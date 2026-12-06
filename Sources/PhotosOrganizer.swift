import SwiftUI
import AppKit

/// 구글포토 정리
/// 백업된 TakeLife 사진(파일 이름 앞 문구)과 타임랩스 영상을 구글포토에서 찾아
/// TL / TL_날짜 / TL_Time-lapse_날짜 앨범에 넣고 보관한다.
/// 실제 작업은 화면에 보이지 않는 전용 크롬(~/Applications/TL-Organizer)이 하고, 앱은 실행·예약·상태 표시를 맡는다.
@MainActor
final class PhotosOrganizer: ObservableObject {
    static let shared = PhotosOrganizer()

    enum Mode: String, CaseIterable, Identifiable {
        case manual, hourly, times, pixel
        var id: String { rawValue }
        var label: String {
            switch self {
            case .manual: return "수동"
            case .hourly: return "매시간"
            case .times: return "정한 시각"
            case .pixel: return "픽셀 백업 후"
            }
        }
    }

    static let home = NSHomeDirectory() + "/Applications/TL-Organizer"
    static let chromeApp = "/Applications/Google Chrome.app"
    static let chromeBin = chromeApp + "/Contents/MacOS/Google Chrome"
    private static let oldAgentLabel = "com.qkrrjs1357.tl-organizer"

    private enum K {
        static let mode = "gp.mode", times = "gp.times", lastRun = "gp.lastRun"
        static let lastResult = "gp.lastResult", doneSlots = "gp.doneSlots"
    }
    private let d = UserDefaults.standard

    // MARK: 설정

    @Published var mode: Mode {
        didSet {
            d.set(mode.rawValue, forKey: K.mode)
            // 매시간으로 바꾸면 바로 돌리지 않고 지금부터 1시간 뒤에 시작
            if mode == .hourly, lastRunDate == nil { lastRunDate = Date() }
        }
    }
    /// 정한 시각 (예: "03:00, 15:30")
    @Published var timesText: String { didSet { d.set(timesText, forKey: K.times) } }

    // MARK: 상태

    @Published var isRunning = false
    @Published var isPreparing = false
    @Published var currentLine = ""
    @Published var lastResult: String { didSet { d.set(lastResult, forKey: K.lastResult) } }
    @Published var lastRunDate: Date? { didSet { d.set(lastRunDate, forKey: K.lastRun) } }

    private var process: Process?
    /// 픽셀 백업 후: 이동 폴더(Syncthing) 파일 수와 마지막으로 줄어든 시각
    private var syncCount: Int?
    private var lastDropAt: Date?
    private var pixelPending: Bool {
        get { d.bool(forKey: "gp.pixelPending") }
        set { d.set(newValue, forKey: "gp.pixelPending") }
    }
    private var loop: Task<Void, Never>?
    private var stopRequested = false

    init() {
        let ud = UserDefaults.standard
        mode = Mode(rawValue: ud.string(forKey: K.mode) ?? "") ?? .manual
        timesText = ud.string(forKey: K.times) ?? "03:00"
        lastResult = ud.string(forKey: K.lastResult) ?? ""
        lastRunDate = ud.object(forKey: K.lastRun) as? Date
    }

