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
