import StoreKit
import StoreKitTest
import UIKit
import XCTest
@testable import pitchperfect

@MainActor
final class AdSubscriptionTests: PitchPerfectTestCase {
    static let storeSession = Result {
        let bundle = Bundle(for: AdSubscriptionTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "RemoveAds", withExtension: "storekit"))
        return try SKTestSession(contentsOf: url)
    }

    private var session: SKTestSession!
    private let subscription = AdSubscription.shared

    override func setUp() async throws {
        try await super.setUp()
        session = try Self.storeSession.get()
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        await subscription.refresh()
        XCTAssertEqual(subscription.state, .free)
    }

    override func tearDown() async throws {
        session?.resetToDefaultState()
        session?.clearTransactions()
        await subscription.refresh()
        session = nil
        try await super.tearDown()
    }

    func testPendingCancelledAndFailedPurchasesKeepAds() async {
        let pending = await subscription.purchaseMessage(for: .success(.pending))
        XCTAssertNotNil(pending)
        let cancelled = await subscription.purchaseMessage(for: .success(.userCancelled))
        XCTAssertNil(cancelled)
        let failure = await subscription.purchaseMessage(for: .failure(StoreKitError.unknown))
        XCTAssertNotNil(failure)
        XCTAssertEqual(subscription.state, .free)
    }

    func testPurchaseRestoreAndLossOfEntitlement() async throws {
        // Drive the local store directly. Product.purchase and AppStore.sync
        // can present Apple Account sign-in on a newly created simulator.
        let transaction = try await session.buyProduct(identifier: AdSubscription.productID)
        // The test session runs outside the app. Wait for the signed transaction
        // to reach this process before simulating the purchase sheet's callback.
        try await waitForStore {
            guard case .verified(let latest) = await StoreKit.Transaction.latest(for: AdSubscription.productID) else {
                return false
            }
            return latest.id == transaction.id
        }
        let latest = await StoreKit.Transaction.latest(for: AdSubscription.productID)
        let result = try XCTUnwrap(latest)
        let message = await subscription.purchaseMessage(for: .success(.success(result)))
        XCTAssertNil(message)
        XCTAssertEqual(subscription.state, .subscribed)
        XCTAssertFalse(AdConsent.canRequestAds)
        let presenter = await AdConsent.waitForPresenter()
        XCTAssertNil(presenter)

        let relaunched = AdSubscription()
        await relaunched.refresh()
        XCTAssertEqual(relaunched.state, .subscribed)
        let restored = AdSubscription()
        var synced = false
        try await restored.restore { synced = true }
        XCTAssertTrue(synced)
        XCTAssertEqual(restored.state, .subscribed)
        // Stopping renewal keeps access through the end of the paid period.
        try session.disableAutoRenewForTransaction(identifier: UInt(transaction.id))
        await relaunched.refresh()
        XCTAssertEqual(relaunched.state, .subscribed)
        // Simulate returning to the app with no current entitlement. StoreKit
        // Test's expireSubscription can immediately renew the local purchase.
        session.clearTransactions()
        try await waitForStore {
            await relaunched.refresh()
            return relaunched.state == .free
        }
    }

    /// Yield the main actor so StoreKit and SwiftUI can deliver their async updates.
    private func waitForStore(file: StaticString = #filePath, line: UInt = #line,
                              until ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for StoreKit", file: file, line: line)
    }

    func testPurchaseAndRefundUpdateTheVisibleScreens() async throws {
        unsetenv("STORE_SCREENSHOTS")
        await subscription.loadOffer()
        XCTAssertEqual(try XCTUnwrap(subscription.offer).type, .autoRenewable)
        let listener = Task { await subscription.listenForTransactions() }
        defer { listener.cancel() }
        let app = try launch()
        func banners() -> [BannerHostView] {
            app.descendants(of: BannerHostView.self, in: app.window).filter { $0.window != nil }
        }
        XCTAssertFalse(banners().isEmpty)
        ScreenCatalog.capture("remove-ads-link", window: app.window)
        app.ui.tap(label: "Tired of Ads?")
        try await waitForStore { app.topPresented !== app.host && app.sheet.exists(label: "Remove Ads") }
        try await waitForStore { app.sheet.elements.contains { $0.accessibilityLabel?.contains("Restore") == true } }
        // StoreKit exposes its controls before its loading overlay fades.
        if ScreenCatalog.directory != nil { try await Task.sleep(for: .seconds(1)) }
        ScreenCatalog.capture("remove-ads-offer", window: app.window)
        let transaction = try await session.buyProduct(identifier: AdSubscription.productID)
        try await waitForStore { self.subscription.state == .subscribed && app.topPresented === app.host && banners().isEmpty }
        XCTAssertFalse(app.ui.exists(label: "Tired of Ads?"))
        ScreenCatalog.capture("remove-ads-subscribed", window: app.window)
        app.openSettings()
        try await waitForStore { app.topPresented !== app.host && app.sheet.exists(label: "Manage Subscription") }
        XCTAssertTrue(banners().isEmpty)
        let editor = SongEditorController(request: SongEditorRequest(song: DPPitchedSong(), isNew: true) { _ in })
        editor.loadViewIfNeeded()
        XCTAssertFalse(editor.view.subviews.contains { $0 is BannerHostView })
        try session.refundTransaction(identifier: UInt(transaction.id))
        try await waitForStore { self.subscription.state == .free && !banners().isEmpty }
        // The returning banner puts Restore Purchases below the fold on iPhone SE.
        if !app.sheet.exists(label: "Restore Purchases") { app.scrollSheetToBottom() }
        try await waitForStore { app.sheet.exists(label: "Remove Ads") && app.sheet.exists(label: "Restore Purchases") }
        ScreenCatalog.capture("remove-ads-settings", window: app.window)
        if UIDevice.current.userInterfaceIdiom == .phone {
            try await waitForStore { editor.view.subviews.contains { $0 is BannerHostView } }
        }

        // A refund while Settings is open must not strand the ad consent flow.
        var waiting = false
        var presenter: UIViewController?
        let pending = Task {
            waiting = true
            presenter = await AdConsent.waitForPresenter()
            waiting = false
        }
        defer { pending.cancel() }
        try await waitForStore { waiting }
        XCTAssertNil(presenter)
        app.sheet.tap(id: "checkmark")
        try await waitForStore { !waiting }
        XCTAssertTrue(presenter === app.host)
        XCTAssertNil(app.host.presentedViewController)
    }
}
