import SwiftUI
import SiftCore

struct FeedFilterBar: View {
    let filters: [FeedFilter]
    let selection: FeedFilter
    var onSelect: (FeedFilter) -> Void

    @State private var contentWidth: CGFloat = 0
    @State private var viewportWidth: CGFloat = 0

    private let trailingFadeWidth: CGFloat = 24

    private var showsTrailingFade: Bool {
        viewportWidth > 0 && contentWidth > viewportWidth + 0.5
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.self) { filter in
                    Button {
                        onSelect(filter)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: filter.symbolName)
                                .font(.caption.weight(.semibold))
                            Text(filter.title)
                                .font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(selection == filter ? Color.white : Color.primary)
                        .background(
                            Capsule(style: .continuous)
                                .fill(selection == filter ? Color.accentColor : Color.secondary.opacity(0.12))
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == filter ? [.isSelected] : [])
                    .accessibilityLabel(filter.title)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .preference(key: FeedFilterBarContentWidthKey.self, value: proxy.size.width)
                }
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .preference(key: FeedFilterBarViewportWidthKey.self, value: proxy.size.width)
            }
        }
        .onPreferenceChange(FeedFilterBarContentWidthKey.self) { contentWidth = $0 }
        .onPreferenceChange(FeedFilterBarViewportWidthKey.self) { viewportWidth = $0 }
        .mask(alignment: .leading) {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(.black)
                if showsTrailingFade {
                    LinearGradient(
                        colors: [.black, .black.opacity(0)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: trailingFadeWidth)
                }
            }
        }
        .background(.bar)
    }
}

private struct FeedFilterBarContentWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct FeedFilterBarViewportWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
