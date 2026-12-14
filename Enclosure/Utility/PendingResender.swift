import Foundation

/// Back online (the inbox connected): sends the 1:1 and group text and contact messages that were
/// written while offline and never went out, without having to open each chat (Android:
/// PendingMessageUploader.resendAll). Messages younger than a minute are skipped (they may still be uploading).
enum PendingResender {
    private static var sending = Set<String>()
    private static let lock = NSLock()

    /// One send at a time per message, shared with the open group screen's own retry.
    static func claim(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sending.insert(id).inserted
    }
    static func release(_ id: String) {
        lock.lock(); sending.remove(id); lock.unlock()
    }

    static func resendAll() {
        resendGroups()
        let token = UserDefaults.standard.string(forKey: Constant.FCM_TOKEN) ?? ""
        for uid in DatabaseHelper.shared.pendingReceivers() {
            DatabaseHelper.shared.getPendingMessages(receiverUid: uid) { pending in
                let cutoff = Date().timeIntervalSince1970 - 60
                for m in pending where m.timestamp < cutoff
                    && (m.dataType == Constant.Text || m.dataType == Constant.contact) {
                    if LocalMessageStore.shared.getMessage(chatUid: uid, modelId: m.id) != nil { continue }   // already queued
                    guard claim(m.id) else { continue }
                    NSLog("📤 [Pending] Sending again after reconnect: \(m.id)")
                    MessageUploadService.shared.uploadMessage(model: m, filePath: nil, userFTokenKey: token) { _, _ in
                        release(m.id)
                    }
                }
            }
        }
    }

    private static func resendGroups() {
        let me = Constant.SenderIdMy
        guard !me.isEmpty else { return }
        let token = UserDefaults.standard.string(forKey: Constant.FCM_TOKEN) ?? ""
        for gid in DatabaseHelper.shared.pendingGroups() {
            DatabaseHelper.shared.getPendingGroupMessages(groupId: gid) { pending in
                let cutoff = Date().timeIntervalSince1970 - 60
                for p in pending where p.timestamp < cutoff
                    && (p.dataType == Constant.Text || p.dataType == Constant.contact) {
                    if ChatSync.groupHas(groupId: gid, modelId: p.id) {   // it did go out: just clear the row
                        _ = DatabaseHelper.shared.removePendingGroupMessage(modelId: p.id, groupId: gid)
                        continue
                    }
                    guard claim(p.id) else { continue }
                    let model = GroupChatMessage(
                        id: p.id, uid: p.uid, message: p.message, time: p.time, document: p.document,
                        dataType: p.dataType, fileExtension: p.fileExtension, name: p.name, phone: p.phone,
                        miceTiming: p.miceTiming, micPhoto: p.micPhoto, createdBy: me, userName: p.userName,
                        receiverUid: gid, docSize: p.docSize, fileName: p.fileName, thumbnail: p.thumbnail,
                        fileNameThumbnail: p.fileNameThumbnail, caption: p.caption, currentDate: p.currentDate,
                        imageWidth: p.imageWidth, imageHeight: p.imageHeight, aspectRatio: p.aspectRatio,
                        active: 0, selectionCount: p.selectionCount, selectionBunch: p.selectionBunch)
                    NSLog("📤 [Pending] Group message sent again after reconnect: \(p.id)")
                    MessageUploadService.shared.uploadGroupMessage(model: model, filePath: nil, userFTokenKey: token) { ok, _ in
                        if ok { _ = DatabaseHelper.shared.removePendingGroupMessage(modelId: p.id, groupId: gid) }
                        release(p.id)
                    }
                }
            }
        }
    }
}
