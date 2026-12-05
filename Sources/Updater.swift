import Foundation
import AppKit

/// GitHub Releases에서 새 버전을 확인하고 앱을 스스로 교체한다
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    static let repo = "qkrrjs1357/TakeLife"

    @Published var latestVersion: String?
    @Published var status = ""
    @Published var busy = false
    private var assetURL: URL?

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    var updateAvailable: Bool {
        guard let l = latestVersion else { return false }
        return Self.isNewer(l, than: currentVersion)
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private struct Release: Decodable {
        let tag_name: String
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
    }

    func check(silent: Bool) async {
        busy = true
        defer { busy = false }
        if !silent { status = "확인 중…" }
        do {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw SimpleError("서버 응답 오류") }
            let rel = try JSONDecoder().decode(Release.self, from: data)
            let v = rel.tag_name.hasPrefix("v") ? String(rel.tag_name.dropFirst()) : rel.tag_name
            latestVersion = v
            assetURL = rel.assets.first(where: { $0.name.hasSuffix(".zip") })?.browser_download_url
            if updateAvailable {
                status = "새 버전 v\(v)이(가) 있습니다."
                if silent { AppState.shared.log("새 버전 v\(v) 업데이트 가능 (창 아래 '업데이트')") }
            } else if !silent {
                status = "최신 버전입니다 (v\(currentVersion))."
            }
        } catch {
            if !silent { status = "확인 실패: \(error.localizedDescription)" }
        }
    }

    func install() async {
        guard let url = assetURL else { status = "다운로드 주소를 찾지 못했습니다."; return }
        busy = true
        status = "다운로드 중…"
        do {
            let (file, _) = try await URLSession.shared.download(from: url)
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent("takelife-update-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = work.appendingPathComponent("TakeLife.zip")
            try fm.moveItem(at: file, to: zip)

            status = "설치 준비 중…"
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", zip.path, work.path]
            try unzip.run()
            unzip.waitUntilExit()
            let newApp = work.appendingPathComponent("TakeLife.app")
            guard unzip.terminationStatus == 0, fm.fileExists(atPath: newApp.path) else {
                throw SimpleError("압축 해제 실패")
            }

            let appPath = Bundle.main.bundlePath
            let parent = (appPath as NSString).deletingLastPathComponent
            guard fm.isWritableFile(atPath: parent) else {
                throw SimpleError("\(parent) 폴더에 쓸 권한이 없습니다")
            }

            // 앱이 종료되면 교체 후 다시 실행
            let script = """
            while kill -0 "$1" 2>/dev/null; do sleep 0.3; done
            rm -rf "$2" && mv "$3" "$2"
            xattr -dr com.apple.quarantine "$2" 2>/dev/null
            open "$2"
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script, "sh", "\(ProcessInfo.processInfo.processIdentifier)", appPath, newApp.path]
            try p.run()
            status = "재시작 중…"
            NSApp.terminate(nil)
        } catch {
            status = "업데이트 실패: \(error.localizedDescription)"
            busy = false
        }
    }
}
