import SwiftUI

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

    // Payment flow
    @State private var isPaymentLoading = false
    @State private var showNativePayment = false
    @State private var pendingSessionId = ""
    @State private var pendingOrderId = ""
    @State private var paymentErrorMessage: String? = nil

    // Plans come from the server (get_premium_plans): the price depends on the country of the
    // user's verified phone number and is decided by the server, never by the app.
    @State private var plans: [[String: Any]]? = nil
    @State private var plansFailed = false
    @State private var selectedPlan = "y1"

    private var selectedPlanInfo: [String: Any]? {
        guard let plans = plans, !plans.isEmpty else { return nil }
        return plans.first { ($0["id"] as? String) == selectedPlan } ?? plans.last
    }
    private var priceLabel: String { selectedPlanInfo?["price"] as? String ?? "" }
    private var billingInfo: String {
        guard let p = selectedPlanInfo else { return "" }
        let label = (p["label"] as? String ?? "").lowercased()
        return "\(priceLabel) one-time payment. Premium for \(label). No auto-renewal."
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
                .padding(.top, 60)
                .padding(.horizontal, 20)

                Spacer()

                // Features card — centered on screen
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Sleep Lock")
                            .font(.custom("Inter18pt-Medium", size: 14))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 25)
                            .padding(.top, 23)
                        Text("Themes")
                            .font(.custom("Inter18pt-Medium", size: 14))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 25)
                            .padding(.top, 16)
                        Spacer()
                    }
                    .frame(width: 223, height: 100, alignment: .leading)
                    .background(backgroundTintColor)
                    .cornerRadius(8)

                    VStack(spacing: 6) {
                        Spacer()
                        if isPremiumUnlocked {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundColor(.green)
                                .font(.system(size: 22))
                            Text("Active")
                                .font(.custom("Inter18pt-Medium", size: 11))
                                .foregroundColor(.green)
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color("TextColor"))
                                    .frame(width: 22, height: 22)
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color("TextColor"), lineWidth: 2))
                                Image(systemName: "checkmark")
                                    .foregroundColor(colorScheme == .dark ? .black : Color(red: 0xF6/255, green: 0xF7/255, blue: 0xFF/255))
                                    .font(.system(size: 12, weight: .bold))
                            }
                            .padding(.leading, 14)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
                }
                .padding(.horizontal, 20)

                // Expiry / renewal info
                if isPremiumUnlocked && !expiryDateString.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "calendar")
                                .font(.system(size: 12))
                                .foregroundColor(.green.opacity(0.8))
                            Text("Premium active until \(expiryDateString)")
                                .font(.custom("Inter18pt-Medium", size: 13))
                                .foregroundColor(.green.opacity(0.8))
                        }
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                                .font(.system(size: 12))
                                .foregroundColor(.green.opacity(0.6))
                            Text("\(remainingDays) day\(remainingDays == 1 ? "" : "s") remaining")
                                .font(.custom("Inter18pt-Medium", size: 12))
                                .foregroundColor(.green.opacity(0.6))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                }

                if isExpired {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.orange)
                        Text("Subscription expired. Please renew.")
                            .font(.custom("Inter18pt-Medium", size: 13))
                            .foregroundColor(.orange)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                }

                Spacer()

                // Texts just above the button
                Text("Make this app more valuable & premium*")
                    .font(.custom("Inter18pt-Medium", size: 15))
                    .foregroundColor(Color("TextColor"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)

                Text(isPremiumUnlocked ? "" : billingInfo)
                    .font(.custom("Inter18pt-Medium", size: 12))
                    .foregroundColor(Color("TextColor").opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                    .padding(.horizontal, 20)

                if !isPremiumUnlocked, let plans = plans, !plans.isEmpty {
                    // Swipe pager: one big premium card per plan
                    TabView(selection: $selectedPlan) {
                        ForEach(plans.indices, id: \.self) { i in
                            planCard(plans[i])
                                .padding(.horizontal, 20)
                                .tag(plans[i]["id"] as? String ?? "")
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .frame(height: 190)
                    .padding(.top, 12)

                    HStack(spacing: 6) {
                        ForEach(plans.indices, id: \.self) { i in
                            let on = (plans[i]["id"] as? String) == (selectedPlanInfo?["id"] as? String)
                            Capsule()
                                .fill(on ? themeColor : Color(hex: "#9EA6B9").opacity(0.35))
                                .frame(width: on ? 22 : 8, height: 8)
                                .onTapGesture { withAnimation { selectedPlan = plans[i]["id"] as? String ?? selectedPlan } }
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: selectedPlan)
                    .padding(.top, 10)
                }

                if let err = paymentErrorMessage {
                    Text(err)
                        .font(.custom("Inter18pt-Medium", size: 13))
                        .foregroundColor(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                }

                Spacer(minLength: 16)

                // Action button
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
                    .padding(.bottom, 30)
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
                                    Text("Setting up…")
                                        .font(.custom("Inter18pt-Medium", size: 15))
                                        .foregroundColor(.white)
                                }
                            } else {
                                Text(selectedPlanInfo == nil ? (plansFailed ? "Try again" : "Loading plans…")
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
                    .padding(.bottom, 10)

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
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                }
            }
        }
        .navigationTitle("Pay")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .background(NavigationGestureEnabler())
        // Native Cashfree payment sheet
        .fullScreenCover(isPresented: $showNativePayment) {
            CashfreePaymentScreen(
                sessionId: pendingSessionId,
                orderId: pendingOrderId,
                totalAmount: selectedPlanInfo?["amount"] as? Double ?? 0,
                currencySymbol: ""
            ) { success in
                if success {
                    let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
                    isPaymentLoading = true
                    ApiService.shared.verifyPaymentAndSavePremium(uid: uid, orderId: pendingOrderId) { verified, expiryTimestamp in
                        DispatchQueue.main.async {
                            isPaymentLoading = false
                            if verified {
                                let expiry = expiryTimestamp
                                UserDefaults.standard.set(expiry, forKey: "premiumExpiryTimestamp")
                                UserDefaults.standard.set(true, forKey: "premiumUnlocked")
                                UserDefaults.standard.set(pendingOrderId, forKey: "cashfreeOrderId")
                                NotificationCenter.default.post(name: NSNotification.Name("PremiumUnlocked"), object: nil)
                                checkPremiumStatus()
                            } else {
                                paymentErrorMessage = "Payment not confirmed by server. Please contact support."
                            }
                        }
                    }
                } else {
                    paymentErrorMessage = "Payment not confirmed. Please try again or contact support."
                }
            }
        }
        .onAppear {
            themeColorHex = Constant.themeColor
            mainvectorTintColor = getMainvectorTintColor(for: Constant.themeColor)
            checkPremiumStatus()       // immediate local display
            syncPremiumFromServer()    // update from server (works across devices)
            loadPlans()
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
        let uid   = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { paymentErrorMessage = "Not logged in."; return }

        isPaymentLoading = true

        let onResult: (Bool, String, String) -> Void = { success, sessionId, orderId in
            DispatchQueue.main.async {
                self.isPaymentLoading = false
                guard success, !sessionId.isEmpty else {
                    self.paymentErrorMessage = "Could not start payment. Please try again."
                    return
                }
                self.pendingOrderId   = orderId
                self.pendingSessionId = sessionId
                self.showNativePayment = true
            }
        }

        guard let plan = selectedPlanInfo?["id"] as? String else {
            isPaymentLoading = false
            loadPlans()
            return
        }
        ApiService.shared.createPremiumOrder(uid: uid, plan: plan) { ok, sessionId, orderId, cfEnv in
            CashfreePaymentService.shared.useProduction = cfEnv.uppercased() == "PRODUCTION"
            onResult(ok, sessionId, orderId)
        }
    }

    private func loadPlans() {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty else { return }
        plansFailed = false
        ApiService.shared.getPremiumPlans(uid: uid) { json in
            DispatchQueue.main.async {
                if let list = json?["plans"] as? [[String: Any]] {
                    plans = list
                    paymentErrorMessage = nil
                } else {
                    plans = []
                    plansFailed = true
                    paymentErrorMessage = "Could not load plans. Tap the button to try again."
                }
            }
        }
    }

    /// One big premium card: theme gradient, price, per-month price, savings badge.
    @ViewBuilder
    private func planCard(_ p: [String: Any]) -> some View {
        let id = p["id"] as? String ?? ""
        let save = p["save"] as? String ?? ""
        let perMonth = p["per_month"] as? String ?? ""
        let badge = id == "y1" ? "BEST VALUE" : save.uppercased()
        let sub = perMonth.isEmpty ? "Billed once for 1 month"
            : (id == "y1" && !save.isEmpty ? "\(perMonth)  ·  \(save)" : perMonth)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text((p["label"] as? String ?? "").uppercased())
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
            Text(p["price"] as? String ?? "")
                .font(.custom("Inter18pt-Medium", size: 38))
                .fontWeight(.bold)
                .foregroundColor(.white)
                .padding(.top, 8)
            Text(sub)
                .font(.custom("Inter18pt-Medium", size: 13))
                .foregroundColor(.white.opacity(0.85))
            Spacer(minLength: 8)
            Text("✓ Sleep Lock    ✓ Themes")
                .font(.custom("Inter18pt-Medium", size: 12))
                .fontWeight(.bold)
                .foregroundColor(.white)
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
