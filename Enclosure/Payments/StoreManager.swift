import Foundation
import StoreKit
import CryptoKit
import UIKit

// MARK: - Product ids (same ids in App Store Connect, Enclosure.storekit and on the server)

enum IAPProducts {
    /// Premium auto-renewing subscriptions, one subscription group. Key = server plan id.
    static let premiumPlans: [(plan: String, productId: String, months: Int, label: String)] = [
        ("m1", "premium_m1", 1, "1 Month"),
        ("m3", "premium_m3", 3, "3 Months"),
        ("m6", "premium_m6", 6, "6 Months"),
        ("y1", "premium_y1", 12, "1 Year"),
    ]
    static var premiumIds: [String] { premiumPlans.map { $0.productId } }

    /// Advertise packs (consumable): daily tier 1...4 × days. The price of each pack in every
    /// country is tier rate × days, from the per-country daily rates.
    static let adTiers = [1, 2, 3, 4]
    static let adMaxDays = 30
    /// 4 amounts. The user picks the days (1...30) the amount is spread over, so the price never
    /// changes with the days. The store ids keep their old "_d1" ending.
    static func adProductId(tier: Int) -> String { "ad_t\(tier)_d1" }
    static var adIds: [String] { adTiers.map { adProductId(tier: $0) } }

    static func isPremium(_ productId: String) -> Bool { productId.hasPrefix("premium_") }
}

// MARK: - StoreManager

/// StoreKit 2 wrapper. Every purchase is checked by the server (signed transaction) before it
/// unlocks anything; a transaction is finished only after the server accepted it.
@MainActor
final class StoreManager: ObservableObject {
    static let shared = StoreManager()

    @Published private(set) var products: [String: Product] = [:]
    /// The last product request failed to reach the App Store (not: returned no products).
    private(set) var lastLoadFailed = false
    private var updatesTask: Task<Void, Never>?

    enum PurchaseResult {
        case success(transaction: Transaction, signed: String)
        case pending            // Ask to Buy / bank approval: unlocks later through Transaction.updates
        case cancelled
        case failed(String)
    }

    private init() {}

    /// Call once at launch: renewals, Ask to Buy approvals and purchases that finished while the
    /// app was closed arrive here.
    func start() {
        guard updatesTask == nil else { return }
        updatesTask = Task.detached(priority: .background) {
            for await update in Transaction.updates {
                await StoreManager.shared.handle(update)
            }
        }
        Task { await syncPremiumEntitlements() }
    }

