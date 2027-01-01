import SwiftUI
import UIKit

/// Interactive editor preview canvas supporting Pinch-to-Zoom (`1×...5×`), Drag-to-Pan,
/// double-tap zoom reset, press-and-hold Original peek, and draggable Split-Screen Before/After Wipe.
public struct SplitCompareZoomCanvas: View {
    public let originalImage: UIImage
    public let editedImage: UIImage
    @Binding public var isSplitWipeEnabled: Bool
    @Binding public var splitFraction: CGFloat
    @Binding public var isShowingOriginalHold: Bool

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero

    public init(
        originalImage: UIImage,
        editedImage: UIImage,
        isSplitWipeEnabled: Binding<Bool>,
        splitFraction: Binding<CGFloat>,
        isShowingOriginalHold: Binding<Bool>
    ) {
        self.originalImage = originalImage
        self.editedImage = editedImage
        self._isSplitWipeEnabled = isSplitWipeEnabled
        self._splitFraction = splitFraction
        self._isShowingOriginalHold = isShowingOriginalHold
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let splitX = min(max(splitFraction, 0.05), 0.95) * width

            ZStack {
                if isSplitWipeEnabled {
                    Image(uiImage: editedImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(zoomScale)
                        .offset(panOffset)

                    Image(uiImage: originalImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                        .mask(
                            HStack(spacing: 0) {
                                Rectangle().frame(width: splitX)
                                Spacer(minLength: 0)
                            }
                        )

                    // Vertical draggable split-screen wipe divider
                    ZStack {
                        Rectangle()
                            .fill(Color.yellow)
                            .frame(width: 2, height: geo.size.height)
                        Circle()
                            .fill(Color.yellow)
                            .frame(width: 28, height: 28)
                            .overlay(
                                Image(systemName: "arrow.left.and.right")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.black)
                            )
                    }
                    .position(x: splitX, y: geo.size.height * 0.5)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                splitFraction = min(max(value.location.x / width, 0.05), 0.95)
                            }
                    )
                } else {
                    Image(uiImage: isShowingOriginalHold ? originalImage : editedImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                        .contentShape(Rectangle())
                        .onLongPressGesture(minimumDuration: 0.08, maximumDistance: 40, perform: {}, onPressingChanged: { pressing in
                            if zoomScale <= 1.02 {
                                isShowingOriginalHold = pressing
                            }
                        })
                }
            }
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        zoomScale = min(max(lastZoomScale * value.magnification, 1.0), 5.0)
                    }
                    .onEnded { _ in
                        lastZoomScale = zoomScale
                        if zoomScale <= 1.02 {
                            withAnimation(.easeOut(duration: 0.18)) {
                                zoomScale = 1.0
                                lastZoomScale = 1.0
                                panOffset = .zero
                                lastPanOffset = .zero
                            }
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        guard zoomScale > 1.02, !isSplitWipeEnabled else { return }
                        panOffset = CGSize(
                            width: lastPanOffset.width + value.translation.width,
                            height: lastPanOffset.height + value.translation.height
                        )
                    }
                    .onEnded { _ in
                        guard zoomScale > 1.02, !isSplitWipeEnabled else { return }
                        lastPanOffset = panOffset
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if zoomScale > 1.05 {
                        zoomScale = 1.0
                        lastZoomScale = 1.0
                        panOffset = .zero
                        lastPanOffset = .zero
                    } else {
                        zoomScale = 2.5
                        lastZoomScale = 2.5
                    }
                }
            }
        }
    }
}
