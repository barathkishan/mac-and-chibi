import Foundation
import AppKit
import CoreAudio
import Network
import MacAndChibiCore

/// Monitors network availability, Bluetooth audio connections, and external volume mounts (S12–S14).
@MainActor
internal final class ConnectivitySensor {
    private final class CleanupState: @unchecked Sendable {
        private let lock = NSLock()
        var pathMonitor: NWPathMonitor?
        var audioListenerQueue: DispatchQueue?
        var audioListenerBlock: AudioObjectPropertyListenerBlock?
        var mountObserver: NSObjectProtocol?

        func invalidateAll() {
            lock.lock()
            let monitor = pathMonitor
            let queue = audioListenerQueue
            let block = audioListenerBlock
            let observer = mountObserver
            pathMonitor = nil
            audioListenerQueue = nil
            audioListenerBlock = nil
            mountObserver = nil
            lock.unlock()

            monitor?.cancel()

            if let block {
                var address = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &address,
                    queue,
                    block
                )
            }

            if let observer {
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
            }
        }
    }

    var onEvent: ((MacEvent) -> Void)?
    private(set) var isWiFiConnected: Bool = true

    private var isRunning = false
    private var lastOutputDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private let cleanupState = CleanupState()
    private let networkQueue = DispatchQueue(label: "com.macandchibi.perception.network", qos: .utility)

    init() {}

    deinit {
        cleanupState.invalidateAll()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true

        startNetworkMonitor()
        startAudioOutputListener()
        startVolumeMountObserver()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        cleanupState.invalidateAll()
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        cleanupState.pathMonitor = monitor

        monitor.pathUpdateHandler = { [weak self] path in
            let isSatisfied = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.isWiFiConnected = isSatisfied
            }
        }
        monitor.start(queue: networkQueue)
    }

    private func startAudioOutputListener() {
        lastOutputDeviceID = Self.readDefaultOutputDeviceID()

        let listenerQueue = DispatchQueue(label: "com.macandchibi.perception.audio.route", qos: .utility)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.handleDefaultOutputDeviceChanged()
            }
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            block
        )

        if status == noErr {
            cleanupState.audioListenerQueue = listenerQueue
            cleanupState.audioListenerBlock = block
        }
    }

    private func handleDefaultOutputDeviceChanged() {
        guard isRunning else { return }

        let newDeviceID = Self.readDefaultOutputDeviceID()
        guard newDeviceID != AudioDeviceID(kAudioObjectUnknown),
              newDeviceID != lastOutputDeviceID
        else {
            return
        }

        lastOutputDeviceID = newDeviceID

        if Self.isBluetoothDevice(newDeviceID) {
            let name = Self.readAudioDeviceName(newDeviceID) ?? "Bluetooth Audio"
            onEvent?(.bluetoothAudioConnected(name: name))
        }
    }

    private func startVolumeMountObserver() {
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            let localizedName = notification.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String
            Task { @MainActor [weak self] in
                self?.handleVolumeMounted(url: volumeURL, localizedName: localizedName)
            }
        }
        cleanupState.mountObserver = observer
    }

    private func handleVolumeMounted(url: URL?, localizedName: String?) {
        guard isRunning else { return }

        if let url {
            let path = url.path
            if path.hasPrefix("/System/Volumes") || path.hasPrefix("/Library/Developer") {
                return
            }

            if let values = try? url.resourceValues(forKeys: [.volumeIsBrowsableKey, .volumeIsInternalKey, .volumeLocalizedNameKey]) {
                if values.volumeIsBrowsable == false || values.volumeIsInternal == true {
                    return
                }
                let resolvedName = values.volumeLocalizedName ?? localizedName ?? url.lastPathComponent
                onEvent?(.externalVolumeMounted(name: resolvedName))
                return
            }
        }

        let fallbackName = localizedName ?? url?.lastPathComponent ?? "External Drive"
        onEvent?(.externalVolumeMounted(name: fallbackName))
    }

    // MARK: - CoreAudio Helpers

    private static func readDefaultOutputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private static func isBluetoothDevice(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transportType: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)

        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &transportType)
        guard status == noErr else { return false }

        return transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func readAudioDeviceName(_ deviceID: AudioDeviceID) -> String? {
        for selector in [kAudioDevicePropertyDeviceNameCFString, kAudioObjectPropertyName] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfName: Unmanaged<CFString>?
            var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)

            let status = withUnsafeMutablePointer(to: &cfName) { pointer in
                AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, pointer)
            }
            if status == noErr, let retained = cfName {
                let value = retained.takeRetainedValue() as String
                if !value.isEmpty {
                    return value
                }
            }
        }
        return nil
    }
}
