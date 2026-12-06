import SwiftUI
import AppKit
import AVFoundation
import CoreGraphics
import ImageIO

// MARK: - 영상 만들기 엔진

enum TimelapseEngine {

    private static let nameRegex = try! NSRegularExpression(
        pattern: "^(?:.*_)?(\\d{8})_\\d{6}(_\\d+)?\\.jpe?g$", options: [.caseInsensitive])

    /// "20261205_103000.jpg" → "20261205"
    static func dayOf(_ name: String) -> String? {
        let range = NSRange(name.startIndex..., in: name)
        guard let m = nameRegex.firstMatch(in: name, range: range),
              let r = Range(m.range(at: 1), in: name) else { return nil }
        return String(name[r])
    }

    /// 날짜별 사진 수
    static func scan(_ dir: String) -> [String: Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        var result: [String: Int] = [:]
        for n in names {
            if let d = dayOf(n) { result[d, default: 0] += 1 }
        }
        return result
    }

    /// 해당 날짜(nil이면 전체)의 사진, 촬영 순서대로
    static func frames(in dir: String, day: String?) -> [URL] {
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names
            .filter { n in
                guard let d = dayOf(n) else { return false }
                return day == nil || d == day
            }
            .sorted()
            .map { base.appendingPathComponent($0) }
    }

    static func imageSize(_ url: URL) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    /// 사진들을 HEVC mp4로 묶는다
    static func make(frames: [URL], output: URL, fps: Double, maxWidth: Int,
                     progress: @escaping @Sendable (Int, Int) -> Void) async throws {
        guard let first = frames.first, let size0 = imageSize(first) else {
            throw SimpleError("사진을 읽을 수 없습니다")
        }
        var W = size0.0, H = size0.1
        if maxWidth > 0, W > maxWidth {
            H = Int(Double(H) * Double(maxWidth) / Double(W))
            W = maxWidth
        }
        W -= W % 2
        H -= H % 2

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("takelife-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: W,
            AVVideoHeightKey: H
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: W,
            kCVPixelBufferHeightKey as String: H
        ])
        guard writer.canAdd(input) else { throw SimpleError("영상 설정 실패") }
        writer.add(input)
        guard writer.startWriting() else {
            throw SimpleError("영상 쓰기 시작 실패: \(writer.error?.localizedDescription ?? "")")
        }
        writer.startSession(atSourceTime: .zero)

        do {
            var written: Int64 = 0
            for (i, url) in frames.enumerated() {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                guard let pool = adaptor.pixelBufferPool else { throw SimpleError("버퍼 생성 실패") }
                var pbOut: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
                guard let pb = pbOut else { throw SimpleError("버퍼 생성 실패") }

                let ok = autoreleasepool { draw(url, into: pb, width: W, height: H) }
                if ok {
                    let time = CMTime(seconds: Double(written) / fps, preferredTimescale: 600_000)
                    guard adaptor.append(pb, withPresentationTime: time) else {
                        throw SimpleError("프레임 추가 실패: \(writer.error?.localizedDescription ?? "")")
                    }
                    written += 1
                }
                if i % 5 == 0 || i == frames.count - 1 { progress(i + 1, frames.count) }
            }
            guard written > 0 else { throw SimpleError("읽을 수 있는 사진이 없습니다") }
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw SimpleError("영상 저장 실패: \(writer.error?.localizedDescription ?? "")")
            }
            try fm.moveItem(at: tmp, to: output)
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// 사진 한 장을 검은 바탕에 비율 유지해서 그린다
    private static func draw(_ url: URL, into pb: CVPixelBuffer, width W: Int, height H: Int) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        let opts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(W, H),
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return false }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pb), width: W, height: H, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return false }

        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let scale = min(Double(W) / Double(img.width), Double(H) / Double(img.height))
        let w = Double(img.width) * scale, h = Double(img.height) * scale
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: (Double(W) - w) / 2, y: (Double(H) - h) / 2, width: w, height: h))
        return true
    }
}

