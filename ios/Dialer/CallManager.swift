import Foundation
import CallKit
import UserNotifications

/// Shows calls ringing on the SIM phone with the iPhone's own incoming-call screen (CallKit),
/// so they ring and can be answered even when the iPhone is locked. The voice stays on the SIM phone.
final class CallManager: NSObject, CXProviderDelegate {
    private unowned let model: AppModel
    private let provider: CXProvider
    private var ringingId: UUID?
    private var activeId: UUID?
    private var lastMuted = false

    init(model: AppModel) {
        self.model = model
        let c = CXProviderConfiguration()
        c.supportsVideo = false
        c.maximumCallGroups = 1
        c.maximumCallsPerCallGroup = 1
        c.supportedHandleTypes = [.phoneNumber]
        c.includesCallsInRecents = false
        provider = CXProvider(configuration: c)
        super.init()
        provider.setDelegate(self, queue: nil)
    }

    /// Called for every call_state from the SIM phone.
    func hostState(_ state: String, number: String?, name: String) {
        switch state {
        case "ringing":
            guard ringingId == nil, activeId == nil else { return }
            let id = UUID()
            ringingId = id
            let u = CXCallUpdate()
            u.remoteHandle = CXHandle(type: .phoneNumber, value: number ?? "Unknown")
            u.localizedCallerName = name
            u.hasVideo = false
            u.supportsHolding = false
            u.supportsGrouping = false
            u.supportsUngrouping = false
            u.supportsDTMF = false
            provider.reportNewIncomingCall(with: id, update: u) { [weak self] error in
                guard let error else { return }
                DispatchQueue.main.async {
                    if self?.ringingId == id { self?.ringingId = nil }
                    self?.model.log("Incoming call screen failed: \(error.localizedDescription)")
                }
            }
        case "offhook":
            // Answered on the SIM phone itself (not from this iPhone).
            if let id = ringingId {
                provider.reportCall(with: id, endedAt: nil, reason: .answeredElsewhere)
                ringingId = nil
            }
        default:
            endAll(reason: .remoteEnded)
        }
    }

    func setMuted(_ on: Bool) {
        lastMuted = on
    }

    private func endAll(reason: CXCallEndedReason) {
        for id in [ringingId, activeId].compactMap({ $0 }) {
            provider.reportCall(with: id, endedAt: nil, reason: reason)
        }
        ringingId = nil
        activeId = nil
    }

    // MARK: CXProviderDelegate

    func providerDidReset(_ provider: CXProvider) {
        ringingId = nil
        activeId = nil
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        model.answer()
        if action.callUUID == ringingId {
            ringingId = nil
            activeId = action.callUUID
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        if action.callUUID == ringingId || action.callUUID == activeId {
            model.end()
        }
        if action.callUUID == ringingId { ringingId = nil }
        if action.callUUID == activeId { activeId = nil }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        if action.isMuted != lastMuted { model.setMute(action.isMuted) }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fail()
    }
}

/// Local notifications (missed calls now; texts in a later version).
enum Notifier {
    private static let delegate = ForegroundDelegate()

    static func setUp() {
        let c = UNUserNotificationCenter.current()
        c.delegate = delegate
        c.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func missedCall(name: String, number: String?) {
        let content = UNMutableNotificationContent()
        content.title = "Missed call"
        content.body = name == (number ?? "") || number == nil ? name : "\(name) · \(number!)"
        content.sound = .default
        content.threadIdentifier = "missed"
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Shows banners while the app is open too.
    private final class ForegroundDelegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
            done([.banner, .list, .sound])
        }
    }
}
