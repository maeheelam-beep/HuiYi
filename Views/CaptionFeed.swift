import SwiftUI

struct CaptionHeader: View {
    let line: TranscriptLine
    let action: () -> Void
    var body: some View {
        HStack(spacing: 9) {
            Text(DialogueClock.label(line.time)).monospacedDigit()
            if line.isMarked { Text("已标记") }
            Spacer()
            Button(action: action) {
                Image(systemName: line.isMarked ? "bookmark.fill" : "bookmark")
                    .font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(line.isMarked ? "取消标记" : "标记这句话")
            .buttonStyle(CuePressStyle()).padding(.trailing, -10)
        }.font(.subheadline).foregroundStyle(Color(white: 0.35))
    }
}

struct CaptionFeed: View {
    @AppStorage(CaptionLayout.setting) private var smartBreaks = true
    @ObservedObject var session: DialogueSession
    let compact: Bool
    let prepareToZoom: () -> Void
    @State private var zoomedReply: TranscriptLine?
    @State private var zoomBoundary: Int?
    @AppStorage("captionScale") var scale: Double = 1.0
    @ScaledMetric(relativeTo: .title) private var latestSize: CGFloat = 31
    @ScaledMetric(relativeTo: .title2) private var oldSize: CGFloat = 22
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("reduceWave") private var reduced = false
    private enum Reading { case live, history, unread }
    @State private var reading: Reading = .live
    @State private var scrolling = false
    @State private var previous: FeedLayout?
    @Namespace private var viewport

    // Observe line wrapping, available height and two distance thresholds, not every
    // changed character or pixel. The outer viewport includes the optional jump row.
    private struct FeedLayout: Equatable, Sendable {
        let contentHeight: Int
        let viewportHeight: Int
        let atEnd: Bool
        let away: Bool

        init(height: CGFloat, bounds: CGRect) {
            contentHeight = Int(height.rounded())
            viewportHeight = Int(bounds.height.rounded())
            // Ignore overscroll when the entire conversation fits on the screen.
            let gap = height - max(bounds.height, bounds.maxY)
            atEnd = gap <= 12
            away = gap > 36
        }
    }

    var body: some View {
        GeometryReader { geo in
            let lines = session.timeline.lines
            let latest = lines.last(where: { $0.kind == .speech })
            let space = viewport
            ScrollViewReader { scroller in
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if lines.isEmpty {
                                emptyState(height: geo.size.height)
                            }
                            // The live timeline only appends or edits rows. Its stable
                            // indices let the lazy stack locate unrendered lines too.
                            ForEach(lines.indices, id: \.self) { index in
                                let line = lines[index]
                                let starts = index == 0 || lines[index - 1].kind != line.kind
                                bubble(line: line, focused: line.id == latest?.id, startsGroup: starts)
                                    .padding(.top, index == 0 ? 0 : starts ? (compact ? 13 : 24) : (compact ? 7 : 10))
                            }
                            Color.clear.frame(height: 12).id("tail")
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, compact || !lines.isEmpty ? (compact ? 6 : 15) : 6)
                        .onGeometryChange(for: FeedLayout?.self) { proxy in
                            guard let bounds = proxy.bounds(of: .named(space)), bounds.height > 0 else { return nil }
                            return FeedLayout(height: proxy.size.height, bounds: bounds)
                        } action: { measured in
                            guard let measured else { return }
                            updatePosition(measured, scroller: scroller)
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .modifier(TrackScrolling(scrolling: $scrolling))
                    .onChange(of: scrolling) { _, moving in
                        guard zoomBoundary == nil, !session.backgrounded, session.returnAnchor == nil else { return }
                        guard reading == .live, let layout = previous, !layout.atEnd else { return }
                        if moving && layout.away { reading = .history }
                        if !moving { scroller.scrollTo("tail", anchor: .bottom) }
                    }
                    if reading != .live && !lines.isEmpty {
                        Button {
                            reading = .live
                            scroller.scrollTo("tail", anchor: .bottom)
                        } label: {
                            HStack(spacing: 14) {
                                Rectangle().fill(Color(white: 0.85)).frame(height: 0.75)
                                Label(reading == .unread ? "看新字幕" : "回到最新", systemImage: "arrow.down")
                                    .font(.subheadline.weight(.semibold)).fixedSize()
                                Rectangle().fill(Color(white: 0.85)).frame(height: 0.75)
                            }
                            .padding(.horizontal, 22)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(CuePressStyle())
                        .accessibilityIdentifier("caption.latest")
                    }
                }
                .coordinateSpace(name: space)
                // Returning from another app needn't change the viewport's
                // size. Also respond to a new target on an existing feed.
                .task(id: zoomBoundary == nil ? session.returnAnchor : nil) {
                    guard let id = session.returnAnchor else { return }
                    await Task.yield()
                    guard !Task.isCancelled, zoomBoundary == nil, !session.backgrounded,
                          session.returnAnchor == id, let layout = previous else { return }
                    restorePosition(id, layout: layout, scroller: scroller)
                }
                .onChange(of: latest) { old, current in
                    if reading == .history, let current, old?.id != current.id || old?.text != current.text {
                        reading = .unread
                    }
                }
                .onChange(of: lines.isEmpty) { _, empty in
                    if empty { reading = .live }
                }
            }
        }
        .fullScreenCover(item: $zoomedReply, onDismiss: finishZoom) { line in
            ReplyZoom(text: line.text, session: session)
        }
    }