    /// The account token tied to this Enclosure user. The server computes the same value from
    /// the uid and refuses a transaction made for another user.
    static func accountToken(uid: String) -> UUID {
        let hash = Array(SHA256.hash(data: Data("enclosure-uid:\(uid)".utf8)))
        var b = Array(hash.prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50   // version 5 style
        b[8] = (b[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private var uid: String { UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "" }

    @discardableResult
    func loadProducts(_ ids: [String]) async -> [String: Product] {
        let missing = ids.filter { products[$0] == nil }
        lastLoadFailed = false
        if !missing.isEmpty {
            do {
                for p in try await Product.products(for: missing) { products[p.id] = p }
            } catch {
                lastLoadFailed = true
                print("💳 [Store] products failed: \(error)")
            }
        }
        return products.filter { ids.contains($0.key) }
    }

    func purchase(_ product: Product) async -> PurchaseResult {
        let uid = self.uid
        guard !uid.isEmpty else { return .failed("Not logged in.") }
        do {
            let result = try await product.purchase(options: [.appAccountToken(Self.accountToken(uid: uid))])
            switch result {
            case .success(let verification):
                guard case .verified(let tx) = verification else {
                    return .failed("The App Store could not verify this purchase.")
                }
                return .success(transaction: tx, signed: verification.jwsRepresentation)
            case .pending:
                return .pending
            case .userCancelled:
                return .cancelled
            @unknown default:
                return .cancelled
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// An ad pack bought earlier that was not used yet (the post failed or the app closed after
    /// paying): it is posted with this purchase instead of charging again.
    func unusedAdPurchase(productId: String) async -> (Transaction, String)? {
        for await v in Transaction.unfinished {
            if case .verified(let tx) = v, tx.productID == productId, tx.revocationDate == nil {
                return (tx, v.jwsRepresentation)
            }
        }
        return nil
    }

    // MARK: Premium

    /// Sends a premium transaction to the server. Returns the new expiry (seconds since 1970).
    func verifyPremium(transaction tx: Transaction, signed: String) async -> (ok: Bool, expiry: Double, message: String) {
        let uid = self.uid
        guard !uid.isEmpty else { return (false, 0, "Not logged in.") }
        let r = await withCheckedContinuation { cont in
            ApiService.shared.verifyIapPremium(uid: uid, platform: "ios", productId: tx.productID, token: signed) { ok, expiry, msg in
                cont.resume(returning: (ok, expiry, msg))
            }
        }
        if r.0 {
            await tx.finish()
            Self.savePremium(expiry: r.1)
        }
        return r
    }

    static func savePremium(expiry: Double) {
        let active = expiry > Date().timeIntervalSince1970
        UserDefaults.standard.set(expiry, forKey: "premiumExpiryTimestamp")
        UserDefaults.standard.set(active, forKey: "premiumUnlocked")
        if active {
            NotificationCenter.default.post(name: NSNotification.Name("PremiumUnlocked"), object: nil)
        }
    }

    /// Restore Purchases: asks the App Store for this Apple ID's subscriptions and gives them to
    /// the server. Returns a message for the user.
    func restore() async -> String {
        do { try await AppStore.sync() } catch {
            if case StoreKitError.userCancelled = error { return "" }
            return "Could not reach the App Store. Please try again."
        }
        let found = await syncPremiumEntitlements()
        return found ? "Your subscription is restored." : "No active subscription found for this Apple ID."
    }

    /// Hands the current premium entitlement (if any) to the server, so a renewal made while the
    /// app was closed shows up even before the server's App Store notification arrives.
    @discardableResult
    func syncPremiumEntitlements() async -> Bool {
        guard !uid.isEmpty else { return false }
        var found = false
        for await v in Transaction.currentEntitlements {
            guard case .verified(let tx) = v, IAPProducts.isPremium(tx.productID), tx.revocationDate == nil else { continue }
            found = true
            _ = await verifyPremium(transaction: tx, signed: v.jwsRepresentation)
        }
        return found
    }

    private func handle(_ update: VerificationResult<Transaction>) async {
        guard case .verified(let tx) = update else { return }
        if IAPProducts.isPremium(tx.productID) {
            _ = await verifyPremium(transaction: tx, signed: update.jwsRepresentation)
        }
        // Ad packs stay unfinished until the ad is posted with them (see unusedAdPurchase).
    }

    // MARK: Helpers

    /// Text for an empty plan list: purchases turned off, no App Store connection, or the
    /// products are not on sale.
    func loadErrorMessage() -> String {
        if !AppStore.canMakePayments {
            return "Purchases are turned off on this device. Allow In-App Purchases in Settings › Screen Time › Content & Privacy Restrictions and try again."
        }
        if lastLoadFailed {
            return "Could not reach the App Store. Check your internet connection and try again."
        }
        return "Plans are not available right now. Please try again later."
    }

    func showManageSubscriptions() {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else { return }
        Task { try? await AppStore.showManageSubscriptions(in: scene) }
    }

    /// "₹14/month"-style text: the product's price divided by `units`, in the product's currency.
    static func pricePer(_ product: Product, units: Int) -> String {
        guard units > 1 else { return product.displayPrice }
        let each = product.price / Decimal(units)
        return each.formatted(product.priceFormatStyle)
    }
}
