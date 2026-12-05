import Foundation
import AVFoundation
import CoreImage
import CoreGraphics

enum WebcamError: LocalizedError {
    case denied
    case noDevice
    case configure(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .denied: return "카메라 권한 없음 (시스템 설정 > 개인정보 보호 및 보안 > 카메라)"
        case .noDevice: return "카메라를 찾을 수 없음"
        case .configure(let s): return "카메라 설정 실패: \(s)"
        case .timeout: return "카메라 응답 시간 초과"
        }
    }
}

struct CameraInfo: Identifiable, Hashable {
    let id: String
    let name: String
}

/// 웹캠에서 사진 한 장을 가져온다 (원본: ffmpeg -f avfoundation -i 0 -vf hflip -frames:v 1)
final class WebcamGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "takelife.webcam")
    private let ciContext = CIContext()
    private var continuation: CheckedContinuation<CGImage, Error>?
    private var finished = false
    private var frames = 0
    private let warmupFrames = 12 // 노출이 자리 잡도록 처음 몇 프레임은 버림

    // MARK: 카메라 목록

    static func availableDevices() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) {
            types = [.builtInWideAngleCamera, .external, .continuityCamera]
        } else {
            types = [.builtInWideAngleCamera, .externalUnknown]
        }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
    }

    static func cameraList() -> [CameraInfo] {
        availableDevices().map { CameraInfo(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func pick(_ id: String) -> AVCaptureDevice? {
        if !id.isEmpty, let d = AVCaptureDevice(uniqueID: id) { return d }
        let devs = availableDevices()
        return devs.first(where: { $0.deviceType == .builtInWideAngleCamera })
            ?? devs.first
            ?? AVCaptureDevice.default(for: .video)
    }

    // MARK: 촬영

    static func grab(deviceID: String, mirror: Bool, timeout: TimeInterval = 10) async throws -> CGImage {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            let ok = await AVCaptureDevice.requestAccess(for: .video)
            if !ok { throw WebcamError.denied }
        default:
            throw WebcamError.denied
        }
        guard let device = pick(deviceID) else { throw WebcamError.noDevice }
        let grabber = WebcamGrabber()
        let img = try await grabber.capture(device: device, timeout: timeout)
        return mirror ? mirrored(img) : img
    }

    private func capture(device: AVCaptureDevice, timeout: TimeInterval) async throws -> CGImage {
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw WebcamError.configure(error.localizedDescription)
        }

        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw WebcamError.configure("입력 추가 불가")
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw WebcamError.configure("출력 추가 불가")
        }
        session.addOutput(output)
        session.commitConfiguration()

        defer { session.stopRunning() }

        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<CGImage, Error>) in
            queue.async {
                self.continuation = c
                self.queue.asyncAfter(deadline: .now() + timeout) {
                    self.finish(.failure(WebcamError.timeout))
                }
            }
            self.session.startRunning()
        }
    }

    private func finish(_ result: Result<CGImage, Error>) {
        guard !finished, let c = continuation else { return }
        finished = true
        continuation = nil
        c.resume(with: result)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !finished, continuation != nil else { return }
        frames += 1
        guard frames > warmupFrames, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ci = CIImage(cvPixelBuffer: pb)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { return }
        finish(.success(cg))
    }

    static func mirrored(_ img: CGImage) -> CGImage {
        guard let ctx = Capturer.makeContext(img.width, img.height) else { return img }
        ctx.translateBy(x: CGFloat(img.width), y: 0)
        ctx.scaleBy(x: -1, y: 1)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage() ?? img
    }
}
