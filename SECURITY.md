# Security & Privacy Policy

## Local-Only Design

**Mac & Chibi** is built from the ground up as a local-first macOS desktop companion:

- **Zero Telemetry or Network Calls:** The application never phones home, never collects analytics, and makes no outbound network requests. All perception runs locally on-device.
- **Zero Clipboard History:** Dragging files, images, or text onto the companion writes directly to `NSPasteboard.general` without saving history to disk.
- **Minimal Permissions:** All core sensors (power, CPU/thermal state, window bounds, full-screen detection, Caps Lock hardware LED state, media state, Downloads/Trash events) operate without elevated privileges or Screen Recording permissions.
- **Optional Accessibility:** Accessibility (`AXIsProcessTrusted`) is strictly optional and only used to read exact Battery / Wi-Fi menu bar icon coordinates (`NSStatusBar` positioning). The app never logs keystrokes or reads document contents.

## Supported Versions

| Version | Supported |
| --- | --- |
| 1.0.x | Yes |

## Reporting a Vulnerability

If you discover a security or privacy issue, please do **not** open a public issue with exploit details. Instead:

- Open a private **GitHub Security Advisory** via the repository's **Security** tab, or contact the maintainer directly.
- Include steps to reproduce, your macOS version, and the app version from the menu bar tooltip (`Mac & Chibi v1.0.0`).
