import SwiftUI
import AppKit
import AVFoundation

// MARK: - 메인 창 (가로 2단)

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @AppStorage("showPreview") private var showPreview = true

    var body: some View {
        VStack(spacing: 0) {
            StatusBar()
            if !state.screenPermission || state.cameraStatus != .authorized {
                PermissionBanner()
            }
            Divider()
            HStack(alignment: .top, spacing: 0) {
                Form {
                    Section("촬영 간격") { IntervalEditor() }
                    Section("저장 폴더") {
                        FolderRow(path: $state.outputDir, defaultPath: AppState.defaultOutputDir)
                    }
                    Section("이동하기") { MoveSection() }
                    Section("파일 이름") { PrefixSection() }
                    Section("구글포토 정리") { PhotosOrganizerSection() }
                }
                .formStyle(.grouped)
                .frame(width: 440)

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    if showPreview { PreviewBox() }
                    LogBox(expand: !showPreview)
                }
                .padding(14)
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 800, minHeight: 500)
        .onAppear {
            state.refreshPermissions()
            state.refreshFolderSize()
        }
    }
}

// MARK: 상단 상태 줄

private struct StatusBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(state.isRunning ? Color.green : Color.secondary)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.isRunning ? "촬영 중 · \(state.intervalText)마다" : "정지됨")
                    .font(.headline)
                Group {
                    if state.isShooting {
                        Text("촬영하는 중…")
                    } else if state.isRunning, let next = state.nextShotDate {
                        Text("다음 촬영 ") + Text(next, style: .time)
                    } else {
                        Text(" ")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Label(state.folderSizeText, systemImage: "internaldrive")
                .help("저장 폴더 용량")
            Text("\(state.shotCount)장").foregroundStyle(.secondary)
                .help("이번 실행에서 찍은 장수")
            Button("지금 찍기") { state.shootNow() }
                .disabled(state.isShooting)
            Button(state.isRunning ? "정지" : "시작") { state.toggle() }
                .buttonStyle(.borderedProminent)
                .tint(state.isRunning ? .red : .accentColor)
            SettingsButton()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct SettingsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: "settings")
            NSApp.activate(ignoringOtherApps: true)
        } label: {
            Image(systemName: "gearshape")
        }
        .help("설정 (웹캠, 옵션, 업데이트)")
    }
}

// MARK: 권한 경고

private struct PermissionBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            if !state.screenPermission {
                Text("화면 기록 권한 필요")
                Button("설정 열기") { openPrivacy("Privacy_ScreenCapture") }
                Button("허용 후 앱 재시작") { state.relaunch() }
            }
            if state.cameraStatus != .authorized {
                Text("카메라 권한 필요")
                if state.cameraStatus == .notDetermined {
                    Button("요청") { Task { await state.requestCameraPermission() } }
                } else {
                    Button("설정 열기") { openPrivacy("Privacy_Camera") }
                }
            }
            Spacer()
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.12))
    }
}

// MARK: 촬영 간격

private struct IntervalEditor: View {
    @EnvironmentObject var state: AppState
    private let presets: [(String, Int)] = [
        ("10초", 10), ("30초", 30), ("1분", 60), ("5분", 300), ("10분", 600), ("30분", 1800), ("1시간", 3600)
    ]

    var body: some View {
        HStack(spacing: 14) {
            NumberField(unit: "시간", value: $state.hours, range: 0...999)
            NumberField(unit: "분", value: $state.minutes, range: 0...59)
            NumberField(unit: "초", value: $state.seconds, range: 0...59)
            Spacer()
            Menu("빠른 선택") {
                ForEach(presets, id: \.1) { p in
                    Button(p.0) { state.setInterval(p.1) }
                }
            }
            .fixedSize()
        }
    }
}

private struct NumberField: View {
    let unit: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 3) {
            TextField("", value: $value, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
            Stepper("", value: $value, in: range).labelsHidden()
            Text(unit)
        }
    }
}

// MARK: 폴더 한 줄

