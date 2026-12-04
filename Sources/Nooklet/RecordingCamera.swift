import AppKit
@preconcurrency import AVFoundation

@MainActor
final class RecordingCamera {
    private var panel: NSPanel?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.local.Nooklet.camera-preview")

    func show(deviceID: String, in bounds: CGRect) async throws {
        let session = self.session
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard let camera = AVCaptureDevice(uniqueID: deviceID), camera.isConnected else {
                        throw RecordingError.message(L10n.text("所选摄像头已断开。"))
                    }
                    let input = try AVCaptureDeviceInput(device: camera)
                    guard session.canAddInput(input) else { throw RecordingError.message(L10n.text("无法打开摄像头。")) }
                    session.addInput(input)
                    session.startRunning()
                    guard session.isRunning else { throw RecordingError.message(L10n.text("无法打开摄像头。")) }
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
        let width = min(180, bounds.width * 0.26, bounds.height * 0.45)
        let margin = min(12, bounds.width * 0.03)
        let frame = CGRect(x: bounds.maxX - width - margin, y: bounds.minY + margin, width: width, height: width * 0.75)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.cornerRadius = 9
        preview.masksToBounds = true
        view.layer = preview
        view.wantsLayer = true
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func stop() {
        panel?.orderOut(nil)
        panel = nil
        let session = self.session
        queue.async { session.stopRunning() }
    }
}
