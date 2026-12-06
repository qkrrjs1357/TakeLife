import SwiftUI
import AppKit

// MARK: - 알림 (종류마다 설정에서 끄고 켤 수 있음)

enum Notifier {
    static func send(_ title: String, _ body: String) {
        func q(_ s: String) -> String {
            let one = s.replacingOccurrences(of: "\n", with: " · ")
            return "\"" + one.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "display notification \(q(body)) with title \(q(title))"]
        try? p.run()
    }
}

// MARK: - 자동화 옵션

enum PipeOpt: String, CaseIterable, Identifiable {
    // 실행 조건
    case strict, phoneMark
    // 확인·재시도
    case verify, retry
    // Syncthing
    case syncthing, keep7, macRestart
    // 업데이트
    case autoUpdate
    // 폰 상태
    case phoneInfo, bigWarn
    // 알림
    case nDone, nError, nCleared, nSummary, nMissing, nSyncStall, nBackupStall, nUpdate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strict: return "TakeLife가 옮긴 파일이 전부 지워졌을 때만 정리"
        case .phoneMark: return "폰 앱의 '공간 확보 완료' 표시도 확인"
        case .verify: return "정리 후 개수 확인, 모자라면 10분 뒤 다시 찾기 (최대 2번)"
        case .retry: return "정리가 실패하면 30분 뒤 다시 하기 (최대 3번)"
        case .syncthing: return "Syncthing 전송 진행률 보기"
        case .keep7: return "지워진 원본을 맥에 7일 보관 (Syncthing 휴지통)"
        case .macRestart: return "픽셀과 30분 넘게 연결이 안 되면 맥 Syncthing 재시작"
        case .autoUpdate: return "새 버전 나오면 자동으로 설치"
        case .nDone: return "구글포토 정리 완료"
        case .nError: return "구글포토 정리 오류"
        case .nCleared: return "픽셀 백업·공간 확보 끝남"
        case .nSummary: return "하루 사이클 요약 (모두 끝났을 때 한 번)"
        case .nMissing: return "구글포토에서 못 찾은 파일이 있을 때"
        case .nSyncStall: return "픽셀로 6시간 넘게 동기화가 안 될 때"
        case .nBackupStall: return "12시간이 지나도 백업·공간 확보가 안 끝날 때"
        case .nUpdate: return "TakeLife 자동 업데이트"
        case .phoneInfo: return "픽셀 상태 보기 (남은 공간·최근 결과)"
        case .bigWarn: return "폰에 안 들어가는 큰 파일 경고 (화면·알림)"
        }
    }

    var help: String? {
        switch self {
        case .strict: return "끄면: 이동 폴더 파일이 줄어들다 3분 동안 멈추면 정리해요."
        case .phoneMark: return "폰이 공간 확보를 끝내고 남긴 표시까지 확인해요. 표시가 30분 안에 안 오면 그냥 진행해요."
        case .keep7: return "픽셀이 지운 원본이 Syncthing을 통해 맥에서도 지워질 때, 이동 폴더 안 .stversions 에 7일 남겼다가 자동으로 비워요."
        case .phoneInfo: return "폰 앱(포토 공간 확보)에서 '폰 상태 보내기'를 켜고 보낼 폴더를 체크해야 보여요. 2시간 넘게 소식이 없으면 폰 Syncthing이 멈췄을 수 있다고 표시해요."
        case .bigWarn: return "픽셀로 아직 못 보낸 파일 중 픽셀 남은 공간보다 큰 파일이 있으면 알려 줘요. 파일은 건드리지 않아요."
        case .macRestart: return "폰 Syncthing은 폰 앱이 다시 켜요. 그 뒤에도 연결이 안 되면 맥 쪽을 재시작해요 (2시간에 한 번까지)."
        case .nDone: return "자동 사이클로 정리할 때는 '하루 사이클 요약'이 켜져 있으면 그것 하나만 보내요."
        default: return nil
        }
    }

    static let conditions: [PipeOpt] = [.strict, .phoneMark]
    static let checks: [PipeOpt] = [.verify, .retry]
    static let syncthingOpts: [PipeOpt] = [.syncthing, .keep7, .macRestart]
    static let notifications: [PipeOpt] = [.nDone, .nError, .nCleared, .nSummary, .nMissing, .nSyncStall, .nBackupStall, .nUpdate]
    static let phoneOpts: [PipeOpt] = [.phoneInfo, .bigWarn]

    /// 기본값: 큰 파일 경고만 끔
    var defaultOn: Bool { self != .bigWarn }
}

// MARK: - 폰 상태, 큰 파일

struct PhoneStatus {
    var time: Date
    var free: Int64
    var total: Int64
    var media: Int
    var mediaBytes: Int64
    var tmpBytes: Int64
    var lastResult: String
    var syncMsg: String
    var version: String
}

struct BigFile: Sendable {
    var name: String
    var size: Int64
}

