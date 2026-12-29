import SwiftUI

/// No automatic import: a user can leave the pending files in place until
/// they've decided which sessions belong in history.
struct RecoveryNotice: View {
    @ObservedObject var store: ArchiveStore
    @State private var showing = false
    var body: some View {
        VStack(spacing: 0) {
            if !store.recoveries.isEmpty {
                Button { showing = true } label: {
                    HStack(spacing: 10) {
                        // interface-details-ignore hit-area-expansion — decorative dot inside a 52 pt row button.
                        Circle().fill(Color.black).frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text("未保存的录音")
                            .font(.body.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Text("\(store.recoveries.count) 段")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Color(white: 0.35))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color(white: 0.45))
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 9)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle())
                .accessibilityLabel("未保存的录音，\(store.recoveries.count) 段")
                .accessibilityHint("查看可恢复的录音")
                .accessibilityIdentifier("recovery.open")
                Divider()
                    .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showing) { RecoveryView(store: store) }
    }
}

private struct RecoveryView: View {
    @ObservedObject var store: ArchiveStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var destructive: Removal?
    @State private var error: String?
    @State private var report: String?
    private struct Removal: Identifiable {
        let id: UUID
        let textOnly: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("未保存的录音").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成") { dismiss() }
                    .font(.body.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                    .buttonStyle(CuePressStyle()).accessibilityIdentifier("recovery.done")
            }
            .padding(.top, 20).padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let report {
                        Label(report, systemImage: "checkmark.circle.fill")
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !store.recoveries.isEmpty {
                        Text("这些录音上次没有保存完，末尾可能不完整。可恢复到对话记录，或稍后再处理。")
                            .font(.callout).lineSpacing(4).foregroundStyle(Color(white: 0.33))
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(store.recoveries) { item in
                            Divider()
                            VStack(alignment: .leading, spacing: 10) {
                                Text(item.created.formatted(.dateTime.year().month().day().hour().minute()))
                                    .font(.headline)
                                Text(detail(item)).font(.subheadline).foregroundStyle(Color(white: 0.34))
                                PillAction(label: "恢复到记录", symbol: "arrow.counterclockwise", dark: true) {
                                    process(item.id, restore: true, audio: item.hasAudio)
                                }.accessibilityIdentifier("recovery.restore")
                                HStack {
                                    if item.hasAudio && item.lineCount > 0 {
                                        Button("只保留文字") { destructive = Removal(id: item.id, textOnly: true) }
                                            .frame(minHeight: 44).accessibilityIdentifier("recovery.text")
                                    }
                                    Spacer()
                                    Button("丢弃") { destructive = Removal(id: item.id, textOnly: false) }
                                        .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("recovery.discard")
                                }
                                .font(.callout.weight(.medium))
                                .buttonStyle(CuePressStyle())
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 22).preferredColorScheme(.light)
        .presentationDragIndicator(.visible)
        .alert(destructive?.textOnly == true ? "只保留文字并删除原声？" : "丢弃这段录音和字幕？",
               isPresented: Binding(get: { destructive != nil }, set: { if !$0 { destructive = nil } }), presenting: destructive) { item in
            Button("取消", role: .cancel) {}
            Button(item.textOnly ? "仅恢复文字" : "确认丢弃", role: .destructive) {
                process(item.id, restore: item.textOnly, audio: false)
            }
        } message: { _ in Text("删除的内容无法恢复。") }
        .alert("无法完成操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func detail(_ item: PendingRecording) -> String {
        let label = item.hasAudio ? (item.lineCount > 0 ? "录音和 \(item.lineCount) 条文字" : "只有录音，未找到字幕") : "只有文字，未找到可用录音"
        return DialogueClock.label(item.duration) + "  ·  " + label
    }

    private func process(_ id: UUID, restore: Bool, audio: Bool) {
        guard phase == .active else { return }
        do {
            if restore {
                try store.recover(id, keepAudio: audio)
                report = "已恢复到对话记录"
            } else {
                try store.discardRecovery(id)
                report = "已丢弃这段录音"
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
