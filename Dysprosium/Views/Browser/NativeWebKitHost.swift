import SwiftUI
import UIKit
import WebKit

// MARK: - 100% Native iOS 27.2 `WKWebView.obscuredContentInsets` + Dynamic Top Inset Host

final class NativeWebKitHostController: UIViewController {
    private(set) weak var hostedWebView: WKWebView?
    private var contentOffsetObservation: NSKeyValueObservation?
    private var scrollState = BrowserChromeScrollState()
    private var isUpdatingModelInternally = false
    private var pendingProgress: (value: CGFloat, animated: Bool)?
    private var progressUpdateQueued = false
    private var lastAppliedMaxViewportTop: CGFloat = -1
    private var lastAppliedTopInset: CGFloat = -1
    private var lastAppliedBottomInset: CGFloat = -1
    private var isTopInsetFlooredByScroll: Bool = false

    weak var collapseModel: BrowserChromeCollapseModel? {
        didSet {
            if oldValue !== collapseModel {
                pendingProgress = nil
                bindExternalCollapseCallback()
            }
        }
    }
    var allowScrollCollapse: Bool = true {
        didSet {
            if oldValue != allowScrollCollapse {
                pendingProgress = nil
                syncWebViewInsets()
            }
        }
    }
    var isScrollViewActive: Bool = true {
        didSet {
            if oldValue != isScrollViewActive {
                syncContentScrollViewOwnership()
            }
        }
    }

    var desiredTopOverlayHeight: CGFloat = 0 {
        didSet {
            if abs(oldValue - desiredTopOverlayHeight) > 0.5 {
                syncViewportInsetBounds()
                syncWebViewInsets()
            }
        }
    }

    deinit {
        contentOffsetObservation?.invalidate()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        syncContentScrollViewOwnership()
        syncWebViewInsets()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncWebViewInsets()
    }

    private func syncContentScrollViewOwnership() {
        if isScrollViewActive, let webView = hostedWebView {
            setContentScrollView(webView.scrollView, for: [.top, .bottom])
        } else {
            setContentScrollView(nil, for: [.top, .bottom])
        }
    }

    private func syncViewportInsetBounds() {
        guard let webView = hostedWebView else { return }
        let clampedTop = max(0, desiredTopOverlayHeight)
        guard abs(lastAppliedMaxViewportTop - clampedTop) > 0.5 else { return }
        lastAppliedMaxViewportTop = clampedTop
        webView.setMinimumViewportInset(
            .zero,
            maximumViewportInset: UIEdgeInsets(top: clampedTop, left: 0, bottom: 0, right: 0)
        )
    }

