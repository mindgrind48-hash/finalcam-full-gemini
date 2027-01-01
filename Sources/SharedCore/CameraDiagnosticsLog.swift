import Foundation
import os

/// 18 structured diagnostic categories covering the entire FinalCam capture, processing, and storage pipeline.
public enum DiagnosticCategory: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case session
    case capture
    case exposure
    case focus
    case zoom
    case hdr
    case raw
    case depth
    case bokeh
    case skin
    case style
    case filmLook
    case vault
    case editor
    case modelLab
    case motion
    case thermal
    case memory

    public var id: String { rawValue }
}

public enum DiagnosticSeverity: String, CaseIterable, Sendable, Equatable, Codable {
    case debug
    case info
    case warning
    case error
}

public struct DiagnosticLogEntry: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let category: DiagnosticCategory
    public let severity: DiagnosticSeverity
    public let message: String
    public let metadata: [String: String]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: DiagnosticCategory,
        severity: DiagnosticSeverity,
        message: String,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.severity = severity
        self.message = message
        self.metadata = metadata
    }
}

/// Hardware capability matrix row captured at runtime for diagnostic troubleshooting.
public struct HardwareCapabilityMatrixEntry: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let lensName: String
    public let supportsProRAW: Bool
    public let supports48MP: Bool
    public let supportsDepth: Bool
    public let supportsTorch: Bool
    public let minZoom: Double
    public let maxZoom: Double

    public init(
        id: String,
        lensName: String,
        supportsProRAW: Bool,
        supports48MP: Bool,
        supportsDepth: Bool,
        supportsTorch: Bool,
        minZoom: Double,
        maxZoom: Double
    ) {
        self.id = id
        self.lensName = lensName
        self.supportsProRAW = supportsProRAW
        self.supports48MP = supports48MP
        self.supportsDepth = supportsDepth
        self.supportsTorch = supportsTorch
        self.minZoom = minZoom
        self.maxZoom = maxZoom
    }
}

/// Privacy-filtered diagnostics bundle safe to export via system share sheet.
public struct PrivacySanitizedDiagnosticsBundle: Sendable, Equatable, Codable {
    public let generatedAt: Date
    public let runtimeSnapshot: RuntimeDiagnosticsSnapshot
    public let capabilityMatrix: [HardwareCapabilityMatrixEntry]
    public let events: [DiagnosticLogEntry]

    public init(
        generatedAt: Date = Date(),
        runtimeSnapshot: RuntimeDiagnosticsSnapshot,
        capabilityMatrix: [HardwareCapabilityMatrixEntry],
        events: [DiagnosticLogEntry]
    ) {
        self.generatedAt = generatedAt
        self.runtimeSnapshot = runtimeSnapshot
        self.capabilityMatrix = capabilityMatrix
        self.events = events
    }
}

/// Strips sensitive GPS coordinates and local container/home file paths from exported diagnostic strings.
public enum DiagnosticsPrivacySanitizer {
    private static let sensitiveMetadataKeys: Set<String> = [
        "gps", "latitude", "longitude", "altitude", "location", "filepath", "path", "url", "home"
    ]

    public static func sanitize(text: String) -> String {
        var result = text
        // Redact absolute UNIX/iOS sandbox paths (e.g., /var/mobile/..., /Users/..., /private/var/...)
        let pathPattern = #"(?:/private/var|/var/mobile|/Users|/working_dir)[^\s"',}\]]*"#
        if let regex = try? NSRegularExpression(pattern: pathPattern, options: []) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "<redacted-path>")
        }
        // Redact decimal lat/lon coordinate pairs (e.g., 37.7749, -122.4194)
        let coordPattern = #"-?\d{1,2}\.\d{4,}\s*,\s*-?\d{1,3}\.\d{4,}"#
        if let regex = try? NSRegularExpression(pattern: coordPattern, options: []) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "<redacted-gps>")
        }
        return result
    }

    public static func sanitize(metadata: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in metadata {
            let lower = k.lowercased()
            if sensitiveMetadataKeys.contains(where: { lower.contains($0) }) {
                out[k] = "<redacted>"
            } else {
                out[k] = sanitize(text: v)
            }
        }
        return out
    }
}

/// Actor-isolated structured 18-category ring-buffer diagnostics log with privacy-filtered JSON export.
public actor CameraDiagnosticsLog {
    public static let shared = CameraDiagnosticsLog()

    public let capacity: Int
    private var entries: [DiagnosticLogEntry] = []
    private var capabilityMatrix: [HardwareCapabilityMatrixEntry] = []

    public init(capacity: Int = 500) {
        self.capacity = max(16, capacity)
    }

    public func record(
        category: DiagnosticCategory,
        severity: DiagnosticSeverity = .info,
        message: String,
        metadata: [String: String] = [:]
    ) {
        let entry = DiagnosticLogEntry(
            category: category,
            severity: severity,
            message: message,
            metadata: metadata
        )
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
    }

    public func recordThermalState(_ state: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) {
        let label: String
        switch state {
        case .nominal: label = "Nominal"
        case .fair: label = "Fair"
        case .serious: label = "Serious"
        case .critical: label = "Critical"
        @unknown default: label = "Unknown"
        }
        record(
            category: .thermal,
            severity: (state == .serious || state == .critical) ? .warning : .info,
            message: "Thermal state updated to \(label)",
            metadata: ["thermalState": label]
        )
    }

    public func recordMemoryHeadroomCheck() {
        let availableBytes = UInt64(os_proc_available_memory())
        let mb = Double(availableBytes) / (1024.0 * 1024.0)
        record(
            category: .memory,
            severity: mb < 250.0 ? .warning : .info,
            message: String(format: "Jetsam available headroom: %.1f MB", mb),
            metadata: ["availableMB": String(format: "%.1f", mb)]
        )
    }

    public func updateCapabilityMatrix(_ matrix: [HardwareCapabilityMatrixEntry]) {
        capabilityMatrix = matrix
    }

    public func recentEntries(limit: Int = 50) -> [DiagnosticLogEntry] {
        Array(entries.suffix(max(1, limit)))
    }

    public func totalEntryCount() -> Int {
        entries.count
    }

    public func clear() {
        entries.removeAll()
    }

    /// Builds a privacy-sanitized diagnostics bundle stripping GPS coordinates and local file paths.
    public func makePrivacySanitizedBundle(
        runtimeSnapshot: RuntimeDiagnosticsSnapshot = .capture()
    ) -> PrivacySanitizedDiagnosticsBundle {
        let sanitizedEvents = entries.map { entry in
            DiagnosticLogEntry(
                id: entry.id,
                timestamp: entry.timestamp,
                category: entry.category,
                severity: entry.severity,
                message: DiagnosticsPrivacySanitizer.sanitize(text: entry.message),
                metadata: DiagnosticsPrivacySanitizer.sanitize(metadata: entry.metadata)
            )
        }
        return PrivacySanitizedDiagnosticsBundle(
            generatedAt: Date(),
            runtimeSnapshot: runtimeSnapshot,
            capabilityMatrix: capabilityMatrix,
            events: sanitizedEvents
        )
    }

    /// Encodes the privacy-sanitized diagnostics bundle to pretty-printed UTF-8 JSON for sharing.
    public func exportPrivacySafeJSONString(
        runtimeSnapshot: RuntimeDiagnosticsSnapshot = .capture()
    ) -> String {
        let bundle = makePrivacySanitizedBundle(runtimeSnapshot: runtimeSnapshot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(bundle),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}
