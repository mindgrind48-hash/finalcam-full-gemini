import ModelLab
import SwiftUI

/// Model Lab sheet for inspecting Apple Native, Apple Vision, and audited permissive optional
/// Core ML models, real on-disk storage usage, and sequential A/B comparison telemetry.
public struct ModelLabView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel = ModelLabViewModel()

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section("Execution Tier") {
                    Picker("Tier", selection: $viewModel.selectedTier) {
                        ForEach(ModelExecutionTier.allCases) { tier in
                            Text(tier.displayName).tag(tier)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text("Models load strictly one at a time and release memory immediately after inference. Only MIT, Apache-2.0, BSD, and Apple System frameworks are permitted.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("On-Device Model Storage") {
                    let usedMB = Double(viewModel.storageSummary.totalInstalledBytes) / (1024.0 * 1024.0)
                    let quotaMB = Double(viewModel.storageSummary.quotaBytes) / (1024.0 * 1024.0)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Installed Optional Models")
                                .font(.subheadline)
                            Spacer()
                            Text(String(format: "%.1f / %.0f MB", usedMB, quotaMB))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: viewModel.storageSummary.quotaUtilizationFraction)
                    }

                    if viewModel.storageSummary.orphanedStagingFileCount > 0 {
                        Button("Clean \(viewModel.storageSummary.orphanedStagingFileCount) Interrupted Staging File(s)") {
                            Task { await viewModel.pruneOrphanedStagingFiles() }
                        }
                        .font(.caption.weight(.semibold))
                    }

                    if viewModel.storageSummary.totalInstalledBytes > 0 {
                        Button("Purge All Optional Models", role: .destructive) {
                            Task { await viewModel.purgeAllOptionalModels() }
                        }
                        .font(.caption.weight(.semibold))
                    }
                }

                if let statusMessage = viewModel.statusMessage {
                    Section {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                if let comparison = viewModel.latestComparison, !comparison.entries.isEmpty {
                    Section("Latest Sequential A/B Telemetry") {
                        ForEach(comparison.entries) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.modelDisplayName)
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(entry.succeeded ? String(format: "%.1f ms", entry.measuredLatencyMilliseconds) : "Aborted")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(entry.succeeded ? .green : .red)
                                }
                                HStack {
                                    Text("Thermal: \(entry.thermalStateLabel)")
                                    Spacer()
                                    let deltaKB = Double(entry.measuredMemoryHeadroomDeltaBytes) / 1024.0
                                    Text(String(format: "RAM Δ: %.0f KB", deltaKB))
                                }
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("Audited Model Catalog") {
                    ForEach(ModelCatalog.models(for: viewModel.selectedTier)) { model in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(model.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(model.license.rawValue)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.blue.opacity(0.15), in: Capsule())
                            }

                            Text(model.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack {
                                Text(model.category.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                installStatusView(for: model)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Model Lab")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task {
                await viewModel.refresh()
            }
        }
    }

    @ViewBuilder
    private func installStatusView(for model: ModelDescriptor) -> some View {
        let state = viewModel.installStates[model.id] ?? (model.requiresDownload ? .notInstalled : .builtIn)
        switch state {
        case .builtIn:
            Text("Built-In")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
        case .notInstalled:
            Button("Download (~\(model.estimatedSizeMB) MB)") {
                Task { await viewModel.downloadModel(model) }
            }
            .font(.caption2.weight(.semibold))
            .buttonStyle(.bordered)
        case .downloading(let progress):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("\(Int(progress * 100))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.blue)
            }
        case .installed:
            Button("Remove", role: .destructive) {
                Task { await viewModel.removeModel(model) }
            }
            .font(.caption2.weight(.semibold))
        case .failed(let message):
            HStack(spacing: 6) {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                Button("Retry") {
                    Task { await viewModel.downloadModel(model) }
                }
                .font(.caption2.weight(.semibold))
            }
        }
    }
}
