import SwiftUI
import AppKit
import AVFoundation
import ServiceManagement

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    // 기존 스크립트의 기본 경로 (/Users/<사용자>/...)
    static let defaultOutputDir = NSHomeDirectory() + "/Pictures/takelife"
    static let defaultMoveDir = NSHomeDirectory() + "/Syncthing/SyncPixelB"

    private enum K {
        static let outputDir = "outputDir", moveDir = "moveDir"
        static let hours = "hours", minutes = "minutes", seconds = "seconds"
        static let includeWebcam = "includeWebcam", mirror = "mirrorWebcam", cameraID = "cameraID"
        static let skipLocked = "skipWhenLocked", autoStart = "autoStart"
        static let autoMove = "autoMoveEnabled", autoMoveGB = "autoMoveGB"
    }
    private let d = UserDefaults.standard

    // MARK: 설정

    @Published var outputDir: String { didSet { d.set(outputDir, forKey: K.outputDir); refreshFolderSize() } }
    @Published var moveDir: String { didSet { d.set(moveDir, forKey: K.moveDir) } }
    @Published var hours: Int { didSet { if hours < 0 { hours = 0 }; if hours > 999 { hours = 999 }; intervalChanged() } }
    @Published var minutes: Int { didSet { if minutes < 0 { minutes = 0 }; if minutes > 59 { minutes = 59 }; intervalChanged() } }
    @Published var seconds: Int { didSet { if seconds < 0 { seconds = 0 }; if seconds > 59 { seconds = 59 }; intervalChanged() } }
    @Published var includeWebcam: Bool { didSet { d.set(includeWebcam, forKey: K.includeWebcam) } }
    @Published var mirrorWebcam: Bool { didSet { d.set(mirrorWebcam, forKey: K.mirror) } }
    @Published var cameraID: String { didSet { d.set(cameraID, forKey: K.cameraID) } }
    @Published var skipWhenLocked: Bool { didSet { d.set(skipWhenLocked, forKey: K.skipLocked) } }
    @Published var autoStart: Bool { didSet { d.set(autoStart, forKey: K.autoStart) } }
    @Published var autoMoveEnabled: Bool { didSet { d.set(autoMoveEnabled, forKey: K.autoMove) } }
    @Published var autoMoveGB: Double { didSet { if autoMoveGB < 0.1 { autoMoveGB = 0.1 }; d.set(autoMoveGB, forKey: K.autoMoveGB) } }
    @Published var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    // MARK: 상태

    @Published var isRunning = false
    @Published var isShooting = false
    @Published var isMoving = false
    @Published var isRenaming = false

    /// 파일 이름 앞에 붙일 문구 (예: takelife → takelife_20261205_134500.jpg)
    @Published var prefixWord: String = UserDefaults.standard.string(forKey: FileOps.prefixKey) ?? "takelife" {
        didSet {
            let clean = prefixWord.filter { !"/:\\".contains($0) }
            if clean != prefixWord { prefixWord = clean }
            UserDefaults.standard.set(prefixWord, forKey: FileOps.prefixKey)
        }
    }

    var fullPrefix: String {
        let w = prefixWord.trimmingCharacters(in: .whitespaces)
        return w.isEmpty ? "" : w + "_"
    }

    /// 저장 폴더 + 이동 폴더의 기존 파일 이름을 지금 문구로 바꾸기
    func renameExisting() async {
        guard !isRenaming else { return }
        isRenaming = true
        defer { isRenaming = false }
        let dirs = [outputDir, moveDir]
        let p = fullPrefix
        let results = await Task.detached(priority: .utility) {
            dirs.map { FileOps.renamePrefix(in: $0, to: p) }
        }.value
        let ok = results.reduce(0) { $0 + $1.renamed }
        let bad = results.reduce(0) { $0 + $1.failed }
        var msg = "기존 파일 이름 변경: \(ok)개 → \(p.isEmpty ? "(문구 없음)" : p)…"
        if bad > 0 { msg += ", 실패 \(bad)개" }
        log(msg)
        if let path = lastImagePath, !FileManager.default.fileExists(atPath: path) {
            let name = (path as NSString).lastPathComponent
            if let parts = FileOps.splitCapture(name) {
                let newPath = (outputDir as NSString).appendingPathComponent(p + parts.core)
                lastImagePath = FileManager.default.fileExists(atPath: newPath) ? newPath : nil
            }
        }
    }
    @Published var nextShotDate: Date?
    @Published var shotCount = 0
    @Published var folderBytes: Int64 = 0
    @Published var logs: [String] = []
    @Published var lastImagePath: String?
    @Published var lastThumbnail: NSImage?
    @Published var screenPermission = CGPreflightScreenCaptureAccess()
    @Published var cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)

    private var captureTask: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var lastAttemptDate: Date?
    private var lastSkipReason: String?

    init() {
        d.register(defaults: [
            K.outputDir: Self.defaultOutputDir, K.moveDir: Self.defaultMoveDir,
            K.hours: 0, K.minutes: 1, K.seconds: 0,
            K.includeWebcam: true, K.mirror: true, K.cameraID: "",
            K.skipLocked: true, K.autoStart: true,
            K.autoMove: false, K.autoMoveGB: 5.0
        ])
        outputDir = d.string(forKey: K.outputDir) ?? Self.defaultOutputDir
        moveDir = d.string(forKey: K.moveDir) ?? Self.defaultMoveDir
        hours = d.integer(forKey: K.hours)
        minutes = d.integer(forKey: K.minutes)
        seconds = d.integer(forKey: K.seconds)
        includeWebcam = d.bool(forKey: K.includeWebcam)
        mirrorWebcam = d.bool(forKey: K.mirror)
        cameraID = d.string(forKey: K.cameraID) ?? ""
        skipWhenLocked = d.bool(forKey: K.skipLocked)
        autoStart = d.bool(forKey: K.autoStart)
        autoMoveEnabled = d.bool(forKey: K.autoMove)
        autoMoveGB = d.double(forKey: K.autoMoveGB)
    }

    // MARK: 간격

    var intervalSeconds: Int { max(5, hours * 3600 + minutes * 60 + seconds) }

    var intervalText: String {
        let t = intervalSeconds
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h)시간") }
        if m > 0 { parts.append("\(m)분") }
        if s > 0 { parts.append("\(s)초") }
        return parts.joined(separator: " ")
    }

    func setInterval(_ total: Int) {
        hours = total / 3600
        minutes = (total % 3600) / 60
        seconds = total % 60
    }

    private func intervalChanged() {
        d.set(hours, forKey: K.hours)
        d.set(minutes, forKey: K.minutes)
        d.set(seconds, forKey: K.seconds)
        if isRunning, nextShotDate != nil {
            nextShotDate = (lastAttemptDate ?? Date()).addingTimeInterval(TimeInterval(intervalSeconds))
        }
    }

    var folderSizeText: String {
        String(format: "%.2fGB", Double(folderBytes) / 1_073_741_824)
    }

    // MARK: 시작/정지

    func onLaunch() {
        log("TakeLife v\(Updater.shared.currentVersion) 실행")
        refreshPermissions()
        refreshFolderSize()
        if autoStart { start() }
    }

    func start() {
        guard captureTask == nil else { return }
        refreshPermissions()
        if !screenPermission {
            CGRequestScreenCaptureAccess()
            log("⚠️ 화면 기록 권한이 필요합니다. 허용 후 앱을 다시 시작하세요.")
        }
        isRunning = true
        lastSkipReason = nil
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "TakeLife 주기 촬영")
        nextShotDate = Date()
        log("촬영 시작 (\(intervalText)마다)")

        captureTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let next = self.nextShotDate, Date() < next {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    continue
                }
                let wait = await self.performShot()
                if Task.isCancelled { break }
                self.lastAttemptDate = Date()
                self.nextShotDate = Date().addingTimeInterval(wait)
            }
        }
    }

    func stop() {
        captureTask?.cancel()
        captureTask = nil
        isRunning = false
        nextShotDate = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        log("촬영 정지")
    }

    func toggle() { isRunning ? stop() : start() }

    func shootNow() {
        guard !isShooting else { return }
        if isRunning {
            nextShotDate = Date()
        } else {
            Task { await self.performShot() }
        }
    }

    // MARK: 촬영 1회

    @discardableResult
    func performShot() async -> TimeInterval {
        let interval = TimeInterval(intervalSeconds)
        if isShooting { return interval }
        isShooting = true
        defer { isShooting = false }

        await refreshFolderSizeAsync()
        if autoMoveEnabled, Double(folderBytes) >= autoMoveGB * 1_073_741_824 {
            await moveNow(auto: true)
        }

        let cfg = ShotConfig(outputDir: outputDir, includeWebcam: includeWebcam,
                             mirror: mirrorWebcam, cameraID: cameraID, skipWhenLocked: skipWhenLocked)
        let outcome = await Task.detached(priority: .utility) { await Capturer.takeShot(cfg) }.value
        cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)

        switch outcome {
        case .saved(let url):
            lastSkipReason = nil
            shotCount += 1
            lastImagePath = url.path
            if let cg = await Task.detached(priority: .utility, operation: { Capturer.thumbnail(url) }).value {
                lastThumbnail = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
            log("저장: \(url.lastPathComponent)")
            await refreshFolderSizeAsync()
            return interval
        case .screenOff:
            skipLog("화면 꺼짐 → 촬영 생략")
            return min(interval, 60)
        case .locked:
            skipLog("화면 잠금 → 촬영 생략")
            return min(interval, 60)
        case .allBlack:
            skipLog("모든 화면이 검은색 → 촬영 생략")
            return min(interval, 60)
        case .failed(let msg, let longRetry):
            lastSkipReason = nil
            log("오류: \(msg)")
            return longRetry ? max(interval, 300) : min(interval, 60)
        }
    }

    private func skipLog(_ reason: String) {
        if lastSkipReason != reason { log(reason) }
        lastSkipReason = reason
    }

    // MARK: 이동

    /// 오늘 날짜 것만 남기고 이전 날짜 사진·영상 전부 이동
    func moveBeforeToday() async {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        await moveNow(before: f.string(from: Date()))
    }

    func moveNow(auto: Bool = false, before: String? = nil) async {
        guard !isMoving else { return }
        let src = outputDir, dst = moveDir
        isMoving = true
        defer { isMoving = false }
        if let b = before {
            log("\(b.suffix(6)) 이전 사진·영상 \(auto ? "자동 " : "")이동 시작 → \(dst)")
        } else {
            log(auto ? "용량 \(folderSizeText) 초과 → 자동 이동 시작" : "이동 시작 → \(dst)")
        }
        let result = await Task.detached(priority: .utility) { FileOps.moveImages(from: src, to: dst, before: before) }.value
        switch result {
        case .success(let r):
            Pipeline.shared.recordMove(names: r.names, dir: dst)
            var msg = "이동 완료: \(r.moved)개"
            if r.failed > 0 { msg += ", 실패 \(r.failed)개 (\(r.firstError ?? ""))" }
            log(msg)
            if let p = lastImagePath, !FileManager.default.fileExists(atPath: p) { lastImagePath = nil }
        case .failure(let e):
            log("이동 실패: \(e.localizedDescription)")
        }
        await refreshFolderSizeAsync()
    }

    // MARK: 기타

    func refreshFolderSize() { Task { await refreshFolderSizeAsync() } }

    func refreshFolderSizeAsync() async {
        let path = outputDir
        folderBytes = await Task.detached(priority: .utility) { FileOps.folderSize(path) }.value
    }

    func refreshPermissions() {
        screenPermission = CGPreflightScreenCaptureAccess()
        cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
    }

    func requestScreenPermission() {
        CGRequestScreenCaptureAccess()
        refreshPermissions()
    }

    func requestCameraPermission() async {
        _ = await AVCaptureDevice.requestAccess(for: .video)
        refreshPermissions()
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            log("로그인 항목 설정 실패: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.3; done; open \"$2\"",
                       "sh", "\(ProcessInfo.processInfo.processIdentifier)", path]
        try? p.run()
        NSApp.terminate(nil)
    }

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    func log(_ s: String) {
        logs.append("[\(Self.timeFmt.string(from: Date()))] \(s)")
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
    }
}
