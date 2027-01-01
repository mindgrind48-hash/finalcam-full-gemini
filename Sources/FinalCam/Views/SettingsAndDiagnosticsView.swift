import SharedCore
import SwiftUI

/// Settings and live hardware/memory diagnostics sheet for FinalCam.
public struct SettingsAndDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings: FinalCamSettings = .defaults
    @State private var diagnostics: RuntimeDiagnosticsSnapshot = .capture()
    @State private var statusBanner: String?

    private let settingsStore: AppSettingsStore

    public init(settingsStore: AppSettingsStore = AppSettingsStore()) {
        self.settingsStore = settingsStore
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

                    Button("Refresh Diagnostics") {
                        diagnostics = .capture()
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
                diagnostics = .capture()
            }
        }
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
