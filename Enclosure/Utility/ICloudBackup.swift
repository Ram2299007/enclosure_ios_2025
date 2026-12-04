import Foundation
import Security
import BackgroundTasks
import Network

/// #12 iCloud chat backup, like WhatsApp on iPhone (Android does the same with Google Drive,
/// Utils/DriveBackup.java). One file per Enclosure account in the app's own iCloud container:
///
///     iCloud.com.enclosure / Backups / enclosure_backup_<uid>.encbak
///
/// The folder is outside "Documents", so it does not show in the Files app (the user asked for
/// a hidden folder on Android too). The file is the normal ChatBackup v2 format: encrypted on the
/// phone with the backup key, which is unlocked by the user's password or 64-digit recovery code.
/// The backup key is kept in this phone's keychain (this device only) so automatic backups need
/// no password; a new phone gets it back by opening the backup with the password or code.
enum ICloudBackup {
    static let containerId = "iCloud.com.enclosure"
    static let taskId = "com.enclosure.icloudbackup"

    enum Frequency: Int, CaseIterable, Identifiable {
        case manual = 0, daily = 1, weekly = 2, monthly = 3, never = 4
        var id: Int { rawValue }
        /// Automatic backups off (Never or by hand only).
        var isAutomatic: Bool { self != .manual && self != .never }
        var title: String {
            switch self {
            case .never: return "Never"
            case .manual: return "Only when I tap \"Back up\""
            case .daily: return "Daily"
            case .weekly: return "Weekly"
            case .monthly: return "Monthly"
            }
        }
        var period: TimeInterval {
            switch self {
            case .manual, .never: return .infinity
            case .daily: return 86_400
            case .weekly: return 7 * 86_400
            case .monthly: return 30 * 86_400
            }
        }
    }

    struct Info { let url: URL; let size: Int64; let date: Date? }

    enum Failure: Error, LocalizedError {
        case notSignedIn, noContainer, noKey, notFound, download(String)
        var errorDescription: String? {
            switch self {
            case .notSignedIn: return "Sign in to iCloud in the iPhone Settings and turn on iCloud Drive."
            case .noContainer: return "iCloud is not available for Enclosure right now."
            case .noKey: return "Create a backup password first."
            case .notFound: return "There is no Enclosure backup in iCloud."
            case .download(let s): return "Couldn't download the backup from iCloud (\(s))."
            }
        }
    }

    // MARK: - Settings

    private static let d = UserDefaults.standard
    private static let kFreq = "ENCBAK_freq", kVideos = "ENCBAK_videos", kHeader = "ENCBAK_header"
    private static let kLastAt = "ENCBAK_last_at", kLastSize = "ENCBAK_last_size", kLastMsgs = "ENCBAK_last_messages"
    private static let kLastMedia = "ENCBAK_last_media", kRestoreDone = "ENCBAK_restore_done_"

    static var frequency: Frequency {
        // Default Never, like Android (DriveBackup.FREQ_NEVER) until the first backup.
        get { d.object(forKey: kFreq) == nil ? .never : (Frequency(rawValue: d.integer(forKey: kFreq)) ?? .never) }
        set { d.set(newValue.rawValue, forKey: kFreq); schedule() }
    }
    static var includeVideos: Bool {
        get { d.object(forKey: kVideos) as? Bool ?? false }
        set { d.set(newValue, forKey: kVideos) }
    }
    static var lastBackupAt: Date? {
        let t = d.double(forKey: kLastAt)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }
    static var lastBackupSize: Int64 { Int64(d.double(forKey: kLastSize)) }
    static var lastCounts: (messages: Int, media: Int) { (d.integer(forKey: kLastMsgs), d.integer(forKey: kLastMedia)) }

    static var uid: String { UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "" }
    static var fileName: String { "enclosure_backup_\(uid).encbak" }

    /// Signed in to iCloud (with iCloud Drive on) on this phone.
    static var isSignedIn: Bool { FileManager.default.ubiquityIdentityToken != nil }

    // MARK: - Backup key (keychain, this device only) + v2 header (defaults; it holds only wrapped keys)

    private static let keyService = "com.enclosure.backup"
    private static let keyAccount = "backup_key"

    static var hasKey: Bool { loadKey() != nil && header != nil }

    static var header: [String: Any]? {
        d.string(forKey: kHeader).flatMap { LocalMessageStore.dict($0) }
    }

