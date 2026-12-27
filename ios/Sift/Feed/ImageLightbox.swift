import SwiftUI

struct ImageLightbox: View {
    let urls: [URL]
    let startIndex: Int
    var onDismiss: () -> Void

    @State private var selection: Int

    init(urls: [URL], startIndex: Int, onDismiss: @escaping () -> Void) {
        self.urls = urls
        self.startIndex = startIndex
        self.onDismiss = onDismiss
        let clamped = urls.isEmpty ? 0 : min(max(startIndex, 0), urls.count - 1)
        _selection = State(initialValue: clamped)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            TabView(selection: $selection) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                    ZoomableLightboxImage(url: url)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            VStack {
                HStack {
                    if urls.count > 1 {
                        Text("\(selection + 1) / \(urls.count)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.45), in: Capsule())
                            .accessibilityLabel("Image \(selection + 1) of \(urls.count)")
                    }
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel("Close image viewer")
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                Spacer()
            }
            .safeAreaPadding(.top)
        }
        .statusBarHidden(true)
    }
}

private struct ZoomableLightboxImage: View {
    let url: URL

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            FeedMediaImage(url: url, contentMode: .fit, placeholder: Color.black)
                .scaleEffect(scale)
                .offset(offset)
                .gesture(magnifyGesture(in: proxy.size))
                .simultaneousGesture(dragGesture(in: proxy.size))
                .onTapGesture(count: 2, perform: toggleZoom)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .background(Color.black)
        }
    }

    private func magnifyGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                scale = min(max(lastScale * value.magnification, 1), 4)
                offset = clamped(offset, scale: scale, in: size)
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.01 {
                    resetZoom()
                } else {
                    offset = clamped(offset, scale: scale, in: size)
                    lastOffset = offset
                }
            }
    }

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard scale > 1 else { return }
                offset = clamped(
                    CGSize(
                        width: lastOffset.width + value.translation.width,
                        height: lastOffset.height + value.translation.height
                    ),
                    scale: scale,
                    in: size
                )
            }
            .onEnded { _ in
                if scale <= 1 {
                    resetZoom()
                } else {
                    offset = clamped(offset, scale: scale, in: size)
                    lastOffset = offset
                }
            }
    }

    private func toggleZoom() {
        if scale > 1.01 {
            resetZoom()
        } else {
            scale = 2.5
            lastScale = 2.5
        }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }

    private func clamped(_ offset: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let maxX = max((size.width * (scale - 1)) / 2, 0)
        let maxY = max((size.height * (scale - 1)) / 2, 0)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }
}