// MARK: - 하루 사이클: 이동 → 픽셀 전송 → 백업·공간 확보 → 구글포토 정리

struct Cycle: Codable {
    var dir: String
    var movedAt: Date
    var lastMoveAt: Date
    var names: [String]
    var photos: Int
    var videos: Int
    var remaining: Int
    var lastChangeAt: Date
    var clearedAt: Date?
    var leftPhotos = 0          // 백업이 안 돼 폰이 못 지운 것
    var leftVideos = 0
    var phoneMarkAt: Date?
    var freed: Int64?
    var orgPhotos = 0
    var orgVideos = 0
    var albums: [String] = []
    var attempts = 0
    var verifies = 0
    var nextTryAt: Date?
    var lastError: String?
    var finishedAt: Date?
    var result: String?
    var notified: [String] = []

    var expPhotos: Int { max(0, photos - leftPhotos) }
    var expVideos: Int { max(0, videos - leftVideos) }
}

@MainActor
final class Pipeline: ObservableObject {
    static let shared = Pipeline()

    @Published private(set) var flags: [String: Bool] = [:]
    @Published private(set) var current: Cycle?
    @Published private(set) var last: Cycle?
    @Published private(set) var sync: SyncthingAPI.Info?
    @Published private(set) var syncNote = ""
    @Published private(set) var keepNote = ""
    @Published private(set) var organizing = false
    @Published private(set) var macNote = ""
    @Published private(set) var phone: PhoneStatus?
    @Published private(set) var bigFiles: [BigFile] = []
    private var lastBigScan = Date.distantPast

    private let d = UserDefaults.standard
    private var loop: Task<Void, Never>?
    private var lastSyncFetch = Date.distantPast
    private var lastUpdateCheck = Date()   // 앱 시작 때는 AppDelegate가 이미 확인함
    private var keepApplied = false
    private var disconnectedSince: Date?
    private var lastMacRestart = Date.distantPast

