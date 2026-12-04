import Foundation
import Security

/// New call room ids, same shape as Android (Constant.java / GroupCallRoom.randomSuffix):
/// "EnclosurePowerfulNext<ms>_<12 url-safe random chars>". The random part makes the id
/// unguessable; the server refuses call rooms without it (call-signal strict_rooms, #19f).
enum CallRoomId {
    static func make() -> String {
        var bytes = [UInt8](repeating: 0, count: 9)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<9).map { _ in UInt8.random(in: 0...255) }
        }
        let suffix = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "EnclosurePowerfulNext\(Int(Date().timeIntervalSince1970 * 1000))_\(suffix)"
    }
}