    func syncWebViewInsets() {
        guard let webView = hostedWebView else { return }
        let scrollView = webView.scrollView
        let p = allowScrollCollapse ? scrollState.progress : 0
        #if targetEnvironment(macCatalyst)
        // On Mac Catalyst, `NativeWebKitHost` sits below the macOS titlebar and `macDesktopNavigationBar`,
        // so it must not inherit `window.safeAreaInsets.top` (the 38 pt titlebar band) as dead top padding.
        let hardwareTop: CGFloat = 0
        #else
        let hardwareTop = max(0, view.window?.safeAreaInsets.top ?? 0)
        #endif
        let expandedTop = max(hardwareTop, desiredTopOverlayHeight)
        let desiredTop = max(hardwareTop, expandedTop * (1 - p))
        let currentOffsetY = scrollView.contentOffset.y
        // Floor by `-contentOffset.y` while still within the initial top band so UIKit never
        // clamps `contentOffset.y` upward under the user's finger or during status-bar transitions.
        let scrollFloorTop = min(expandedTop, max(0, -currentOffsetY))
        let effectiveTop = max(desiredTop, scrollFloorTop)
        isTopInsetFlooredByScroll = (scrollFloorTop > desiredTop + 0.5)
        let effectiveBottom = max(0, view.safeAreaInsets.bottom)

        let topChanged = abs(lastAppliedTopInset - effectiveTop) > 0.5
        let bottomChanged = abs(lastAppliedBottomInset - effectiveBottom) > 0.5
        if topChanged || bottomChanged {
            let previousTop = lastAppliedTopInset
            let wasRestingAtTop = (previousTop < 0 && abs(currentOffsetY) < 1.0)
                || (previousTop >= 0 && abs(currentOffsetY + previousTop) < 1.5 && p < 0.01)
            lastAppliedTopInset = effectiveTop
            lastAppliedBottomInset = effectiveBottom
            let insets = UIEdgeInsets(top: effectiveTop, left: 0, bottom: effectiveBottom, right: 0)
            scrollView.contentInset = insets
            scrollView.verticalScrollIndicatorInsets = insets
            if #available(iOS 26.0, *) {
                webView.obscuredContentInsets = insets
            }
            if wasRestingAtTop, !scrollView.isTracking, !scrollView.isDragging {
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: -effectiveTop), animated: false)
            }
        }
    }

    private func bindExternalCollapseCallback() {
        collapseModel?.onExternalProgressChange = { [weak self] target in
            self?.applyExternalProgress(target)
        }
    }

    private func applyExternalProgress(_ target: CGFloat) {
        pendingProgress = nil
        let clamped = allowScrollCollapse ? min(1, max(0, target)) : 0
        let currentOffsetY = hostedWebView?.scrollView.contentOffset.y ?? 0
        scrollState.syncExternal(progress: clamped, contentOffsetY: currentOffsetY)
        syncWebViewInsets()
        if clamped <= 0.01, let scrollView = hostedWebView?.scrollView, scrollView.contentOffset.y <= 2 {
            let topRest = -scrollView.adjustedContentInset.top
            if scrollView.contentOffset.y > topRest + 1 {
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: topRest), animated: true)
            }
        }
    }

    func syncExternalCollapseState() {
        guard !isUpdatingModelInternally, pendingProgress == nil, let model = collapseModel else { return }
        let target = allowScrollCollapse ? model.progress : 0
        guard abs(scrollState.progress - target) > 0.005 else { return }
        let currentOffsetY = hostedWebView?.scrollView.contentOffset.y ?? 0
        scrollState.syncExternal(progress: target, contentOffsetY: currentOffsetY)
        syncWebViewInsets()
    }

    func detachScrollObservers() {
        pendingProgress = nil
        contentOffsetObservation?.invalidate()
        contentOffsetObservation = nil
        hostedWebView?.scrollView.panGestureRecognizer.removeTarget(self, action: #selector(handleScrollPanGesture(_:)))
        setContentScrollView(nil, for: [.top, .bottom])
    }

    func attach(_ webView: WKWebView?) {
        guard hostedWebView !== webView else { return }
        let previousWebView = hostedWebView
        detachScrollObservers()
        if let previousWebView {
            // Hide immediately, then defer `removeFromSuperview()` to the next RunLoop turn.
            // Calling `removeFromSuperview()` synchronously inside `updateUIViewController` while
            // the outgoing `WKWebView` holds first responder triggers `UIResponder.nextFirstResponder`
            // -> `_UIHostingView.canBecomeFirstResponder` -> SwiftUI `AttributeGraph` re-entrancy deadlock.
            previousWebView.isHidden = true
            previousWebView.isUserInteractionEnabled = false
            DispatchQueue.main.async { [weak self, weak previousWebView] in
                guard let self, let previousWebView,
                      previousWebView !== self.hostedWebView,
                      previousWebView.superview === self.view else { return }
                previousWebView.endEditing(true)
                previousWebView.removeFromSuperview()
            }
        }
        hostedWebView = webView
        lastAppliedMaxViewportTop = -1
        lastAppliedTopInset = -1
        lastAppliedBottomInset = -1
        isTopInsetFlooredByScroll = false
        scrollState.reset()
        guard let webView else {
            syncContentScrollViewOwnership()
            return
        }
        webView.isHidden = false
        webView.isUserInteractionEnabled = true
        // Manage scroll & obscured insets explicitly via `contentInset` + `WKWebView.obscuredContentInsets`
        // so `NavigationStack`'s phantom 24 pt inline bar inset never pins site sticky headers 24 pt below the top edge.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, *) {
            webView.scrollView.topEdgeEffect.style = .soft
        }
        webView.frame = view.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if webView.superview !== view {
            view.addSubview(webView)
        } else {
            view.bringSubviewToFront(webView)
        }
        // Register WebKit's scroll view with UIKit so `TabView.tabBarMinimizeBehavior(.onScrollDown)`
        // natively minimizes the Inner Portrait bottom tab bar alongside the top domain pill.
        syncContentScrollViewOwnership()
        syncViewportInsetBounds()
        syncWebViewInsets()

        // Passively observe `contentOffset` via KVO and pan end via `panGestureRecognizer.addTarget`
        // without ever replacing `WKWebView`'s own `UIScrollViewDelegate`.
        webView.scrollView.panGestureRecognizer.addTarget(self, action: #selector(handleScrollPanGesture(_:)))
        contentOffsetObservation = webView.scrollView.observe(
            \.contentOffset,
            options: [.new]
        ) { [weak self] scrollView, _ in
            MainActor.assumeIsolated {
                self?.handleScrollOffsetChange(scrollView)
            }
        }
    }

    @objc private func handleScrollPanGesture(_ pan: UIPanGestureRecognizer) {
        guard allowScrollCollapse,
              pan.state == .ended || pan.state == .cancelled,
              let scrollView = hostedWebView?.scrollView else {
            return
        }
        let velocityY = pan.velocity(in: scrollView).y
        let preferMinimize: Bool?
        if velocityY < -120 {
            preferMinimize = true
        } else if velocityY > 120 {
            preferMinimize = false
        } else {
            preferMinimize = nil
        }

        if scrollState.settleIfPartial(preferMinimize: preferMinimize) {
            syncWebViewInsets()
            emitProgress(scrollState.progress, animated: true)
        }
    }

    private func handleScrollOffsetChange(_ scrollView: UIScrollView) {
        guard allowScrollCollapse else { return }
        let isUserDriven = scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
        let changed = scrollState.handleScroll(
            contentOffsetY: scrollView.contentOffset.y,
            topInset: scrollView.adjustedContentInset.top,
            bottomInset: scrollView.adjustedContentInset.bottom,
            contentHeight: scrollView.contentSize.height,
            viewportHeight: scrollView.bounds.height,
            isUserDriven: isUserDriven
        )
        if changed || (scrollState.progress > 0.001 && (scrollView.contentOffset.y < 0 || isTopInsetFlooredByScroll)) {
            syncWebViewInsets()
        }
        if changed {
            // Finger-tracked during drag (`animated: false`), spring-smoothed on programmatic scroll-to-top (`animated: true`).
            emitProgress(scrollState.progress, animated: !isUserDriven)
        }
    }

    private func emitProgress(_ nextProgress: CGFloat, animated: Bool) {
        guard let model = collapseModel else { return }
        // KVO can deliver several offsets per run-loop turn, including a reversal.
        // Insets track the finger immediately. SwiftUI only needs the latest value.
        guard pendingProgress != nil || abs(model.progress - nextProgress) > 0.001 else { return }
        pendingProgress = (nextProgress, animated)
        guard !progressUpdateQueued else { return }
        progressUpdateQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.progressUpdateQueued = false
            guard let update = self.pendingProgress, let model = self.collapseModel else { return }
            self.pendingProgress = nil
            self.isUpdatingModelInternally = true
            defer { self.isUpdatingModelInternally = false }
            model.updateFromScroll(update.value, animated: update.animated)
        }
    }
}

