import ModelLab
import SwiftUI

/// Model Lab sheet for inspecting Apple Native, Apple Vision, and audited permissive optional
/// Core ML models, their licenses, and local install/cleanup status.
public struct ModelLabView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTier: ModelExecutionTier = .autoBest
    @State private var installStates: [String: ModelInstallState] = [:]
    @State private var statusMessage: String?

    private let downloadManager = ModelDownloadManager()

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section("Execution Tier") {
                    Picker("Tier", selection: $selectedTier) {
                        ForEach(ModelExecutionTier.allCases) { tier in
                            Text(tier.displayName).tag(tier)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text("Models load strictly one at a time and release memory immediately after inference. Only MIT, Apache-2.0, BSD, and Apple System frameworks are permitted.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Section("Audited Model Catalog") {
                    ForEach(ModelCatalog.models(for: selectedTier)) { model in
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
                await refreshStates()
            }
        }
    }

    @ViewBuilder
    private func installStatusView(for model: ModelDescriptor) -> some View {
        let state = installStates[model.id] ?? (model.requiresDownload ? .notInstalled : .builtIn)
        switch state {
        case .builtIn:
            Text("Built-In")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
        case .notInstalled:
            Text("Optional • ~\(model.estimatedSizeMB) MB")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .downloading(let progress):
            Text("Downloading \(Int(progress * 100))%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.blue)
        case .installed:
            Button("Remove", role: .destructive) {
                Task {
                    do {
                        try await downloadManager.deleteModel(model)
                        await refreshStates()
                        statusMessage = "Removed \(model.displayName) from local storage."
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                }
            }
            .font(.caption2.weight(.semibold))
        case .failed(let message):
            Text(message)
                .font(.caption2)
                .foregroundStyle(.red)
        }
    }

    private func refreshStates() async {
        var updated: [String: ModelInstallState] = [:]
        for model in ModelCatalog.allModels {
            updated[model.id] = await downloadManager.state(for: model)
        }
        installStates = updated
    }
}
