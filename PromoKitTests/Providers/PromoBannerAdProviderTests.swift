import XCTest
import UIKit
import GoogleMobileAds
@testable import PromoKit
@testable import PromoKitGoogleAds

@MainActor
final class PromoBannerAdProviderTests: XCTestCase {

    func testDefaultPaddingInsetsBannerAndRoundsBackground() {
        let promoView = PromoView(frame: .zero)
        promoView.frame = CGRect(x: 0, y: 0, width: 336, height: 66)
        promoView.currentProvider = PromoBannerAdProvider(adUnitID: "test-banner")
        promoView.reloadContentView()
        promoView.layoutIfNeeded()

        XCTAssertEqual(promoView.contentView?.frame, CGRect(x: 8, y: 8, width: 320, height: 50))
        XCTAssertEqual(promoView.backgroundView.layer.cornerRadius, 8)
    }

    func testBannerProviderConfigurationAndReloadBuckets() {
        let provider = PromoBannerAdProvider(adUnitID: "test-banner")

        XCTAssertTrue(provider.isInternetAccessRequired)
        XCTAssertTrue(provider.showsLoadingIndicatorDuringFetch)
        XCTAssertTrue(provider.needsReloadOnSizeChange)
        XCTAssertFalse(provider.shouldReloadForSizeChange(from: CGSize(width: 320, height: 50),
                                                          to: CGSize(width: 467, height: 60)))
        XCTAssertTrue(provider.shouldReloadForSizeChange(from: CGSize(width: 467, height: 60),
                                                         to: CGSize(width: 468, height: 60)))

        provider.restrictToStandardBannerSize()

        XCTAssertEqual(provider.supportedBannerSizes, [.standard])
        XCTAssertFalse(provider.shouldReloadForSizeChange(from: CGSize(width: 320, height: 50),
                                                          to: CGSize(width: 600, height: 60)))
    }

    func testBannerPreferredContentSizeUsesSuperviewWidthAndRestriction() {
        let provider = PromoBannerAdProvider(adUnitID: "test-banner")
        let promoView = PromoView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))

        XCTAssertEqual(provider.preferredContentSize(fittingSize: CGSize(width: 600, height: 200),
                                                     for: promoView),
                       CGSize(width: 468, height: 60))

        let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 500, height: 200))
        hostView.addSubview(promoView)

        XCTAssertEqual(provider.preferredContentSize(fittingSize: CGSize(width: 600, height: 200),
                                                     for: promoView),
                       CGSize(width: 468, height: 60))

        provider.restrictToStandardBannerSize()

        XCTAssertEqual(provider.preferredContentSize(fittingSize: CGSize(width: 600, height: 200),
                                                     for: promoView),
                       CGSize(width: 320, height: 50))
        XCTAssertEqual(provider.cornerRadius(for: promoView,
                                             with: UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)),
                       7)
    }

    func testBannerContentViewHostsAndUnhidesBannerView() {
        let provider = PromoBannerAdProvider(adUnitID: "test-banner")
        let promoView = PromoView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))

        let contentView = provider.contentView(for: promoView)
        guard let containerView = contentView as? PromoContainerContentView else {
            return XCTFail("Banner ads should be hosted in a container content view")
        }

        XCTAssertEqual(containerView.subviews.count, 1)
        XCTAssertFalse(containerView.subviews[0].isHidden)
    }

    func testBannerDelegateCallbacksResolveFetchResults() throws {
        let promoView = PromoView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))

        let successProvider = PromoBannerAdProvider(adUnitID: "test-banner")
        let success = expectation(description: "Banner success resolves content")
        successProvider.fetchNewContent(for: promoView) { result in
            XCTAssertEqual(result, .contentAvailable)
            success.fulfill()
        }
        successProvider.bannerViewDidReceiveAd(try XCTUnwrap(successProvider.pendingBanner))
        wait(for: [success], timeout: 1.0)

        let failureProvider = PromoBannerAdProvider(adUnitID: "test-banner")
        let failure = expectation(description: "Banner failure resolves fetch failure")
        failureProvider.fetchNewContent(for: promoView) { result in
            XCTAssertEqual(result, .fetchRequestFailed)
            failure.fulfill()
        }
        failureProvider.bannerView(try XCTUnwrap(failureProvider.pendingBanner),
                                   didFailToReceiveAdWithError: NSError(domain: "PromoKitTests", code: 1))
        wait(for: [failure], timeout: 1.0)
    }
}


extension PromoBannerAdProviderTests {
    func testBannerSizingRespectsFittingWidth() {
        let provider = PromoBannerAdProvider(adUnitID: "audit-banner")
        let view = PromoView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        let parent = UIView(frame: CGRect(x: 0, y: 0, width: 768, height: 1024))
        parent.addSubview(view)
        let preferred = provider.preferredContentSize(fittingSize: CGSize(width: 320, height: 100), for: view)
        XCTAssertEqual(preferred, CGSize(width: 320, height: 50), "A narrow column in a wide superview must get a fitting banner")
    }
}

// A banner's requested size must not follow the window. PromoKit refetches when a
// resize crosses a banner-size boundary, so a provider free to widen on a roomy
// window would issue a fresh ad request every time a split-screen divider crossed
// that boundary — a stream of requests for one placement.
@MainActor
final class PromoBannerAdProviderFixedSizeTests: XCTestCase {

