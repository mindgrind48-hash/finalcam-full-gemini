import SwiftUI
import UIKit

/// Basic Phase 3 PhotoKit gallery browser showing FinalCam captures with full-screen viewer.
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
                assets = await libraryService.fetchRecentAssets(limit: 120)
                isLoading = false
            }
            .sheet(item: $selectedAsset) { asset in
                GalleryDetailView(asset: asset, libraryService: libraryService)
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct GalleryThumbnailCell: View {
    let asset: GalleryAssetItem
    let libraryService: PhotoLibraryService
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.08)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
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
    @State private var fullImage: UIImage?

    var body: some View {
        NavigationStack {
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
            .navigationTitle("\(asset.pixelWidth) × \(asset.pixelHeight)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
        }
        .preferredColorScheme(.dark)
    }
}
