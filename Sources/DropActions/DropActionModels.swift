import Foundation
import MacAndChibiCore

/// Outcome status of a Drop-to-Do remote worker request.
public enum DropActionStatus: String, Sendable, Equatable {
    case processed
    case fallbackLocal
    case error
}

/// Optional binary file returned by the remote Drop-to-Do worker (e.g. compressed audio or CSV).
public struct DropWorkerOutputFile: Sendable, Codable, Equatable {
    public var filename: String
    public var base64Data: String

    public init(filename: String, base64Data: String) {
        self.filename = filename
        self.base64Data = base64Data
    }
}

/// JSON payload returned by `POST /v1/drop` on the remote Drop-to-Do server.
public struct DropWorkerResponse: Sendable, Codable, Equatable {
    public var status: String?
    public var action: String?
    public var clipboardText: String?
    public var renameTo: String?
    public var outputFile: DropWorkerOutputFile?
    public var bubbleText: String?
    public var detail: String?

    public init(
        status: String? = "ok",
        action: String? = nil,
        clipboardText: String? = nil,
        renameTo: String? = nil,
        outputFile: DropWorkerOutputFile? = nil,
        bubbleText: String? = nil,
        detail: String? = nil
    ) {
        self.status = status
        self.action = action
        self.clipboardText = clipboardText
        self.renameTo = renameTo
        self.outputFile = outputFile
        self.bubbleText = bubbleText
        self.detail = detail
    }
}

/// Result applied locally on macOS after a Drop-to-Do invocation.
public struct DropActionResult: Sendable, Equatable {
    public var status: DropActionStatus
    public var kind: DropContentKind
    public var clipboardText: String?
    public var renamedFileURL: URL?
    public var savedOutputURL: URL?
    public var bubbleText: String?
    public var detail: String?

    public init(
        status: DropActionStatus,
        kind: DropContentKind,
        clipboardText: String? = nil,
        renamedFileURL: URL? = nil,
        savedOutputURL: URL? = nil,
        bubbleText: String? = nil,
        detail: String? = nil
    ) {
        self.status = status
        self.kind = kind
        self.clipboardText = clipboardText
        self.renamedFileURL = renamedFileURL
        self.savedOutputURL = savedOutputURL
        self.bubbleText = bubbleText
        self.detail = detail
    }
}

/// Live capability report returned by `GET /health` on the remote Drop-to-Do server.
public struct DropServerHealth: Sendable, Codable, Equatable {
    public var isReachable: Bool
    public var ollamaAvailable: Bool
    public var visionModel: String?
    public var textModel: String?
    public var speachesAvailable: Bool
    public var ffmpegAvailable: Bool
    public var gpuUtilizationPercent: Double
    public var gamingMode: Bool
    public var activeJobName: String?
    public var capabilities: [String]
    public var message: String

    private enum CodingKeys: String, CodingKey {
        case isReachable
        case ollamaAvailable
        case visionModel
        case textModel
        case speachesAvailable
        case ffmpegAvailable
        case gpuUtilizationPercent
        case gamingMode
        case activeJobName
        case capabilities
        case message
    }

    public init(
        isReachable: Bool,
        ollamaAvailable: Bool = false,
        visionModel: String? = nil,
        textModel: String? = nil,
        speachesAvailable: Bool = false,
        ffmpegAvailable: Bool = false,
        gpuUtilizationPercent: Double = 0,
        gamingMode: Bool = false,
        activeJobName: String? = nil,
        capabilities: [String] = [],
        message: String
    ) {
        self.isReachable = isReachable
        self.ollamaAvailable = ollamaAvailable
        self.visionModel = visionModel
        self.textModel = textModel
        self.speachesAvailable = speachesAvailable
        self.ffmpegAvailable = ffmpegAvailable
        self.gpuUtilizationPercent = gpuUtilizationPercent
        self.gamingMode = gamingMode
        self.activeJobName = activeJobName
        self.capabilities = capabilities
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isReachable = try c.decodeIfPresent(Bool.self, forKey: .isReachable) ?? true
        self.ollamaAvailable = try c.decodeIfPresent(Bool.self, forKey: .ollamaAvailable) ?? false
        self.visionModel = try c.decodeIfPresent(String.self, forKey: .visionModel)
        self.textModel = try c.decodeIfPresent(String.self, forKey: .textModel)
        self.speachesAvailable = try c.decodeIfPresent(Bool.self, forKey: .speachesAvailable) ?? false
        self.ffmpegAvailable = try c.decodeIfPresent(Bool.self, forKey: .ffmpegAvailable) ?? false
        self.gpuUtilizationPercent = try c.decodeIfPresent(Double.self, forKey: .gpuUtilizationPercent) ?? 0
        self.gamingMode = try c.decodeIfPresent(Bool.self, forKey: .gamingMode) ?? false
        self.activeJobName = try c.decodeIfPresent(String.self, forKey: .activeJobName)
        self.capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        self.message = try c.decodeIfPresent(String.self, forKey: .message) ?? "Connected"
    }
}