    func testUnrestrictedProviderRefetchesAcrossTheSizeBoundary() {
        // The default behaviour, and the reason the restriction exists.
        let provider = PromoBannerAdProvider(adUnitID: "test-banner")
        XCTAssertTrue(provider.shouldReloadForSizeChange(from: CGSize(width: 360, height: 50),
                                                         to: CGSize(width: 800, height: 60)))
    }

    func testRestrictedProviderNeverReportsASizeChange() {
        let provider = PromoBannerAdProvider(adUnitID: "test-banner")
        provider.restrictToStandardBannerSize()
        for (from, to) in [(320.0, 1194.0), (1194.0, 320.0), (480.0, 500.0)] {
            XCTAssertFalse(provider.shouldReloadForSizeChange(from: CGSize(width: from, height: 60),
                                                              to: CGSize(width: to, height: 60)),
                           "a standard-only banner must not refetch going \(from) -> \(to)")
        }
    }
}

extension PromoBannerAdProviderTests {
    func testFailedBannerRefreshKeepsTheDisplayedBannerVisible() throws {
        let provider = PromoBannerAdProvider(adUnitID: "test-banner")
        let promoView = PromoView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        var results: [PromoProviderFetchContentResult] = []
        provider.fetchNewContent(for: promoView) { results.append($0) }
        let banner = try XCTUnwrap(provider.pendingBanner)
        banner.delegate = nil
        provider.bannerViewDidReceiveAd(banner)
        let displayedContent = provider.contentView(for: promoView)
        promoView.contentView = displayedContent
        promoView.currentProvider = provider
        XCTAssertFalse(banner.isHidden)

        provider.fetchNewContent(for: promoView) {
            XCTAssertFalse(banner.isHidden, "Failure observers must still see the original card")
            results.append($0)
        }
        let pending = try XCTUnwrap(provider.pendingBanner)
        XCTAssertFalse(pending === banner)
        XCTAssertFalse(banner.isHidden)
        XCTAssertTrue(banner.superview === displayedContent)
        provider.bannerView(pending, didFailToReceiveAdWithError: NSError(domain: "PromoKitTests", code: 1))

        XCTAssertEqual(results, [.contentAvailable, .fetchRequestFailed])
        XCTAssertTrue(promoView.contentView === displayedContent)
        XCTAssertTrue(banner.superview === displayedContent)
        XCTAssertFalse(banner.isHidden)
    }
}

extension PromoBannerAdProviderTests {
    func testOnlyTheLatestRequestCanReplaceTheDisplayedBanner() throws {
        let provider = PromoBannerAdProvider(adUnitID: "test-banner")
        let view = PromoView(frame: CGRect(x: 0, y: 0, width: 336, height: 66))
        let original = provider.contentView(for: view)
        let visible = try XCTUnwrap(original.subviews.first as? BannerView)
        provider.fetchNewContent(for: view) { _ in XCTFail("Superseded request completed") }
        let stale = try XCTUnwrap(provider.pendingBanner)
        var results: [PromoProviderFetchContentResult] = []
        provider.fetchNewContent(for: view) { results.append($0) }
        let replacement = try XCTUnwrap(provider.pendingBanner)
        provider.bannerViewDidReceiveAd(stale)
        XCTAssertTrue(results.isEmpty)
        XCTAssertTrue(provider.pendingBanner === replacement)
        XCTAssertFalse(visible.isHidden)
        provider.bannerViewDidReceiveAd(replacement)
        XCTAssertEqual(results, [.contentAvailable])
        XCTAssertTrue(visible.superview === original)
        XCTAssertFalse(visible.isHidden)
        let refreshed = provider.contentView(for: view)
        XCTAssertTrue(replacement.superview === refreshed)
        XCTAssertFalse(replacement.isHidden)
        XCTAssertNil(provider.pendingBanner)
    }

    func testInitialBannerFailureDoesNotRevealUnresolvedContent() throws {
        let provider = PromoBannerAdProvider(adUnitID: "test-banner")
        let view = PromoView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        provider.fetchNewContent(for: view) { XCTAssertEqual($0, .fetchRequestFailed) }
        let banner = try XCTUnwrap(provider.pendingBanner)
        banner.delegate = nil

        provider.bannerView(banner, didFailToReceiveAdWithError: NSError(domain: "PromoKitTests", code: 1))

        XCTAssertTrue(banner.isHidden)
        XCTAssertNil(view.contentView)
    }
}

extension PromoBannerAdProviderTests {
    func testUnfinishedBannerRequestDoesNotRetainProviderOrHost() throws {
        weak var releasedProvider: PromoBannerAdProvider?
        weak var releasedView: PromoView?
        var retainedBanner: BannerView?

        try autoreleasepool {
            let provider = PromoBannerAdProvider(adUnitID: "test-banner")
            let view = PromoView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
            releasedProvider = provider
            releasedView = view
            provider.fetchNewContent(for: view) { _ in
                XCTFail("An unfinished request must not deliver a result after teardown")
            }
            retainedBanner = try XCTUnwrap(provider.pendingBanner)
            XCTAssertTrue(retainedBanner?.delegate === provider)
        }

        XCTAssertNil(releasedProvider)
        XCTAssertNil(releasedView)
        XCTAssertNil(retainedBanner?.delegate, "The SDK view may outlive its provider")
        retainedBanner?.delegate = nil
    }
}
