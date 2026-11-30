import CryptoKit
import Foundation

/// #18f: safety number for a 1:1 chat, same on both phones (Android Utils/SafetyNumber.java).
/// If the two people see the same 60 digits, each is using the other's real key and nobody
/// (not even our server) has swapped a key in between.
///
/// Per person: h = SHA-512(0x00 0x00 || publicKey || uid); 5200 times h = SHA-512(h || publicKey);
/// the first 30 bytes as six 5-byte big-endian numbers, each mod 100000 as 5 digits.
/// The two 30-digit halves are joined with the smaller first.
enum SafetyNumber {
    private static let iterations = 5200

    static func of(_ uidA: String, _ keyA: Data, _ uidB: String, _ keyB: Data) -> String {
        let a = half(uidA, keyA), b = half(uidB, keyB)
        return a <= b ? a + b : b + a
    }

    static func half(_ uid: String, _ publicKey: Data) -> String {
        var h = Data(SHA512.hash(data: Data([0, 0]) + publicKey + Data(uid.utf8)))
        for _ in 0..<iterations {
            h = Data(SHA512.hash(data: h + publicKey))
        }
        let bytes = [UInt8](h)
        var s = ""
        for k in 0..<6 {
            var v: UInt64 = 0
            for j in 0..<5 { v = (v << 8) | UInt64(bytes[k * 5 + j]) }
            s += String(format: "%05llu", v % 100000)
        }
        return s
    }

    /// 12 groups of 5 digits, 4 per line.
    static func pretty(_ digits: String) -> String {
        let chars = Array(digits)
        var out = ""
        var i = 0
        while i < chars.count {
            if i > 0 { out += i % 20 == 0 ? "\n" : " " }
            out += String(chars[i..<min(i + 5, chars.count)])
            i += 5
        }
        return out
    }
}
