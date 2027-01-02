@preconcurrency import AVFoundation
import AVKit
import CoreGraphics
import SwiftUI
import UIKit

/// PhotoKit gallery browser showing FinalCam captures with video playback, failed-load recovery,
/// pending video save retry, and non-destructive editor access.
public struct BasicGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    let libraryService: PhotoLibraryService

    @State private var assets: [GalleryAssetItem] = []
    @State private var selectedAsset: GalleryAssetItem?
    @State private var isLoading: Bool = true
    @State private var pendingVideoCount: Int = 0
    @State private var retryStatusMessage: String?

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
            VStack(spacing: 0) {
                if pendingVideoCount > 0 {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                        Text("\(pendingVideoCount) video(s) failed to save")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        Button("Retry") {
                            Task {
                                let res = await libraryService.retryPendingVideoSaves()
                                retryStatusMessage = res.remaining == 0
                                    ? "Saved \(res.saved) pending video(s)."
                                    : "Saved \(res.saved); \(res.remaining) still pending."
                                await reloadAssets()
                            }
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.yellow)

                        Button("Discard", role: .destructive) {
                            Task {
                                await libraryService.discardPendingVideoSaves()
                                retryStatusMessage = nil
                                await reloadAssets()
                            }
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.1))
                }

                if let retryStatusMessage {
                    Text(retryStatusMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }

                Group {
                    if isLoading {
                        ProgressView("Loading Photos...")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if assets.isEmpty {
                        ContentUnavailableView(
                            "No Photos Yet",
                            systemImage: "photo.on.rectangle.angled",
                            description: Text("Photos and videos you capture in FinalCam will appear here.")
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
        pendingVideoCount = await libraryService.pendingFailedVideoCount()
        isLoading = false
    }
}

private struct GalleryThumbnailCell: View {
    let asset: GalleryAssetItem
    let libraryService: PhotoLibraryService
    @State private var image: UIImage?
    @State private var loadFailed: Bool = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.white.opacity(0.08)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if loadFailed {
                Image(systemName: "photo.badge.exclamationmark")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            loadFailed = false
            let loaded = await libraryService.loadImage(
                for: asset.id,
                targetSize: CGSize(width: 260, height: 260)
            )
            image = loaded
            loadFailed = (loaded == nil)
        }
    }
}

private struct GalleryDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let asset: GalleryAssetItem
    let libraryService: PhotoLibraryService
    let onGalleryUpdated: () -> Void

    @State private var fullImage: UIImage?
    @State private var videoPlayer: AVPlayer?
    @State private var isLoadingMedia: Bool = true
    @State private var loadFailed: Bool = false
    @State private var showEditor: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black.ignoresSafeArea()
                    if asset.isVideo, let videoPlayer {
                        VideoPlayer(player: videoPlayer)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .onAppear { videoPlayer.play() }
                            .onDisappear { videoPlayer.pause() }
                    } else if let fullImage {
                        Image(uiImage: fullImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if isLoadingMedia {
                        ProgressView()
                    } else if loadFailed {
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.largeTitle)
                                .foregroundStyle(.yellow)
                            Text("Unable to load \(asset.isVideo ? "video" : "photo").")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Retry") {
                                Task { await loadMedia() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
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
                await loadMedia()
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

    private func loadMedia() async {
        isLoadingMedia = true
        loadFailed = false
        defer { isLoadingMedia = false }

        if asset.isVideo {
            if let box = await libraryService.loadVideoPlayerItem(for: asset.id) {
                videoPlayer = AVPlayer(playerItem: box.playerItem)
            } else {
                loadFailed = true
            }
        } else {
            if let img = await libraryService.loadImage(
                for: asset.id,
                targetSize: CGSize(width: 2048, height: 2048)
            ) {
                fullImage = img
            } else {
                loadFailed = true
            }
        }
    }
}
