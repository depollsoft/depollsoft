//
//  AdBanner.swift
//  pitchperfect
//
//  The anchored adaptive banner every instrument screen docks at its foot.
//  The slot always reserves the adaptive height for its width, so a screen's
//  layout does not jump when an ad arrives (or never does).
//

import GoogleMobileAds
import StoreKit
import SwiftUI
import UIKit

enum AdBanner {
    static var unitID: String {
#if DEBUG
        return "ca-app-pub-3940256099942544/2934735716"
#else
        if Bundle.main.bundleIdentifier?.hasSuffix(".private") == true {
            return "ca-app-pub-3940256099942544/2934735716"
        }
        return "a14fd7eba4542f0"
#endif
    }

    /// Store capture keeps the no-fill layout without requesting a test creative.
    /// The switch is absent from release builds.
    static var suppressed: Bool {
#if DEBUG
        return ProcessInfo.processInfo.environment["STORE_SCREENSHOTS"] == "1"
#else
        return false
#endif
    }

    /// The widest banner to show. The SDK refuses a banner view wider than the main
    /// screen's long side ("Ad size will not fit on screen"), and on an iPhone Duo
    /// the main screen is the outer display (678 points long) however the Duo is
    /// held: open and held wide, a banner as wide as the inner display's page (867)
    /// gets no ad at all. The only read of `UIScreen.main`, since it mirrors the SDK's.
    static var widest: CGFloat {
        let main = UIScreen.main.bounds
        return max(main.width, main.height)
    }

    static func size(width: CGFloat, landscape: Bool) -> AdSize {
        landscape ? landscapeAnchoredAdaptiveBanner(width: width) : portraitAnchoredAdaptiveBanner(width: width)
    }
}

/// Hosts the SDK's banner view: sizes it to the slot (centred, up to the widest
/// the SDK takes), loads once it is on screen and consent allows, and reloads
/// when the width or orientation changes.
final class BannerHostView: UIView, BannerViewDelegate {
    let banner = BannerView()
    /// The width and shape the current ad size was chosen for.
    private var loaded: (width: CGFloat, landscape: Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear
        banner.adUnitID = AdBanner.unitID
        banner.delegate = self
        banner.backgroundColor = .clear
        banner.clipsToBounds = true
        addSubview(banner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A landscape banner for a window wider than it is tall. The window's shape,
    /// not the interface orientation: an iPhone Duo's inner display ignores the
    /// supported orientations, and a window beside another app can be tall on a
    /// screen held sideways.
    var isLandscape: Bool {
        guard let window else { return false }
        return window.bounds.width > window.bounds.height
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The banner's own screen presents the ad's overlay, as UIKit had it: the
        // window's root would already be presenting Settings when the banner is in it.
        banner.rootViewController = owningViewController ?? window?.rootViewController
        reloadIfNeeded(force: true)
    }

    /// The banner's width in this slot: the slot's, up to the widest the SDK takes.
    private var bannerWidth: CGFloat { min(bounds.width, AdBanner.widest) }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Centred: a slot wider than the widest banner keeps the plate either side.
        banner.frame = CGRect(x: ((bounds.width - bannerWidth) / 2).rounded(), y: 0,
                              width: bannerWidth, height: bounds.height)
        reloadIfNeeded(force: false)
    }

    private func reloadIfNeeded(force: Bool) {
        guard window != nil, bounds.width > 0 else { return }
        // A window can turn landscape without its width changing (a Duo opening, a
        // window beside another app), which changes the banner's size as well.
        let landscape = isLandscape
        guard force || loaded?.width != bounds.width || loaded?.landscape != landscape else { return }
        loaded = (bounds.width, landscape)
        banner.adSize = AdBanner.size(width: bannerWidth, landscape: landscape)
        guard !AdBanner.suppressed, AdConsent.canRequestAds else { return }
        banner.load(Request())
    }

    func bannerViewDidReceiveAd(_ bannerView: BannerView) {
        DPAppLog.log("Pitch Perfect banner ad loaded: \(bannerView.adUnitID ?? "")")
    }

    func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
        DPAppLog.log("Pitch Perfect banner ad failed (\(bannerView.adUnitID ?? "")): \(error.localizedDescription)")
    }
}