// MARK: - 상태 관리

struct DayInfo: Identifiable, Hashable {
    let day: String   // 20261205
    let count: Int
    var id: String { day }
    var label: String {
        let y = day.prefix(4), m = day.dropFirst(4).prefix(2), d = day.suffix(2)
        return "\(y)-\(m)-\(d) (\(count)장)"
    }
}

@MainActor
final class TimelapseManager: ObservableObject {
    static let shared = TimelapseManager()

    enum Source: String, CaseIterable, Identifiable {
        case output, move, custom
        var id: String { rawValue }
        var label: String {
            switch self {
            case .output: return "저장 폴더"
            case .move: return "이동 폴더"
            case .custom: return "다른 폴더"
            }
        }
    }

    private let d = UserDefaults.standard

    @Published var source: Source { didSet { d.set(source.rawValue, forKey: "tl.source"); Task { await refreshDays() } } }
    @Published var customDir: String { didSet { d.set(customDir, forKey: "tl.customDir"); Task { await refreshDays() } } }
    @Published var fps: Double { didSet { if fps < 0.1 { fps = 0.1 }; if fps > 1000 { fps = 1000 }; d.set(fps, forKey: "tl.fps") } }
    /// 영상 파일 이름 (예: TL_Time-lapse → TL_Time-lapse_20261205_134500.mp4)
    @Published var videoName: String {
        didSet {
            let clean = videoName.filter { !"/:\\".contains($0) }
            if clean != videoName { videoName = clean }
            d.set(videoName, forKey: "tl.videoName")
        }
    }
    @Published var maxWidth: Int { didSet { d.set(maxWidth, forKey: "tl.maxWidth") } }
    @Published var autoDaily: Bool { didSet { d.set(autoDaily, forKey: "tl.autoDaily") } }
    /// 자정에 어제 영상을 만든 뒤 지난 사진·영상을 이동 폴더로 옮기기
    @Published var moveAfterDaily: Bool { didSet { d.set(moveAfterDaily, forKey: "tl.moveAfterDaily") } }
    /// true: 어제 것은 남기고 그 전 것만 / false: 오늘 것만 남기고 전부
    @Published var keepYesterday: Bool { didSet { d.set(keepYesterday, forKey: "tl.keepYesterday") } }

    @Published var days: [DayInfo] = []
    @Published var selectedDay = ""          // "" = 전체
    @Published var isMaking = false
    @Published var progress: Double = 0
    @Published var status = ""
    @Published var lastVideo: URL?

    private var task: Task<Void, Never>?
    private var autoLoop: Task<Void, Never>?

    init() {
        d.register(defaults: ["tl.source": Source.output.rawValue, "tl.fps": 24, "tl.maxWidth": 1920, "tl.autoDaily": true, "tl.moveAfterDaily": true])
        source = Source(rawValue: d.string(forKey: "tl.source") ?? "") ?? .output
        customDir = d.string(forKey: "tl.customDir") ?? NSHomeDirectory() + "/Pictures"
        fps = max(0.1, d.double(forKey: "tl.fps"))
        videoName = d.string(forKey: "tl.videoName") ?? "TL_Time-lapse"
        maxWidth = d.integer(forKey: "tl.maxWidth")
        autoDaily = d.bool(forKey: "tl.autoDaily")
        moveAfterDaily = d.bool(forKey: "tl.moveAfterDaily")
        keepYesterday = d.object(forKey: "tl.keepYesterday") as? Bool ?? false
    }

    var sourceDir: String {
        switch source {
        case .output: return AppState.shared.outputDir
        case .move: return AppState.shared.moveDir
        case .custom: return customDir
        }
    }

    var selectedCount: Int {
        selectedDay.isEmpty ? days.reduce(0) { $0 + $1.count } : (days.first { $0.day == selectedDay }?.count ?? 0)
    }

    var durationText: String {
        let secs = Double(selectedCount) / max(fps, 0.1)
        return secs >= 60 ? String(format: "%d분 %d초", Int(secs) / 60, Int(secs) % 60) : String(format: "%.1f초", secs)
    }

