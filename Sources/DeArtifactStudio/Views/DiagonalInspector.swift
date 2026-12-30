import DeArtifactCore
import SwiftUI

struct DiagonalGridToggle: View {
    @Binding var parameters: ArtifactParameters

    var body: some View {
        Toggle(tr("대각선 격자 제거"), isOn: Binding(
            get: { parameters.diagonalGrid ?? false },
            set: { parameters.diagonalGrid = $0 }
        ))
        .disabled(parameters.residualStrength == nil)
    }
}
