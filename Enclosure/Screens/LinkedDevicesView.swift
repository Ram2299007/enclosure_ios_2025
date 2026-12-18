import SwiftUI
import AVFoundation

/// Web phase 2: "Linked devices" (three-dot menu). Shows the browsers linked to this account
/// (Enclosure Web), links a new one by scanning the QR code on web.enclosuremessenger.com, and logs
/// them out. After a link the last 3 months of chats are copied to the browser (HistorySync).
/// Same as Android LinkedDevicesActivity.
struct LinkedDevicesView: View {
    private static let base = "https://confidential.enclosuremessenger.com/"

    struct Device: Identifiable {
        let id: String       // "w12"
        let name: String
        let subtitle: String
    }

    @Environment(\.colorScheme) var colorScheme
    @State private var devices: [Device] = []
    @State private var loaded = false
    @State private var linking = false
    @State private var showScanner = false
    @State private var logoutTarget: Device?

    private var accent: Color { Color(hex: Constant.themeColor) }
    private var myUid: String { UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "" }

    var body: some View {
        ZStack {
            Color("background_color").ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 10) {
                        Image(systemName: "laptopcomputer")
                            .font(.system(size: 54, weight: .light))
                            .foregroundColor(accent)
                            .padding(.top, 24)
                        Text("Use Enclosure on your computer")
                            .font(.custom("Inter18pt-SemiBold", size: 18))
                            .foregroundColor(Color("TextColor"))
                            .multilineTextAlignment(.center)
                        Text("Open web.enclosuremessenger.com on your computer and scan the code shown there. Your messages stay end-to-end encrypted, and the last 3 months of chats are copied to it.")
                            .font(.custom("Inter18pt-Regular", size: 14))
                            .foregroundColor(Color(hex: "#78787A"))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 8)
                        Button(action: startScan) {
                            Text(linking ? "Linking…" : "Link a device")
                                .font(.custom("Inter18pt-SemiBold", size: 15))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(accent)
                                .cornerRadius(23)
                        }
                        .disabled(linking)
                        .padding(.top, 10)
                    }
                    .frame(maxWidth: .infinity)

                    Text("LINKED DEVICES")
                        .font(.custom("Inter18pt-SemiBold", size: 12))
                        .foregroundColor(Color(hex: "#78787A"))
                        .padding(.top, 32)
                        .padding(.bottom, 4)

                    if loaded && devices.isEmpty {
                        Text("No devices linked yet.")
                            .font(.custom("Inter18pt-Regular", size: 14))
                            .foregroundColor(Color(hex: "#78787A"))
                            .padding(.vertical, 12)
                    }
                    ForEach(devices) { d in
                        Button { logoutTarget = d } label: {
                            HStack(spacing: 16) {
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 22))
                                    .foregroundColor(accent)
                                    .frame(width: 28, height: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(d.name)
                                        .font(.custom("Inter18pt-SemiBold", size: 15))
                                        .foregroundColor(Color("TextColor"))
                                    Text(d.subtitle)
                                        .font(.custom("Inter18pt-Regular", size: 13))
                                        .foregroundColor(Color(hex: "#78787A"))
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
        .navigationTitle("Linked devices")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .background(NavigationGestureEnabler())
        .onAppear(perform: load)
        .fullScreenCover(isPresented: $showScanner) {
            QRScannerView { code in
                showScanner = false
                if let code = code { approve(code.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            .ignoresSafeArea()   // camera and mask fill the whole screen
            .preferredColorScheme(.dark)   // white status bar over the camera
        }
        .alert(logoutTarget?.name ?? "", isPresented: Binding(get: { logoutTarget != nil },
                                                               set: { if !$0 { logoutTarget = nil } })) {
            Button("Cancel", role: .cancel) { logoutTarget = nil }
            Button("Log out", role: .destructive) {
                if let d = logoutTarget { unlink(d.id) }
                logoutTarget = nil
            }
        } message: {
            Text("Log out of Enclosure on this device?")
        }
    }

    private func startScan() {
        #if targetEnvironment(simulator)
        // The Simulator has no camera: take the QR text from the clipboard (xcrun simctl pbcopy);
        // with no code there, the scanner screen opens (black, to check its layout).
        if let text = UIPasteboard.general.string, text.hasPrefix("enclosure-link:") {
            approve(text.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            showScanner = true
        }
        #else
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: showScanner = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    if ok { showScanner = true } else { Constant.showToast(message: "Allow camera access in Settings to scan the code.") }
                }
            }
        default: Constant.showToast(message: "Allow camera access in Settings to scan the code.")
        }
        #endif
    }

    /// The phone confirms the link; the browser picks up its session by itself.
    private func approve(_ qr: String) {
        // QR content made by the web page: enclosure-link:1:<link id>:<browser key id>
        let parts = qr.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "enclosure-link", parts[1] == "1",
              parts[2].range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
              parts[3].range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil else {
            Constant.showToast(message: "This is not an Enclosure Web code.")
            return
        }
        linking = true
        Self.post("link_approve", ["uid": myUid, "link_id": parts[2], "key_id": parts[3]]) { r in
            linking = false
            if let r = r, "\(r["success"] ?? "")" == "1", let device = r["device"] as? String {
                Constant.showToast(message: "Linked. Copying the last 3 months of chats…")
                HistorySync.start(device: device)
                load()
            } else {
                Constant.showToast(message: (r?["message"] as? String) ?? "No connection. Try again.")
            }
        }
    }

    private func load() {
        Self.post("linked_devices", ["uid": myUid]) { r in
            let rows = r?["data"] as? [[String: Any]] ?? []
            devices = rows.compactMap { d in
                guard let id = d["device"] as? String else { return nil }
                let name = (d["name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
                let seen = d["last_seen"] as? String ?? ""
                let sub = seen.isEmpty ? "Linked " + Self.when(d["linked_at"] as? String ?? "")
                                       : "Last active " + Self.when(seen)
                return Device(id: id, name: name.isEmpty ? "Browser" : name, subtitle: sub)
            }
            loaded = true
        }
    }

    private func unlink(_ device: String) {
        Self.post("unlink_device", ["uid": myUid, "device": device]) { r in
            Constant.showToast(message: r.map { "\($0["success"] ?? "")" == "1" } == true ? "Logged out." : "Could not log out. Try again.")
            load()
        }
    }

    /// POST to the API with the login session; nil when there is no answer. Calls back on main.
    private static func post(_ path: String, _ fields: [String: String], done: @escaping ([String: Any]?) -> Void) {
        var request = URLRequest(url: URL(string: base + path)!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(fields.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").utf8)
        request.addEnclosureSession()
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async { done(json) }
        }.resume()
    }

    /// "2026-12-16 04:50:00" (server time, UTC) as "16 Dec, 10:20 am" in this phone's time zone.
    private static func when(_ sql: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let d = f.date(from: sql) else { return "recently" }
        let out = DateFormatter()
        out.dateFormat = "d MMM, hh:mm a"
        return out.string(from: d)
    }
}

/// Full-screen camera that reads one QR code, then calls back (nil = closed).
struct QRScannerView: UIViewControllerRepresentable {
    let onResult: (String?) -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        let c = QRScannerController()
        c.onResult = onResult
        return c
    }

    func updateUIViewController(_ uiViewController: QRScannerController, context: Context) {}
}

final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onResult: ((String?) -> Void)?
    private let session = AVCaptureSession()
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        if let camera = AVCaptureDevice.default(for: .video),
           let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) {
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.qr]
            }
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
        }

