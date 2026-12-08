import SwiftUI
import StoreKit

// MARK: - PayView

struct PayView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var colorScheme
    @State private var themeColorHex: String = Constant.themeColor
    @State private var mainvectorTintColor: Color = Color(hex: "#01253B")

    // Premium state
    @State private var isPremiumUnlocked = false
    @State private var isExpired = false
    @State private var expiryDateString = ""
    @State private var remainingDays: Int = 0

    // Payment flow (App Store auto-renewing subscriptions)
    @State private var isPaymentLoading = false
    @State private var paymentErrorMessage: String? = nil
    @State private var infoMessage: String? = nil

    // Products from the App Store: the price shown is the App Store price for this Apple ID's
    // country; the server checks every purchase before premium unlocks.
    @State private var products: [String: Product] = [:]
    @State private var productsFailed = false
    @State private var selectedPlan = "y1"

    private var plans: [(plan: String, productId: String, months: Int, label: String)] {
        IAPProducts.premiumPlans.filter { products[$0.productId] != nil }
    }
    private var selectedEntry: (plan: String, productId: String, months: Int, label: String)? {
        plans.first { $0.plan == selectedPlan } ?? plans.last
    }
    private var selectedProduct: Product? { selectedEntry.flatMap { products[$0.productId] } }
    private var priceLabel: String { selectedProduct?.displayPrice ?? "" }
    private var billingInfo: String {
        guard let e = selectedEntry, selectedProduct != nil else { return "" }
        let every = e.months == 12 ? "year" : (e.months == 1 ? "month" : "\(e.months) months")
        return "\(priceLabel) every \(every). Renews automatically until you cancel. Cancel anytime in Settings › Apple ID › Subscriptions, at least 24 hours before the renewal date."
    }

    private var themeColor: Color {
        Color(hex: themeColorHex.isEmpty ? Constant.themeColor : themeColorHex)
    }

    private var backgroundTintColor: Color {
        colorScheme == .light ? Color("appThemeColor") : mainvectorTintColor
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    var body: some View {
        ZStack {
            Color("BackgroundColor")
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { hideKeyboard() }

            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        // Header banner
                        ZStack {
                            Image("pnglabel")
                                .resizable()
                                .renderingMode(.template)
                                .foregroundColor(themeColor)
                                .scaledToFill()
                                .frame(height: 50)
                                .clipped()
                            Text("Enclosure Exclusive Features")
                                .font(.custom("Inter18pt-Medium", size: 17))
                                .fontWeight(.bold)
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                        }
                        .frame(height: 50)
                        .padding(.top, 20)
                        .padding(.horizontal, 20)

                        Text("Make this app more valuable & premium")
                            .font(.custom("Inter18pt-Medium", size: 13))
                            .foregroundColor(Color("TextColor").opacity(0.6))
                            .padding(.top, 6)

                        featuresCard
                            .padding(.horizontal, 20)
                            .padding(.top, 20)

                        if isPremiumUnlocked && !expiryDateString.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Premium active until \(expiryDateString)")
                                    .font(.custom("Inter18pt-Medium", size: 14))
                                    .fontWeight(.bold)
                                Text("\(remainingDays) day\(remainingDays == 1 ? "" : "s") remaining")
                                    .font(.custom("Inter18pt-Medium", size: 12))
                                    .opacity(0.8)
                            }
                            .foregroundColor(.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.1)))
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                        }

                        if isExpired {
                            Text("⚠ Your premium has expired. Choose a plan to renew.")
                                .font(.custom("Inter18pt-Medium", size: 13))
                                .foregroundColor(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
                                .padding(.horizontal, 20)
                                .padding(.top, 12)
                        }

                        if !isPremiumUnlocked, !plans.isEmpty {
                            Text("Choose your plan")
                                .font(.custom("Inter18pt-Medium", size: 16))
                                .fontWeight(.bold)
                                .foregroundColor(Color("TextColor"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20)
                                .padding(.top, 24)

                            // Swipe pager: one big premium card per plan
                            TabView(selection: $selectedPlan) {
                                ForEach(plans, id: \.plan) { e in
                                    if let p = products[e.productId] {
                                        planCard(e, p)
                                            .padding(.horizontal, 20)
                                            .tag(e.plan)
                                    }
                                }
                            }
                            .tabViewStyle(.page(indexDisplayMode: .never))
                            .frame(height: 140)
                            .padding(.top, 12)

                            HStack(spacing: 6) {
                                ForEach(plans, id: \.plan) { e in
                                    let on = e.plan == selectedEntry?.plan
                                    Capsule()
                                        .fill(on ? themeColor : Color(hex: "#9EA6B9").opacity(0.35))
                                        .frame(width: on ? 22 : 8, height: 8)
                                        .onTapGesture { withAnimation { selectedPlan = e.plan } }
                                }
                            }
                            .animation(.easeInOut(duration: 0.2), value: selectedPlan)
                            .padding(.top, 12)
                        }
                    }
                    .padding(.bottom, 8)
                }

                // Bottom action area: always visible
                VStack(spacing: 0) {
                    if let info = infoMessage {
                        Text(info)
                            .font(.custom("Inter18pt-Medium", size: 13))
                            .foregroundColor(.green)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 6)
                    }

                    if let err = paymentErrorMessage {
                        Text(err)
                            .font(.custom("Inter18pt-Medium", size: 13))
                            .foregroundColor(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 6)
                    }

                    if !isPremiumUnlocked && !billingInfo.isEmpty {
                        Text(billingInfo)
                            .font(.custom("Inter18pt-Medium", size: 12))
                            .foregroundColor(Color("TextColor").opacity(0.55))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                    }

                    if isPremiumUnlocked {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.open.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Features Unlocked")
                                .font(.custom("Inter18pt-Medium", size: 16))
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(.green)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Color.green.opacity(0.12))
                        .cornerRadius(14)
                        .padding(.horizontal, 20)

                        Button("Manage subscription") { StoreManager.shared.showManageSubscriptions() }
                            .font(.custom("Inter18pt-Medium", size: 13))
                            .foregroundColor(themeColor)
                            .padding(.top, 12)
                            .padding(.bottom, 24)
                    } else {
                        Button(action: {
                            guard !isPaymentLoading else { return }
                            paymentErrorMessage = nil
                            startPayment()
                        }) {
                            ZStack {
                                if isPaymentLoading {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                        Text("Please wait…")
                                            .font(.custom("Inter18pt-Medium", size: 15))
                                            .foregroundColor(.white)
                                    }
                                } else {
                                    Text(selectedProduct == nil ? (productsFailed ? "Try again" : "Loading plans…")
                                         : (isExpired ? "Renew \(priceLabel)" : "Subscribe \(priceLabel)"))
                                        .font(.custom("Inter18pt-Medium", size: 16))
                                        .fontWeight(.semibold)
                                        .foregroundColor(.white)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(themeColor)
                            .cornerRadius(14)
                        }
                        .disabled(isPaymentLoading)
                        .padding(.horizontal, 20)

                        // Terms & Privacy Policy — required for App Store
                        HStack(spacing: 3) {
                            Text("By subscribing you agree to our")
                                .foregroundColor(Color("TextColor").opacity(0.45))
                            NavigationLink(destination: TermsAndConditionsView()) {
                                Text("Terms")
                                    .foregroundColor(themeColor)
                            }
                            Text("&")
                                .foregroundColor(Color("TextColor").opacity(0.45))
                            NavigationLink(destination: PrivacyPolicyView()) {
                                Text("Privacy Policy")
                                    .foregroundColor(themeColor)
                            }
                        }
                        .font(.custom("Inter18pt-Medium", size: 11))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 10)

                        Button("Restore purchases") { restorePurchases() }
                            .font(.custom("Inter18pt-Medium", size: 12))
                            .foregroundColor(themeColor)
                            .disabled(isPaymentLoading)
                            .padding(.top, 8)
                            .padding(.bottom, 20)
                    }
                }
                .padding(.top, 8)
            }
        }
        .navigationTitle("Pay")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .background(NavigationGestureEnabler())
        .onAppear {
            themeColorHex = Constant.themeColor
            mainvectorTintColor = getMainvectorTintColor(for: Constant.themeColor)
            checkPremiumStatus()       // immediate local display
            syncPremiumFromServer()    // update from server (works across devices)
            loadProducts()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ThemeColorUpdated"))) { _ in
            themeColorHex = Constant.themeColor
            mainvectorTintColor = getMainvectorTintColor(for: Constant.themeColor)
        }
    }

    // MARK: - Premium status check

    private func checkPremiumStatus() {
        let expiry = UserDefaults.standard.double(forKey: "premiumExpiryTimestamp")
        guard expiry > 0 else {
            isPremiumUnlocked = false
            isExpired = false
            return
        }
        let expiryDate = Date(timeIntervalSince1970: expiry)
        if Date() < expiryDate {
            isPremiumUnlocked = true
            isExpired = false
            let fmt = DateFormatter()
            fmt.dateStyle = .medium
            expiryDateString = fmt.string(from: expiryDate)
            let today     = Calendar.current.startOfDay(for: Date())
            let expiryDay = Calendar.current.startOfDay(for: expiryDate)
            remainingDays = Calendar.current.dateComponents([.day], from: today, to: expiryDay).day ?? 0
        } else {
            isPremiumUnlocked = false
            isExpired = true
            UserDefaults.standard.set(false, forKey: "premiumUnlocked")
        }
    }

    private func syncPremiumFromServer() {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { return }
        ApiService.shared.getPremiumStatus(uid: uid) { unlocked, expiryTimestamp in
            DispatchQueue.main.async {
                if unlocked && expiryTimestamp > 0 {
                    UserDefaults.standard.set(expiryTimestamp, forKey: "premiumExpiryTimestamp")
                    UserDefaults.standard.set(true, forKey: "premiumUnlocked")
                } else if !unlocked {
                    UserDefaults.standard.set(0, forKey: "premiumExpiryTimestamp")
                    UserDefaults.standard.set(false, forKey: "premiumUnlocked")
                }
                self.checkPremiumStatus()
            }
        }
    }

    // MARK: - Payment flow

    private func startPayment() {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { paymentErrorMessage = "Not logged in."; return }
        guard let product = selectedProduct else { loadProducts(); return }
        infoMessage = nil
        isPaymentLoading = true
        Task { @MainActor in
            defer { isPaymentLoading = false }
            switch await StoreManager.shared.purchase(product) {
            case .success(let tx, let signed):
                let r = await StoreManager.shared.verifyPremium(transaction: tx, signed: signed)
                if r.ok {
                    checkPremiumStatus()
                } else {
                    // Not finished: StoreKit gives it again at the next launch and it is retried.
                    paymentErrorMessage = r.message.isEmpty ? "Payment received, but the server could not confirm it yet. It will be applied automatically." : r.message
                }
            case .pending:
                infoMessage = "Purchase is waiting for approval. Premium unlocks as soon as it is approved."
            case .cancelled:
                break
            case .failed(let msg):
                paymentErrorMessage = msg
            }
        }
    }

    private func restorePurchases() {
        paymentErrorMessage = nil
        infoMessage = nil
        isPaymentLoading = true
        Task { @MainActor in
            let msg = await StoreManager.shared.restore()
            isPaymentLoading = false
            checkPremiumStatus()
            if !msg.isEmpty { infoMessage = msg }
        }
    }

    private func loadProducts() {
        productsFailed = false
        Task { @MainActor in
            let loaded = await StoreManager.shared.loadProducts(IAPProducts.premiumIds)
            products = loaded
            if loaded.isEmpty {
                productsFailed = true
                paymentErrorMessage = StoreManager.shared.loadErrorMessage()
            } else {
                paymentErrorMessage = nil
            }
        }
    }

    /// "What you get": the premium features, with Active / Locked status.
    private var featuresCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("WHAT YOU GET")
                    .font(.custom("Inter18pt-Medium", size: 11))
                    .fontWeight(.bold)
                    .kerning(0.9)
                    .foregroundColor(.white.opacity(0.7))
                Spacer()
                if isPremiumUnlocked {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.seal.fill")
                        Text("Active").fontWeight(.bold)
                    }
                    .font(.custom("Inter18pt-Medium", size: 12))
                    .foregroundColor(.green)
                } else {
                    Text("Locked")
                        .font(.custom("Inter18pt-Medium", size: 11))
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            featureRow(icon: "unlock", tint: true, title: "Sleep Lock", detail: "Keep your chats locked while you are away")
            featureRow(icon: "theme", tint: false, title: "Themes", detail: "Choose your own colour for the whole app")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(backgroundTintColor))
    }

    private func featureRow(icon: String, tint: Bool, title: String, detail: String) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(themeColor)
                if tint {
                    Image(icon).resizable().renderingMode(.template).foregroundColor(.white).scaledToFit().frame(width: 20, height: 20)
                } else {
                    Image(icon).resizable().scaledToFit().frame(width: 22, height: 22)
                }
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.custom("Inter18pt-Medium", size: 15))
                    .fontWeight(.bold)
                    .foregroundColor(.white)
                Text(detail)
                    .font(.custom("Inter18pt-Medium", size: 12))
                    .foregroundColor(.white.opacity(0.65))
            }
        }
    }

    /// One big premium card: theme gradient, App Store price, per-month price, savings badge.
    @ViewBuilder
    private func planCard(_ e: (plan: String, productId: String, months: Int, label: String), _ p: Product) -> some View {
        let perMonth = e.months > 1 ? "\(StoreManager.pricePer(p, units: e.months))/month" : ""
        let save: String = {
            guard e.months > 1, let m1 = products["premium_m1"], m1.price > 0 else { return "" }
            let ratio = (p.price / Decimal(e.months)) / m1.price
            let pct = Int((1 - NSDecimalNumber(decimal: ratio).doubleValue) * 100)
            return pct > 0 ? "Save \(pct)%" : ""
        }()
        let badge = e.plan == "y1" ? "BEST VALUE" : save.uppercased()
        let sub = perMonth.isEmpty ? "Renews every month"
            : (e.plan == "y1" && !save.isEmpty ? "\(perMonth)  ·  \(save)" : perMonth)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(e.label.uppercased())
                    .font(.custom("Inter18pt-Medium", size: 13))
                    .fontWeight(.bold)
                    .kerning(1)
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                if !badge.isEmpty {
                    Text(badge)
                        .font(.custom("Inter18pt-Medium", size: 10))
                        .fontWeight(.bold)
                        .kerning(0.6)
                        .foregroundColor(themeColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white))
                }
            }
            Text(p.displayPrice)
                .font(.custom("Inter18pt-Medium", size: 38))
                .fontWeight(.bold)
                .foregroundColor(.white)
                .padding(.top, 8)
            Text(sub)
                .font(.custom("Inter18pt-Medium", size: 13))
                .foregroundColor(.white.opacity(0.85))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(LinearGradient(colors: [themeColor, Color(hex: "#011224").opacity(0.55)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .background(RoundedRectangle(cornerRadius: 20).fill(themeColor))
        )
    }

    // MARK: - Theme helper

    private func getMainvectorTintColor(for themeColor: String) -> Color {
        switch themeColor.lowercased() {
        case "#ff0080": return Color(hex: "#4D0026")
        case "#00a3e9": return Color(hex: "#01253B")
        case "#7adf2a": return Color(hex: "#25430D")
        case "#ec0001": return Color(hex: "#470000")
        case "#16f3ff": return Color(hex: "#05495D")
        case "#ff8a00": return Color(hex: "#663700")
        case "#7f7f7f": return Color(hex: "#2B3137")
        case "#d9b845": return Color(hex: "#413815")
        case "#346667": return Color(hex: "#1F3D3E")
        case "#9846d9": return Color(hex: "#2d1541")
        case "#a81010": return Color(hex: "#430706")
        default:        return Color(hex: "#01253B")
        }
    }
}


#Preview {
    PayView()
}
