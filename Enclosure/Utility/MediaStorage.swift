import Foundation
import FirebaseAuth
import UniformTypeIdentifiers

/// Chat media storage on Oracle Object Storage, with the same call shape as the
/// Firebase Storage code it replaces:
///
///     let ref = MediaStorage.reference().child(storagePath)
///     ref.putData(data, metadata: metadata) { _, error in
///         ref.downloadURL { url, error in ... }
///     }
///
/// `putData` asks the call server for a 10-minute signed upload URL (Firebase ID token
/// auth) and PUTs the bytes straight into a private bucket. `downloadURL` then returns a
/// stable link https://turn.enclosuremessenger.com/m/<region>-<id>.<ext>, which redirects
/// to a short-lived signed download URL. Objects are deleted after 30 days.
/// Completion handlers run on the main queue, as Firebase's do.
enum MediaStorage {
    static func reference() -> MediaStorageReference { MediaStorageReference(path: "") }
}

/// Upload options; only the MIME type is used.
final class MediaStorageMetadata {
    var contentType: String?
}

enum MediaStorageError: LocalizedError {
    case notSignedIn
    case notUploaded
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Not signed in"
        case .notUploaded: return "File has not been uploaded yet"
        case .server(let message): return message
        }
    }
}

final class MediaStorageReference {
    private static let apiURL = URL(string: "https://turn.enclosuremessenger.com/api/media/upload-url")!

    let path: String
    private var uploadedURL: URL?

    init(path: String) {
        self.path = path
    }

    func child(_ name: String) -> MediaStorageReference {
        MediaStorageReference(path: path.isEmpty ? name : "\(path)/\(name)")
    }

    /// Uploads `data`. `metadata.contentType` is used when set; otherwise it is inferred
    /// from the path's extension.
    func putData(_ data: Data, metadata: MediaStorageMetadata? = nil,
                 completion: ((MediaStorageMetadata?, Error?) -> Void)? = nil) {
        let ext = Self.fileExtension(of: path)
        let contentType = metadata?.contentType
            ?? UTType(filenameExtension: ext)?.preferredMIMEType
            ?? "application/octet-stream"

        func finish(_ error: Error?) {
            DispatchQueue.main.async { completion?(error == nil ? metadata : nil, error) }
        }

        guard let user = Auth.auth().currentUser else { return finish(MediaStorageError.notSignedIn) }
        user.getIDToken { token, error in
            guard let token = token, error == nil else {
                return finish(error ?? MediaStorageError.notSignedIn)
            }
            var components = URLComponents(url: Self.apiURL, resolvingAgainstBaseURL: false)!
            components.queryItems = [
                URLQueryItem(name: "contentType", value: contentType),
                URLQueryItem(name: "size", value: String(data.count)),
                URLQueryItem(name: "ext", value: ext),
            ]
            var request = URLRequest(url: components.url!, timeoutInterval: 20)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: request) { body, response, error in
                guard error == nil,
                      let http = response as? HTTPURLResponse,
                      let body = body else {
                    return finish(error ?? MediaStorageError.server("upload-url: no response"))
                }
                guard http.statusCode == 200,
                      let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let uploadString = json["uploadUrl"] as? String, let uploadURL = URL(string: uploadString),
                      let linkString = json["url"] as? String, let link = URL(string: linkString) else {
                    let text = String(data: body, encoding: .utf8) ?? ""
                    return finish(MediaStorageError.server("upload-url HTTP \(http.statusCode) \(text)"))
                }
                var put = URLRequest(url: uploadURL, timeoutInterval: 300)
                put.httpMethod = "PUT"
                put.setValue(contentType, forHTTPHeaderField: "Content-Type")
                URLSession.shared.uploadTask(with: put, from: data) { putBody, putResponse, putError in
                    if let putError = putError { return finish(putError) }
                    guard let putHTTP = putResponse as? HTTPURLResponse, (200..<300).contains(putHTTP.statusCode) else {
                        let code = (putResponse as? HTTPURLResponse)?.statusCode ?? -1
                        let text = putBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        return finish(MediaStorageError.server("upload HTTP \(code) \(text)"))
                    }
                    self.uploadedURL = link
                    NSLog("✅ [MediaStorage] Uploaded \(data.count) bytes -> \(link.absoluteString)")
                    finish(nil)
                }.resume()
            }.resume()
        }
    }

    /// The stable link of the uploaded file. Call after `putData` succeeds.
    func downloadURL(completion: @escaping (URL?, Error?) -> Void) {
        let url = uploadedURL
        DispatchQueue.main.async {
            if let url = url { completion(url, nil) } else { completion(nil, MediaStorageError.notUploaded) }
        }
    }

    private static func fileExtension(of path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext.range(of: "^[a-z0-9]{1,8}$", options: .regularExpression) != nil ? ext : "bin"
    }
}