    private func zoom(_ line: TranscriptLine) {
        guard zoomedReply == nil, !session.backgrounded else { return }
        zoomBoundary = session.timeline.lines.count
        prepareToZoom()
        zoomedReply = line
    }

    private func finishZoom() {
        guard let boundary = zoomBoundary else { return }
        zoomBoundary = nil
        // Leave a manually scrolled reader in place. A live reader can catch
        // up from the first new utterance, as after showing a new reply.
        if reading == .live, let missed = session.timeline.lines.dropFirst(boundary).first(where: { $0.kind == .speech }) {
            session.returnAnchor = missed.id
        }
    }

    private func updatePosition(_ layout: FeedLayout, scroller: ScrollViewProxy) {
        let resized = previous?.contentHeight != layout.contentHeight || previous?.viewportHeight != layout.viewportHeight
        previous = layout
        guard zoomBoundary == nil, !session.backgrounded else { return }
        if let id = session.returnAnchor {
            restorePosition(id, layout: layout, scroller: scroller)
            return
        }
        if layout.atEnd {
            if reading != .live { reading = .live }
        } else if scrolling && layout.away {
            if reading == .live { reading = .history }
        } else if reading == .live && !scrolling && resized {
            scroller.scrollTo("tail", anchor: .bottom)
        }
    }

    private func restorePosition(_ id: UUID, layout: FeedLayout, scroller: ScrollViewProxy) {
        session.returnAnchor = nil
        guard layout.contentHeight - layout.viewportHeight > 12 else {
            reading = .live
            return
        }
        let wasFollowing = reading == .live && !scrolling
        reading = .unread
        // Keep a reader's explicit scroll position. Only move someone who was
        // following along when they left. The jump button remains available.
        if wasFollowing, let index = session.timeline.lines.lastIndex(where: { $0.id == id }) {
            scroller.scrollTo(index, anchor: .top)
        }
    }

    private struct TrackScrolling: ViewModifier {
        @Binding var scrolling: Bool
        @GestureState private var dragging = false

        func body(content: Content) -> some View {
            if #available(iOS 18.0, *) {
                content.onScrollPhaseChange { _, phase in
                    scrolling = phase == .interacting || phase == .decelerating
                }
            } else {
                content.simultaneousGesture(DragGesture(minimumDistance: 10).updating($dragging) { value, active, _ in
                    active = abs(value.translation.height) > abs(value.translation.width)
                })
                .onChange(of: dragging) { _, active in scrolling = active }
            }
        }
    }

