import Foundation
import CryptoKit
import CommonCrypto
import Compression

/// Password-protected chat backup (roadmap #12). Same file as Android Utils/ChatBackup.java:
///
///     file   = "ENCBAK01" | u16 BE header length | header JSON | MediaCrypto stream of a zip
///     header = {"v":1,"kdf":"pbkdf2-sha256","iter":600000,"salt":"<base64 16 bytes>"}
///     key    = PBKDF2-HMAC-SHA256(password UTF-8, salt, iter, 32 bytes)
///     zip    = messages.jsonl, media/<path under Documents/Enclosure/Media>, manifest.json
///
/// Nobody without the password can read it; a forgotten password means no restore.
/// Zips written here use "stored" entries; Android's deflated entries are inflated on restore.
enum ChatBackup {
    static let iterations = 600_000
    static let minPassword = 6
    static let magic = Data("ENCBAK01".utf8)

    struct Result { var messages = 0; var media = 0 }

    enum Failure: Error, LocalizedError {
        case wrongPassword, notABackup, damaged(String), io(String)
        var errorDescription: String? {
            switch self {
            case .wrongPassword: return "Wrong password (or not an Enclosure backup)."
            case .notABackup: return "This is not an Enclosure backup."
            case .damaged(let s): return "The backup is damaged (\(s))."
            case .io(let s): return s
            }
        }
    }

