import Foundation

enum FileOps {

    /// 앱이 만든 촬영 파일인지 (원본 백업 기능: [0-9]*.jpg, [0-9]*.mp4)
    static func isCaptureFile(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first,
              CharacterSet.decimalDigits.contains(first) else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "mp4"].contains(ext)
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
        var firstError: String?
    }

    static func moveImages(from src: String, to dst: String) -> Result<MoveResult, Error> {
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
            let target = uniqueDestination(dir: dstURL, name: file.lastPathComponent)
            do {
                try fm.moveItem(at: file, to: target)
                r.moved += 1
            } catch {
                r.failed += 1
                if r.firstError == nil { r.firstError = error.localizedDescription }
            }
        }
        return .success(r)
    }
}
