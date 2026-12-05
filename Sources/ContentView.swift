import SwiftUI
import AppKit
import AVFoundation

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var updater: Updater
    @State private var cameras: [CameraInfo] = []

    private let presets: [(String, Int)] = [
        ("10초", 10), ("30초", 30), ("1분", 60), ("5분", 300), ("10분", 600), ("30분", 1800), ("1시간", 3600)
    ]

    var body: some View {
        Form {
            Section { statusHeader }

            Section("권한") { permissionRows }

            Section("촬영 간격") { intervalEditor }

            Section("저장 폴더") {
                folderRow(path: $state.outputDir, defaultPath: AppState.defaultOutputDir)
            }

            Section("이동하기") { moveSection }

            Section("웹캠") { webcamSection }

            Section("옵션") {
                Toggle("화면 잠금 중에는 촬영 건너뛰기", isOn: $state.skipWhenLocked)
                Toggle("앱을 열면 바로 촬영 시작", isOn: $state.autoStart)
                Toggle("로그인 시 자동 실행", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }))
                Text("창을 닫아도 메뉴 막대(📷 아이콘)에서 계속 촬영합니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("최근 촬영") { previewSection }

            Section("기록") { logView }

            Section("업데이트") { updateSection }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 560)
        .onAppear {
            cameras = WebcamGrabber.cameraList()
            state.refreshPermissions()
            state.refreshFolderSize()
        }
    }

    // MARK: 상태

    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle()
                    .fill(state.isRunning ? Color.green : Color.secondary)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.isRunning ? "촬영 중 · \(state.intervalText)마다" : "정지됨")
                        .font(.headline)
                    if state.isShooting {
                        Text("촬영하는 중…").font(.caption).foregroundStyle(.secondary)
                    } else if state.isRunning, let next = state.nextShotDate {
                        (Text("다음 촬영 ") + Text(next, style: .time))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("지금 찍기") { state.shootNow() }
                    .disabled(state.isShooting)
                Button(state.isRunning ? "정지" : "시작") { state.toggle() }
                    .buttonStyle(.borderedProminent)
                    .tint(state.isRunning ? .red : .accentColor)
            }
            HStack {
                Label("저장 폴더 용량 \(state.folderSizeText)", systemImage: "internaldrive")
                Spacer()
                Text("이번 실행에서 \(state.shotCount)장")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }

    // MARK: 권한

    @ViewBuilder
    private var permissionRows: some View {
        HStack {
            permissionLabel("화면 기록", ok: state.screenPermission)
            Spacer()
            if !state.screenPermission {
                Button("권한 요청") { state.requestScreenPermission() }
                Button("설정 열기") { openPrivacy("Privacy_ScreenCapture") }
                Button("앱 재시작") { state.relaunch() }
            }
        }
        HStack {
            permissionLabel("카메라", ok: state.cameraStatus == .authorized)
            Spacer()
            if state.cameraStatus != .authorized {
                if state.cameraStatus == .notDetermined {
                    Button("권한 요청") { Task { await state.requestCameraPermission() } }
                }
                Button("설정 열기") { openPrivacy("Privacy_Camera") }
            }
        }
        if !state.screenPermission {
            Text("화면 기록 권한은 허용한 뒤 앱을 다시 시작해야 적용됩니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func permissionLabel(_ title: String, ok: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Color.green : Color.orange)
            Text(title)
            Text(ok ? "허용됨" : "필요").foregroundStyle(.secondary)
        }
    }

    // MARK: 간격

    @ViewBuilder
    private var intervalEditor: some View {
        HStack(spacing: 16) {
            numberField("시간", value: $state.hours, range: 0...999)
            numberField("분", value: $state.minutes, range: 0...59)
            numberField("초", value: $state.seconds, range: 0...59)
            Spacer()
        }
        HStack(spacing: 6) {
            ForEach(presets, id: \.1) { p in
                Button(p.0) { state.setInterval(p.1) }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        Text("→ \(state.intervalText)마다 촬영 (최소 5초)")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func numberField(_ unit: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack(spacing: 4) {
            TextField("", value: value, format: .number)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 52)
            Stepper("", value: value, in: range)
                .labelsHidden()
            Text(unit)
        }
    }

    // MARK: 폴더

    private func folderRow(path: Binding<String>, defaultPath: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(path.wrappedValue)
                .font(.system(.body, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            HStack {
                Button("폴더 선택…") {
                    if let p = pickFolder(startAt: path.wrappedValue) { path.wrappedValue = p }
                }
                Button("Finder에서 열기") { openInFinder(path.wrappedValue) }
                if path.wrappedValue != defaultPath {
                    Button("기본값으로") { path.wrappedValue = defaultPath }
                }
            }
        }
    }

    @ViewBuilder
    private var moveSection: some View {
        Text("이동할 위치").font(.caption).foregroundStyle(.secondary)
        folderRow(path: $state.moveDir, defaultPath: AppState.defaultMoveDir)
        HStack {
            Button {
                Task { await state.moveNow() }
            } label: {
                Label("이동하기", systemImage: "arrow.right.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.isMoving)
            if state.isMoving { ProgressView().controlSize(.small) }
            Spacer()
        }
        Text("저장 폴더에 있는 촬영 이미지(숫자로 시작하는 .jpg 등)를 전부 이동 위치로 옮깁니다.")
            .font(.caption).foregroundStyle(.secondary)
        Toggle("저장 폴더 용량이 넘으면 자동으로 이동", isOn: $state.autoMoveEnabled)
        if state.autoMoveEnabled {
            HStack {
                Text("기준 용량")
                TextField("", value: $state.autoMoveGB, format: .number)
                    .labelsHidden()
                    .frame(width: 60)
                Text("GB")
            }
        }
    }

    // MARK: 웹캠

    @ViewBuilder
    private var webcamSection: some View {
        Toggle("웹캠 사진 포함", isOn: $state.includeWebcam)
        if state.includeWebcam {
            HStack {
                Picker("카메라", selection: $state.cameraID) {
                    Text("기본 (내장 카메라)").tag("")
                    ForEach(cameras) { c in
                        Text(c.name).tag(c.id)
                    }
                }
                Button {
                    cameras = WebcamGrabber.cameraList()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("카메라 목록 새로고침")
            }
            Toggle("좌우 반전 (거울 모드)", isOn: $state.mirrorWebcam)
        }
    }

    // MARK: 미리보기 / 로그 / 업데이트

    @ViewBuilder
    private var previewSection: some View {
        if let img = state.lastThumbnail, let p = state.lastImagePath {
            Image(nsImage: img)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 280)
                .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
            HStack {
                Text((p as NSString).lastPathComponent).font(.caption)
                Spacer()
                Button("Finder에서 보기") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                }
                .controlSize(.small)
            }
        } else {
            Text("아직 촬영한 이미지가 없습니다.").foregroundStyle(.secondary)
        }
    }

    private var logView: some View {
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
            }
            .frame(height: 150)
            .onChange(of: state.logs.count) { _ in
                if !state.logs.isEmpty { proxy.scrollTo(state.logs.count - 1, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private var updateSection: some View {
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

    // MARK: 도우미

    private func pickFolder(startAt: String) -> String? {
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

    private func openInFinder(_ path: String) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