    private static func loadKey() -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keyService,
                                kSecAttrAccount as String: keyAccount, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data, data.count == 32 else { return nil }
        return data
    }

    static func store(key: Data, header h: [String: Any]) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keyService,
                                   kSecAttrAccount as String: keyAccount]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = key
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
        d.set(LocalMessageStore.json(h), forKey: kHeader)
    }

    /// First backup: makes the backup key from the password; returns the recovery code to show once.
    static func setPassword(_ password: String) throws -> String {
        let (key, h, code) = try ChatBackup.newKey(password: password)
        store(key: key, header: h)
        return code
    }

    /// New password, same key and recovery code (old backups keep their old password).
    static func changePassword(_ password: String) throws {
        guard password.count >= ChatBackup.minPassword else { throw ChatBackup.Failure.io("Password too short") }
        guard let key = loadKey(), let h = header else { throw Failure.noKey }
        store(key: key, header: try ChatBackup.replaceSlot(h, kind: "password", secret: password, backupKey: key))
    }

    /// A new recovery code for the next backups (the old one stops working for them).
    static func newRecoveryCode() throws -> String {
        guard let key = loadKey(), let h = header else { throw Failure.noKey }
        let code = ChatBackup.newRecoveryCode()
        store(key: key, header: try ChatBackup.replaceSlot(h, kind: "code", secret: code, backupKey: key))
        return code
    }

    // MARK: - iCloud container (call off the main thread: the first lookup can block)

    static func folder() throws -> URL {
        guard isSignedIn else { throw Failure.notSignedIn }
        guard let c = FileManager.default.url(forUbiquityContainerIdentifier: containerId) else { throw Failure.noContainer }
        let dir = c.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Back up

    private static let lock = NSLock()
    private static var running = false

    /// Makes a backup with the stored key and puts it in iCloud (replacing the previous one). Blocking.
    @discardableResult
    static func backupNow() throws -> ChatBackup.Result {
        guard !uid.isEmpty else { throw ChatBackup.Failure.io("Not signed in to Enclosure") }
        guard let key = loadKey(), let h = header else { throw Failure.noKey }
        lock.lock()
        if running { lock.unlock(); throw ChatBackup.Failure.io("A backup is already running") }
        running = true
        lock.unlock()
        defer { lock.lock(); running = false; lock.unlock() }

        let dest = try folder().appendingPathComponent(fileName)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".encbak")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let r = try ChatBackup.create(key: key, header: h, includeMedia: true, includeVideos: includeVideos, to: tmp)

        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: dest, options: .forReplacing, error: &coordError) { url in
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
                } else {
                    try FileManager.default.copyItem(at: tmp, to: url)
                }
            } catch { writeError = error }
        }
        if let e = coordError ?? writeError as NSError? { throw ChatBackup.Failure.io("Couldn't save to iCloud: \(e.localizedDescription)") }

        let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        d.set(Date().timeIntervalSince1970, forKey: kLastAt)
        d.set(Double(size), forKey: kLastSize)
        d.set(r.messages, forKey: kLastMsgs)
        d.set(r.media, forKey: kLastMedia)
        if frequency == .never { d.set(Frequency.manual.rawValue, forKey: kFreq) }   // backed up once: by hand from now (Android same)
        schedule()
        return r
    }

    // MARK: - Upload state

    /// Why the last backup is not in iCloud yet (nil when it uploaded or is still uploading normally).
    /// Waits up to `wait` seconds for iCloud to either finish or report an error. Call off the main thread.
    static func uploadProblem(wait: TimeInterval = 0) -> String? {
        guard isSignedIn, let dir = try? folder() else { return nil }
        var url = dir.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let end = Date().addingTimeInterval(wait)
        repeat {
            url.removeAllCachedResourceValues()
            let v = try? url.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey])
            if v?.ubiquitousItemIsUploaded == true { return nil }
            if let e = v?.ubiquitousItemUploadingError {
                let text = "\(e.localizedDescription) \((e.userInfo[NSUnderlyingErrorKey] as? NSError)?.localizedDescription ?? "")".lowercased()
                if e.code == NSUbiquitousFileUbiquityServerNotAvailable || text.contains("quota") {
                    return "Your iCloud storage is full, so this backup is only on this iPhone. Free up iCloud space or upgrade your iCloud plan, then tap Back up again."
                }
                return "This backup is not in iCloud yet: \(e.localizedDescription)"
            }
            if Date() >= end { break }
            Thread.sleep(forTimeInterval: 1)
        } while true
        return nil
    }

    // MARK: - Find / restore

    /// Looks for this account's backup in iCloud (also files not downloaded to this phone yet).
    static func find(timeout: TimeInterval = 20, completion: @escaping (Result<Info?, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do { _ = try folder() } catch { DispatchQueue.main.async { completion(.failure(error)) }; return }
            let name = fileName
            DispatchQueue.main.async {
                let q = NSMetadataQuery()
                q.searchScopes = [NSMetadataQueryUbiquitousDataScope]
                q.predicate = NSPredicate(format: "%K == %@", NSMetadataItemFSNameKey, name)
                var finished = false
                var token: NSObjectProtocol?
                func finish(_ r: Result<Info?, Error>) {
                    guard !finished else { return }
                    finished = true
                    q.stop()
                    if let t = token { NotificationCenter.default.removeObserver(t) }
                    completion(r)
                }
                token = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q, queue: .main) { _ in
                    q.disableUpdates()
                    let items = (0..<q.resultCount).compactMap { q.result(at: $0) as? NSMetadataItem }
                    let infos = items.compactMap { it -> Info? in
                        guard let url = it.value(forAttribute: NSMetadataItemURLKey) as? URL else { return nil }
                        let size = (it.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber)?.int64Value ?? 0
                        return Info(url: url, size: size, date: it.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date)
                    }
                    finish(.success(infos.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }))
                }
                if !q.start() { finish(.failure(Failure.noContainer)); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(.success(nil)) }
            }
        }
    }

    /// Downloads (if needed) and restores the backup with the password or recovery code; then keeps
    /// the backup key so the next automatic backups go on without asking. Blocking.
    static func restore(_ info: Info, secret: String, progress: ((String) -> Void)? = nil) throws -> ChatBackup.Result {
        let url = info.url
        let fm = FileManager.default
        if (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) != .current {
            do { try fm.startDownloadingUbiquitousItem(at: url) } catch { throw Failure.download(error.localizedDescription) }
            let start = Date()
            while true {
                var u = url
                u.removeAllCachedResourceValues()
                let v = try? u.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey])
                if v?.ubiquitousItemDownloadingStatus == .current { break }
                if let e = v?.ubiquitousItemDownloadingError { throw Failure.download(e.localizedDescription) }
                if Date().timeIntervalSince(start) > 30 * 60 { throw Failure.download("timed out") }
                progress?("Downloading from iCloud...")
                Thread.sleep(forTimeInterval: 1)
            }
        }
        var coordError: NSError?
        var result: Swift.Result<ChatBackup.Result, Error> = .failure(ChatBackup.Failure.io("Can't read the file"))
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            progress?("Restoring your messages and media... keep the app open.")
            result = Swift.Result {
                try ChatBackup.restore(from: u, password: secret) { key, h in
                    if (h["v"] as? Int) == 2 { store(key: key, header: h) }   // v1 files: ask for a password at next backup
                }
            }
        }
        if let e = coordError { throw ChatBackup.Failure.io(e.localizedDescription) }
        let r = try result.get()
        if frequency == .never { frequency = .daily }   // like WhatsApp after a restore (Android same)
        return r
    }

    // MARK: - After login (like Android RestoreBackupActivity.maybeShow)

    /// True once per account on this phone, when there are no chats yet: offer a restore.
    static func shouldOfferRestore() -> Bool {
        let u = uid
        guard !u.isEmpty, !d.bool(forKey: kRestoreDone + u) else { return false }
        if !LocalMessageStore.shared.isEmpty() { markRestoreOffered(); return false }
        return true
    }

    static func markRestoreOffered() {
        let u = uid
        if !u.isEmpty { d.set(true, forKey: kRestoreDone + u) }
    }

    // MARK: - Automatic backups (BGProcessingTask, Wi-Fi only)

    static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: nil) { task in
            handle(task as! BGProcessingTask)
        }
    }

    static func schedule() {
        let f = frequency
        guard f.isAutomatic, hasKey else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskId)
            return
        }
        let req = BGProcessingTaskRequest(identifier: taskId)
        req.requiresNetworkConnectivity = true
        req.requiresExternalPower = false
        let due = (lastBackupAt ?? .distantPast).addingTimeInterval(f.period)
        req.earliestBeginDate = max(due, Date().addingTimeInterval(15 * 60))
        do { try BGTaskScheduler.shared.submit(req) } catch { NSLog("[ICloudBackup] schedule failed: \(error)") }
    }

    static var isDue: Bool {
        let f = frequency
        guard f.isAutomatic, hasKey, !uid.isEmpty else { return false }
        return Date().timeIntervalSince(lastBackupAt ?? .distantPast) >= f.period
    }

    private static func onWiFi() -> Bool {
        let monitor = NWPathMonitor()
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        monitor.pathUpdateHandler = { p in ok = p.status == .satisfied && !p.isExpensive && !p.isConstrained; sem.signal() }
        monitor.start(queue: DispatchQueue(label: "ICloudBackup.path"))
        _ = sem.wait(timeout: .now() + 3)
        monitor.cancel()
        return ok
    }

    private static func handle(_ task: BGProcessingTask) {
        schedule()   // the next one
        guard isDue, isSignedIn else { task.setTaskCompleted(success: true); return }
        let work = DispatchWorkItem {
            guard onWiFi() else { task.setTaskCompleted(success: true); return }
            do {
                try backupNow()
                task.setTaskCompleted(success: true)
            } catch {
                NSLog("[ICloudBackup] automatic backup failed: \(error.localizedDescription)")
                task.setTaskCompleted(success: false)
            }
        }
        task.expirationHandler = { work.cancel() }
        DispatchQueue.global(qos: .utility).async(execute: work)
    }
}
