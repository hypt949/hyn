import DeArtifactCore
import SwiftUI

/// Precision pro-app slider row with formatted numeric readout and double-click reset to default.
public struct SliderRow: View {
    let title: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let defaultValue: Float
    let format: FormatStyle
    var accentColor: Color = Theme.accent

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
        accentColor: Color = Theme.accent
    ) {
        self.title = title
        self._value = value
        self.range = range
        self.defaultValue = defaultValue
        self.format = format
        self.accentColor = accentColor
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                label
                Spacer()
                valueText
            }
            slider
        }
    }

    private var label: some View {
        Text(title)
            .onTapGesture(count: 2) { value = defaultValue }
            .help(tr("더블 클릭하여 기본값으로 초기화"))
    }

    private var slider: some View {
        Slider(value: $value, in: range).labelsHidden().controlSize(.small).frame(maxWidth: .infinity)
    }

    private var valueText: some View {
        Text(formattedValue)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            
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
