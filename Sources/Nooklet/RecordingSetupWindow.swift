import AppKit
import SwiftUI

/// Audio recording has no screen selection to anchor its settings to.
@MainActor
final class RecordingSetupWindow: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private weak var recorder: CaptureRecorder?

    func showAudio(recorder: CaptureRecorder) {
        panel?.close()
        guard !recorder.busy else { return }
        let kind = CaptureRecorder.Kind.microphone
        self.recorder = recorder
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = kind.title
        panel.appearance = NSAppearance(named: .vibrantDark)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: RecordingSetup(recorder: recorder, kind: kind) { [weak panel] in
            panel?.close()
            recorder.start(kind)
        }.frame(width: 530).fixedSize(horizontal: false, vertical: true))
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.center()
        panel.delegate = self
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        recorder?.sounds.cancel()
        panel = nil
    }
}
