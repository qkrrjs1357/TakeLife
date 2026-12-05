import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 한 번의 촬영에 필요한 설정 (백그라운드 스레드로 넘기기 위한 값 복사본)
struct ShotConfig: Sendable {
    let outputDir: String
    let includeWebcam: Bool
    let mirror: Bool
    let cameraID: String
    let skipWhenLocked: Bool
}

enum ShotOutcome: Sendable {
    case saved(URL)
    case screenOff
    case locked
    case allBlack
    case failed(String, longRetry: Bool)
}

struct SimpleError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// 원본 스크립트의 촬영 로직을 그대로 옮긴 부분
enum Capturer {

    // MARK: - 한 장 촬영

    static func takeShot(_ cfg: ShotConfig) async -> ShotOutcome {
        // 화면이 꺼져 있거나 슬립 상태면 생략
        if screenIsOff() { return .screenOff }
        if cfg.skipWhenLocked && screenIsLocked() { return .locked }

        let fm = FileManager.default
        let outDir = URL(fileURLWithPath: cfg.outputDir, isDirectory: true)
        do {
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            return .failed("저장 폴더 생성 실패: \(error.localizedDescription)", longRetry: false)
        }

        let stamp = timestamp()
        let tmp = fm.temporaryDirectory.appendingPathComponent("takelife-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // 메인 디스플레이 캡처
        let mainURL = tmp.appendingPathComponent("display_1.png")
        guard screencapture(display: 1, to: mainURL), let mainImage = loadImage(mainURL) else {
            return .failed("메인 디스플레이 캡처 실패", longRetry: false)
        }

        // 보조 디스플레이 캡처
        var secondary: [CGImage] = []
        let count = displayCount()
        if count >= 2 {
            for n in 2...count {
                let u = tmp.appendingPathComponent("display_\(n).png")
                if screencapture(display: n, to: u), let img = loadImage(u) {
                    secondary.append(img)
                }
            }
        }

        // 보조 화면들 위, 메인 화면 아래 (원본과 같은 순서)
        let screens = secondary + [mainImage]

        // 모든 화면이 검은색이면 생략
        if screens.allSatisfy({ isNearlyBlack($0) }) { return .allBlack }

        var parts = screens

        // 웹캠 촬영
        if cfg.includeWebcam {
            do {
                let cam = try await WebcamGrabber.grab(deviceID: cfg.cameraID, mirror: cfg.mirror)
                if let tile = fitted(cam, width: 1920, height: 1080) {
                    parts.append(tile)
                }
            } catch {
                return .failed("웹캠 촬영 실패: \(error.localizedDescription)", longRetry: true)
            }
        }

        // 세로로 이어 붙이기
        guard let combined = stack(parts) else {
            return .failed("이미지 결합 실패", longRetry: false)
        }

        let tmpOut = tmp.appendingPathComponent("\(FileOps.prefix)\(stamp).jpg")
        guard writeJPEG(combined, to: tmpOut) else {
            return .failed("JPEG 저장 실패", longRetry: false)
        }

        let final = FileOps.uniqueDestination(dir: outDir, name: "\(FileOps.prefix)\(stamp).jpg")
        do {
            try fm.moveItem(at: tmpOut, to: final)
        } catch {
            return .failed("파일 저장 실패: \(error.localizedDescription)", longRetry: false)
        }
        return .saved(final)
    }

    // MARK: - 화면 상태

    static func screenIsOff() -> Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    static func screenIsLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let n = dict["CGSSessionScreenIsLocked"] as? NSNumber { return n.boolValue }
        if let b = dict["CGSSessionScreenIsLocked"] as? Bool { return b }
        return false
    }

    static func displayCount() -> Int {
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &n) == .success else { return 1 }
        return max(1, Int(n))
    }

    // MARK: - 도우미

    static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }

    @discardableResult
    static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    static func screencapture(display: Int, to url: URL) -> Bool {
        let status = run("/usr/sbin/screencapture", ["-x", "-D", "\(display)", url.path])
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        return status == 0 && size > 0
    }

    static func loadImage(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return CGImageSourceCreateImageAtIndex(src, 0, opts)
    }

    static func makeContext(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    /// 원본: magick -colorspace Gray -format %[fx:maxima] < 0.03
    static func isNearlyBlack(_ img: CGImage) -> Bool {
        let w = img.width, h = img.height
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return false }
        let bpr = ctx.bytesPerRow
        let p = data.bindMemory(to: UInt8.self, capacity: bpr * h)
        let threshold: UInt8 = 8 // 0.03 * 255 ≈ 7.65
        for y in 0..<h {
            let row = p + y * bpr
            for x in 0..<w where row[x] >= threshold {
                return false
            }
        }
        return true
    }

    /// 웹캠 사진을 1920x1080 검은 바탕 가운데에 맞춤 (원본: -gravity center -extent 1920x1080)
    static func fitted(_ img: CGImage, width W: Int, height H: Int) -> CGImage? {
        if img.width == W && img.height == H { return img }
        guard let ctx = makeContext(W, H) else { return nil }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let scale = min(Double(W) / Double(img.width), Double(H) / Double(img.height))
        let w = Double(img.width) * scale, h = Double(img.height) * scale
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: (Double(W) - w) / 2, y: (Double(H) - h) / 2, width: w, height: h))
        return ctx.makeImage()
    }

    /// 위에서 아래로 이어 붙이기, 가로 가운데 정렬, 검은 배경 (원본: -append)
    static func stack(_ images: [CGImage]) -> CGImage? {
        guard !images.isEmpty else { return nil }
        let W = images.map { $0.width }.max() ?? 0
        let H = images.reduce(0) { $0 + $1.height }
        guard W > 0, H > 0, let ctx = makeContext(W, H) else { return nil }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        var top = 0
        for img in images {
            let x = (W - img.width) / 2
            let y = H - top - img.height // CoreGraphics는 아래가 원점
            ctx.draw(img, in: CGRect(x: x, y: y, width: img.width, height: img.height))
            top += img.height
        }
        return ctx.makeImage()
    }

    static func writeJPEG(_ img: CGImage, to url: URL, quality: Double = 1.0) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        let props = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, img, props)
        return CGImageDestinationFinalize(dest)
    }

    static func thumbnail(_ url: URL, maxPixel: Int = 900) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts)
    }
}
