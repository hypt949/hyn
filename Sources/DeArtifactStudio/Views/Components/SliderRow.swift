import SwiftUI

/// Precision pro-app slider row with formatted numeric readout and double-click reset to default.
public struct SliderRow: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let defaultValue: Float
    let format: FormatStyle
    var accentColor: Color = .accentColor

    public enum FormatStyle {
        case percent
        case decimal(Int)
        case pixels
    }

    public init(
        _ title: String,
        value: Binding<Float>,
        in range: ClosedRange<Float> = 0...1,
        defaultValue: Float,
        format: FormatStyle = .percent,
        accentColor: Color = .accentColor
    ) {
        self.title = title
        self._value = value
        self.range = range
        self.defaultValue = defaultValue
        self.format = format
        self.accentColor = accentColor
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .onTapGesture(count: 2) {
                        value = defaultValue
                    }
                    .help("더블 클릭하여 기본값으로 초기화")
                Spacer()
                Text(formattedValue)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.88))
            }
            Slider(value: $value, in: range)
                .controlSize(.small)
                .tint(accentColor)
        }
    }

    private var formattedValue: String {
        switch format {
        case .percent:
            return "\(Int(round(value * 100)))%"
        case .decimal(let digits):
            return String(format: "%.\(digits)f", value)
        case .pixels:
            return String(format: "%.1f px", value)
        }
    }
}
