import CryptoKit
import Foundation

/// End-to-end encrypted media files (#18e). Same format as Android Utils/MediaCrypto.java.
///
/// Each file gets its own random 32-byte key, carried only inside the (end-to-end
/// encrypted) message as the fragment of the media link:
/// `https://turn.enclosuremessenger.com/m/<id>.jpg#e2e=<base64url key>`. HTTP clients never
/// send the fragment, so the server only stores and serves ciphertext.
///
/// Format v1: an 8-byte random prefix, then the plaintext in 64 KiB segments, each sealed
/// with AES-256-GCM (16-byte tag) under nonce = prefix || uint32 BE (index, top bit set on
/// the last segment), so cutting the file short is detected.
enum MediaCrypto {
    static let fragment = "#e2e="
    static let segment = 64 * 1024
    private static let tag = 16

    enum Failure: Error { case tooShort, cutShort }

    static func newKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    /// The key in a media link, or nil when the link is not end-to-end encrypted.
    static func key(of link: String?) -> Data? {
        guard let link = link, let r = link.range(of: fragment) else { return nil }
        var s = String(link[r.upperBound...]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let k = Data(base64Encoded: s), k.count == 32 else { return nil }
        return k
    }

    static func withKey(_ link: String, _ key: Data) -> String {
        let b64 = key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return stripKey(link) + fragment + b64
    }

    /// The link without its key (what is sent over HTTP).
    static func stripKey(_ link: String) -> String {
        guard let i = link.firstIndex(of: "#") else { return link }
        return String(link[..<i])
    }

    static func encrypt(_ plain: Data, key: Data) throws -> Data {
        var prefix = Data(count: 8)
        _ = prefix.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
        return try encrypt(plain, key: key, prefix: prefix)
    }

    /// Fixed prefix: only for test vectors.
    static func encrypt(_ plain: Data, key: Data, prefix: Data) throws -> Data {
        let k = SymmetricKey(data: key)
        var out = prefix
        var index: UInt32 = 0
        var offset = 0
        repeat {
            let end = min(offset + segment, plain.count)
            let last = end == plain.count
            let box = try AES.GCM.seal(plain.subdata(in: offset..<end), using: k,
                                       nonce: try nonce(prefix, index, last))
            out.append(box.ciphertext)
            out.append(box.tag)
            offset = end
            index += 1
            if last { break }
        } while true
        return out
    }

    static func decrypt(_ sealed: Data, key: Data) throws -> Data {
        guard sealed.count >= 8 + tag else { throw Failure.tooShort }
        let k = SymmetricKey(data: key)
        let prefix = sealed.prefix(8)
        var out = Data()
        var index: UInt32 = 0
        var offset = sealed.startIndex + 8
        while true {
            let end = min(offset + segment + tag, sealed.endIndex)
            let chunk = sealed[offset..<end]
            guard chunk.count >= tag else { throw Failure.cutShort }
            let last = end == sealed.endIndex
            let box = try AES.GCM.SealedBox(nonce: try nonce(Data(prefix), index, last),
                                            ciphertext: chunk.dropLast(tag), tag: chunk.suffix(tag))
            out.append(try AES.GCM.open(box, using: k))
            if last { break }
            offset = end
            index += 1
        }
        return out
    }

    // MARK: - Playing encrypted media (#18e-2)

    private static func plainCacheURL(for link: String) -> URL? {
        guard key(of: link) != nil,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let name = SHA256.hash(data: Data(stripKey(link).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let ext = (URL(string: stripKey(link))?.pathExtension).flatMap { $0.isEmpty ? nil : $0 } ?? "bin"
        return caches.appendingPathComponent("e2e_media/\(name).\(ext)")
    }

    /// The decrypted copy of an encrypted link if it was fetched before, else nil.
    static func cachedPlainFile(for link: String) -> URL? {
        guard let f = plainCacheURL(for: link), FileManager.default.fileExists(atPath: f.path) else { return nil }
        return f
    }

    /// Downloads and decrypts an encrypted link into the cache. Completion on main queue.
    static func fetchPlainFile(_ link: String, completion: @escaping (URL?) -> Void) {
        guard let dest = plainCacheURL(for: link), let key = key(of: link),
              let url = URL(string: stripKey(link)) else { return completion(nil) }
        URLSession.shared.dataTask(with: url) { data, response, _ in
            var out: URL?
            if let data = data, (response as? HTTPURLResponse)?.statusCode == 200,
               let plain = try? decrypt(data, key: key) {
                try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? plain.write(to: dest, options: .atomic)) != nil { out = dest }
            }
            DispatchQueue.main.async { completion(out) }
        }.resume()
    }

    /// Decrypts a downloaded file when its link carries a key (no-op otherwise).
    static func decryptFileInPlace(_ file: URL, link: String) throws {
        guard let key = key(of: link) else { return }
        let plain = try decrypt(Data(contentsOf: file), key: key)
        try plain.write(to: file, options: .atomic)
    }

    static func nonce(_ prefix: Data, _ index: UInt32, _ last: Bool) throws -> AES.GCM.Nonce {   // also #12 backups
        let v = index | (last ? 0x8000_0000 : 0)
        var n = Data(prefix)
        n.append(contentsOf: [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)])
        return try AES.GCM.Nonce(data: n)
    }
}