struct FolderRow: View {
    @Binding var path: String
    let defaultPath: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            Text(displayPath)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
            Spacer(minLength: 4)
            if path != defaultPath {
                Button {
                    path = defaultPath
                } label: { Image(systemName: "arrow.uturn.backward") }
                .help("기본 폴더로 되돌리기")
            }
            Button("변경…") {
                if let p = pickFolder(startAt: path) { path = p }
            }
            Button {
                openInFinder(path)
            } label: { Image(systemName: "arrow.up.forward.app") }
            .help("Finder에서 열기")
        }
    }

    private var displayPath: String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

// MARK: 이동하기

private struct MoveSection: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        FolderRow(path: $state.moveDir, defaultPath: AppState.defaultMoveDir)
        HStack {
            Button {
                Task { await state.moveNow() }
            } label: {
                Label("전부 이동", systemImage: "arrow.right.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.isMoving)
            .help("저장 폴더의 촬영 사진·영상을 전부 위 폴더로 옮김")
            Button {
                Task { await state.moveBeforeToday() }
            } label: {
                Label("오늘 것 빼고 이동", systemImage: "calendar.badge.minus")
            }
            .disabled(state.isMoving)
            .help("오늘 날짜 사진·영상은 남기고, 이전 날짜 것만 전부 위 폴더로 옮김")
            if state.isMoving { ProgressView().controlSize(.small) }
            Spacer()
        }
        HStack(spacing: 4) {
            Text("저장 폴더가")
            TextField("", value: $state.autoMoveGB, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
            Text("GB를 넘으면 자동으로 이동")
            Spacer()
            Toggle("", isOn: $state.autoMoveEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .foregroundStyle(state.autoMoveEnabled ? .primary : .secondary)
    }
}

// MARK: 파일 이름 앞 문구

private struct PrefixSection: View {
    @EnvironmentObject var state: AppState
    @State private var confirm = false

    var body: some View {
        HStack(spacing: 6) {
            Text("앞에 붙일 문구")
            TextField("없음", text: $state.prefixWord)
                .labelsHidden()
                .frame(width: 110)
            Spacer()
            Text("\(state.fullPrefix)20261205_134500.jpg")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        HStack {
            Button("기존 파일 이름도 바꾸기") { confirm = true }
                .disabled(state.isRenaming)
            if state.isRenaming { ProgressView().controlSize(.small) }
            Spacer()
            Text("저장 폴더 + 이동 폴더")
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert("기존 파일 이름 바꾸기", isPresented: $confirm) {
            Button("바꾸기") { Task { await state.renameExisting() } }
            Button("취소", role: .cancel) {}
        } message: {
            Text("저장 폴더와 이동 폴더의 촬영 사진·타임랩스 이름 앞부분을 '\(state.fullPrefix.isEmpty ? "(문구 없음)" : state.fullPrefix)'로 바꿉니다.")
        }
    }
}

// MARK: 오른쪽: 미리보기 / 기록

private struct PreviewBox: View {
    @EnvironmentObject var state: AppState
    @AppStorage("showPreview") private var showPreview = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("최근 촬영").font(.headline)
                Spacer()
                if let p = state.lastImagePath {
                    Text((p as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary)
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                    } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless)
                    .help("Finder에서 보기")
                }
                Button {
                    showPreview = false
                } label: { Image(systemName: "eye.slash") }
                .buttonStyle(.borderless)
                .help("미리보기 숨기기 (설정 › 일반에서 다시 켤 수 있음)")
            }
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25))
                if let img = state.lastThumbnail, let p = state.lastImagePath {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
                        .help("클릭하면 크게 보기")
                } else {
                    Text("아직 없음").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
        }
    }
}

