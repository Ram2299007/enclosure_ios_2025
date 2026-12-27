import UIKit

/// Report a person, a message, a story or a group to Enclosure (App Store 1.2). Same as Android Utils/ReportHelper.java.
/// POST report_content; the server takes the reporter from the session token. Chats are end-to-end encrypted, so for
/// a message the phone sends that one message (it has it in plain text); the sheet says so before sending.
enum ReportManager {
    private static let reasons: [(code: String, title: String)] = [
        ("spam", "Spam"), ("scam", "Scam or fraud"), ("harassment", "Harassment or bullying"), ("hate", "Hate speech"),
        ("sexual", "Nudity or sexual content"), ("violence", "Violence or threats"), ("child_safety", "Child safety"),
        ("other", "Something else"),
    ]

    private static var me: String { UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "" }

    /// Whether a message/story from this uid can be reported by me (not mine, not the official account).
    static func canReport(_ uid: String) -> Bool { !uid.isEmpty && uid != me && !OfficialAccount.is(uid) }

    static func reportUser(_ uid: String) {
        guard canReport(uid) else { return }
        ask(title: "Report this person?",
            note: "Enclosure will review this account. The person won't know you reported them. You can also block them from the chat menu.",
            fields: ["kind": "user", "target_uid": uid])
    }

    static func reportMessage(senderUid: String, modelId: String, groupId: String = "", text: String,
                              dataType: String, media: String) {
        guard canReport(senderUid) else { return }
        ask(title: "Report this message?",
            note: "This message will be sent to Enclosure so we can review it. The person won't know you reported them.",
            fields: ["kind": "message", "target_uid": senderUid, "ref_id": modelId, "group_id": groupId,
                     "content": String(text.prefix(4000)), "data_type": dataType, "media": media])
    }

    /// onClose runs when the sheet closes (a reason picked or Cancel).
    static func reportStory(ownerUid: String, storyId: String, onClose: (() -> Void)? = nil) {
        guard canReport(ownerUid) else { onClose?(); return }
        ask(title: "Report this story?", note: "Enclosure will review this story. The person won't know you reported them.",
            fields: ["kind": "story", "target_uid": ownerUid, "ref_id": storyId], onClose: onClose)
    }

    static func reportGroup(_ groupId: String) {
        guard !groupId.isEmpty else { return }
        ask(title: "Report this group?", note: "Enclosure will review this group. Its members won't know you reported it.",
            fields: ["kind": "group", "target_uid": "0", "group_id": groupId])
    }

    #if DEBUG
    static func debugTest(_ spec: String) {
        let p = spec.split(separator: ":").map(String.init)
        if p.count == 4, p[0] == "send" {
            var f = ["kind": p[1], "target_uid": p[2], "reason": p[3], "uid": me]
            if p[1] == "message" { f["ref_id"] = "test-\(Int(Date().timeIntervalSince1970))"; f["content"] = "Report test message"; f["data_type"] = "Text" }
            send(f) ; NSLog("🧪 [ReportTest] sent \(f)")
        } else if p.count == 2 {
            switch p[0] {
            case "story": reportStory(ownerUid: p[1], storyId: "0")
            case "group": reportGroup(p[1])
            case "message": reportMessage(senderUid: p[1], modelId: "test", text: "Report test message", dataType: "Text", media: "")
            default: reportUser(p[1])
            }
        }
    }
    #endif

    // MARK: - UI

    private static func topController() -> UIViewController? {
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        var top = root
        while let p = top?.presentedViewController, !p.isBeingDismissed { top = p }
        return top
    }

    private static func ask(title: String, note: String, fields: [String: String], onClose: (() -> Void)? = nil) {
        // after a menu closes, wait for its animation so the sheet has a window to show in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard let top = topController() else { onClose?(); return }
            let sheet = UIAlertController(title: title, message: note + "\n\nWhy are you reporting this?", preferredStyle: .actionSheet)
            for r in reasons {
                sheet.addAction(UIAlertAction(title: r.title, style: .default) { _ in
                    var f = fields; f["reason"] = r.code; f["uid"] = me
                    send(f)
                    onClose?()
                })
            }
            sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in onClose?() })
            if let pop = sheet.popoverPresentationController {   // iPad
                pop.sourceView = top.view
                pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
                pop.permittedArrowDirections = []
            }
            top.present(sheet, animated: true)
        }
    }

    private static func toast(_ text: String) {
        DispatchQueue.main.async {
            guard let top = topController() else { return }
            let a = UIAlertController(title: nil, message: text, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "OK", style: .default))
            top.present(a, animated: true)
        }
    }

    private static func send(_ fields: [String: String]) {
        guard let url = URL(string: Constant.baseURL + "report_content") else { return }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.addEnclosureSession()
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        req.httpBody = fields.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").data(using: .utf8)
        URLSession.shared.dataTask(with: req) { data, _, error in
            #if DEBUG
            NSLog("🧪 [ReportTest] reply \(data.map { String(decoding: $0, as: UTF8.self) } ?? "-") \(error?.localizedDescription ?? "")")
            #endif
            if error != nil { return toast("Couldn't send the report. Check your internet and try again.") }
            let j = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
            if (j["success"] as? String) == "1" {
                toast("Thanks. Enclosure will review your report within 24 hours.")
            } else {
                toast((j["message"] as? String) ?? "Couldn't send the report. Please try again.")
            }
        }.resume()
    }
}
