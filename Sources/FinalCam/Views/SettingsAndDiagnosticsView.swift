import SharedCore
import SwiftUI

/// Settings and live hardware/memory diagnostics sheet for FinalCam with privacy-safe JSON export.
public struct SettingsAndDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings: FinalCamSettings = .defaults
    @State private var diagnostics: RuntimeDiagnosticsSnapshot = .capture()
    @State private var recentLogEntries: [DiagnosticLogEntry] = []
    @State private var privacySafeJSONExport: String = "{}"
    @State private var statusBanner: String?

    private let settingsStore: AppSettingsStore
    private let diagnosticsLog: CameraDiagnosticsLog

    public init(
        settingsStore: AppSettingsStore = AppSettingsStore(),
        diagnosticsLog: CameraDiagnosticsLog = .shared
    ) {
        self.settingsStore = settingsStore
        self.diagnosticsLog = diagnosticsLog
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("Pro Viewfinder Defaults") {
                    Toggle("Live Luminance Histogram", isOn: $settings.showLiveHistogramByDefault)
                    Toggle("Horizon Level Indicator", isOn: $settings.showHorizonLevelByDefault)
                    Toggle("Zebra Overexposure Stripes", isOn: $settings.showZebraStripesByDefault)
                    Toggle("Focus Peaking Overlay", isOn: $settings.showFocusPeakingByDefault)
                    Toggle("Protect Skin Undertones", isOn: $settings.protectSkinUndertonesByDefault)
                }

                Section("Performance & Storage Guardrails") {
                    Toggle("Abort Heavy Exports on Critical Thermal", isOn: $settings.abortExportsOnCriticalThermal)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Model Lab Storage Quota")
                            Spacer()
                            Text("\(settings.modelStorageQuotaMB) MB")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(settings.modelStorageQuotaMB) },
                                set: { settings.modelStorageQuotaMB = Int($0.rounded()) }
                            ),
                            in: 128...2048,
                            step: 64
                        )
                    }

                    Button("Save Preferences") {
                        Task {
                            do {
                                try await settingsStore.save(settings)
                                statusBanner = "Preferences saved."
                            } catch {
                                statusBanner = error.localizedDescription
                            }
                        }
                    }

                    Button("Reset to Defaults", role: .destructive) {
                        Task {
                            do {
                                settings = try await settingsStore.resetToDefaults()
                                statusBanner = "Preferences reset to defaults."
                            } catch {
                                statusBanner = error.localizedDescription
                            }
                        }
                    }
                }

                if let statusBanner {
                    Section {
                        Text(statusBanner)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Live Hardware & Memory Diagnostics") {
                    diagnosticRow("App Version", "\(diagnostics.appVersion) (\(diagnostics.buildNumber))")
                    diagnosticRow("OS", diagnostics.osVersionString)
                    diagnosticRow("CPU Cores", "\(diagnostics.processorCount)")
                    diagnosticRow(
                        "Physical RAM",
                        String(format: "%.2f GB", Double(diagnostics.physicalMemoryBytes) / (1024.0 * 1024.0 * 1024.0))
                    )
                    diagnosticRow(
                        "Jetsam Headroom",
                        String(format: "%.1f MB", Double(diagnostics.availableJetsamHeadroomBytes) / (1024.0 * 1024.0))
                    )
                    diagnosticRow("Thermal State", diagnostics.thermalStateLabel)
                    diagnosticRow("Low Power Mode", diagnostics.isLowPowerModeEnabled ? "Enabled" : "Off")
                    diagnosticRow("Logged Events (18 Categories)", "\(recentLogEntries.count)")

                    Button("Refresh Diagnostics") {
                        Task { await refreshDiagnostics() }
                    }

                    ShareLink(
                        item: privacySafeJSONExport,
                        subject: Text("FinalCam Privacy-Safe Diagnostics"),
                        message: Text("GPS coordinates and local file paths are stripped automatically.")
                    ) {
                        Label("Export Privacy-Safe Diagnostics JSON", systemImage: "square.and.arrow.up")
                    }
                }

                if !recentLogEntries.isEmpty {
                    Section("Recent Diagnostic Events") {
                        ForEach(recentLogEntries.suffix(8).reversed()) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(entry.category.rawValue.uppercased())
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.yellow)
                                    Text(entry.severity.rawValue.uppercased())
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(entry.message)
                                    .font(.caption)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Settings & Diagnostics")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task {
                settings = await settingsStore.load()
                await refreshDiagnostics()
            }
        }
    }

    private func refreshDiagnostics() async {
        diagnostics = .capture()
        await diagnosticsLog.recordThermalState()
        await diagnosticsLog.recordMemoryHeadroomCheck()
        recentLogEntries = await diagnosticsLog.recentEntries(limit: 50)
        privacySafeJSONExport = await diagnosticsLog.exportPrivacySafeJSONString(runtimeSnapshot: diagnostics)
    }

    private func diagnosticRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
