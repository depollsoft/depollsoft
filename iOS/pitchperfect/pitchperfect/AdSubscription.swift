import StoreKit
import SwiftUI

/// App Store ownership follows the Apple Account, independently of song sync.
@MainActor
@Observable
final class AdSubscription {
    static let shared = AdSubscription()
    static let productID = "depollsoft.pitchperfect.removeads"

    enum State { case checking, free, subscribed }
    private(set) var state = State.free
    private(set) var offer: Product?
    @ObservationIgnored private var loadingOffer = false
    @ObservationIgnored private var lastRefresh: Task<Void, Never>?
    @ObservationIgnored private var expiryCheck: Task<Void, Never>?
    @ObservationIgnored var onChange: (() -> Void)?

    /// Called once at launch, before attaching a banner or asking for ad consent.
    func start() {
        state = .checking
        Task { await listenForTransactions() }
        Task { await listenForStatusChanges() }
        Task { await refresh() }
        Task { await loadOffer() }
    }

    /// Avoid advertising a purchase in a storefront (or a private build) where
    /// Apple doesn't offer it. A failed lookup can retry on the next activation.
    func loadOffer() async {
        guard offer == nil, !loadingOffer, AppStore.canMakePayments else { return }
        loadingOffer = true
        defer { loadingOffer = false }
        offer = try? await Product.products(for: [Self.productID]).first { $0.type == .autoRenewable }
    }

    // An expiration can change subscription status without a new purchase.
    private func listenForStatusChanges() async {
        for await _ in Product.SubscriptionInfo.Status.updates {
            await refresh()
        }
    }

    func listenForTransactions() async {
        for await result in StoreKit.Transaction.updates {
            if case .verified(let transaction) = result {
                await deliver(transaction)
            }
        }
    }

    private func deliver(_ transaction: StoreKit.Transaction) async {
        guard transaction.productID == Self.productID else { return }
        await refresh()
        await transaction.finish()
    }

    /// Foreground, purchase, restore and status callbacks can overlap. Serialize
    /// reads so each caller sees its result before reporting success or finishing.
    func refresh() async {
        let previous = lastRefresh
        let task = Task {
            await previous?.value
            await readEntitlements()
        }
        lastRefresh = task
        await task.value
    }

    /// StoreKit includes billing grace periods in currentEntitlements and drops
    /// expired purchases. Never unlock from an unverified transaction or a saved flag.
    private func readEntitlements() async {
        expiryCheck?.cancel()
        var next = State.free
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.productID, transaction.revocationDate == nil,
               !transaction.isUpgraded {
                next = .subscribed
                // Recheck if the app stays open through the end of the paid
                // period even when StoreKit sends no status update.
                if let delay = transaction.expirationDate?.timeIntervalSinceNow, delay > 0 {
                    expiryCheck = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(delay + 1))
                        if !Task.isCancelled { await self?.refresh() }
                    }
                }
                break
            }
        }
        guard state != next else { return }
        state = next
        onChange?()
    }

    func restore(sync: () async throws -> Void = AppStore.sync) async throws {
        try await sync()
        await refresh()
    }

    func purchaseMessage(for result: Result<Product.PurchaseResult, Error>) async -> String? {
        switch result {
        case .success(.success(.verified(let transaction))):
            await deliver(transaction)
            return nil
        case .success(.userCancelled):
            return nil
        case .success(.pending):
            return "Your purchase is pending approval. Ads will disappear once it’s approved."
        default:
            return "We couldn’t confirm your subscription. Try again or restore your purchases."
        }
    }
}

/// StoreKit supplies the localized price, billing period and purchase confirmation.
struct RemoveAdsSheet: View {
    let offer: Product
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?

    var body: some View {
        SubscriptionStoreView(subscriptions: [offer]) {
            VStack(spacing: 12) {
                Image(systemName: "music.note")
                    .font(.largeTitle)
                    .accessibilityHidden(true)
                Text("Remove Ads").font(.title.bold())
                Text("Hide banners and give your pitch pipe and song lists more room while you’re subscribed.")
                    .multilineTextAlignment(.center)
            }
            .padding()
        }
        .subscriptionStorePolicyDestination(url: URL(string: "https://apps.depoll.com/privacy/")!,
                                            for: .privacyPolicy)
        .subscriptionStorePolicyDestination(url: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!,
                                            for: .termsOfService)
        .subscriptionStoreButtonLabel(.action)
        .storeButton(.visible, for: .restorePurchases, .policies, .cancellation)
        .onInAppPurchaseCompletion { _, result in
            message = await AdSubscription.shared.purchaseMessage(for: result)
        }
        .onChange(of: AdSubscription.shared.state) { _, state in
            if state == .subscribed { dismiss() }
        }
        .alert("Remove Ads", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        } message: {
            Text(message ?? "")
        }
    }
}
