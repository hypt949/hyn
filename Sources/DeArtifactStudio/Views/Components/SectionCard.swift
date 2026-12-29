import SwiftUI

/// The one card used for every sidebar section: icon tile, title, optional subtitle/badge, optional on/off switch.
struct SectionCard<Content: View>: View {
    private let tint = Theme.accent
    let title: String
    var subtitle: String? = nil
    let icon: String
    var accent: Color = Theme.accent  // ignored: one functional accent app-wide
    var badge: String? = nil
    var isOn: Binding<Bool>? = nil
    var dimmed = false
    @ViewBuilder var content: () -> Content

    private var active: Bool { isOn?.wrappedValue ?? true }

    var body: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.medium)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if let badge, active {
                    Text(badge).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let isOn {
                    Toggle(title, isOn: isOn.animation(Theme.motion))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            if active {
                content().disabled(dimmed)
            }
        }
    }
}

/// Small uppercase label that groups cards in the sidebar.
struct SectionHeader: View {
    let text: String
    var body: some View {
        EmptyView()  // Form sections already group content
    }
}

/// Muted helper text under controls.
struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