    static var mediaRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Enclosure/Media", isDirectory: true)
    }

    static func deriveKey(password: String, salt: Data, iterations: Int) -> Data {
        var key = Data(count: 32)
        let pw = Array(password.utf8)
        _ = key.withUnsafeMutableBytes { k in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                     k.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        return key
    }

    // MARK: - Create

    // MARK: - v2 header: a random backup key, opened by the password or a 64-digit recovery code
    //
    // {"v":2,"slots":[{"kind":"password"|"code","kdf":"pbkdf2-sha256","iter","salt","n","c"}]}
    // slot key = PBKDF2-HMAC-SHA256(secret, salt, iter); c = AES-256-GCM(slot key, n, backup key) incl. tag,
    // AAD "enclosure-backup-v2|<kind>". Same as Android ChatBackup.java.

    static let codeIterations = 100_000
    static let codeDigits = 64

    static func newRecoveryCode() -> String {
        var bytes = [UInt8](repeating: 0, count: codeDigits)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        // Rejection sampling keeps every digit uniform.
        var out = ""
        var i = 0
        while out.count < codeDigits {
            if i == bytes.count { _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes); i = 0 }
            let b = bytes[i]; i += 1
            if b < 250 { out.append(Character(String(b % 10))) }
        }
        return out
    }

    static func digitsOf(_ s: String) -> String { s.filter { $0.isASCII && $0.isNumber } }

    private static func random(_ n: Int) -> Data {
        var d = Data(count: n)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        return d
    }

    static func slot(kind: String, secret: String, backupKey: Data) throws -> [String: Any] {
        let code = kind == "code"
        let s = code ? digitsOf(secret) : secret
        let iter = code ? codeIterations : iterations
        let salt = random(16)
        let k = SymmetricKey(data: deriveKey(password: s, salt: salt, iterations: iter))
        let box = try AES.GCM.seal(backupKey, using: k, nonce: try AES.GCM.Nonce(data: random(12)),
                                   authenticating: Data("enclosure-backup-v2|\(kind)".utf8))
        return ["kind": kind, "kdf": "pbkdf2-sha256", "iter": iter, "salt": salt.base64EncodedString(),
                "n": Data(box.nonce).base64EncodedString(), "c": (box.ciphertext + box.tag).base64EncodedString()]
    }

    /// The stream key from a header (v1 or v2) and a password or recovery code.
    static func resolveKey(_ header: [String: Any], secret: String) throws -> SymmetricKey {
        switch header["v"] as? Int {
        case 1:
            guard header["kdf"] as? String == "pbkdf2-sha256",
                  let iter = header["iter"] as? Int, (100_000...10_000_000).contains(iter),
                  let salt = (header["salt"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw Failure.notABackup }
            return SymmetricKey(data: deriveKey(password: secret, salt: salt, iterations: iter))
        case 2:
            guard let slots = header["slots"] as? [[String: Any]] else { throw Failure.notABackup }
            for sl in slots {
                guard let kind = sl["kind"] as? String, let iter = sl["iter"] as? Int, (10_000...10_000_000).contains(iter),
                      let salt = (sl["salt"] as? String).flatMap({ Data(base64Encoded: $0) }),
                      let n = (sl["n"] as? String).flatMap({ Data(base64Encoded: $0) }),
                      let c = (sl["c"] as? String).flatMap({ Data(base64Encoded: $0) }), c.count > 16 else { continue }
                let s = kind == "code" ? digitsOf(secret) : secret
                if kind == "code" && s.count != codeDigits { continue }
                let k = SymmetricKey(data: deriveKey(password: s, salt: salt, iterations: iter))
                if let box = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: n), ciphertext: c.dropLast(16), tag: c.suffix(16)),
                   let key = try? AES.GCM.open(box, using: k, authenticating: Data("enclosure-backup-v2|\(kind)".utf8)) {
                    return SymmetricKey(data: key)
                }
            }
            throw Failure.wrongPassword
        default:
            throw Failure.notABackup
        }
    }

    /// Writes a backup file (v2) to a new temporary URL; returns it with the new 64-digit recovery
    /// code to show the user once. The caller lets the user save the file. Blocking.
    static func create(password: String, includeMedia: Bool) throws -> (URL, Result, String) {
        let (backupKey, headerObj, code) = try newKey(password: password)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Enclosure-backup-\(stamp.string(from: Date())).encbak")
        let r = try create(key: backupKey, header: headerObj, includeMedia: includeMedia, to: url)
        return (url, r, code)
    }

    /// A new backup key with its v2 header (password slot + recovery-code slot) and the new code.
    static func newKey(password: String) throws -> (Data, [String: Any], String) {
        guard password.count >= minPassword else { throw Failure.io("Password too short") }
        let backupKey = random(32)
        let code = newRecoveryCode()
        let header: [String: Any] = ["v": 2, "slots": [try slot(kind: "password", secret: password, backupKey: backupKey),
                                                      try slot(kind: "code", secret: code, backupKey: backupKey)]]
        return (backupKey, header, code)
    }

    /// Replaces one slot ("password" or "code") of a v2 header; the backup key stays the same.
    static func replaceSlot(_ header: [String: Any], kind: String, secret: String, backupKey: Data) throws -> [String: Any] {
        var slots = (header["slots"] as? [[String: Any]] ?? []).filter { $0["kind"] as? String != kind }
        slots.append(try slot(kind: kind, secret: secret, backupKey: backupKey))
        return ["v": 2, "slots": slots]
    }

    /// Writes a backup encrypted with an existing key + header (automatic backups reuse them). Blocking.
    @discardableResult
    static func create(key backupKey: Data, header headerObj: [String: Any], includeMedia: Bool,
                       includeVideos: Bool = true, to url: URL) throws -> Result {
        let key = backupKey
        try? FileManager.default.removeItem(at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let fh = try? FileHandle(forWritingTo: url) else { throw Failure.io("Can't create the file") }
        defer { try? fh.close() }

        let header = LocalMessageStore.json(headerObj)!
        let h = Data(header.utf8)
        var head = magic
        head.append(contentsOf: [UInt8(h.count >> 8), UInt8(h.count & 0xff)])
        head.append(h)
        fh.write(head)

        let enc = SegmentWriter(fh: fh, key: key)
        var zip = ZipWriter(out: enc)
        var result = Result()

        var jsonl = Data()
        for row in LocalMessageStore.shared.backupRows() {
            if let line = LocalMessageStore.json(row) { jsonl.append(Data(line.utf8)); jsonl.append(0x0a) }
            result.messages += 1
        }
        try zip.add(name: "messages.jsonl", data: jsonl)

        if includeMedia, let files = FileManager.default.enumerator(at: mediaRoot, includingPropertiesForKeys: [.isRegularFileKey]) {
            let rootPath = mediaRoot.standardizedFileURL.path + "/"
            for case let f as URL in files {
                guard (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                let p = f.standardizedFileURL.path
                guard p.hasPrefix(rootPath) else { continue }
                if !includeVideos && p.dropFirst(rootPath.count).hasPrefix("Videos/") { continue }
                guard let data = try? Data(contentsOf: f, options: .mappedIfSafe) else { continue }
                try zip.add(name: "media/" + String(p.dropFirst(rootPath.count)), data: data)
                result.media += 1
            }
        }

        let manifest = LocalMessageStore.json([
            "v": 1, "platform": "ios", "uid": UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "",
            "created": Int64(Date().timeIntervalSince1970 * 1000), "messages": result.messages, "media": result.media,
        ])!
        try zip.add(name: "manifest.json", data: Data(manifest.utf8))
        try zip.finish()
        try enc.close()
        return result
    }

    // MARK: - Restore

    /// Opens the whole file (every zip entry read and checked) and counts, writing nothing.
    static func inspect(_ url: URL, password: String) throws -> Result {
        try restore(from: url, password: password, write: false)
    }

    /// Restores a backup file: adds missing messages and missing media. Blocking.
    static func restore(from url: URL, password: String, write: Bool = true,
                        opened: ((Data, [String: Any]) -> Void)? = nil) throws -> Result {
        guard let fh = try? FileHandle(forReadingFrom: url) else { throw Failure.io("Can't read the file") }
        defer { try? fh.close() }
        guard fh.readData(ofLength: 8) == magic else { throw Failure.notABackup }
        let lenBytes = fh.readData(ofLength: 2)
        guard lenBytes.count == 2 else { throw Failure.notABackup }
        let hlen = Int(lenBytes[lenBytes.startIndex]) << 8 | Int(lenBytes[lenBytes.startIndex + 1])
        guard let header = (try? JSONSerialization.jsonObject(with: fh.readData(ofLength: hlen))) as? [String: Any] else {
            throw Failure.notABackup
        }
        let key = try resolveKey(header, secret: password)   // v1 or v2 (password or recovery code)
        let keyData = key.withUnsafeBytes { Data($0) }

        // Decrypt to a temporary zip (Android writes data descriptors: the central directory has the sizes).
        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        FileManager.default.createFile(atPath: zipURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: zipURL) }
        guard let out = try? FileHandle(forWritingTo: zipURL) else { throw Failure.io("No space for the restore") }
        let prefix = fh.readData(ofLength: 8)
        guard prefix.count == 8 else { throw Failure.damaged("too short") }
        let tag = 16, seg = MediaCrypto.segment
        var cur = fh.readData(ofLength: seg + tag)
        var index: UInt32 = 0
        while true {
            guard cur.count >= tag else { throw Failure.damaged("cut short") }
            let next = cur.count == seg + tag ? fh.readData(ofLength: seg + tag) : Data()
            let last = next.isEmpty
            do {
                let box = try AES.GCM.SealedBox(nonce: try MediaCrypto.nonce(prefix, index, last),
                                                ciphertext: cur.dropLast(tag), tag: cur.suffix(tag))
                out.write(try AES.GCM.open(box, using: key))
            } catch {
                try? out.close()
                throw index == 0 ? Failure.wrongPassword : Failure.damaged("segment \(index)")
            }
            if last { break }
            cur = next
            index += 1
        }
        try? out.close()
        opened?(keyData, header)   // the whole file decrypted: the caller may keep the key for next backups

        var result = Result()
        let reader = try ZipReader(url: zipURL)
        let root = mediaRoot.standardizedFileURL
        for e in reader.entries {
            if e.name == "messages.jsonl" {
                let data = try reader.extract(e)
                var rows: [[String: Any]] = []
                for line in data.split(separator: 0x0a) where !line.isEmpty {
                    if let r = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] { rows.append(r) }
                }
                result.messages = write ? LocalMessageStore.shared.restoreRows(rows) : rows.count
            } else if e.name.hasPrefix("media/"), !e.name.hasSuffix("/") {
                if !write { _ = try reader.extract(e); result.media += 1; continue }
                let dest = root.appendingPathComponent(String(e.name.dropFirst(6))).standardizedFileURL
                guard dest.path.hasPrefix(root.path + "/") else { continue }   // no "../" escapes
                if FileManager.default.fileExists(atPath: dest.path) { continue }
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try reader.extract(e).write(to: dest, options: .atomic)
                result.media += 1
            }
        }
        return result
    }

    // MARK: - Encrypted segment writer (MediaCrypto v1 format)

    /// Holds a full segment back until more data (not last) or close() (last) arrives.
    final class SegmentWriter {
        private let fh: FileHandle
        private let key: SymmetricKey
        private var prefix = Data(count: 8)
        private var buf = Data()
        private var index: UInt32 = 0
        private var started = false

        init(fh: FileHandle, key: Data) {
            self.fh = fh
            self.key = SymmetricKey(data: key)
        }

        private func start() {
            guard !started else { return }
            started = true
            _ = prefix.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
            fh.write(prefix)
        }

        private func seal(last: Bool) throws {
            let box = try AES.GCM.seal(buf, using: key, nonce: try MediaCrypto.nonce(prefix, index, last))
            fh.write(box.ciphertext)
            fh.write(box.tag)
            index += 1
            buf.removeAll(keepingCapacity: true)
        }

        func write(_ data: Data) throws {
            start()
            var off = data.startIndex
            while off < data.endIndex {
                if buf.count == MediaCrypto.segment { try seal(last: false) }
                let n = min(MediaCrypto.segment - buf.count, data.endIndex - off)
                buf.append(data[off..<(off + n)])
                off += n
            }
        }

        func close() throws {
            start()
            try seal(last: true)
        }
    }

    // MARK: - Minimal zip (stored entries out; stored + deflate in)

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xffff_ffff
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for b in p { c = crcTable[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
        }
        return c ^ 0xffff_ffff
    }

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xedb8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    struct ZipWriter {
        let out: SegmentWriter
        private var offset: UInt32 = 0
        private var central = Data()
        private var count: UInt16 = 0

        init(out: SegmentWriter) { self.out = out }

        private static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
        private static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24)] }

        mutating func add(name: String, data: Data) throws {
            guard data.count < Int(UInt32.max) - 1 else { throw Failure.io("File too large: \(name)") }
            let n = Data(name.utf8)
            let crc = ChatBackup.crc32(data), size = UInt32(data.count)
            var local = Data(Self.le32(0x0403_4b50))
            local += Self.le16(20) + Self.le16(0x0800) + Self.le16(0) + Self.le16(0) + Self.le16(0x21)   // UTF-8 names, stored, 1980-01-01
            local += Self.le32(crc) + Self.le32(size) + Self.le32(size) + Self.le16(UInt16(n.count)) + Self.le16(0)
            local.append(n)
            try out.write(local)
            try out.write(data)
            var c = Data(Self.le32(0x0201_4b50))
            c += Self.le16(20) + Self.le16(20) + Self.le16(0x0800) + Self.le16(0) + Self.le16(0) + Self.le16(0x21)
            c += Self.le32(crc) + Self.le32(size) + Self.le32(size) + Self.le16(UInt16(n.count))
            c += Self.le16(0) + Self.le16(0) + Self.le16(0) + Self.le16(0) + Self.le32(0) + Self.le32(offset)
            c.append(n)
            central.append(c)
            offset += UInt32(local.count) + size
            count += 1
        }

        mutating func finish() throws {
            try out.write(central)
            var end = Data(Self.le32(0x0605_4b50))
            end += Self.le16(0) + Self.le16(0) + Self.le16(count) + Self.le16(count)
            end += Self.le32(UInt32(central.count)) + Self.le32(offset) + Self.le16(0)
            try out.write(end)
        }
    }

    final class ZipReader {
        struct Entry { let name: String; let method: UInt16; let compSize: Int; let size: Int; let localOffset: Int }
        private let fh: FileHandle
        private(set) var entries: [Entry] = []

        init(url: URL) throws {
            fh = try FileHandle(forReadingFrom: url)
            let total = Int(fh.seekToEndOfFile())
            let tailLen = min(total, 65_557)
            fh.seek(toFileOffset: UInt64(total - tailLen))
            let tail = fh.readData(ofLength: tailLen)
            guard let eocd = Self.lastIndex(of: [0x50, 0x4b, 0x05, 0x06], in: tail) else { throw Failure.damaged("no zip directory") }
            let count = Int(Self.u16(tail, eocd + 10)), dirSize = Int(Self.u32(tail, eocd + 12)), dirOff = Int(Self.u32(tail, eocd + 16))
            fh.seek(toFileOffset: UInt64(dirOff))
            let dir = fh.readData(ofLength: dirSize)
            var p = dir.startIndex
            for _ in 0..<count {
                guard p + 46 <= dir.endIndex, Self.u32(dir, p) == 0x0201_4b50 else { throw Failure.damaged("zip directory") }
                let method = Self.u16(dir, p + 10)
                let comp = Int(Self.u32(dir, p + 20)), size = Int(Self.u32(dir, p + 24))
                let nlen = Int(Self.u16(dir, p + 28)), xlen = Int(Self.u16(dir, p + 30)), clen = Int(Self.u16(dir, p + 32))
                let local = Int(Self.u32(dir, p + 42))
                let name = String(decoding: dir[(p + 46)..<(p + 46 + nlen)], as: UTF8.self)
                entries.append(Entry(name: name, method: method, compSize: comp, size: size, localOffset: local))
                p += 46 + nlen + xlen + clen
            }
        }

        deinit { try? fh.close() }

        func extract(_ e: Entry) throws -> Data {
            fh.seek(toFileOffset: UInt64(e.localOffset))
            let lh = fh.readData(ofLength: 30)
            guard lh.count == 30, Self.u32(lh, lh.startIndex) == 0x0403_4b50 else { throw Failure.damaged("zip entry") }
            let skip = Int(Self.u16(lh, lh.startIndex + 26)) + Int(Self.u16(lh, lh.startIndex + 28))
            fh.seek(toFileOffset: UInt64(e.localOffset + 30 + skip))
            let raw = fh.readData(ofLength: e.compSize)
            switch e.method {
            case 0: return raw
            case 8: return try Self.inflate(raw, size: e.size)
            default: throw Failure.damaged("zip method \(e.method)")
            }
        }

        /// Raw DEFLATE (COMPRESSION_ZLIB in Apple's Compression is raw deflate, no zlib header).
        static func inflate(_ data: Data, size: Int) throws -> Data {
            if size == 0 { return Data() }
            var out = Data(count: size)
            let n = out.withUnsafeMutableBytes { dst in
                data.withUnsafeBytes { src in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                              src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard n == size else { throw Failure.damaged("inflate") }
            return out
        }

        static func u16(_ d: Data, _ i: Int) -> UInt16 { UInt16(d[i]) | UInt16(d[i + 1]) << 8 }
        static func u32(_ d: Data, _ i: Int) -> UInt32 {
            UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24
        }
        static func lastIndex(of sig: [UInt8], in d: Data) -> Int? {
            guard d.count >= 22 else { return nil }
            var i = d.endIndex - 22
            while i >= d.startIndex {
                if d[i] == sig[0], d[i + 1] == sig[1], d[i + 2] == sig[2], d[i + 3] == sig[3] { return i }
                i -= 1
            }
            return nil
        }
    }
}
