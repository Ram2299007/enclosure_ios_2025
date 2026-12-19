import AuthenticationServices
import CryptoKit
import SwiftUI
import UIKit

/// Google and Apple sign-in. The server checks the ID token and answers with our own session.
/// Google runs in the system sign-in sheet (OAuth code + PKCE), so no Google SDK is needed.
final class SocialAuth: NSObject, ObservableObject {
    enum Next { case verifyNumber, home }

    @Published var busy = false
    @Published var next: Next?

    private static let googleClientId = "991229033071-g3ufhnmfvdsf1ufu730jb3kd65sdleac.apps.googleusercontent.com"
    private static let googleScheme = "com.googleusercontent.apps.991229033071-g3ufhnmfvdsf1ufu730jb3kd65sdleac"

    private var webSession: ASWebAuthenticationSession?
    private var appleNonce = ""

    // MARK: - "Verify my number" while signed in

    private static let linkingKey = "SOCIAL_LINK_NUMBER"
    /// True while the phone-number screens add a number to this account instead of logging in.
    static var isLinking: Bool {
        get { UserDefaults.standard.bool(forKey: linkingKey) && !sessionToken.isEmpty }
        set { UserDefaults.standard.set(newValue, forKey: linkingKey) }
    }
    static var hasNumber: Bool { !(UserDefaults.standard.string(forKey: Constant.PHONE_NUMBERKEY) ?? "").isEmpty }
    private static var sessionToken: String { UserDefaults.standard.string(forKey: "SESSION_TOKEN") ?? "" }

    // MARK: - Helpers

    private static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func random() -> String {
        var g = SystemRandomNumberGenerator()
        return base64url(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &g) }))
    }

    private static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func form(_ p: [String: String]) -> Data {
        let ok = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(p.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }.joined(separator: "&").utf8)
    }

    private static func post(_ url: String, _ p: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        r.timeoutInterval = 30
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = form(p)
        let (d, _) = try await URLSession.shared.data(for: r)
        return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    @MainActor private func fail(_ message: String) {
        busy = false
        Constant.showToast(message: message)
    }

    // MARK: - Apple

    @MainActor func apple() {
        busy = true
        appleNonce = Self.random()
        let r = ASAuthorizationAppleIDProvider().createRequest()
        r.requestedScopes = [.fullName, .email]
        r.nonce = Self.sha256Hex(appleNonce)
        let c = ASAuthorizationController(authorizationRequests: [r])
        c.delegate = self
        c.presentationContextProvider = self
        c.performRequests()
    }

    // MARK: - Google

    @MainActor func google() {
        busy = true
        let nonce = Self.random(), verifier = Self.random(), state = Self.random()
        let redirect = Self.googleScheme + ":/oauth2redirect"
        var u = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        u.queryItems = [
            .init(name: "client_id", value: Self.googleClientId),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid email profile"),
            .init(name: "state", value: state),
            .init(name: "nonce", value: Self.sha256Hex(nonce)),
            .init(name: "code_challenge", value: Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "prompt", value: "select_account"),
        ]
        let s = ASWebAuthenticationSession(url: u.url!, callbackURLScheme: Self.googleScheme) { [weak self] url, error in
            Task { @MainActor in
                guard let self else { return }
                self.webSession = nil
                if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin { self.busy = false; return }
                let q = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                let value = { (n: String) in q.first { $0.name == n }?.value }
                guard value("state") == state, let code = value("code") else {
                    self.fail("Google sign-in failed. Please try again.")
                    return
                }
                do {
                    let t = try await Self.post("https://oauth2.googleapis.com/token", [
                        "client_id": Self.googleClientId, "code": code, "code_verifier": verifier,
                        "grant_type": "authorization_code", "redirect_uri": redirect,
                    ])
                    guard let id = t["id_token"] as? String else {
                        self.fail("Google sign-in failed. Please try again.")
                        return
                    }
                    await self.login(["provider": "google", "id_token": id, "nonce": nonce])
                } catch {
                    self.fail("Could not reach Google. Please try again.")
                }
            }
        }
        s.presentationContextProvider = self
        webSession = s
        if !s.start() { fail("Google sign-in failed. Please try again.") }
    }

    // MARK: - Our server

    @MainActor private func login(_ base: [String: String]) async {
        let d = UserDefaults.standard
        let saved = d.string(forKey: Constant.FCM_TOKEN) ?? ""
        var p = base
        p["f_token"] = saved.isEmpty ? "apns_missing" : saved   // replaced once APNs is ready
        p["voip_token"] = VoIPPushManager.shared.getVoIPToken() ?? ""
        p["device_id"] = UIDevice.current.identifierForVendor?.uuidString ?? "unknown"
        p["phone_id"] = p["device_id"]
        do {
            let r = try await Self.post(Constant.baseURL + "social_login", p)
            guard "\(r["error_code"] ?? "")" == "200", let u = (r["data"] as? [[String: Any]])?.first,
                  let session = u["session_token"] as? String, !session.isEmpty else {
                fail(r["message"] as? String ?? "Sign-in failed. Please try again.")
                return
            }
            let phone = u["mobile_no"] as? String ?? ""
            d.set("\(u["uid"] ?? "0")", forKey: Constant.UID_KEY)
            d.set(phone, forKey: Constant.PHONE_NUMBERKEY)
            d.set(u["f_token"] as? String ?? "", forKey: Constant.FCM_TOKEN)
            d.set(session, forKey: "SESSION_TOKEN")
            E2EKeys.clearPublished()   // new login: put our key on the server again
            d.set("2", forKey: Constant.DEVICE_TYPE_KEY)
            d.set(Constant.loggedInKey, forKey: Constant.loggedInKey)
            Self.isLinking = false
            InboxClient.shared.start()
            busy = false
            next = phone.isEmpty ? .verifyNumber : .home
        } catch {
            fail("Could not reach Enclosure. Please try again.")
        }
    }
}

extension SocialAuth: ASAuthorizationControllerDelegate {
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization a: ASAuthorization) {
        Task { @MainActor in
            guard let c = a.credential as? ASAuthorizationAppleIDCredential, let d = c.identityToken,
                  let id = String(data: d, encoding: .utf8) else {
                fail("Apple sign-in failed. Please try again.")
                return
            }
            // Apple gives the name only on the first sign-in; the server keeps it, so the app never asks for it
            // (App Review 4.0, Sign in with Apple).
            let name = c.fullName.map { PersonNameComponentsFormatter().string(from: $0) }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            await login(["provider": "apple", "id_token": id, "nonce": appleNonce, "full_name": name])
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        Task { @MainActor in
            if (error as? ASAuthorizationError)?.code == .canceled { busy = false }
            else { fail("Apple sign-in failed. Please try again.") }
        }
    }
}

extension SocialAuth: ASAuthorizationControllerPresentationContextProviding, ASWebAuthenticationPresentationContextProviding {
    private var window: UIWindow {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? UIWindow()
    }
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}
