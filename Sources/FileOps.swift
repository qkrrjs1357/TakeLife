import Foundation

enum FileOps {

    /// 앱이 만든 촬영 파일인지 (원본 백업 기능: [0-9]*.jpg, [0-9]*.mp4)
    static let prefixKey = "filePrefix"

    /// 사용자가 정한 문구 + "_" (비워 두면 접두어 없음)
    static var prefix: String {
        let w = (UserDefaults.standard.string(forKey: prefixKey) ?? "takelife").trimmingCharacters(in: .whitespaces)
        return w.isEmpty ? "" : w + "_"
    }

    private static let coreRegex = try! NSRegularExpression(
        pattern: "^(.*?)(\\d{8}_\\d{6}(?:_\\d+)?\\.jpe?g|\\d{8}(?:-\\d{8})?_timelapse(?:_\\d+)?\\.mp4)$",
        options: [.caseInsensitive])

    /// "tl_20261205_134500.jpg" → ("tl_", "20261205_134500.jpg")
    static func splitCapture(_ name: String) -> (prefix: String, core: String)? {
        let r = NSRange(name.startIndex..., in: name)
        guard let m = coreRegex.firstMatch(in: name, range: r),
              let p = Range(m.range(at: 1), in: name),
              let c = Range(m.range(at: 2), in: name) else { return nil }
        return (String(name[p]), String(name[c]))
    }

    /// 이미 찍힌 파일들의 앞 문구를 새 문구로 바꾼다
    static func renamePrefix(in dir: String, to newPrefix: String) -> (renamed: Int, failed: Int) {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        let names = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        var ok = 0, bad = 0
        for name in names {
            guard let parts = splitCapture(name), parts.prefix != newPrefix else { continue }
            let target = uniqueDestination(dir: base, name: newPrefix + parts.core)
            do {
                try fm.moveItem(at: base.appendingPathComponent(name), to: target)
                ok += 1
            } catch {
                bad += 1
            }
        }
        return (ok, bad)
    }

    /// 타임랩스 영상인지 (TL_Time-lapse_….mp4, 예전 이름 …_timelapse.mp4 / TL_Time-lapse_20261205.mp4 포함)
    static func isTimelapseVideo(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard ["mp4", "mov", "m4v"].contains(ext) else { return false }
        let lower = name.lowercased()
        if lower.contains("time-lapse") || lower.contains("timelapse") { return true }
        let base = (UserDefaults.standard.string(forKey: "tl.videoName") ?? "TL_Time-lapse").trimmingCharacters(in: .whitespaces)
        return !base.isEmpty && name.hasPrefix(base + "_")
    }

    static func isCaptureFile(_ name: String) -> Bool {
        if splitCapture(name) != nil { return true }
        if isTimelapseVideo(name) { return true }
        // 타임랩스 영상 (예: TL_Time-lapse_20261205_134500.mp4)
        if name.range(of: "\\d{8}_\\d{6}(_\\d+)?\\.mp4$", options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard let first = name.unicodeScalars.first,
              CharacterSet.decimalDigits.contains(first) else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "mp4"].contains(ext)
    }

    /// 예전 이름(20261205_134500.jpg)을 takelife_20261205_134500.jpg 로 바꾼다
    static func addPrefixToOldFiles(in dir: String) -> Int {
        let re = try! NSRegularExpression(pattern: "^\\d{8}[_-].*\\.(jpe?g|mp4)$", options: [.caseInsensitive])
        let fm = FileManager.default
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        let names = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        var count = 0
        for name in names {
            let range = NSRange(name.startIndex..., in: name)
            guard re.firstMatch(in: name, range: range) != nil else { continue }
            let target = uniqueDestination(dir: base, name: prefix + name)
            if (try? fm.moveItem(at: base.appendingPathComponent(name), to: target)) != nil { count += 1 }
        }
        return count
    }

    static func folderSize(_ path: String) -> Int64 {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in e {
            guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    static func captureFiles(in path: String) -> [URL] {
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return names.filter(isCaptureFile).map { dir.appendingPathComponent($0) }.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    static func uniqueDestination(dir: URL, name: String) -> URL {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(name)
        if !fm.fileExists(atPath: url.path) { return url }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var i = 1
        repeat {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base)_\(i)" : "\(base)_\(i).\(ext)")
            i += 1
        } while fm.fileExists(atPath: url.path)
        return url
    }

    struct MoveResult {
        var moved = 0
        var failed = 0
        var names: [String] = []
        var firstError: String?
    }

    /// 파일 이름 속 촬영 날짜 (yyyyMMdd)
    static func dateOf(_ name: String) -> String? {
        guard let r = name.range(of: "\\d{8}_\\d{6}(_\\d+)?\\.(jpe?g|png|mp4)$",
                                 options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(name[r].prefix(8))
    }

    /// before 가 있으면 그 날짜보다 이전 파일만 옮긴다
    static func moveImages(from src: String, to dst: String, before: String? = nil) -> Result<MoveResult, Error> {
        let fm = FileManager.default
        let s = URL(fileURLWithPath: src).standardizedFileURL.path
        let d = URL(fileURLWithPath: dst).standardizedFileURL.path
        if s == d { return .failure(SimpleError("저장 폴더와 이동 폴더가 같습니다")) }
        do {
            try fm.createDirectory(atPath: dst, withIntermediateDirectories: true)
        } catch {
            return .failure(SimpleError("이동 폴더 생성 실패: \(error.localizedDescription)"))
        }
        let dstURL = URL(fileURLWithPath: dst, isDirectory: true)
        var r = MoveResult()
        for file in captureFiles(in: src) {
            // 날짜 기준은 사진에만: 다 만들어진 타임랩스 영상은 날짜와 상관없이 옮긴다
            if let b = before, !isTimelapseVideo(file.lastPathComponent) {
                guard let d = dateOf(file.lastPathComponent), d < b else { continue }
            }
            let target = uniqueDestination(dir: dstURL, name: file.lastPathComponent)
            do {
                try fm.moveItem(at: file, to: target)
                r.moved += 1
                r.names.append(target.lastPathComponent)
            } catch {
                r.failed += 1
                if r.firstError == nil { r.firstError = error.localizedDescription }
            }
        }
        return .success(r)
    }
}