    func refreshDays() async {
        let dir = sourceDir
        let map = await Task.detached(priority: .utility) { TimelapseEngine.scan(dir) }.value
        days = map.map { DayInfo(day: $0.key, count: $0.value) }.sorted { $0.day > $1.day }
        if !selectedDay.isEmpty, !days.contains(where: { $0.day == selectedDay }) { selectedDay = "" }
    }

    func make() {
        guard !isMaking else { return }
        let day = selectedDay.isEmpty ? nil : selectedDay
        task = Task { _ = await self.run(day: day, dir: self.sourceDir, auto: false) }
    }

    func cancel() {
        task?.cancel()
    }

    private func run(day: String?, dir: String, auto: Bool) async -> Bool {
        isMaking = true
        progress = 0
        defer { isMaking = false }

        let frames = await Task.detached(priority: .utility) { TimelapseEngine.frames(in: dir, day: day) }.value
        guard !frames.isEmpty else {
            status = "사진이 없습니다."
            return false
        }
        // 이름의 날짜·시각 = 영상을 만든 시각 (예: TL_Time-lapse_20261206_155050.mp4)
        let sf = DateFormatter()
        sf.locale = Locale(identifier: "en_US_POSIX")
        sf.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = sf.string(from: Date())
        let base = videoName.trimmingCharacters(in: .whitespaces)
        let name = base.isEmpty ? "\(stamp).mp4" : "\(base)_\(stamp).mp4"
        let output = FileOps.uniqueDestination(dir: URL(fileURLWithPath: dir, isDirectory: true), name: name)

        status = "만드는 중… (\(frames.count)장)"
        AppState.shared.log("\(auto ? "자동 " : "")타임랩스 만들기 시작: \(frames.count)장")
        let fps = self.fps, maxWidth = self.maxWidth
        let start = Date()
        var succeeded = false
        do {
            let work = Task.detached(priority: .userInitiated) {
                try await TimelapseEngine.make(frames: frames, output: output, fps: fps, maxWidth: maxWidth) { done, total in
                    Task { @MainActor in TimelapseManager.shared.progress = Double(done) / Double(total) }
                }
            }
            try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            progress = 1
            lastVideo = output
            let took = Int(Date().timeIntervalSince(start))
            status = "완료: \(output.lastPathComponent) (\(took)초 걸림)"
            AppState.shared.log("타임랩스 저장: \(output.lastPathComponent)")
            succeeded = true
        } catch is CancellationError {
            status = "취소했습니다."
        } catch {
            status = "실패: \(error.localizedDescription)"
            AppState.shared.log("타임랩스 실패: \(error.localizedDescription)")
        }
        await refreshDays()
        return succeeded
    }

