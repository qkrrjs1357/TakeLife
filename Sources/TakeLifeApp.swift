import SwiftUI
import AppKit

@main
struct TakeLifeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState.shared
    @StateObject private var updater = Updater.shared
    @StateObject private var organizer = PhotosOrganizer.shared
    @AppStorage("showMenuBar") private var showMenuBar = true

    var body: some Scene {
        Window("TakeLife", id: "main") {
            MainWindow()
                .environmentObject(state)
                .environmentObject(updater)
                .environmentObject(organizer)
        }
        .defaultSize(width: 880, height: 580)

        Window("TakeLife 설정", id: "settings") {
            SettingsView()
                .environmentObject(state)
                .environmentObject(updater)
        }
        .windowResizability(.contentSize)
        .commands { SettingsCommand() }

        Window("타임랩스 만들기", id: "timelapse") {
            TimelapseView()
        }
        .defaultSize(width: 500, height: 560)

        MenuBarExtra(isInserted: $showMenuBar) {
            MenuContent()
                .environmentObject(state)
                .environmentObject(organizer)
        } label: {
            Image(systemName: state.isRunning ? "camera.fill" : "camera")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            AppState.shared.onLaunch()
            TimelapseManager.shared.startAutoLoop()
            PhotosOrganizer.shared.start()
            await Updater.shared.check(silent: true)
        }
    }

    // 창을 닫아도 메뉴 막대에서 계속 동작
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuContent: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var organizer: PhotosOrganizer
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(state.isRunning ? "● 촬영 중 (\(state.intervalText)마다)" : "정지됨")
        Text("폴더 용량: \(state.folderSizeText)")
        Divider()
        Button(state.isRunning ? "촬영 정지" : "촬영 시작") { state.toggle() }
        Button("지금 찍기") { state.shootNow() }
        Button("이동하기") { Task { await state.moveNow() } }
        Button("타임랩스 만들기…") {
            openWindow(id: "timelapse")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        if organizer.isRunning || organizer.isPreparing {
            Text("구글포토 정리 중…")
            Button("구글포토 정리 중지") { organizer.stop() }
        } else {
            Button("구글포토 정리") { Task { await organizer.runNow() } }
        }
        Divider()
        Button("창 열기") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("종료") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// 앱 메뉴의 "설정…" (⌘,)
struct SettingsCommand: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("설정…") {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut(",")
        }
    }
}
