import Foundation

/// Back online (the inbox connected): sends the 1:1 text and contact messages that were written
/// while offline and never reached the inbox, without having to open each chat (Android:
/// PendingMessageUploader.resendAll). Messages younger than a minute are skipped (they may still be uploading).
enum PendingResender {
    private static var sending = Set<String>()
    private static let lock = NSLock()

    static func resendAll() {
        let token = UserDefaults.standard.string(forKey: Constant.FCM_TOKEN) ?? ""
        for uid in DatabaseHelper.shared.pendingReceivers() {
            DatabaseHelper.shared.getPendingMessages(receiverUid: uid) { pending in
                let cutoff = Date().timeIntervalSince1970 - 60
                for m in pending where m.timestamp < cutoff
                    && (m.dataType == Constant.Text || m.dataType == Constant.contact) {
                    if LocalMessageStore.shared.getMessage(chatUid: uid, modelId: m.id) != nil { continue }   // already queued
                    lock.lock()
                    let fresh = sending.insert(m.id).inserted
                    lock.unlock()
                    guard fresh else { continue }
                    NSLog("📤 [Pending] Sending again after reconnect: \(m.id)")
                    MessageUploadService.shared.uploadMessage(model: m, filePath: nil, userFTokenKey: token) { _, _ in
                        lock.lock(); sending.remove(m.id); lock.unlock()
                    }
                }
            }
        }
    }
}
