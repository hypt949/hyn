import SwiftUI

/// Liquid Glass capsule tab bar: the selected item floats as a lighter glass pill that morphs between tabs.
struct GlassTabs<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    @Namespace private var ns

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(items, id: \.self) { item in
                    let selected = item == selection
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { selection = item }
                    } label: {
                        Text(title(item))
                            .font(.system(size: 13, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .background {
                        if selected {
                            Capsule().fill(.white.opacity(0.12))
                                .glassEffect(.regular.interactive(), in: .capsule)
                                .matchedGeometryEffect(id: "pill", in: ns)
                        }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .glassEffect(.regular, in: .capsule)
        }
    }
}

extension View {
    /// Floating glass capsule for overlays on the canvas.
    func glassCapsule() -> some View { glassEffect(.regular, in: .capsule) }
}
