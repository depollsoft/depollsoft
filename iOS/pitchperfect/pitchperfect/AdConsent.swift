import UIKit
import UserMessagingPlatform
import AppTrackingTransparency
import GoogleMobileAds

@MainActor
@objc final class AdConsent: NSObject {
    private static var privacyDismissed = false
    private static var allowsAds: Bool { AdSubscription.shared.state == .free }
    private static var gathering = false
    private static var gathered = false
    private static var adsStarted = false
    @objc static var onConsentFlowFinished: (() -> Void)?
    @objc static var canRequestAds: Bool { allowsAds && gathered && ConsentInformation.shared.canRequestAds }

    @objc static func configure() {
        TelemetryConsent.adPrivacyRequired = {
            ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        }
        TelemetryConsent.showAdPrivacy = { presenter in
            ConsentForm.presentPrivacyOptionsForm(from: presenter) { error in
                if error != nil {
                    let alert = UIAlertController(title: "Ad privacy choices unavailable",
                        message: "Please try again when you have an internet connection.", preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    presenter.present(alert, animated: true)
                }
                Task { @MainActor in startAdsIfAllowed() }
            }
        }
        // Either the privacy sheet or the initial StoreKit query can finish first.
        TelemetryConsent.onDismiss = {
            privacyDismissed = true
            gather()
        }
        AdSubscription.shared.onChange = { gather() }
    }

    private static var presenter: UIViewController? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
    }

    private static func gather() {
#if DEBUG
        if ProcessInfo.processInfo.environment["STORE_SCREENSHOTS"] == "1" { return }
#endif
        guard privacyDismissed, !gathering, !gathered, AdSubscription.shared.state != .checking else { return }
        guard allowsAds else {
            // Skip ad prompts but keep the optional song-sync invitation once per launch.
            onConsentFlowFinished?()
            onConsentFlowFinished = nil
            return
        }
        gathering = true
        ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters()) { error in
            Task { @MainActor in
                // A sheet can already be open when access expires, or open
                // during the request. Keep this one attempt pending in either case.
                guard let presenter = await waitForPresenter() else {
                    gathering = false
                    return
                }
                if error == nil {
                    try? await ConsentForm.loadAndPresentIfRequired(from: presenter)
                }
                finish()
            }
        }
    }

    /// Recheck the key window after dismissal without retaining the sheet.
    /// Regaining access cancels the prompt. Activation retries if we went inactive.
    static func waitForPresenter() async -> UIViewController? {
        while allowsAds, UIApplication.shared.applicationState == .active, !Task.isCancelled {
            if let presenter, presenter.viewIfLoaded?.window != nil,
               presenter.presentedViewController == nil, presenter.transitionCoordinator == nil {
                return presenter
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    private static func finish() {
        let complete = {
            gathered = allowsAds
            gathering = false
            startAdsIfAllowed()
            onConsentFlowFinished?()
        }
        if allowsAds && ConsentInformation.shared.canRequestAds && ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
            ATTrackingManager.requestTrackingAuthorization { _ in DispatchQueue.main.async(execute: complete) }
        } else { complete() }
    }

    private static func startAdsIfAllowed() {
        guard canRequestAds else { return }
        if !adsStarted {
            adsStarted = true
            MobileAds.shared.start { _ in Task { @MainActor in reloadVisibleBanners() } }
        } else { reloadVisibleBanners() }
    }

    private static func reloadVisibleBanners() {
        guard canRequestAds, let view = presenter?.view else { return }
        func reload(_ view: UIView) {
            if let banner = view as? BannerView, banner.window != nil { banner.load(Request()) }
            view.subviews.forEach(reload)
        }
        reload(view)
    }
}
