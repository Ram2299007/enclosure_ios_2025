import Foundation

/// The other person's daily message limit was reached (create_individual_chatting answered 403): the message was not
/// sent. It is taken off this phone (pending queue, local history, the open chat) and the person is told "Not sent".
/// Same as Android Utils/MessageLimit.java.
enum MessageLimit {
    static func notSent(_ m: ChatMessage, serverMessage: String) {
        let chat = m.receiverId, id = m.id
        _ = DatabaseHelper.shared.removePendingMessage(modelId: id, receiverUid: chat)
        LocalMessageStore.shared.delete(chatUid: chat, modelId: id)
        let n = serverMessage.filter(\.isNumber)
        let text = "Not sent: this person allows \(n.isEmpty ? "only a few" : n) message\(n == "1" ? "" : "s") a day from you. Try again tomorrow."
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: ["chatUids": [chat], "removed": [id]])
            Constant.showToast(message: text)
        }
    }
}