        // WhatsApp-style: darkened around a rounded square with white corner marks, back + title
        // on top, the hint under the square.
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)

        let hint = UILabel()
        hint.text = "Scan the QR code shown on web.enclosuremessenger.com on your computer"
        hint.textColor = .white
        hint.font = UIFont(name: "Inter18pt-Medium", size: 15) ?? .systemFont(ofSize: 15, weight: .medium)
        hint.numberOfLines = 0
        hint.textAlignment = .center
        hint.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hint)

        let back = UIButton(type: .system)
        back.setImage(UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)), for: .normal)
        back.tintColor = .white
        back.accessibilityLabel = "Back"
        back.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        back.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(back)

        let title = UILabel()
        title.text = "Scan QR code"
        title.textColor = .white
        title.font = UIFont(name: "Inter18pt-SemiBold", size: 19) ?? .systemFont(ofSize: 19, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(title)

        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            back.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            back.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            back.widthAnchor.constraint(equalToConstant: 44),
            back.heightAnchor.constraint(equalToConstant: 44),
            title.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 6),
            hint.topAnchor.constraint(equalTo: view.centerYAnchor, constant: overlay.side / 2 + 28),
            hint.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hint.widthAnchor.constraint(equalToConstant: overlay.side + 16),
        ])
    }

    private let overlay = ScanOverlay(side: min(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * 0.72)

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.layer.sublayers?.compactMap { $0 as? AVCaptureVideoPreviewLayer }.forEach { $0.frame = view.bounds }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        DispatchQueue.global(qos: .userInitiated).async { [session] in session.startRunning() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        DispatchQueue.global(qos: .userInitiated).async { [session] in session.stopRunning() }
    }

    @objc private func closeTapped() { finish(nil) }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let code = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        finish(code)
    }

    private func finish(_ code: String?) {
        guard !finished else { return }
        finished = true
        onResult?(code)
    }
}

/// The dark mask with a rounded square hole and white corner marks (QRScannerController).
final class ScanOverlay: UIView {
    let side: CGFloat
    private let radius: CGFloat = 22, arm: CGFloat = 34

    init(side: CGFloat) {
        self.side = side
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        let hole = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let mask = UIBezierPath(rect: bounds)
        mask.append(UIBezierPath(roundedRect: hole, cornerRadius: radius))
        mask.usesEvenOddFillRule = true
        UIColor(white: 0, alpha: 0.6).setFill()
        mask.fill()

        let (l, t, r, b, rr) = (hole.minX, hole.minY, hole.maxX, hole.maxY, radius)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: l, y: t + arm)); p.addLine(to: CGPoint(x: l, y: t + rr))
        p.addQuadCurve(to: CGPoint(x: l + rr, y: t), controlPoint: CGPoint(x: l, y: t)); p.addLine(to: CGPoint(x: l + arm, y: t))
        p.move(to: CGPoint(x: r - arm, y: t)); p.addLine(to: CGPoint(x: r - rr, y: t))
        p.addQuadCurve(to: CGPoint(x: r, y: t + rr), controlPoint: CGPoint(x: r, y: t)); p.addLine(to: CGPoint(x: r, y: t + arm))
        p.move(to: CGPoint(x: r, y: b - arm)); p.addLine(to: CGPoint(x: r, y: b - rr))
        p.addQuadCurve(to: CGPoint(x: r - rr, y: b), controlPoint: CGPoint(x: r, y: b)); p.addLine(to: CGPoint(x: r - arm, y: b))
        p.move(to: CGPoint(x: l + arm, y: b)); p.addLine(to: CGPoint(x: l + rr, y: b))
        p.addQuadCurve(to: CGPoint(x: l, y: b - rr), controlPoint: CGPoint(x: l, y: b)); p.addLine(to: CGPoint(x: l, y: b - arm))
        p.lineWidth = 5
        p.lineCapStyle = .round
        UIColor.white.setStroke()
        p.stroke()
    }
}
