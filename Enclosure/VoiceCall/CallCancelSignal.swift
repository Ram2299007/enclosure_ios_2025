import Foundation
import FirebaseDatabase

/// "Caller hung up before the call connected" signal, shared with Android
/// (com.enclosure.voicecall.CallCancelSignal).
///
/// The caller writes `<node>/<receiverUid>/<autoId> = {roomId, ts}`. The receiver acts only on
/// the entry for the call that is ringing, so an entry left over from an earlier call can no
/// longer cancel the next one. Old entries are deleted when seen.
enum CallCancelSignal {
    static let voice = "removeCallNotification"
    static let video = "removeVideoCallNotification"

    /// Entries older than this belong to calls that stopped ringing long ago.
    private static let staleSeconds: TimeInterval = 120

    static func send(node: String, receiverUid: String, roomId: String) {
        Database.database().reference().child(node).child(receiverUid).childByAutoId()
            .setValue(["roomId": roomId, "ts": ServerValue.timestamp()])
    }

    /// True when `entry` cancels the call for `roomId`. Other entries are ignored, and deleted
    /// if they are old or in an unknown format. With no roomId, any recent entry counts.
    static func isFor(_ entry: DataSnapshot, roomId: String?) -> Bool {
        let value = entry.value as? [String: Any]
        let entryRoom = value?["roomId"] as? String
        let ts = (value?["ts"] as? NSNumber)?.doubleValue
        let recent = ts.map { abs(Date().timeIntervalSince1970 * 1000 - $0) < staleSeconds * 1000 } ?? false
        if let roomId = roomId, !roomId.isEmpty {
            if entryRoom == roomId { return true }
        } else if recent {
            return true
        }
        if !recent { entry.ref.removeValue() }
        return false
    }
}