    var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: Self.home + "/node/bin/node")
            && FileManager.default.fileExists(atPath: Self.home + "/node_modules/playwright-core/package.json")
    }

    var isSignedIn: Bool {
        FileManager.default.fileExists(atPath: Self.home + "/chrome-profile/Default/Cookies")
    }

    var statusText: String {
        if isPreparing { return "준비 중…" }
        if isRunning { return currentLine.isEmpty ? "정리 중…" : currentLine }
        if lastResult.isEmpty { return "아직 실행한 적 없음" }
        return lastResult
    }

    /// 정한 시각 목록 (분 단위, 0...1439)
    var scheduledMinutes: [Int] {
        timesText
            .split(whereSeparator: { ",; \n".contains($0) })
            .compactMap { part -> Int? in
                let p = part.split(separator: ":")
                guard let h = Int(p.first ?? ""), (0...23).contains(h) else { return nil }
                let m = p.count > 1 ? (Int(p[1]) ?? -1) : 0
                guard (0...59).contains(m) else { return nil }
                return h * 60 + m
            }
            .sorted()
    }

    var scheduleSummary: String {
        switch mode {
        case .manual:
            return "'지금 정리'를 누를 때만 실행"
        case .hourly:
            if let last = lastRunDate {
                let next = max(last.addingTimeInterval(3600), Date())
                return "1시간마다 · 다음 " + Self.hm.string(from: next)
            }
            return "1시간마다"
        case .times:
            let list = scheduledMinutes.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) }
            return list.isEmpty ? "시각을 입력하세요 (예: 03:00, 15:30)" : "매일 " + list.joined(separator: ", ")
        case .pixel:
            let folder = (AppState.shared.moveDir as NSString).lastPathComponent
            return "\(folder)에서 사진이 지워지면(픽셀이 백업 후 공간 확보) 3분 뒤 실행"
        }
    }

    // MARK: 시작 (앱 실행 시)

    func start() {
        removeOldAgent()
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                await self?.tick()
            }
        }
    }

    private func tick() async {
        let now = Date()
        if mode == .pixel {
            // Syncthing 폴더의 사진 수를 계속 지켜봄 (정리 중에도). 줄어들면 = 픽셀이 백업 후 지운 것
            let dir = AppState.shared.moveDir
            let count = await Task.detached(priority: .utility) { FileOps.captureFiles(in: dir).count }.value
            if let prev = syncCount, count < prev {
                lastDropAt = now
                if !pixelPending { AppState.shared.log("구글포토 정리: 픽셀 공간 확보 감지 (\(prev) → \(count)개), 끝나면 정리할게요") }
                pixelPending = true
            }
            syncCount = count
            if pixelPending, lastDropAt == nil { lastDropAt = now } // 앱을 다시 켠 경우
        } else {
            syncCount = nil
        }
        guard !isRunning, !isPreparing else { return }
        switch mode {
        case .manual:
            return
        case .pixel:
            // 지워지는 게 3분 동안 멈추면 (다 지워짐) 한 번 실행
            guard pixelPending, let t = lastDropAt, now.timeIntervalSince(t) >= 180 else { return }
            pixelPending = false
            lastDropAt = nil
            await runNow(reason: "픽셀 백업 완료")
        case .hourly:
            if let last = lastRunDate, now.timeIntervalSince(last) < 3600 { return }
            await runNow(reason: "매시간 자동")
        case .times:
            let cal = Calendar.current
            let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
            let day = Self.dayKey.string(from: now)
            var done = Set(d.stringArray(forKey: K.doneSlots) ?? [])
            // 오늘 시각 중 지났고 아직 안 한 것 (맥이 잠들어 놓쳤으면 6시간 안에 깨어날 때 실행)
            for m in scheduledMinutes where nowMin >= m && nowMin - m <= 360 {
                let key = day + String(format: "-%04d", m)
                if done.contains(key) { continue }
                done.insert(key)
                d.set(Array(done.filter { $0.hasPrefix(day) }), forKey: K.doneSlots)
                await runNow(reason: String(format: "%02d:%02d 예약", m / 60, m % 60))
                return
            }
        }
    }

    // MARK: 실행

    func runNow(reason: String = "수동") async {
        guard !isRunning, !isPreparing else { return }
        stopRequested = false
        // 이 앱이 돌리는 정리가 없는데 남아 있는 예전 실행(멈춘 것)은 치우고 시작
        await killLeftovers()
        guard FileManager.default.fileExists(atPath: Self.chromeApp) else {
            finish("구글 크롬이 필요해요 (/Applications/Google Chrome.app)")
            return
        }
        isPreparing = true
        let ok = await prepare()
        isPreparing = false
        guard ok, !stopRequested else { return }
        guard isSignedIn else {
            finish("구글 로그인이 필요해요. '구글 로그인'을 눌러 한 번 로그인해 주세요.")
            return
        }

        isRunning = true
        currentLine = "구글포토 여는 중…"
        lastRunDate = Date()
        AppState.shared.log("구글포토 정리 시작 (\(reason))")

        let result = await runProcess(
            "/usr/bin/caffeinate",
            ["-i", Self.home + "/node/bin/node", Self.home + "/runner.js"],
            env: [
                "TL_HOME": Self.home,
                "TL_PHOTO_PREFIX": AppState.shared.fullPrefix,
                "TL_VIDEO_PREFIX": TimelapseManager.shared.videoName.trimmingCharacters(in: .whitespaces) + "_",
            ],
            logName: "app"
        )
        isRunning = false
        process = nil
        finish(stopRequested ? "중지했어요. 다음 실행 때 남은 것부터 이어서 해요." : summarize(result))
    }

    func stop() {
        stopRequested = true
        process?.terminate()
        // 숨겨진 크롬과 실행기 정리 (평소 쓰는 크롬은 건드리지 않음)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "pkill -f \"$1/runner.js\"; pkill -f \"user-data-dir=$1/chrome-profile\"; rm -f \"$1/run.lock\"", "sh", Self.home]
        try? p.run()
        p.waitUntilExit()
        isRunning = false
        isPreparing = false
    }

    /// 남아 있는 실행기와 숨겨진(headless) 정리용 크롬만 끈다. 로그인용 크롬 창은 건드리지 않음.
    private func killLeftovers() async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", """
        found=0
        for pid in $(pgrep -f "$1/runner.js"); do kill "$pid" && found=1; done
        for pid in $(pgrep -f "user-data-dir=$1/chrome-profile"); do
          ps -o command= -p "$pid" | grep -q -- --headless && kill "$pid" && found=1
        done
        rm -f "$1/run.lock"
        [ "$found" = 1 ] && sleep 2
        exit 0
        """, "sh", Self.home]
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            p.terminationHandler = { _ in cont.resume() }
            do { try p.run() } catch { p.terminationHandler = nil; cont.resume() }
        }
    }

    /// 전용 크롬 창을 열어 구글에 로그인 (로그인 후 그 창은 ⌘Q로 닫기)
    func openLogin() {
        if isRunning { stop() }
        try? FileManager.default.createDirectory(atPath: Self.home + "/chrome-profile", withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.chromeBin)
        p.arguments = ["--user-data-dir=\(Self.home)/chrome-profile", "--use-mock-keychain",
                       "--no-first-run", "--no-default-browser-check", "https://photos.google.com/?hl=ko"]
        do {
            try p.run()
            AppState.shared.log("구글포토 정리: 로그인용 크롬 창을 열었어요. 로그인 후 그 창을 ⌘Q로 닫으세요.")
        } catch {
            finish("크롬을 열지 못했어요: \(error.localizedDescription)")
        }
    }

    func openLogs() { openInFinder(Self.home + "/logs") }

    // MARK: 준비 (처음 한 번: Node.js + 부품 설치, 앱 업데이트 시 실행기 교체)

    private func prepare() async -> Bool {
        let fm = FileManager.default
        guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("organizer").path,
              fm.fileExists(atPath: bundled + "/runner.js") else {
            finish("앱 안에 정리 프로그램이 없어요 (앱을 다시 설치해 주세요)")
            return false
        }
        do {
            try fm.createDirectory(atPath: Self.home + "/core", withIntermediateDirectories: true)
            try fm.createDirectory(atPath: Self.home + "/logs", withIntermediateDirectories: true)
            let installedV = (try? String(contentsOfFile: Self.home + "/VERSION", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            let bundledV = (try? String(contentsOfFile: bundled + "/VERSION", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            let oldPkg = try? String(contentsOfFile: Self.home + "/package.json", encoding: .utf8)
            if installedV != bundledV || !fm.fileExists(atPath: Self.home + "/runner.js") {
                for f in ["runner.js", "package.json", "VERSION", "core/tl-core.js"] {
                    let dst = Self.home + "/" + f
                    if fm.fileExists(atPath: dst) { try fm.removeItem(atPath: dst) }
                    try fm.copyItem(atPath: bundled + "/" + f, toPath: dst)
                }
                AppState.shared.log("구글포토 정리 프로그램 v\(bundledV) 준비")
            }
            let newPkg = try? String(contentsOfFile: Self.home + "/package.json", encoding: .utf8)
            if isInstalled && oldPkg == newPkg { return true }
        } catch {
            finish("준비 실패: \(error.localizedDescription)")
            return false
        }

        currentLine = "처음 한 번 필요한 부품 설치 중… (1~2분)"
        AppState.shared.log("구글포토 정리: 필요한 부품 설치 중 (Node.js, playwright)")
        let code = await runProcess("/bin/bash", ["-c", Self.installScript, "install", Self.home], env: [:], logName: "install")
        if code.exitCode != 0 || !isInstalled {
            finish("부품 설치 실패 (인터넷 연결 확인). 기록: TL-Organizer/logs")
            return false
        }
        return true
    }

    /// Node.js(앱 전용)와 playwright-core 설치. 관리자 권한 필요 없음.
    private static let installScript = #"""
    set -e
    APP="$1"
    cd "$APP"
    if [ ! -x "$APP/node/bin/node" ]; then
      ARCH="$(uname -m)"; [ "$ARCH" = "arm64" ] && PLAT="darwin-arm64" || PLAT="darwin-x64"
      FILE="$(curl -fsSL https://nodejs.org/dist/latest-v22.x/SHASUMS256.txt | awk '{print $2}' | grep -E "^node-v22\.[0-9.]+-$PLAT\.tar\.gz$" | head -1)"
      [ -n "$FILE" ] || { echo "Node.js 파일을 찾지 못함"; exit 1; }
      echo "Node.js 내려받는 중: $FILE"
      curl -fsSL "https://nodejs.org/dist/latest-v22.x/$FILE" -o "$APP/node.tgz"
      mkdir -p "$APP/node"
      tar -xzf "$APP/node.tgz" -C "$APP/node" --strip-components=1
      rm -f "$APP/node.tgz"
    fi
    echo "playwright-core 설치 중"
    PATH="$APP/node/bin:$PATH" "$APP/node/bin/npm" install --omit=dev --no-audit --no-fund --prefix "$APP"
    echo "설치 완료"
    """#

    /// 예전에 만든 자동 실행 등록(LaunchAgent)은 이제 앱이 대신하므로 지운다
    private func removeOldAgent() {
        let plist = NSHomeDirectory() + "/Library/LaunchAgents/\(Self.oldAgentLabel).plist"
        guard FileManager.default.fileExists(atPath: plist) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["bootout", "gui/\(getuid())/\(Self.oldAgentLabel)"]
        try? p.run()
        p.waitUntilExit()
        try? FileManager.default.removeItem(atPath: plist)
    }

    // MARK: 프로세스 실행 + 출력 읽기

    struct RunResult { var exitCode: Int32; var lines: [String] }

    private func runProcess(_ exe: String, _ args: [String], env: [String: String], logName: String) async -> RunResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = Self.home + "/node/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        for (k, v) in env { e[k] = v }
        p.environment = e
        p.currentDirectoryURL = URL(fileURLWithPath: Self.home)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe

        let logURL = URL(fileURLWithPath: Self.home + "/logs/\(logName)-\(Self.dayKey.string(from: Date())).log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        let logHandle = try? FileHandle(forWritingTo: logURL)
        _ = try? logHandle?.seekToEnd()

        let collector = LineCollector()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            try? logHandle?.write(contentsOf: data)
            let newLines = collector.add(data)
            if newLines.isEmpty { return }
            Task { @MainActor in
                if let last = newLines.last(where: { !$0.isEmpty }) {
                    // "2026-12-06 13:10:39 메시지" → "메시지"
                    PhotosOrganizer.shared.currentLine = Self.stripStamp(last)
                }
            }
        }

        process = p
        let code: Int32 = await withCheckedContinuation { cont in
            p.terminationHandler = { proc in cont.resume(returning: proc.terminationStatus) }
            do { try p.run() } catch {
                p.terminationHandler = nil
                cont.resume(returning: -1)
            }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? pipe.fileHandleForReading.readToEnd() {
            try? logHandle?.write(contentsOf: rest)
            _ = collector.add(rest)
        }
        try? logHandle?.close()
        return RunResult(exitCode: code, lines: collector.all())
    }

    private func summarize(_ r: RunResult) -> String {
        let lines = r.lines.map(Self.stripStamp)
        if let l = lines.last(where: { $0.hasPrefix("done:") }) {
            // "done: TakeLife 사진 3장 -> TL_261205"
            let body = l.dropFirst("done:".count).trimmingCharacters(in: .whitespaces)
            let parts = body.components(separatedBy: " -> ")
            return "✅ \(parts.first ?? body) → \(parts.count > 1 ? parts[1] : "") 앨범에 넣고 보관"
        }
        if lines.contains(where: { $0.hasPrefix("nothing to do") }) { return "정리할 새 사진이 없었어요" }
        if lines.contains(where: { $0.hasPrefix("not signed in") }) { return "구글 로그인이 필요해요. '구글 로그인'을 눌러 주세요." }
        if lines.contains(where: { $0.hasPrefix("another run is in progress") }) { return "이미 다른 정리가 실행 중이에요" }
        if lines.contains(where: { $0.hasPrefix("the login Chrome window is still open") }) { return "로그인용 크롬 창이 열려 있어요. ⌘Q로 닫고 다시 눌러 주세요." }
        if let l = lines.last(where: { $0.hasPrefix("failed:") }) {
            return "⚠️ " + l.dropFirst("failed:".count).trimmingCharacters(in: .whitespaces)
        }
        if let l = lines.last(where: { $0.hasPrefix("crash:") }) {
            return "⚠️ 오류: " + l.dropFirst("crash:".count).trimmingCharacters(in: .whitespaces).prefix(150)
        }
        return r.exitCode == 0 ? "끝났어요" : "⚠️ 오류로 멈췄어요 (기록: TL-Organizer/logs)"
    }

    private func finish(_ msg: String) {
        lastResult = msg + " · " + Self.mdhm.string(from: Date())
        currentLine = ""
        AppState.shared.log("구글포토 정리: " + msg)
    }

    nonisolated static func stripStamp(_ s: String) -> String {
        // 앞의 "YYYY-MM-DD HH:MM:SS " 제거
        if s.count > 20, s.dropFirst(4).first == "-", s.dropFirst(13).first == ":" {
            return String(s.dropFirst(20))
        }
        return s
    }

    private static let hm: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static let mdhm: DateFormatter = { let f = DateFormatter(); f.dateFormat = "M/d HH:mm"; return f }()
    nonisolated static let dayKey: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd"; return f
    }()
}

/// 파이프에서 들어오는 조각을 줄 단위로 모은다 (스레드 안전)
final class LineCollector: @unchecked Sendable {
    private var buffer = Data()
    private var lines: [String] = []
    private let lock = NSLock()

    func add(_ data: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        buffer.append(data)
        var out: [String] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            let s = String(decoding: lineData, as: UTF8.self)
            out.append(s)
        }
        lines.append(contentsOf: out)
        if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
        return out
    }

    func all() -> [String] {
        lock.lock(); defer { lock.unlock() }
        if !buffer.isEmpty { return lines + [String(decoding: buffer, as: UTF8.self)] }
        return lines
    }
}

// MARK: - 화면: 메인 창의 "구글포토 정리" 칸

struct PhotosOrganizerSection: View {
    @EnvironmentObject var org: PhotosOrganizer

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(org.isRunning || org.isPreparing ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 9, height: 9)
                .padding(.top, 4)
            Text(org.statusText)
                .font(.callout)
                .lineLimit(2)
                .truncationMode(.tail)
                .help(org.statusText)
            Spacer(minLength: 0)
        }
        HStack {
            if org.isRunning || org.isPreparing {
                ProgressView().controlSize(.small)
                Button("중지") { org.stop() }
            } else {
                Button {
                    Task { await org.runNow() }
                } label: {
                    Label("지금 정리", systemImage: "photo.stack")
                }
                .buttonStyle(.borderedProminent)
                .help("구글포토에서 새로 백업된 TakeLife 사진·타임랩스를 앨범에 넣고 보관")
            }
            Button("구글 로그인") { org.openLogin() }
                .help("정리용 크롬 창을 열어 구글에 로그인 (처음 한 번)")
            Spacer()
            Button {
                org.openLogs()
            } label: { Image(systemName: "doc.text.magnifyingglass") }
            .help("정리 기록 폴더 열기")
        }
        Picker("자동 실행", selection: $org.mode) {
            ForEach(PhotosOrganizer.Mode.allCases) { m in Text(m.label).tag(m) }
        }
        .pickerStyle(.segmented)
        if org.mode == .times {
            HStack(spacing: 6) {
                Text("시각")
                TextField("03:00, 15:30", text: $org.timesText)
                    .labelsHidden()
            }
        }
        Text(org.scheduleSummary + " · 앨범: TL → 가득 차면 TL_날짜 / 타임랩스: TL_Time-lapse_날짜")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}