struct BannerAdSlot: UIViewRepresentable {
    func makeUIView(context: Context) -> BannerHostView { BannerHostView() }

    func updateUIView(_ view: BannerHostView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: BannerHostView, context: Context) -> CGSize? {
        // Without a proposal or a window yet, the narrowest phone's width stands in
        // until layout proposes one (an iPhone Duo has two screens, so there is no
        // one screen to ask).
        let width = proposal.width ?? uiView.window?.bounds.width ?? 320
        let size = AdBanner.size(width: min(width, AdBanner.widest), landscape: uiView.isLandscape).size
        return CGSize(width: width, height: size.height)
    }
}

/// A screen on the instrument: content over the staff, docked banner below.
struct InstrumentPage<Content: View>: View {
    var showsBanner = true
    var offersRemoval = true
    /// The style of the UIKit table this screen's list stands in for.
    var tableStyle = UITableView.Style.plain
    @ViewBuilder let content: () -> Content
    @State private var selectedOffer: Product?
    /// An iPhone Duo standing half open (tabletop): the fold runs across the page.
    @State private var standing = false
    @State private var hingeStatus = 0

    var body: some View {
        // Standing, the banner tops the upper half, so the keys on the lower half
        // under the fingers have the room it took and never sit against an ad.
        BannerStack(bannerOnTop: standing) {
            if showsBanner && AdSubscription.shared.state == .free { banner }
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            GeometryReader { proxy in
                let _ = hingeStatus
                let sides = FoldSides(bounds: CGRect(origin: .zero, size: proxy.size), fold: Fold.band(in: proxy))
                Color.clear.preference(key: StandingKey.self, value: sides.map { $0.across && $0.parts } ?? false)
            }
        }
        .onPreferenceChange(StandingKey.self) { standing = $0 }
        .hingeStatus($hingeStatus)
        // UIKit's screens pinned the banner to the safe area's foot and never made
        // room for the keyboard: it covered the banner and the rows beneath it.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .staffScreenBackground()
        .tableMargins(style: tableStyle)
        .sheet(item: $selectedOffer) { RemoveAdsSheet(offer: $0) }
    }

    private var banner: some View {
        VStack(spacing: 0) {
            if offersRemoval, !AdBanner.suppressed, let offer = AdSubscription.shared.offer {
                Button { selectedOffer = offer } label: {
                    Text("Tired of Ads?")
                        .font(.footnote.italic())
                        .underline()
                        .foregroundStyle(Plate.inkSecondary)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityHint("View the Remove Ads subscription")
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            BannerAdSlot()
                .accessibilityHidden(true)
        }
    }
}

/// The banner (first, when there is one) docked below the content or topping it. One
/// layout either way, so moving it keeps the same banner view and the ad it loaded,
/// rather than building a new one that requests another ad on every fold.
struct BannerStack: Layout {
    var bannerOnTop: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        let banner = subviews[0], content = subviews[1]
        let bannerHeight = min(banner.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height,
                               bounds.height)
        let contentHeight = bounds.height - bannerHeight
        let bannerY = bannerOnTop ? bounds.minY : bounds.minY + contentHeight
        let contentY = bannerOnTop ? bounds.minY + bannerHeight : bounds.minY
        banner.place(at: CGPoint(x: bounds.minX, y: bannerY),
                     proposal: ProposedViewSize(width: bounds.width, height: bannerHeight))
        content.place(at: CGPoint(x: bounds.minX, y: contentY),
                      proposal: ProposedViewSize(width: bounds.width, height: contentHeight))
    }
}

/// Whether a fold runs across an instrument page (an iPhone Duo in tabletop).
private struct StandingKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
