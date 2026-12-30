import SwiftUI
import UIKit

struct OmniboxLoadingProgressStrip: View {
    let session: CleanroomWebKitSession
    let accentColor: Color

    var body: some View {
        if session.isLoading {
            let clamped = min(1.0, max(0.10, session.estimatedProgress))
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(.primary.opacity(0.06))
                Rectangle()
                    .fill(accentColor)
                    .scaleEffect(x: clamped, y: 1, anchor: .leading)
                    .animation(.easeOut(duration: 0.18), value: clamped)
            }
            .frame(height: 2.5)
            .padding(.horizontal, 12)
            .transition(.opacity)
        }
    }
}

// MARK: - Isolated Continuous Scroll-Collapse State & Persistent Liquid Glass Overlay

@MainActor
@Observable
final class BrowserChromeCollapseModel {
    /// Continuous collapse fraction: `0.0` (expanded 36 pt omnibox) ... `1.0` (24 pt centered domain pill).
    var progress: CGFloat = 0 {
        didSet {
            updateImmersiveHiddenIfNeeded()
        }
    }

    /// Discrete hysteresis-filtered immersive state (`true` when chrome is collapsed to the compact pill).
    /// Drives system status-bar hiding (`prefersStatusBarHidden`) at most once per direction change—never at 120 Hz.
    private(set) var isImmersiveHidden: Bool = false

    @ObservationIgnored
    var onImmersiveHiddenChange: ((Bool) -> Void)?

    @ObservationIgnored
    var onExternalProgressChange: ((CGFloat) -> Void)?

    func updateFromScroll(_ nextProgress: CGFloat, animated: Bool) {
        let clamped = min(1, max(0, nextProgress))
        guard abs(progress - clamped) > 0.001 else { return }
        if animated {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                progress = clamped
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                progress = clamped
            }
        }
    }

    func setExternalProgress(_ target: CGFloat, animated: Bool) {
        let clamped = min(1, max(0, target))
        if animated {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                progress = clamped
            }
        } else {
            progress = clamped
        }
        onExternalProgressChange?(clamped)
    }

    private func updateImmersiveHiddenIfNeeded() {
        let next: Bool
        if progress >= 0.55 {
            next = true
        } else if progress <= 0.45 {
            next = false
        } else {
            return
        }
        guard next != isImmersiveHidden else { return }
        isImmersiveHidden = next
        onImmersiveHiddenChange?(next)
    }
}

@MainActor
private enum BrowserCompactPillWidthCache {
    private static var widths: [String: CGFloat] = [:]
    private static let font = UIFont.systemFont(ofSize: 11.5, weight: .semibold)

    static func width(title: String, hasIcon: Bool, maxWidth: CGFloat) -> CGFloat {
        let key = "\(title)|\(hasIcon ? 1 : 0)|\(Int(maxWidth))"
        if let cached = widths[key] {
            return cached
        }
        let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let iconWidth: CGFloat = hasIcon ? 14 : 0
        let resolved = min(maxWidth, max(72, textWidth + iconWidth + 24))
        if widths.count >= 64 {
            widths.removeAll(keepingCapacity: true)
        }
        widths[key] = resolved
        return resolved
    }
}

struct BrowserFloatingTopChromeOverlay<
    OmniboxExpandedContent: View,
    BackButtonContent: View,
    TrailingCapsuleContent: View