    @ViewBuilder private func emptyState(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if session.phase == .idle {
                if !compact {
                    CueWordmark()
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 5)
                    Text("对方说话，你看字幕。打字就能回复。")
                        .font(.body).lineSpacing(4).foregroundStyle(Color(white: 0.29))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button { session.invite() } label: {
                    HStack(spacing: 13) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("给对方看提示").font(.headline)
                            Text("全屏提示对方说话，开启字幕，不录音")
                                .font(.footnote).foregroundStyle(Color(white: 0.32))
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.body.weight(.medium))
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 16)
                    .overlay(alignment: .top) { Rectangle().fill(Color(white: 0.87)).frame(height: 0.75) }
                    .overlay(alignment: .bottom) { Rectangle().fill(Color(white: 0.87)).frame(height: 0.75) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(CuePressStyle())
                .accessibilityLabel("给对方看提示，开启本机字幕，不保存录音")
                .accessibilityIdentifier("caption.invite")
                .padding(.top, compact ? 0 : 16)
            } else if session.busy {
                ProgressView().controlSize(.large)
                Text(session.status).font(.title3)
            } else if session.onAir {
                Text("等待对方说话…").font(.title.bold())
                Text(session.recording ? "正在录音，结束后选择保存方式。" : "只显示实时字幕，不保存原声。")
                    .foregroundStyle(.secondary)
            } else {
                Text("仍然可以打字回复").font(.title3)
            }
        }.frame(maxWidth: .infinity, minHeight: max(0, height - 18), alignment: .leading)
    }

    @ViewBuilder private func bubble(line: TranscriptLine, focused: Bool, startsGroup: Bool) -> some View {
        switch line.kind {
        case .gap:
            HStack {
                Rectangle().frame(height: 1).opacity(0.22)
                Text(line.text).font(.footnote).fixedSize(horizontal: true, vertical: false)
                Rectangle().frame(height: 1).opacity(0.22)
            }.foregroundStyle(.secondary)
        case .reply:
            ReplyBubble(line: line, fontSize: oldSize * 0.90 * scale)
                .modifier(CueArrival(enabled: session.justReturned(line.id), reply: true))
                .onTapGesture(count: 2) { zoom(line) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("我的回复，") + Text(verbatim: line.text))
                .accessibilityValue(line.isMarked ? "已标记" : "")
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("放大这条回复")
                .accessibilityAction { zoom(line) }
                .accessibilityAction(named: Text(line.isMarked ? "取消标记" : "标记这句话")) { toggleMark(line) }
                .contextMenu {
                    Button("放大回复", systemImage: "arrow.up.left.and.arrow.down.right") { zoom(line) }
                    markButton(line)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, compact ? 24 : 30)
        case .speech:
            if line.groupMode == true {
                let rows = line.speechRows
                VStack(alignment: .leading, spacing: compact ? 5 : 9) {
                    ForEach(rows) { row in
                        speech(row, focused: focused && row.id == rows.last?.id, startsGroup: true)
                    }
                }
            } else { speech(line, focused: focused, startsGroup: startsGroup) }
        }
    }

    private func speech(_ line: TranscriptLine, focused: Bool, startsGroup: Bool) -> some View {
        let shown = CaptionLayout.format(line.text, enabled: smartBreaks && line.text.count > 16)
        return VStack(alignment: .leading, spacing: line.groupMode == true ? 0 : 5) {
            if line.groupMode == true {
                SpeakerLabel(line: line) { session.correctSpeaker(line.id, to: $0) }
            } else if startsGroup {
                Text("对方").font(.footnote.weight(.medium))
                    .foregroundStyle(Color(white: 0.37))
                    .accessibilityHidden(true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Group {
                    if focused && !reduced && !reduceMotion {
                        IncrementalCaption(text: shown)
                    } else {
                        Text(verbatim: shown)
                    }
                }
                .font(.system(size: (focused ? latestSize * (compact ? 0.84 : 0.94) : oldSize * 0.92) * scale,
                              weight: focused ? .semibold : .regular))
                .lineSpacing(compact ? 3 : 4)
                .foregroundStyle(focused ? Color.black : Color(white: 0.24))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .topTrailing) {
                if line.isMarked {
                    Image(systemName: "bookmark.fill").font(.footnote)
                        .offset(x: 16, y: 4)
                        .transition(.scale(scale: 0.75, anchor: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion || reduced ? nil : .easeOut(duration: 0.15), value: line.isMarked)
            .frame(minHeight: 44, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { toggleMark(line) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(line.speakerTitle + "，") + Text(verbatim: line.text))
            .accessibilityValue(line.isMarked ? "已标记" : "")
            .accessibilityAction(named: Text(line.isMarked ? "取消标记" : "标记这句话")) { toggleMark(line) }
            .contextMenu { markButton(line) }
        }
        .padding(.vertical, 2)
    }

    private func toggleMark(_ line: TranscriptLine) {
        if session.mark(line.id) { CueFeedback.marked() }
    }

    private func markButton(_ line: TranscriptLine) -> some View {
        Button {
            toggleMark(line)
        } label: {
            Label(line.isMarked ? "取消标记" : "标记这句话", systemImage: line.isMarked ? "bookmark.slash" : "bookmark")
        }
    }
}

/// The small identity mark sits on the first line even when a reply wraps.
struct ReplyBubble: View {
    let line: TranscriptLine
    let fontSize: CGFloat
    var showsBookmark = true
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var badge: CGFloat = 24

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 17, bottomLeadingRadius: 17,
                                           bottomTrailingRadius: 6, topTrailingRadius: 17, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: line.text)
                .font(.system(size: fontSize, weight: .medium))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Color(white: 0.075))
            if showsBookmark && line.isMarked { Image(systemName: "bookmark.fill").font(.caption) }
            Text("我")
                .font(.system(size: badge * 0.535, weight: .semibold))
                .foregroundStyle(Color(white: 0.22))
                .frame(width: badge, height: badge)
                .background(Color.white, in: Circle())
                .overlay(Circle().strokeBorder(Color.black.opacity(0.055), lineWidth: 0.65))
                .baselineOffset(1)
                .fixedSize()
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 11)
        .background {
            shape.fill(Color(white: 0.94))
                .overlay(shape.strokeBorder(Color.black.opacity(contrast == .increased ? 0.50 : 0), lineWidth: 1))
        }
        .contentShape(shape)
    }
}

/// Characters already on screen keep their original position. Newly decoded
/// text is readable immediately, with no animation task on historical rows.
private struct IncrementalCaption: View {
    let text: String
    @State private var prefix = ""
    @State private var settled = true
    var body: some View {
        let head = text.hasPrefix(prefix) ? prefix : ""
        let suffix = String(text.dropFirst(head.count))
        (Text(verbatim: head) + Text(verbatim: suffix).foregroundColor(.black.opacity(settled ? 1 : 0.78)))
            .onChange(of: text) { old, new in
                prefix = old.commonPrefix(with: new)
                settled = false
            }
            .onChange(of: settled) { _, done in
                if !done { withAnimation(.easeOut(duration: 0.1)) { settled = true } }
            }
    }
}
