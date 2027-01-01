import CoreGraphics
import SwiftUI
import UIKit

/// PhotoKit gallery browser showing FinalCam captures with metadata badges and non-destructive editor access.
public struct BasicGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    let libraryService: PhotoLibraryService

    @State private var assets: [GalleryAssetItem] = []
    @State private var selectedAsset: GalleryAssetItem?
    @State private var isLoading: Bool = true

    private let columns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2)
    ]

    public init(libraryService: PhotoLibraryService) {
        self.libraryService = libraryService
    }

    public var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading Photos...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if assets.isEmpty {
                    ContentUnavailableView(
                        "No Photos Yet",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("Photos you capture in FinalCam will appear here.")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(assets) { asset in
                                GalleryThumbnailCell(asset: asset, libraryService: libraryService)
                                    .onTapGesture {
                                        selectedAsset = asset
                                    }
                            }
                        }
                    }
                }
            }
            .background(Color.black)
            .navigationTitle("FinalCam Gallery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task {
                await reloadAssets()
            }
            .sheet(item: $selectedAsset) { asset in
                GalleryDetailView(
                    asset: asset,
                    libraryService: libraryService,
                    onGalleryUpdated: {
                        Task { await reloadAssets() }
                    }
                )
            }
        }
        .preferredColorScheme(.dark)
    }

    private func reloadAssets() async {
        assets = await libraryService.fetchRecentAssets(limit: 120)
        isLoading = false
    }
}

private struct GalleryThumbnailCell: View {
    let asset: GalleryAssetItem
    let libraryService: PhotoLibraryService
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.white.opacity(0.08)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
            if asset.isVideo {
                Image(systemName: "video.fill")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(.black.opacity(0.6), in: Circle())
                    .padding(5)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .task(id: asset.id) {
            image = await libraryService.loadImage(
                for: asset.id,
                targetSize: CGSize(width: 260, height: 260)
            )
        }
    }
}

private struct GalleryDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let asset: GalleryAssetItem
    let libraryService: PhotoLibraryService
    let onGalleryUpdated: () -> Void

    @State private var fullImage: UIImage?
    @State private var showEditor: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black.ignoresSafeArea()
                    if let fullImage {
                        Image(uiImage: fullImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ProgressView()
                    }
                }

                HStack {
                    Label(asset.isVideo ? "Video" : "Photo", systemImage: asset.isVideo ? "video" : "photo")
                    Spacer()
                    Text(asset.resolutionLabel)
                        .monospacedDigit()
                    Spacer()
                    Text(asset.creationDate.formatted(date: .abbreviated, time: .shortened))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(white: 0.08))
            }
            .navigationTitle(asset.resolutionLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !asset.isVideo {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Edit") {
                            showEditor = true
                        }
                        .fontWeight(.semibold)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
            .task(id: asset.id) {
                fullImage = await libraryService.loadImage(
                    for: asset.id,
                    targetSize: CGSize(width: 2048, height: 2048)
                )
            }
            .fullScreenCover(isPresented: $showEditor) {
                PhotoEditorView(
                    asset: asset,
                    libraryService: libraryService,
                    onSavedCopy: onGalleryUpdated
                )
            }
        }
        .preferredColorScheme(.dark)
    }
}