    private static let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TakeLife", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pipeline.json")
    }()

    private struct Saved: Codable { var current: Cycle?; var last: Cycle? }

    init() {
        var f: [String: Bool] = [:]
        for o in PipeOpt.allCases { f[o.rawValue] = d.object(forKey: "pl." + o.rawValue) as? Bool ?? o.defaultOn }
        flags = f
        if let data = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Saved.self, from: data) {
            current = s.current
            last = s.last
        }
    }

    func on(_ o: PipeOpt) -> Bool { flags[o.rawValue] ?? o.defaultOn }

    func set(_ o: PipeOpt, _ v: Bool) {
        flags[o.rawValue] = v
        d.set(v, forKey: "pl." + o.rawValue)
        if o == .keep7 { Task { await applyKeep7() } }
        if o == .syncthing, v { lastSyncFetch = .distantPast; Task { await refreshSync(force: true) } }
    }

    func binding(_ o: PipeOpt) -> Binding<Bool> {
        Binding(get: { self.on(o) }, set: { self.set(o, $0) })
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Saved(current: current, last: last)) {
            try? data.write(to: Self.file, options: .atomic)
        }
    }

    private func log(_ s: String) { AppState.shared.log("자동 사이클: " + s) }

    private func notify(_ o: PipeOpt, _ title: String, _ body: String) {
        if on(o) { Notifier.send(title, body) }
    }

    // MARK: 시작

    func start() {
        loop?.cancel()
        loop = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await self?.applyKeep7()
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    // MARK: TakeLife가 이동 폴더로 옮겼을 때

    func recordMove(names: [String], dir: String) {
        guard !names.isEmpty else { return }
        let now = Date()
        var c: Cycle
        if var cur = current, cur.finishedAt == nil, cur.dir == dir {
            // 아직 안 끝난 사이클에 합침 (다시 전부 지워질 때까지 기다림)
            var have = Set(cur.names)
            for n in names where !have.contains(n) { cur.names.append(n); have.insert(n) }
            cur.lastMoveAt = now
            cur.clearedAt = nil
            cur.phoneMarkAt = nil
            cur.nextTryAt = nil
            c = cur
        } else {
            if let cur = current, cur.finishedAt == nil, cur.dir != dir {
                // 이동 폴더를 바꾼 경우: 예전 사이클은 그대로 끝냄
                var old = cur
                old.finishedAt = now
                old.result = "이동 폴더가 바뀌어 중단"
                last = old
            }
            c = Cycle(dir: dir, movedAt: now, lastMoveAt: now, names: names, photos: 0, videos: 0,
                      remaining: names.count, lastChangeAt: now)
        }
        c.videos = c.names.filter { FileOps.isTimelapseVideo($0) }.count
        c.photos = c.names.count - c.videos
        c.remaining = c.names.count
        c.lastChangeAt = now
        current = c
        save()
        log("이동 \(names.count)개 기록 (이번 사이클: 사진 \(c.photos)장, 타임랩스 \(c.videos)개)")
        lastSyncFetch = .distantPast
    }

    /// 구글포토 정리가 한 번 끝날 때마다 (수동 포함): 이번 사이클 정리 개수에 더함
    func noteRun(photos: Int, videos: Int, albums: [String]) {
        guard var c = current, c.finishedAt == nil else { return }
        c.orgPhotos += photos
        c.orgVideos += videos
        for a in albums where !c.albums.contains(a) { c.albums.append(a) }
        current = c
        save()
    }

    // MARK: 주기 확인 (30초)

    private func tick() async {
        await maintenance()
        await refreshPhone()
        guard var c = current, c.finishedAt == nil else { return }
        let now = Date()

        // 이동 폴더에 아직 남은 파일
        let dir = c.dir, names = c.names
        let leftNames = await Task.detached(priority: .utility) { () -> [String] in
            let fm = FileManager.default
            return names.filter { fm.fileExists(atPath: dir + "/" + $0) }
        }.value
        if leftNames.count != c.remaining { c.remaining = leftNames.count; c.lastChangeAt = now }

        // 폰 앱의 완료 표시
        if let m = Self.readMark(dir: dir), m.time > c.lastMoveAt, c.phoneMarkAt != m.time {
            c.phoneMarkAt = m.time
            c.freed = m.freed
        }

        // 백업·공간 확보가 끝났나
        if c.clearedAt == nil {
            var cleared = false
            if c.remaining == 0 {
                cleared = true
            } else if c.remaining < c.names.count {
                if !on(.strict) && now.timeIntervalSince(c.lastChangeAt) >= 180 {
                    cleared = true
                } else if let pm = c.phoneMarkAt, now.timeIntervalSince(c.lastChangeAt) >= 7200, now.timeIntervalSince(pm) >= 600 {
                    // 폰은 공간 확보를 끝냈는데 2시간째 일부가 안 지워짐 = 백업 안 된 파일. 나머지만 정리.
                    cleared = true
                }
            }
            if cleared {
                c.clearedAt = now
                c.leftVideos = leftNames.filter { FileOps.isTimelapseVideo($0) }.count
                c.leftPhotos = leftNames.count - c.leftVideos
                let leftTxt = leftNames.isEmpty ? "" : " (백업 안 된 \(leftNames.count)개는 남음)"
                log("픽셀 백업·공간 확보 끝남" + leftTxt)
                notify(.nCleared, "픽셀 백업 끝남", "사진 \(c.expPhotos)장·타임랩스 \(c.expVideos)개가 백업되고 픽셀에서 지워졌어요" + leftTxt)
            }
        }

        // 멈춤 알림 (아직 안 끝났을 때)
        if c.clearedAt == nil {
            let age = now.timeIntervalSince(c.lastMoveAt)
            if age > 6 * 3600, !c.notified.contains("sync"), let s = sync, s.percent < 100 || !s.connected {
                c.notified.append("sync")
                let why = s.connected ? "전송 \(Int(s.percent))%" : "픽셀 연결 끊김"
                log("픽셀로 6시간 넘게 동기화가 안 끝남 (\(why))")
                notify(.nSyncStall, "픽셀 동기화가 멈췄어요", "6시간이 지나도 픽셀로 전송이 안 끝났어요 (\(why)). 픽셀의 Syncthing과 Wi-Fi를 확인해 주세요.")
            }
            if age > 12 * 3600, !c.notified.contains("backup") {
                c.notified.append("backup")
                log("12시간이 지나도 백업·공간 확보가 안 끝남 (남은 \(c.remaining)개)")
                notify(.nBackupStall, "픽셀 백업이 안 끝났어요", "12시간이 지나도 \(c.remaining)개가 남아 있어요. 픽셀의 구글 포토 백업과 공간 확보 앱을 확인해 주세요.")
            }
        }
        current = c
        save()

        if c.clearedAt != nil { await organizeIfReady() }
    }

    private func organizeIfReady() async {
        guard let c = current, let cl = c.clearedAt, c.finishedAt == nil else { return }
        let org = PhotosOrganizer.shared
        let now = Date()
        guard org.mode == .pixel else {
            finish(note: "픽셀 백업 완료 · 구글포토 자동 정리는 '픽셀 백업 후'를 고르면 해요")
            return
        }
        guard !org.isRunning, !org.isPreparing else { return }
        if let t = c.nextTryAt {
            if now < t { return }
        } else {
            if now.timeIntervalSince(cl) < 60 { return }                       // 구글포토에 다 올라갈 시간
            if on(.phoneMark), c.phoneMarkAt == nil, now.timeIntervalSince(cl) < 1800 { return }
        }
        var c1 = c
        c1.nextTryAt = nil
        current = c1
        save()

        organizing = true
        let out = await org.runNow(reason: "픽셀 백업 완료", fromCycle: true)
        organizing = false

        guard var c2 = current, c2.finishedAt == nil else { return }
        let after = Date()
        switch out {
        case .done, .nothing:
            c2.lastError = nil
            let missP = max(0, c2.expPhotos - c2.orgPhotos), missV = max(0, c2.expVideos - c2.orgVideos)
            if on(.verify), missP + missV > 0, c2.verifies < 2 {
                c2.verifies += 1
                c2.nextTryAt = after.addingTimeInterval(600)
                current = c2
                save()
                log("개수가 모자라요 (사진 \(c2.orgPhotos)/\(c2.expPhotos), 타임랩스 \(c2.orgVideos)/\(c2.expVideos)) → 10분 뒤 다시 찾을게요")
            } else {
                current = c2
                if missP + missV > 0 {
                    log("구글포토에서 \(missP + missV)개를 못 찾았어요")
                    notify(.nMissing, "구글포토에서 못 찾은 파일", "사진 \(missP)장·타임랩스 \(missV)개를 구글포토에서 찾지 못했어요. 나중에 '지금 정리'를 눌러 보세요.")
                }
                finish(note: nil)
            }
        case .failed(let msg):
            c2.lastError = msg
            if on(.retry), c2.attempts < 3 {
                c2.attempts += 1
                c2.nextTryAt = after.addingTimeInterval(1800)
                current = c2
                save()
                log("정리 실패 → 30분 뒤 다시 (\(c2.attempts)/3): \(msg)")
                notify(.nError, "구글포토 정리 오류", msg + " · 30분 뒤 다시 해요 (\(c2.attempts)/3)")
            } else {
                current = c2
                notify(.nError, "구글포토 정리 오류", msg)
                finish(note: "구글포토 정리 실패: " + msg)
            }
        case .stopped:
            // 직접 중지함: 30분 뒤에 다시
            c2.nextTryAt = after.addingTimeInterval(1800)
            current = c2
            save()
        }
    }

    private func finish(note: String?) {
        guard var c = current else { return }
        let now = Date()
        c.finishedAt = now
        var parts: [String] = []
        if c.orgPhotos > 0 || c.orgVideos > 0 {
            var s = "사진 \(c.orgPhotos)장·타임랩스 \(c.orgVideos)개"
            if !c.albums.isEmpty { s += " → " + c.albums.joined(separator: ", ") + " 앨범, 보관 완료" }
            parts.append(s)
        }
        if let n = note { parts.append(n) }
        if let f = c.freed, f > 0 { parts.append(String(format: "픽셀 %.1fGB 확보", Double(f) / 1e9)) }
        if c.leftPhotos + c.leftVideos > 0 { parts.append("백업 안 된 \(c.leftPhotos + c.leftVideos)개 남음") }
        let text = parts.isEmpty ? "끝났어요" : parts.joined(separator: " · ")
        c.result = text
        last = c
        current = nil
        save()
        log("끝: " + text)
        notify(.nSummary, "TakeLife 하루 정리 끝", text)
    }

    // MARK: Syncthing, 업데이트 (주기 작업)

    private func maintenance() async {
        let now = Date()
        if (on(.syncthing) || on(.nSyncStall) || on(.macRestart)), current?.clearedAt == nil, current != nil,
           now.timeIntervalSince(lastSyncFetch) >= 60 {
            await refreshSync(force: false)
        }
        // 픽셀과 30분 넘게 연결이 안 되면 맥 Syncthing 재시작 (2시간에 한 번까지)
        if on(.macRestart), let ds = disconnectedSince, now.timeIntervalSince(ds) >= 1800,
           now.timeIntervalSince(lastMacRestart) >= 7200 {
            lastMacRestart = now
            disconnectedSince = nil
            switch await SyncthingAPI.shared.restart(folderPath: current?.dir ?? AppState.shared.moveDir) {
            case .success: log("픽셀과 30분 넘게 연결이 안 돼서 맥 Syncthing을 재시작했어요")
            case .failure(let e): log("맥 Syncthing 재시작 실패: " + e.localizedDescription)
            }
        }
        if !keepApplied, on(.keep7) { await applyKeep7() }
        if on(.autoUpdate), now.timeIntervalSince(lastUpdateCheck) >= 6 * 3600 {
            lastUpdateCheck = now
            await autoUpdate()
        }
    }

    func refreshSync(force: Bool) async {
        lastSyncFetch = Date()
        let dir = current?.dir ?? AppState.shared.moveDir
        let r = await SyncthingAPI.shared.info(forFolderPath: dir)
        switch r {
        case .success(let i):
            sync = i
            syncNote = ""
            if i.connected { disconnectedSince = nil } else if disconnectedSince == nil { disconnectedSince = Date() }
        case .failure(let e): sync = nil; syncNote = e.localizedDescription
        }
    }

    /// 설정 화면 버튼: 맥 Syncthing 재시작
    func restartMacSyncthing() async {
        macNote = "재시작 중…"
        switch await SyncthingAPI.shared.restart(folderPath: current?.dir ?? AppState.shared.moveDir) {
        case .success:
            macNote = "✓ 맥 Syncthing을 재시작했어요"
            log("맥 Syncthing 재시작 (직접)")
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            await refreshSync(force: true)
        case .failure(let e):
            macNote = "재시작 못 함: " + e.localizedDescription
        }
    }

    /// 설정 화면에 보이는 Syncthing 상태 한 줄
    var syncSummary: String {
        if let s = sync {
            let dev = s.device.isEmpty ? "픽셀" : s.device
            return "Syncthing 연결됨 · \(dev) " + (s.connected ? "연결됨" : "연결 끊김") + String(format: " · 이동 폴더 전송 %.0f%%", s.percent)
        }
        return syncNote.isEmpty ? "Syncthing 상태 확인 중…" : "Syncthing: " + syncNote
    }

    func applyKeep7() async {
        let dir = AppState.shared.moveDir
        let want = on(.keep7)
        let weSet = d.bool(forKey: "pl.keep7Set")
        if !want && !weSet { keepApplied = true; keepNote = ""; return }
        let r = await SyncthingAPI.shared.setTrashcan(folderPath: dir, days: want ? 7 : 0)
        switch r {
        case .success(let msg):
            keepApplied = true
            keepNote = msg
            d.set(want, forKey: "pl.keep7Set")
        case .failure(let e):
            keepNote = "설정 못 함: " + e.localizedDescription
        }
    }

    var isIdle: Bool {
        let org = PhotosOrganizer.shared
        let st = AppState.shared
        return !org.isRunning && !org.isPreparing && !TimelapseManager.shared.isMaking && !st.isMoving && !st.isRenaming && !organizing
    }

    private func autoUpdate() async {
        let up = Updater.shared
        await up.check(silent: true)
        guard up.updateAvailable, let v = up.latestVersion else { return }
        guard isIdle else { lastUpdateCheck = Date().addingTimeInterval(-6 * 3600 + 600); return } // 10분 뒤 다시
        AppState.shared.log("새 버전 v\(v) 자동 설치")
        notify(.nUpdate, "TakeLife 업데이트", "새 버전 v\(v)을 설치하고 다시 시작해요.")
        await up.install()
    }

    // MARK: 폰 완료 표시 (.tl-freeup.json)

    struct Mark { var time: Date; var freed: Int64 }

    nonisolated static func readMark(dir: String) -> Mark? {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(".tl-freeup.json")
        guard let data = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = (o["time"] as? NSNumber)?.doubleValue else { return nil }
        let freed = (o["freed"] as? NSNumber)?.int64Value ?? 0
        return Mark(time: Date(timeIntervalSince1970: t / 1000), freed: freed)
    }

    // MARK: 폰 상태 (.tl-phone.json), 큰 파일 경고

    nonisolated static func readPhone(dir: String) -> PhoneStatus? {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(".tl-phone.json")
        guard let data = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = (o["time"] as? NSNumber)?.doubleValue else { return nil }
        func i64(_ k: String) -> Int64 { (o[k] as? NSNumber)?.int64Value ?? 0 }
        return PhoneStatus(time: Date(timeIntervalSince1970: t / 1000), free: i64("free"), total: i64("total"),
                           media: Int(i64("media")), mediaBytes: i64("mediaBytes"), tmpBytes: i64("tmpBytes"),
                           lastResult: o["lastResult"] as? String ?? "", syncMsg: o["syncMsg"] as? String ?? "",
                           version: o["version"] as? String ?? "")
    }

    private func refreshPhone() async {
        let dir = current?.dir ?? AppState.shared.moveDir
        phone = Self.readPhone(dir: dir)
        guard on(.bigWarn), let ph = phone, Date().timeIntervalSince(ph.time) < 6 * 3600 else {
            if !bigFiles.isEmpty { bigFiles = [] }
            return
        }
        guard Date().timeIntervalSince(lastBigScan) >= 300 else { return }
        lastBigScan = Date()
        let free = ph.free
        var found: [BigFile]
        // 픽셀이 아직 못 받은 파일 목록 (Syncthing). 안 되면 이동 폴더 전체로 판단.
        switch await SyncthingAPI.shared.remoteNeed(folderPath: dir) {
        case .success(let need):
            found = need.filter { $0.size > free }
        case .failure:
            found = await Task.detached(priority: .utility) { () -> [BigFile] in
                let fm = FileManager.default
                guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
                var out: [BigFile] = []
                for n in names where !n.hasPrefix(".") {
                    guard let a = try? fm.attributesOfItem(atPath: dir + "/" + n),
                          (a[.type] as? FileAttributeType) == .typeRegular,
                          let s = (a[.size] as? NSNumber)?.int64Value, s > free else { continue }
                    out.append(BigFile(name: n, size: s))
                }
                return out
            }.value
        }
        found.sort { $0.size > $1.size }
        bigFiles = found
        let key = found.map { $0.name }.sorted().joined(separator: "|")
        if !found.isEmpty, key != d.string(forKey: "pl.bigNotified") {
            d.set(key, forKey: "pl.bigNotified")
            let list = Self.bigList(found)
            log("폰에 안 들어가는 큰 파일 \(found.count)개: " + list)
            Notifier.send("폰에 안 들어가는 큰 파일",
                          "\(found.count)개 · \(list) — 픽셀 남은 공간 " + String(format: "%.1fGB", Double(free) / 1e9) + "보다 커서 동기화가 멈춰요")
        }
    }

    private static func bigList(_ fs: [BigFile]) -> String {
        fs.prefix(3).map { $0.name + String(format: " (%.1fGB)", Double($0.size) / 1e9) }.joined(separator: ", ")
            + (fs.count > 3 ? " 외 \(fs.count - 3)개" : "")
    }

    private var phoneLines: [String] {
        guard on(.phoneInfo) else { return [] }
        guard let p = phone else { return ["픽셀 상태: 아직 없음 (폰 앱에서 '폰 상태 보내기'와 보낼 폴더를 켜 주세요)"] }
        let age = Date().timeIntervalSince(p.time)
        let ago = age < 120 ? "방금" : (age < 3600 ? "\(Int(age / 60))분 전" : String(format: "%.1f시간 전", age / 3600))
        var s = String(format: "픽셀: 남은 공간 %.1fGB / %.0fGB", Double(p.free) / 1e9, Double(p.total) / 1e9) + " · " + ago
        if p.media > 0 { s += String(format: " · 폰에 남은 사진·영상 %d개(%.1fGB)", p.media, Double(p.mediaBytes) / 1e9) }
        if p.tmpBytes > 0 { s += String(format: " · 받는 중 %.1fGB", Double(p.tmpBytes) / 1e9) }
        var out = [s]
        if age > 2 * 3600 { out.append("⚠️ 픽셀 소식이 \(Int(age / 3600))시간째 없어요 · 폰 Syncthing이 멈췄을 수 있어요") }
        if !p.lastResult.isEmpty { out.append("   폰 최근: " + p.lastResult) }
        return out
    }

    private var bigLines: [String] {
        guard on(.bigWarn), !bigFiles.isEmpty else { return [] }
        return ["⚠️ 폰에 안 들어가는 큰 파일 \(bigFiles.count)개: " + Self.bigList(bigFiles)]
    }

    // MARK: 화면용 문구

    var statusLines: [String] { cycleLines + phoneLines + bigLines }

    private var cycleLines: [String] {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        guard let c = current else {
            if let l = last, let t = l.finishedAt { return ["지난 사이클 (\(f.string(from: t))): " + (l.result ?? "")] }
            return ["아직 없음 · TakeLife가 사진을 이동 폴더로 옮기면 시작돼요"]
        }
        var out: [String] = []
        out.append("① 이동 ✓ 사진 \(c.photos)장·타임랩스 \(c.videos)개 (\(f.string(from: c.lastMoveAt)))")
        if c.clearedAt != nil {
            out.append("② 픽셀로 전송 ✓")
        } else if on(.syncthing) {
            if let s = sync {
                out.append("② 픽셀로 전송 " + (s.percent >= 100 ? "✓" : String(format: "%.0f%%", s.percent))
                           + (s.connected ? "" : " · 픽셀 연결 안 됨") + (s.device.isEmpty ? "" : " (\(s.device))"))
            } else {
                out.append("② 픽셀로 전송: " + (syncNote.isEmpty ? "확인 중…" : syncNote))
            }
        } else {
            out.append("② 픽셀로 전송")
        }
        if let cl = c.clearedAt {
            var s = "③ 백업·공간 확보 ✓ (\(f.string(from: cl)))"
            if c.phoneMarkAt != nil { s += " · 폰 완료 표시 ✓" }
            if let fr = c.freed, fr > 0 { s += String(format: " · %.1fGB", Double(fr) / 1e9) }
            if c.leftPhotos + c.leftVideos > 0 { s += " · 백업 안 된 \(c.leftPhotos + c.leftVideos)개" }
            out.append(s)
        } else {
            out.append("③ 백업·공간 확보: 남은 \(c.remaining) / \(c.names.count)개")
        }
        if c.clearedAt == nil {
            out.append("④ 구글포토 정리: 백업이 끝나면 시작")
        } else if organizing || PhotosOrganizer.shared.isRunning {
            out.append("④ 구글포토 정리 중…")
        } else if let t = c.nextTryAt {
            out.append("④ 구글포토 정리: \(f.string(from: t))에 다시" + (c.lastError.map { " (\($0))" } ?? ""))
        } else if on(.phoneMark), c.phoneMarkAt == nil {
            out.append("④ 구글포토 정리: 폰 완료 표시 기다리는 중 (최대 30분)")
        } else {
            out.append("④ 구글포토 정리: 곧 시작")
        }
        if c.orgPhotos + c.orgVideos > 0 {
            out.append("   정리됨: 사진 \(c.orgPhotos)/\(c.expPhotos)장, 타임랩스 \(c.orgVideos)/\(c.expVideos)개")
        }
        return out
    }
}

