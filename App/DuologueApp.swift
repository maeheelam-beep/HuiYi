import SwiftUI
import AVFoundation
#if os(iOS)
import UIKit
#endif

@main
struct DuologueApp: App {
    @StateObject private var session = DialogueSession(archive: ArchiveStore())
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            DialogueRoot(session: session)
                .tint(.black)
                .preferredColorScheme(.light)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .onChange(of: phase) { _, value in
                    if value == .background { session.setBackground(true) }
                    if value == .active { session.setBackground(false) }
                    updateIdleTimer()
                }
                .onChange(of: session.phase) { _, _ in updateIdleTimer() }
                .onChange(of: session.presentation) { _, _ in updateIdleTimer() }
                #if os(iOS)
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { event in
                    if let raw = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                       raw == AVAudioSession.InterruptionType.began.rawValue {
                        session.pause(reason: "麦克风被占用，通话结束后可恢复。")
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { event in
                    let reason = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                        session.pause(reason: "音频设备断开，点恢复继续。")
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification).receive(on: DispatchQueue.main)) { _ in
                    session.pause(reason: "系统音频服务已重启，请恢复收音。")
                }
                #endif
        }
    }
    @MainActor private func updateIdleTimer() {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = phase == .active &&
            (session.onAir || session.presentation == .hand || session.presentation == .invitation || session.presentation == .facing)
        #endif
    }
}