/// Media is deleted 30 days after upload, so a link forwarded on day 29 would break a day
/// later for the new recipient. Before forwarding, ask the server for a link with a fresh
/// 30 days (it copies media older than 15 days inside Object Storage; same as Android's
/// MediaUploader.refreshLinkSync).
enum MediaLinkRefresher {
    static let linkPrefix = "https://turn.enclosuremessenger.com/m/"
    private static let refreshURL = URL(string: "https://turn.enclosuremessenger.com/api/media/refresh")!

    enum Outcome {
        case link(String)   // fresh or unchanged link
        case expired        // media already deleted
    }

    /// Error for a non-2xx download response; media links that are gone get a clear message.
    static func httpError(_ response: URLResponse?, url: URL) -> Error? {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return nil }
        if (http.statusCode == 404 || http.statusCode == 410) && url.absoluteString.hasPrefix(linkPrefix) {
            return NSError(domain: "DownloadError", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: "This media is no longer available (older than 30 days)"])
        }
        return NSError(domain: "DownloadError", code: http.statusCode, userInfo: [
            NSLocalizedDescriptionKey: "Download failed (HTTP \(http.statusCode))"])
    }

    /// Non-media links and network problems give the link back unchanged.
    /// Completion runs on the main queue.
    static func refresh(_ link: String?, completion: @escaping (Outcome) -> Void) {
        let done: (Outcome) -> Void = { outcome in DispatchQueue.main.async { completion(outcome) } }
        guard let link = link, link.hasPrefix(linkPrefix),
              var components = URLComponents(url: refreshURL, resolvingAgainstBaseURL: false) else {
            return done(.link(link ?? ""))
        }
        guard let user = Auth.auth().currentUser else { return done(.link(link)) }
        components.queryItems = [URLQueryItem(name: "url", value: link)]
        user.getIDToken { token, _ in
            guard let token = token, let url = components.url else { return done(.link(link)) }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: request) { data, response, _ in
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                if status == 410 { return done(.expired) }
                guard status == 200, let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let fresh = json["url"] as? String else { return done(.link(link)) }
                done(.link(fresh))
            }.resume()
        }
    }

    /// Refreshes document, thumbnail and multi-image links of each message. Messages whose
    /// main media has expired are dropped; `expired` counts them. Completion on main queue.
    static func refreshForForward(_ messages: [ChatMessage],
                                  completion: @escaping (_ refreshed: [ChatMessage], _ expired: Int) -> Void) {
        var results = messages.map { Optional($0) }
        let group = DispatchGroup()
        for index in messages.indices {
            let message = messages[index]
            group.enter()
            refresh(message.document) { outcome in
                switch outcome {
                case .expired: results[index] = nil
                case .link(let link): results[index]?.document = link
                }
                group.leave()
            }
            if let thumb = message.thumbnail, thumb.hasPrefix(linkPrefix) {
                group.enter()
                refresh(thumb) { outcome in
                    if case .link(let link) = outcome { results[index]?.thumbnail = link }
                    group.leave()
                }
            }
            for (i, item) in (message.selectionBunch ?? []).enumerated() where item.imgUrl.hasPrefix(linkPrefix) {
                group.enter()
                refresh(item.imgUrl) { outcome in
                    switch outcome {
                    case .expired: results[index] = nil
                    case .link(let link): results[index]?.selectionBunch?[i].imgUrl = link
                    }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            let kept = results.compactMap { $0 }
            completion(kept, messages.count - kept.count)
        }
    }
}