private struct LogBox: View {
    @EnvironmentObject var state: AppState
    var expand = false
    @AppStorage("showPreview") private var showPreview = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("기록").font(.headline)
                Spacer()
                if !showPreview {
                    Button {
                        showPreview = true
                    } label: { Label("미리보기 보기", systemImage: "eye") }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(state.logs.enumerated()), id: \.offset) { i, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .id(i)
                        }
                    }
                    .padding(6)
                }
                .frame(minHeight: 130, maxHeight: expand ? .infinity : 130)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.15)))
                .onChange(of: state.logs.count) { _ in
                    if !state.logs.isEmpty { proxy.scrollTo(state.logs.count - 1, anchor: .bottom) }
                }
            }
        }
    }
}

// MARK: - 설정 창 (⌘,)

struct SettingsView: View {
    var body: some View {
        TabView {
            WebcamSettings().tabItem { Label("웹캠", systemImage: "camera") }
            GeneralSettings().tabItem { Label("일반", systemImage: "gearshape") }
            AutomationSettings().tabItem { Label("자동화", systemImage: "arrow.triangle.2.circlepath") }
            UpdateSettings().tabItem { Label("업데이트", systemImage: "arrow.down.circle") }
        }
        .frame(width: 520, height: 520)
    }
}

private struct WebcamSettings: View {
    @EnvironmentObject var state: AppState
    @State private var cameras: [CameraInfo] = []

    var body: some View {
        Form {
            Toggle("웹캠 사진 포함", isOn: $state.includeWebcam)
            HStack {
                Picker("카메라", selection: $state.cameraID) {
                    Text("기본 (내장 카메라)").tag("")
                    ForEach(cameras) { c in Text(c.name).tag(c.id) }
                }
                Button {
                    cameras = WebcamGrabber.cameraList()
                } label: { Image(systemName: "arrow.clockwise") }
                .help("카메라 목록 새로고침")
            }
            .disabled(!state.includeWebcam)
            Toggle("좌우 반전 (거울 모드)", isOn: $state.mirrorWebcam)
                .disabled(!state.includeWebcam)
        }
        .formStyle(.grouped)
        .onAppear { cameras = WebcamGrabber.cameraList() }
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject var state: AppState
    @AppStorage("showMenuBar") private var showMenuBar = true
    @AppStorage("showPreview") private var showPreview = true

    var body: some View {
        Form {
            Toggle("화면 잠금 중에는 촬영 건너뛰기", isOn: $state.skipWhenLocked)
            Toggle("앱을 열면 바로 촬영 시작", isOn: $state.autoStart)
            Toggle("로그인 시 자동 실행", isOn: Binding(
                get: { state.launchAtLogin },
                set: { state.setLaunchAtLogin($0) }))
            Toggle("메인 창에 최근 촬영 미리보기 표시", isOn: $showPreview)
            Toggle("메뉴 막대에 📷 아이콘 표시", isOn: $showMenuBar)
            Text(showMenuBar
                 ? "창을 닫아도 메뉴 막대 아이콘에서 계속 촬영·조작할 수 있습니다."
                 : "창을 닫아도 촬영은 계속됩니다. Dock의 TakeLife 아이콘을 누르면 창이 다시 열립니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

private struct UpdateSettings: View {
    @EnvironmentObject var updater: Updater

    var body: some View {
        Form {
            HStack {
                Text("현재 버전 v\(updater.currentVersion)")
                Spacer()
                if updater.busy { ProgressView().controlSize(.small) }
                if updater.updateAvailable, let v = updater.latestVersion {
                    Button("v\(v)로 업데이트") { Task { await updater.install() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(updater.busy)
                } else {
                    Button("업데이트 확인") { Task { await updater.check(silent: false) } }
                        .disabled(updater.busy)
                }
            }
            if !updater.status.isEmpty {
                Text(updater.status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 도우미

func pickFolder(startAt: String) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "선택"
    if FileManager.default.fileExists(atPath: startAt) {
        panel.directoryURL = URL(fileURLWithPath: startAt)
    }
    return panel.runModal() == .OK ? panel.url?.path : nil
}

func openInFinder(_ path: String) {
    try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    NSWorkspace.shared.open(URL(fileURLWithPath: path))
}

func openPrivacy(_ anchor: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
        NSWorkspace.shared.open(url)
    }
}
