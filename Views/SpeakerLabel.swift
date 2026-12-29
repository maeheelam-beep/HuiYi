import SwiftUI

/// A label is scoped to this conversation, not a person's identity.
struct SpeakerLabel: View {
    let line: TranscriptLine
    let assign: (Int?) -> Void
    var inline = false
    @State private var selecting = false

    var body: some View {
        Button { selecting = true } label: {
            HStack(spacing: 6) {
                if let slot = line.speaker, SpeakerMode.names.indices.contains(slot) {
                    Image(systemName: ["circle.fill", "circle", "diamond.fill", "diamond", "square.fill",
                                       "square", "triangle.fill", "triangle", "hexagon.fill", "hexagon"][slot])
                        .font(.system(size: 10, weight: .semibold))
                } else {
                    Image(systemName: "mic").font(.system(size: 12, weight: .medium))
                }
                Text(line.speakerTitle).font(.footnote.weight(.semibold))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(white: 0.40))
            }
            .padding(.horizontal, inline ? 0 : 11).padding(.vertical, 6)
            .foregroundStyle(Color(white: line.speaker == nil ? 0.35 : 0.13))
            .background(inline ? Color.clear : Color(white: 0.946), in: Capsule())
            .frame(minHeight: 44, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(CuePressStyle())
        .accessibilityLabel(line.speakerTitle + "，更正说话人")
        .accessibilityHint("只更改这一段")
        .accessibilityIdentifier("speaker.edit")
        .confirmationDialog("这一段是谁说的？", isPresented: $selecting, titleVisibility: .visible) {
            ForEach(SpeakerMode.names.indices, id: \.self) { index in
                Button(SpeakerMode.title(index)) { assign(index) }
            }
            Button("对方（不确定）") { assign(nil) }
            Button("取消", role: .cancel) {}
        }
    }
}