>: View {
    let collapseModel: BrowserChromeCollapseModel
    let allowScrollCollapse: Bool
    let viewportWidth: CGFloat
    let layout: BrowserTopChromeLayout
    let isVerticalRailActive: Bool
    let hasBackButton: Bool
    let trailingClusterWidth: CGFloat
    let compactDomainTitle: String
    let isPrivate: Bool
    let isInsecureHTTP: Bool
    let profileSymbolName: String?
    let profileAccent: Color
    let privateAccent: Color
    let warningTint: Color
    let glassIconPrimary: Color
    let progressAccent: Color
    let session: CleanroomWebKitSession
    let canSwipeSwitchTabs: Bool
    let onSwipeTabDelta: (Int) -> Void
    let onExpandFromPill: () -> Void
    let omniboxExpandedContent: OmniboxExpandedContent
    let backButtonContent: BackButtonContent
    let trailingCapsuleContent: TrailingCapsuleContent

    private var measuredCompactPillWidth: CGFloat {
        let hasIcon = isPrivate || isInsecureHTTP || profileSymbolName != nil
        return BrowserCompactPillWidthCache.width(
            title: compactDomainTitle,
            hasIcon: hasIcon,
            maxWidth: layout.compactMaxWidth
        )
    }

    var body: some View {
        let p: CGFloat = allowScrollCollapse ? min(1, max(0, collapseModel.progress)) : 0
        let capsuleFrame = layout.omniboxFrame(
            viewportWidth: viewportWidth,
            isVerticalRailActive: isVerticalRailActive,
            hasBackButton: hasBackButton,
            trailingClusterWidth: trailingClusterWidth,
            compactPillWidth: measuredCompactPillWidth,
            progress: p
        )
        let expandedOpacity = max(0, 1 - p * 2.15)
        let compactOpacity = max(0, (p - 0.42) / 0.58)
        let isExpandedInteractive = p < 0.35
        let showExpandedSiblings = !isVerticalRailActive && p < 0.35
        let isPillTapActive = p >= 0.5

        GlassEffectContainer(spacing: 8) {
            ZStack(alignment: .topLeading) {
                if showExpandedSiblings && hasBackButton {
                    backButtonContent
                        .glassEffectTransition(.materialize)
                        .offset(x: layout.leading, y: layout.top)
                        .transition(.opacity)
                }

                // Single persistent Liquid Glass capsule: smoothly morphs from 36 pt omnibox
                // to 24 pt top-edge centered domain pill without ever unmounting `UITextField`.
                ZStack {
                    omniboxExpandedContent
                        .opacity(expandedOpacity)
                        .allowsHitTesting(isExpandedInteractive)
                        .accessibilityHidden(!isExpandedInteractive)

                    HStack(spacing: 4) {
                        if isPrivate {
                            Image(systemName: "hand.raised.fill")
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(privateAccent)
                        } else if isInsecureHTTP {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(warningTint)
                        } else if let profileSymbolName {
                            Image(systemName: profileSymbolName)
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(profileAccent)
                        }

                        Text(compactDomainTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(glassIconPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 12)
                    .opacity(compactOpacity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .frame(width: capsuleFrame.width, height: capsuleFrame.height)
                .overlay(alignment: .bottom) {
                    if expandedOpacity > 0.01 {
                        OmniboxLoadingProgressStrip(
                            session: session,
                            accentColor: progressAccent
                        )
                        .clipShape(Capsule())
                        .opacity(expandedOpacity)
                    }
                }
                .clipShape(Capsule())
                .glassEffect(.regular.interactive(), in: Capsule())
                .simultaneousGesture(
                    DragGesture(minimumDistance: (canSwipeSwitchTabs && isExpandedInteractive) ? 24 : 10_000, coordinateSpace: .local)
                        .onEnded { value in
                            guard canSwipeSwitchTabs && isExpandedInteractive else { return }
                            let dx = value.translation.width
                            let dy = value.translation.height
                            guard abs(dx) >= 48, abs(dx) > abs(dy) * 1.4 else { return }
                            onSwipeTabDelta(dx < 0 ? 1 : -1)
                        }
                )
                .overlay(alignment: .top) {
                    if isPillTapActive {
                        Button(action: onExpandFromPill) {
                            Color.clear
                                .frame(width: max(capsuleFrame.width, 84), height: capsuleFrame.height + 10)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("Expand address bar, \(compactDomainTitle)"))
                        .accessibilityIdentifier("browser-minimized-pill")
                    }
                }
                .offset(x: capsuleFrame.minX, y: capsuleFrame.minY)

                if showExpandedSiblings {
                    let trailingX = max(layout.leading, viewportWidth - layout.trailing - trailingClusterWidth)
                    trailingCapsuleContent
                        .glassEffectTransition(.materialize)
                        .offset(x: trailingX, y: layout.top)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.snappy(duration: 0.2), value: showExpandedSiblings)
        }
    }
}