struct NativeWebKitHost: UIViewControllerRepresentable {
    let webView: WKWebView?
    let desiredTopOverlayHeight: CGFloat
    let collapseModel: BrowserChromeCollapseModel
    let allowScrollCollapse: Bool
    let isScrollViewActive: Bool

    func makeUIViewController(context: Context) -> NativeWebKitHostController {
        let vc = NativeWebKitHostController()
        vc.view.backgroundColor = .clear
        vc.collapseModel = collapseModel
        vc.allowScrollCollapse = allowScrollCollapse
        vc.isScrollViewActive = isScrollViewActive
        vc.desiredTopOverlayHeight = desiredTopOverlayHeight
        vc.attach(webView)
        vc.syncExternalCollapseState()
        return vc
    }

    func updateUIViewController(_ uiViewController: NativeWebKitHostController, context: Context) {
        uiViewController.collapseModel = collapseModel
        uiViewController.allowScrollCollapse = allowScrollCollapse
        uiViewController.isScrollViewActive = isScrollViewActive
        uiViewController.desiredTopOverlayHeight = desiredTopOverlayHeight
        uiViewController.attach(webView)
        uiViewController.syncExternalCollapseState()
    }

    static func dismantleUIViewController(_ uiViewController: NativeWebKitHostController, coordinator: ()) {
        uiViewController.detachScrollObservers()
    }
}