    /// 매일 자동으로 전날 영상 만들기 (10분마다 확인)
    func startAutoLoop() {
        guard autoLoop == nil else { return }
        autoLoop = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.autoDaily, !self.isMaking {
                    let f = DateFormatter()
                    f.locale = Locale(identifier: "en_US_POSIX")
                    f.dateFormat = "yyyyMMdd"
                    let today = f.string(from: Date())
                    let yesterday = f.string(from: Date().addingTimeInterval(-86400))
                    if self.d.string(forKey: "tl.lastAutoDay") != yesterday {
                        self.d.set(yesterday, forKey: "tl.lastAutoDay")
                        let dir = AppState.shared.outputDir
                        let has = !(await Task.detached { TimelapseEngine.frames(in: dir, day: yesterday) }.value).isEmpty
                        var ok = true
                        if has { ok = await self.run(day: yesterday, dir: dir, auto: true) }
                        if ok && self.moveAfterDaily {
                            await AppState.shared.moveNow(auto: true, before: self.keepYesterday ? yesterday : today)
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }
}

// MARK: - 화면

struct TimelapseView: View {
    @ObservedObject var tl = TimelapseManager.shared

    var body: some View {
        Form {
            Section("사진 위치") {
                Picker("폴더", selection: $tl.source) {
                    ForEach(TimelapseManager.Source.allCases) { s in Text(s.label).tag(s) }
                }
                .pickerStyle(.segmented)
                HStack {
                    Text(tl.sourceDir)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if tl.source == .custom {
                        Button("선택…") {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true
                            p.canChooseFiles = false
                            if p.runModal() == .OK, let u = p.url { tl.customDir = u.path }
                        }
                    }
                    Button {
                        Task { await tl.refreshDays() }
                    } label: { Image(systemName: "arrow.clockwise") }
                }
            }

            Section("날짜") {
                if tl.days.isEmpty {
                    Text("이 폴더에 촬영 사진이 없습니다.").foregroundStyle(.secondary)
                } else {
                    Picker("날짜", selection: $tl.selectedDay) {
                        Text("전체 (\(tl.days.reduce(0) { $0 + $1.count })장)").tag("")
                        ForEach(tl.days) { d in Text(d.label).tag(d.day) }
                    }
                }
            }

            Section("영상 설정") {
                HStack(spacing: 6) {
                    Text("파일 이름")
                    Spacer()
                    TextField("TL_Time-lapse", text: $tl.videoName)
                        .labelsHidden()
                        .frame(width: 170)
                    Text("_20261205_134500.mp4")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text("속도")
                    Spacer()
                    Text("초당")
                    TextField("", value: $tl.fps, format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 60)
                    Stepper("", value: $tl.fps, in: 0.1...1000, step: 1)
                        .labelsHidden()
                    Text("장")
                }
                Picker("크기", selection: $tl.maxWidth) {
                    Text("가로 1280").tag(1280)
                    Text("가로 1920 (추천)").tag(1920)
                    Text("가로 2560").tag(2560)
                    Text("원본").tag(0)
                }
                Text("\(tl.selectedCount)장 → 약 \(tl.durationText) 영상 (HEVC mp4, 사진과 같은 폴더에 저장)")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("매일 0시에 어제 영상 자동으로 만들기 (저장 폴더 기준)", isOn: $tl.autoDaily)
                Toggle("만든 뒤 지난 사진·영상을 이동 폴더로 옮기기", isOn: $tl.moveAfterDaily)
                    .disabled(!tl.autoDaily)
                if tl.autoDaily && tl.moveAfterDaily {
                    Picker("옮길 범위", selection: $tl.keepYesterday) {
                        Text("어제 것은 남기고 그 전 것만").tag(true)
                        Text("어제 것까지 전부 (오늘 것만 남김)").tag(false)
                    }
                    Text(tl.keepYesterday
                         ? "예: 12/06 0시 → 12/05 영상 만들고, 12/04까지의 사진·영상 이동"
                         : "예: 12/06 0시 → 12/05 영상 만들고, 12/05까지의 사진·영상 이동")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                HStack {
                    if tl.isMaking {
                        ProgressView(value: tl.progress)
                        Text("\(Int(tl.progress * 100))%").monospacedDigit()
                        Button("취소") { tl.cancel() }
                    } else {
                        Button {
                            tl.make()
                        } label: {
                            Label("타임랩스 만들기", systemImage: "film.stack")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(tl.selectedCount == 0)
                        Spacer()
                    }
                }
                if !tl.status.isEmpty {
                    Text(tl.status).font(.caption).foregroundStyle(.secondary)
                }
                if let v = tl.lastVideo, !tl.isMaking {
                    HStack {
                        Button("재생") { NSWorkspace.shared.open(v) }
                        Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([v]) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 460, minHeight: 440)
        .task { await tl.refreshDays() }
    }
}

/// 메인 창: 기존 화면 + 툴바에 타임랩스 버튼
struct MainWindow: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView()
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        openWindow(id: "timelapse")
                    } label: {
                        Label("타임랩스", systemImage: "film.stack")
                    }
                    .help("촬영 사진으로 타임랩스 영상 만들기")
                }
            }
    }
}
