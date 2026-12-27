import SwiftUI
import SiftCore

struct FeedFilterBar: View {
    let filters: [FeedFilter]
    let selection: FeedFilter
    var onSelect: (FeedFilter) -> Void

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
        }
        .background(.bar)
    }
}
