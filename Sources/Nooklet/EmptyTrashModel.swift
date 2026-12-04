import Carbon
import Combine
import Foundation

@MainActor
final class EmptyTrashModel: ObservableObject {
    enum Feedback {
        case emptied
        case failed(String)
    }

    @Published private(set) var working = false
    @Published private(set) var feedback: Feedback?

    func empty() async {
        guard !working else { return }
        working = true
        feedback = nil
        defer { working = false }

        do {
            try await Task.detached(priority: .userInitiated) { try Self.emptyInFinder() }.value
            feedback = .emptied
        } catch let error as NSError where error.domain == NSOSStatusErrorDomain {
            switch error.code {
            case Int(userCanceledErr): break
            case Int(errAEEventNotPermitted):
                feedback = .failed(L10n.text("请在「系统设置 → 隐私与安全性 → 自动化」中允许 Nooklet 控制 Finder，然后重试。"))
            case Int(errAETimeout):
                feedback = .failed(L10n.text("Finder 未及时响应，请在 Finder 中查看废纸篓。"))
            default: feedback = .failed(L10n.text("无法清空废纸篓。%@", error.localizedDescription))
            }
        } catch {
            feedback = .failed(L10n.text("无法清空废纸篓。%@", error.localizedDescription))
        }
    }

    private nonisolated static func emptyInFinder() throws {
        // Finder.sdef declares the empty command as 'fndr'/'empt'.
        let event = NSAppleEventDescriptor(eventClass: 0x666E6472, eventID: AEEventID(kAEEmptyTrash),
                                          targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder"),
                                          returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        let reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 180)
        if let code = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, code != 0 {
            let message = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(code),
                          userInfo: message.map { [NSLocalizedDescriptionKey: $0] } ?? [:])
        }
    }
}