// MARK: - Syncthing (맥에서 실행 중인 Syncthing의 로컬 API)

final class SyncthingAPI: NSObject, URLSessionDelegate, @unchecked Sendable {
    static let shared = SyncthingAPI()

    struct Info { var percent: Double; var connected: Bool; var device: String }

    private struct Conf {
        var base: URL
        var key: String
        var folderID: String
        var devices: [String]
        var names: [String: String]
    }

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 6
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    // 자체 서명 인증서(https)도 이 맥 안의 주소면 허용
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let ps = challenge.protectionSpace
        if ps.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           ["127.0.0.1", "localhost", "::1"].contains(ps.host), let t = ps.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: t))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    private static func configFile() -> URL? {
        let home = NSHomeDirectory()
        let candidates = [
            home + "/Library/Application Support/Syncthing/config.xml",
            home + "/.local/state/syncthing/config.xml",
            home + "/.config/syncthing/config.xml",
        ]
        return candidates.map { URL(fileURLWithPath: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func norm(_ p: String) -> String {
        let e = (p as NSString).expandingTildeInPath
        return URL(fileURLWithPath: e).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func loadConf(folderPath: String) throws -> Conf {
        guard let file = Self.configFile() else { throw SimpleError("Syncthing 설정을 못 찾았어요") }
        let doc = try XMLDocument(contentsOf: file, options: [])
        func text(_ xp: String) -> String? { (try? doc.nodes(forXPath: xp))?.first?.stringValue }
        guard let key = text("/configuration/gui/apikey"), !key.isEmpty else { throw SimpleError("Syncthing API 키가 없어요") }
        var addr = text("/configuration/gui/address") ?? "127.0.0.1:8384"
        if addr.hasPrefix("0.0.0.0") { addr = "127.0.0.1" + addr.dropFirst("0.0.0.0".count) }
        if addr.hasPrefix(":") { addr = "127.0.0.1" + addr }
        let tls = (try? doc.nodes(forXPath: "/configuration/gui/@tls"))?.first?.stringValue == "true"
        guard !addr.hasPrefix("unix"), let base = URL(string: (tls ? "https://" : "http://") + addr) else {
            throw SimpleError("Syncthing 주소를 읽지 못했어요")
        }
        let want = Self.norm(folderPath)
        var folderID: String?
        var devices: [String] = []
        for case let el as XMLElement in (try? doc.nodes(forXPath: "/configuration/folder")) ?? [] {
            guard let p = el.attribute(forName: "path")?.stringValue, Self.norm(p) == want else { continue }
            folderID = el.attribute(forName: "id")?.stringValue
            for case let dv as XMLElement in el.elements(forName: "device") {
                if let id = dv.attribute(forName: "id")?.stringValue { devices.append(id) }
            }
            break
        }
        guard let fid = folderID else { throw SimpleError("이동 폴더가 Syncthing 공유 폴더가 아니에요") }
        var names: [String: String] = [:]
        for case let el as XMLElement in (try? doc.nodes(forXPath: "/configuration/device")) ?? [] {
            if let id = el.attribute(forName: "id")?.stringValue { names[id] = el.attribute(forName: "name")?.stringValue ?? "" }
        }
        return Conf(base: base, key: key, folderID: fid, devices: devices, names: names)
    }

    private func call(_ c: Conf, _ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        let root = c.base.absoluteString.hasSuffix("/") ? String(c.base.absoluteString.dropLast()) : c.base.absoluteString
        guard var comp = URLComponents(string: root + path) else { throw SimpleError("Syncthing 주소 오류") }
        if !query.isEmpty { comp.queryItems = query }
        guard let url = comp.url else { throw SimpleError("Syncthing 주소 오류") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(c.key, forHTTPHeaderField: "X-API-Key")
        if let b = body { req.httpBody = b; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw SimpleError("Syncthing 응답 오류 (\(code))") }
        return data
    }

    private func json(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

    /// 이동 폴더를 픽셀로 얼마나 보냈는지
    func info(forFolderPath path: String) async -> Result<Info, Error> {
        do {
            let c = try loadConf(folderPath: path)
            let status = json(try await call(c, "GET", "/rest/system/status"))
            let me = status["myID"] as? String ?? ""
            let others = c.devices.filter { $0 != me }
            guard !others.isEmpty else { throw SimpleError("공유된 기기가 없어요") }
            let conns = json(try await call(c, "GET", "/rest/system/connections"))["connections"] as? [String: Any] ?? [:]
            var best: Info?
            for dev in others {
                let comp = json(try await call(c, "GET", "/rest/db/completion",
                                                query: [URLQueryItem(name: "folder", value: c.folderID), URLQueryItem(name: "device", value: dev)]))
                let pct = (comp["completion"] as? NSNumber)?.doubleValue ?? 0
                let connected = ((conns[dev] as? [String: Any])?["connected"] as? Bool) ?? false
                let i = Info(percent: pct, connected: connected, device: c.names[dev] ?? "")
                // 여러 기기면 가장 덜 받은 기기 기준
                if best == nil || pct < best!.percent { best = i }
            }
            return .success(best!)
        } catch {
            return .failure(error)
        }
    }

    /// 픽셀이 아직 못 받은 파일 (이름·크기)
    func remoteNeed(folderPath: String) async -> Result<[BigFile], Error> {
        do {
            let c = try loadConf(folderPath: folderPath)
            let me = json(try await call(c, "GET", "/rest/system/status"))["myID"] as? String ?? ""
            guard let dev = c.devices.first(where: { $0 != me }) else { throw SimpleError("공유된 기기가 없어요") }
            let o = json(try await call(c, "GET", "/rest/db/remoteneed",
                                        query: [URLQueryItem(name: "folder", value: c.folderID),
                                                URLQueryItem(name: "device", value: dev),
                                                URLQueryItem(name: "page", value: "1"),
                                                URLQueryItem(name: "perpage", value: "5000")]))
            let files = o["files"] as? [[String: Any]] ?? []
            let out: [BigFile] = files.compactMap { f in
                guard let n = f["name"] as? String else { return nil }
                return BigFile(name: n, size: (f["size"] as? NSNumber)?.int64Value ?? 0)
            }
            return .success(out)
        } catch {
            return .failure(error)
        }
    }

    /// 맥 Syncthing 재시작
    func restart(folderPath: String) async -> Result<Void, Error> {
        do {
            let c = try loadConf(folderPath: folderPath)
            _ = try await call(c, "POST", "/rest/system/restart")
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// 이동 폴더에 휴지통 보관(cleanoutDays) 설정. days == 0 이면 끔.
    func setTrashcan(folderPath: String, days: Int) async -> Result<String, Error> {
        do {
            let c = try loadConf(folderPath: folderPath)
            let path = "/rest/config/folders/" + c.folderID
            var folder = json(try await call(c, "GET", path))
            guard !folder.isEmpty else { throw SimpleError("폴더 설정을 읽지 못했어요") }
            var v = folder["versioning"] as? [String: Any] ?? [:]
            let type = v["type"] as? String ?? ""
            let params = v["params"] as? [String: Any] ?? [:]
            if days > 0 {
                if type == "trashcan", (params["cleanoutDays"] as? String) == String(days) { return .success("✓ 7일 보관 중") }
                v["type"] = "trashcan"
                v["params"] = ["cleanoutDays": String(days)]
                if v["cleanupIntervalS"] == nil { v["cleanupIntervalS"] = 3600 }
            } else {
                guard type == "trashcan" else { return .success("") }
                v["type"] = ""
                v["params"] = [String: Any]()
            }
            folder["versioning"] = v
            let body = try JSONSerialization.data(withJSONObject: folder)
            _ = try await call(c, "PUT", path, body: body)
            return .success(days > 0 ? "✓ 7일 보관 켜짐" : "보관 끔")
        } catch {
            return .failure(error)
        }
    }
}

// MARK: - 화면

/// 메인 창 구글포토 정리 칸에 들어가는 사이클 진행 표시
struct PipelineStatusView: View {
    @ObservedObject var p = Pipeline.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("하루 사이클").font(.caption.bold())
            ForEach(Array(p.statusLines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 설정 창 "자동화" 탭
struct AutomationSettings: View {
    @ObservedObject var p = Pipeline.shared

    var body: some View {
        Form {
            Section("구글포토 자동 정리 조건 ('픽셀 백업 후' 모드)") { rows(PipeOpt.conditions) }
            Section("확인·재시도") { rows(PipeOpt.checks) }
            Section("Syncthing") {
                rows(PipeOpt.syncthingOpts)
                Text(p.syncSummary).font(.caption).foregroundStyle(.secondary)
                if !p.keepNote.isEmpty { Text("7일 보관: " + p.keepNote).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Button("연결 확인") { Task { await p.refreshSync(force: true) } }
                    Button("맥 Syncthing 지금 재시작") { Task { await p.restartMacSyncthing() } }
                }
                if !p.macNote.isEmpty { Text(p.macNote).font(.caption).foregroundStyle(.secondary) }
            }
            Section("픽셀 상태") { rows(PipeOpt.phoneOpts) }
            Section("업데이트") { rows([.autoUpdate]) }
            Section("알림") { rows(PipeOpt.notifications) }
        }
        .formStyle(.grouped)
        .task { await p.refreshSync(force: true) }
    }

    @ViewBuilder
    private func rows(_ list: [PipeOpt]) -> some View {
        ForEach(list) { o in
            VStack(alignment: .leading, spacing: 2) {
                Toggle(o.label, isOn: p.binding(o))
                if let h = o.help { Text(h).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
