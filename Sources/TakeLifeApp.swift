import SwiftUI
import AppKit

@main
struct TakeLifeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState.shared
    @StateObject private var updater = Updater.shared

    var body: some Scene {
        Window("TakeLife", id: "main") {
            ContentView()
                .environmentObject(state)
                .environmentObject(updater)
        }
        .defaultSize(width: 560, height: 820)

        MenuBarExtra {
            MenuContent()
                .environmentObject(state)
        } label: {
            Image(systemName: state.isRunning ? "camera.fill" : "camera")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            AppState.shared.onLaunch()
            await Updater.shared.check(silent: true)
        }
    }

    // 창을 닫아도 메뉴 막대에서 계속 동작
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuContent: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(state.isRunning ? "● 촬영 중 (\(state.intervalText)마다)" : "정지됨")
        Text("폴더 용량: \(state.folderSizeText)")
        Divider()
        Button(state.isRunning ? "촬영 정지" : "촬영 시작") { state.toggle() }
        Button("지금 찍기") { state.shootNow() }
        Button("이동하기") { Task { await state.moveNow() } }
        Divider()
        Button("창 열기") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("종료") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
