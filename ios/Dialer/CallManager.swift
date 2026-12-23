import Foundation
import CallKit
import UserNotifications
import UIKit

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
            guard activeId == nil else { return }
            let u = CXCallUpdate()
            u.remoteHandle = CXHandle(type: .phoneNumber, value: number ?? "Unknown")
            u.localizedCallerName = name
            u.hasVideo = false
            u.supportsHolding = false
            u.supportsGrouping = false
            u.supportsUngrouping = false
            u.supportsDTMF = false
            // Android reports each call twice, first without the number and a few ms later with it:
            // the second one puts the caller's name on the call that is already ringing.
            if let id = ringingId {
                if number != nil { provider.reportCall(with: id, updated: u) }
                return
            }
            let id = UUID()
            ringingId = id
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
        action.fulfill()
        // The voice is on the SIM phone. Ending the iPhone's side of the call right away stops iOS from
        // taking the audio (and pulling multipoint earbuds over to the iPhone, which would be silent).
        let id = action.callUUID
        if ringingId == id { ringingId = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.provider.reportCall(with: id, endedAt: nil, reason: .answeredElsewhere)
        }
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

/// Local notifications: missed calls, texts (Reply / Copy code / Mark as read), SIM phone battery.
enum Notifier {
    private static let delegate = NotificationDelegate()
    fileprivate static weak var model: AppModel?

    static func setUp(model: AppModel) {
        self.model = model
        let c = UNUserNotificationCenter.current()
        c.delegate = delegate
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let read = UNNotificationAction(identifier: "read", title: "Mark as Read", options: [])
        let copy = UNNotificationAction(identifier: "copy", title: "Copy code", options: [])
        c.setNotificationCategories([
            UNNotificationCategory(identifier: "text", actions: [reply, read], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: "otp", actions: [copy, reply, read], intentIdentifiers: [], options: []),
        ])
        c.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private static func post(_ content: UNMutableNotificationContent, id: String = UUID().uuidString) {
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    static func missedCall(name: String, number: String?) {
        let content = UNMutableNotificationContent()
        content.title = "Missed call"
        content.body = name == (number ?? "") || number == nil ? name : "\(name) · \(number!)"
        content.sound = .default
        content.threadIdentifier = "missed"
        if let number { content.userInfo = ["number": number] }
        post(content)
    }

    static func text(name: String, number: String, body: String, thread: String) {
        let content = UNMutableNotificationContent()
        content.title = name
        content.body = body
        content.sound = .default
        content.threadIdentifier = "sms-" + thread
        var info: [String: Any] = ["number": number, "thread": thread]
        if let code = Otp.find(body) {
            content.categoryIdentifier = "otp"
            content.subtitle = "Code \(code)"
            info["code"] = code
        } else {
            content.categoryIdentifier = "text"
        }
        content.userInfo = info
        post(content, id: "sms-\(thread)-\(UUID().uuidString)")
    }

    static func lowBattery(_ level: Int) {
        let content = UNMutableNotificationContent()
        content.title = "SIM phone battery low"
        content.body = "The SIM phone is at \(level)%. Charge it so calls and texts keep coming through."
        content.sound = .default
        post(content, id: "battery")
    }

    /// Removes delivered notifications of a conversation once it's read.
    static func clearTexts(thread: String) {
        let c = UNUserNotificationCenter.current()
        c.getDeliveredNotifications { list in
            let ids = list.map(\.request).filter { $0.content.threadIdentifier == "sms-" + thread }.map(\.identifier)
            c.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    private final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
        /// Shows banners while the app is open too (not for the conversation on screen).
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
            done([.banner, .list, .sound])
        }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                    withCompletionHandler done: @escaping () -> Void) {
            let info = response.notification.request.content.userInfo
            let number = info["number"] as? String
            let thread = info["thread"] as? String
            DispatchQueue.main.async {
                defer { done() }
                guard let m = Notifier.model else { return }
                switch response.actionIdentifier {
                case "reply":
                    if let r = response as? UNTextInputNotificationResponse, let number {
                        m.sendText(to: number, body: r.userText)
                        if let thread { m.markRead(thread) }
                    }
                case "read":
                    if let thread { m.markRead(thread) }
                case "copy":
                    if let code = info["code"] as? String { UIPasteboard.general.string = code }
                case UNNotificationDefaultActionIdentifier:
                    if let number, thread != nil { m.requestedThread = number }
                default:
                    break
                }
            }
        }
    }
}
