import SwiftUI

/// Shared palette and surface styles for the studio.
public enum Theme {
    // System semantic colors: follow light/dark, increased contrast and the user's accent color.
    public static let canvas = Color(nsColor: .underPageBackgroundColor)
    public static let sidebar = Color.clear
    public static let panel = Color.clear
    public static let surface = Color(nsColor: .controlBackgroundColor)
    public static let accent = Color.accentColor
    public static let accent2 = Color.accentColor
    public static let success = Color.green
    public static let gradient = LinearGradient(colors: [Color.accentColor], startPoint: .top, endPoint: .bottom)
    public static let stroke = Color(nsColor: .separatorColor)
    public static let motion = Animation.easeOut(duration: 0.15)

    public enum Space {
        public static let xs: CGFloat = 4, sm: CGFloat = 8, md: CGFloat = 10, lg: CGFloat = 14, xl: CGFloat = 20
    }

    public enum Font {
        public static let title = SwiftUI.Font.system(size: 13, weight: .semibold)
        public static let body = SwiftUI.Font.system(size: 12)
        public static let caption = SwiftUI.Font.system(size: 11)
        public static let mono = SwiftUI.Font.system(size: 11, weight: .medium, design: .monospaced)
    }
}

struct CardStyle: ViewModifier {
    var highlight: Color? = nil
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(highlight == nil ? Theme.stroke : Theme.accent.opacity(0.3), lineWidth: 1)
            )
    }
}

extension View {
    func cardStyle(highlight: Color? = nil) -> some View { modifier(CardStyle(highlight: highlight)) }
}
