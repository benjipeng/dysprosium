import Foundation

/// Isolated `.defaultClient` JavaScript probes supporting Dysprosium's native WebKit Shield runtime.
/// Kept completely invisible to page scripts (`WKContentWorld.defaultClient`) with zero scroll/mousemove
/// listeners and zero `MutationObserver` overhead to preserve 120 Hz ProMotion smooth scrolling.
public enum ShieldRuntimeProbes {
    /// Lightweight (~1.8 KB) passive click-capture probe injected in `.defaultClient` at `.atDocumentStart`
    /// (`forMainFrameOnly: false`) ONLY when `shieldEnabled == true`.
    /// - Inspects discrete `pointerdown` / `click` targets for invisible/transparent full-viewport click-hijack
    ///   overlays, untrusted synthetic clicks (`!e.isTrusted`), and cross-origin `target="_blank"` anchors.
    /// - Posts `{ type: "gestureAudit", ... }` via `BrowserInjectedScripts.clientBridgeMessageHandlerName`
    ///   ONLY on suspicious/overlay/cross-origin-blank clicks (0 IPC on routine taps or scrolling).
    /// - Exposes `window.__dysNeutralizeLastHijackOverlay()` in `.defaultClient` so Swift can disable
    ///   `pointer-events` and hide ONLY the exact confirmed hijacking element after blocking its popup.
    public static let popupGestureProvenanceProbe = #"""
    (function() {
        if (window.__dysPopupProbeInstalled) return;
        window.__dysPopupProbeInstalled = true;

        const mkRef = typeof WeakRef === 'function'
            ? function(el) { return new WeakRef(el); }
            : function(el) { return { deref: function() { return el; } }; };

        let lastHijackCandidate = null;
        let lastPostedAt = 0;
        let lastPostedOverlay = false;
        let lastAuditCache = null;

        function isTransparentBg(bg) {
            if (!bg || bg === 'transparent' || bg === 'rgba(0, 0, 0, 0)') return true;
            return /^rgba\(\s*\d+\s*,\s*\d+\s*,\s*\d+\s*,\s*0(?:\.0+)?\s*\)$/i.test(bg);
        }

        function resolveHttpHref(raw) {
            if (!raw || typeof raw !== 'string') return '';
            const trimmed = raw.trim();
            if (!trimmed || trimmed.startsWith('javascript:') || trimmed.startsWith('#')) return '';
            try {
                const u = new URL(trimmed, document.baseURI);
                if (u.protocol === 'http:' || u.protocol === 'https:') return u.href;
            } catch (_) {}
            return '';
        }

        function isCrossOriginHref(href) {
            if (!href) return false;
            try {
                const targetHost = new URL(href).hostname.toLowerCase();
                const currentHost = (window.location && window.location.hostname || '').toLowerCase();
                return Boolean(targetHost && currentHost && targetHost !== currentHost);
            } catch (_) {
                return false;
            }
        }

        function isNeutralizableOverlay(el) {
            if (!el || el.nodeType !== 1) return false;
            const tag = el.tagName;
            if (!tag || tag === 'HTML' || tag === 'BODY' || tag === 'VIDEO' || tag === 'AUDIO' || tag === 'IFRAME') {
                return false;
            }
            return true;
        }

        function hasUnderlyingMedia(excludeNode, clientX, clientY) {
            if (typeof document.elementsFromPoint !== 'function') return false;
            if (typeof clientX !== 'number' || typeof clientY !== 'number' || !isFinite(clientX) || !isFinite(clientY)) {
                return false;
            }
            try {
                const stack = document.elementsFromPoint(clientX, clientY);
                for (let i = 0; i < stack.length && i < 12; i++) {
                    const node = stack[i];
                    if (!node || node === excludeNode || (excludeNode && excludeNode.contains && excludeNode.contains(node))) {
                        continue;
                    }
                    const tag = node.tagName;
                    if (tag === 'VIDEO' || tag === 'IFRAME') return true;
                    if (typeof node.matches === 'function' && node.matches('[class*="player" i], [id*="player" i], .vjs-tech, .jw-video')) {
                        return true;
                    }
                }
            } catch (_) {}
            return false;
        }

        function isNewWindowTarget(rawTarget) {
            if (!rawTarget || typeof rawTarget !== 'string') return false;
            const t = rawTarget.trim().toLowerCase();
            if (!t) return false;
            return t !== '_self' && t !== '_parent' && t !== '_top';
        }

        function anchorOpensNewWindow(anchor) {
            if (!anchor) return false;
            const ownTarget = (anchor.getAttribute && anchor.getAttribute('target')) || '';
            if (ownTarget.trim()) {
                return isNewWindowTarget(ownTarget);
            }
            const doc = anchor.ownerDocument || document;
            const baseEl = doc && doc.querySelector ? doc.querySelector('base[target]') : null;
            const baseTarget = baseEl ? (baseEl.getAttribute('target') || '') : '';
            return isNewWindowTarget(baseTarget);
        }

        function resolveComposedTargetAndAnchor(e) {
            const path = (e && typeof e.composedPath === 'function') ? e.composedPath() : null;
            let target = null;
            let anchor = null;
            if (path && path.length > 0) {
                for (let i = 0; i < path.length; i++) {
                    const node = path[i];
                    if (!node || node.nodeType !== 1) continue;
                    if (!target) target = node;
                    if (!anchor && typeof node.matches === 'function' && node.matches('a[href]')) {
                        anchor = node;
                        break;
                    }
                }
            }
            if (!target) {
                let fallback = e && e.target;
                if (fallback && fallback.nodeType === 3) fallback = fallback.parentElement;
                if (fallback && fallback.nodeType === 1) target = fallback;
            }
            if (!anchor && target && typeof target.closest === 'function') {
                anchor = target.closest('a[href]');
            }
            return { target: target, anchor: anchor };
        }

        function inspectElementForHijack(el, anchor, anchorHref, clientX, clientY) {
            const candidate = anchor || el;
            if (!isNeutralizableOverlay(candidate)) {
                return { isInvisibleOverlay: false, isSuspiciousTransparent: false, overMedia: false, areaRatio: 0, overlayNode: null };
            }
            try {
                const cs = window.getComputedStyle ? window.getComputedStyle(candidate) : null;
                if (!cs) {
                    return { isInvisibleOverlay: false, isSuspiciousTransparent: false, overMedia: false, areaRatio: 0, overlayNode: null };
                }
                const opacity = parseFloat(cs.opacity);
                const hiddenStyle = (isFinite(opacity) && opacity < 0.08) || cs.visibility === 'hidden';
                const pos = cs.position;
                const isPositioned = pos === 'fixed' || pos === 'absolute';
                const transparentSurface = isTransparentBg(cs.backgroundColor) && (!cs.backgroundImage || cs.backgroundImage === 'none');
                let isBlanket = false;
                let isSuspiciousTransparent = false;
                let overMedia = false;
                let areaRatio = 0;

                if (hiddenStyle || (isPositioned && transparentSurface)) {
                    const rect = candidate.getBoundingClientRect ? candidate.getBoundingClientRect() : null;
                    const vw = Math.max(1, window.innerWidth || 1);
                    const vh = Math.max(1, window.innerHeight || 1);
                    const computedRatio = rect ? ((rect.width * rect.height) / (vw * vh)) : 0;
                    const textLen = (candidate.textContent || '').trim().length;
                    const hasVisibleChild = Boolean(candidate.querySelector && candidate.querySelector('img, svg, canvas, video, input, button'));
                    const minimalContent = textLen <= 2 && !hasVisibleChild;

                    if (hiddenStyle && (computedRatio >= 0.05 || anchor)) {
                        areaRatio = computedRatio;
                        isBlanket = true;
                        overMedia = hasUnderlyingMedia(candidate, clientX, clientY);
                    } else if (isPositioned && transparentSurface && minimalContent) {
                        areaRatio = computedRatio;
                        if (computedRatio >= 0.12) {
                            overMedia = hasUnderlyingMedia(candidate, clientX, clientY);
                        }
                        if (overMedia && computedRatio >= 0.12) {
                            isBlanket = true;
                        } else if (computedRatio >= 0.75) {
                            isBlanket = true;
                        } else if (computedRatio >= 0.35) {
                            if (!anchor || !anchorHref) {
                                isBlanket = true;
                            } else {
                                // Positioned transparent anchor (e.g. `.stretched-link` card) with real href:
                                // keep `isInvisibleOverlay: false` so honest targets pass, while reporting `areaRatio`
                                // and retaining `overlayNode` so Swift can still block/neutralize mismatched hijacks.
                                isSuspiciousTransparent = true;
                            }
                        }
                    }
                }

                return {
                    isInvisibleOverlay: isBlanket,
                    isSuspiciousTransparent: isSuspiciousTransparent,
                    overMedia: overMedia,
                    areaRatio: areaRatio,
                    overlayNode: (isBlanket || isSuspiciousTransparent) ? candidate : null
                };
            } catch (_) {
                return { isInvisibleOverlay: false, isSuspiciousTransparent: false, overMedia: false, areaRatio: 0, overlayNode: null };
            }
        }

        function postAudit(payload) {
            try {
                const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dysprosiumClientBridge;
                if (h) h.postMessage(payload);
            } catch (_) {}
        }

        function handleGesture(e) {
            try {
                const resolved = resolveComposedTargetAndAnchor(e);
                const target = resolved.target;
                if (!target || target.nodeType !== 1) return;

                const anchor = resolved.anchor;
                const trusted = Boolean(e && e.isTrusted);
                const tag = target.tagName;
                if (!anchor && trusted && (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT')) {
                    return;
                }

                const anchorHref = anchor ? resolveHttpHref(anchor.getAttribute('href') || anchor.href || '') : '';
                const anchorTargetBlank = anchorOpensNewWindow(anchor);
                const crossOriginAnchor = isCrossOriginHref(anchorHref);
                const now = performance.now ? performance.now() : Date.now();

                let finalCheck = null;
                if (e && e.type === 'click' && lastAuditCache && (now - lastAuditCache.ts) < 400) {
                    const cachedTarget = lastAuditCache.targetRef ? lastAuditCache.targetRef.deref() : null;
                    const cachedAnchor = lastAuditCache.anchorRef ? lastAuditCache.anchorRef.deref() : null;
                    if (cachedTarget === target && cachedAnchor === anchor) {
                        finalCheck = {
                            isInvisibleOverlay: lastAuditCache.isInvisibleOverlay,
                            isSuspiciousTransparent: lastAuditCache.isSuspiciousTransparent,
                            overMedia: lastAuditCache.overMedia,
                            areaRatio: lastAuditCache.areaRatio,
                            overlayNode: lastAuditCache.overlayNodeRef ? lastAuditCache.overlayNodeRef.deref() : null
                        };
                    }
                }
                if (!finalCheck) {
                    const primaryCheck = inspectElementForHijack(target, anchor, anchorHref, e.clientX, e.clientY);
                    finalCheck = primaryCheck;
                    if (!primaryCheck.isInvisibleOverlay && anchor && target !== anchor) {
                        const innerCheck = inspectElementForHijack(target, null, '', e.clientX, e.clientY);
                        if (innerCheck.isInvisibleOverlay) finalCheck = innerCheck;
                    }
                    if (e && e.type === 'pointerdown') {
                        lastAuditCache = {
                            targetRef: mkRef(target),
                            anchorRef: anchor ? mkRef(anchor) : null,
                            ts: now,
                            isInvisibleOverlay: finalCheck.isInvisibleOverlay,
                            isSuspiciousTransparent: finalCheck.isSuspiciousTransparent,
                            overMedia: finalCheck.overMedia,
                            areaRatio: finalCheck.areaRatio,
                            overlayNodeRef: finalCheck.overlayNode ? mkRef(finalCheck.overlayNode) : null
                        };
                    }
                }

                const shouldReport = finalCheck.isInvisibleOverlay
                    || finalCheck.isSuspiciousTransparent
                    || !trusted
                    || (anchorTargetBlank && crossOriginAnchor)
                    || (crossOriginAnchor && finalCheck.overMedia);
                if (!shouldReport) return;

                if ((now - lastPostedAt) < 80 && !(!lastPostedOverlay && finalCheck.isInvisibleOverlay)) {
                    if (finalCheck.overlayNode) lastHijackCandidate = mkRef(finalCheck.overlayNode);
                    return;
                }
                lastPostedAt = now;
                lastPostedOverlay = finalCheck.isInvisibleOverlay;

                if (finalCheck.overlayNode) {
                    lastHijackCandidate = mkRef(finalCheck.overlayNode);
                }

                postAudit({
                    type: 'gestureAudit',
                    isTrusted: trusted,
                    isInvisibleOverlay: finalCheck.isInvisibleOverlay,
                    overMedia: finalCheck.overMedia,
                    areaRatio: Number((finalCheck.areaRatio || 0).toFixed(3)),
                    anchorHref: anchorHref,
                    anchorTargetBlank: anchorTargetBlank,
                    isMainFrame: (window === window.top)
                });
            } catch (_) {}
        }

        document.addEventListener('pointerdown', handleGesture, { capture: true, passive: true });
        document.addEventListener('click', handleGesture, { capture: true, passive: true });

        window.__dysNeutralizeLastHijackOverlay = function() {
            try {
                const el = lastHijackCandidate ? lastHijackCandidate.deref() : null;
                lastHijackCandidate = null;
                if (!isNeutralizableOverlay(el)) return false;
                el.style.setProperty('pointer-events', 'none', 'important');
                el.style.setProperty('display', 'none', 'important');
                return true;
            } catch (_) {
                return false;
            }
        };
    })();
    """#

    /// Passive `.defaultClient` resource-error subresource telemetry probe (`.atDocumentStart`, `forMainFrameOnly: true`).
    /// Captures failed `SCRIPT`/`IMG`/`IFRAME`/`LINK` loads (dropped by `WKContentRuleList`), caps at 200 URLs/page,
    /// batches every >= 500 ms with zero scroll/mutation overhead, and posts
    /// `{ type: "shieldStatsDelta", resourceHosts: { host: count } }` to `BrowserInjectedScripts.clientBridgeMessageHandlerName`.
    public static let resourceTelemetryProbe = #"""
    (function() {
        if (window !== window.top) return;
        if (window.__dysTelemetryProbeInstalled) return;
        window.__dysTelemetryProbeInstalled = true;

        const MAX_TRACKED_URLS = 200;
        const FLUSH_INTERVAL_MS = 550;
        const TRACKED_TAGS = { SCRIPT: 1, IMG: 1, IFRAME: 1, LINK: 1 };

        const seenURLs = new Set();
        let pendingHosts = Object.create(null);
        let pendingTotal = 0;
        let flushTimer = null;

        function currentHostname() {
            try {
                return String((window.location && window.location.hostname) || '').toLowerCase();
            } catch (_) {
                return '';
            }
        }

        function postDelta(hostsMap) {
            try {
                const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dysprosiumClientBridge;
                if (h) {
                    h.postMessage({
                        type: 'shieldStatsDelta',
                        resourceHosts: hostsMap
                    });
                }
            } catch (_) {}
        }

        function flushNow() {
            if (flushTimer !== null) {
                clearTimeout(flushTimer);
                flushTimer = null;
            }
            if (pendingTotal <= 0) return;
            const snapshot = pendingHosts;
            pendingHosts = Object.create(null);
            pendingTotal = 0;
            postDelta(snapshot);
        }

        function scheduleFlush() {
            if (flushTimer !== null) return;
            flushTimer = setTimeout(flushNow, FLUSH_INTERVAL_MS);
        }

        function recordURL(rawUrl, tag) {
            if (!rawUrl || typeof rawUrl !== 'string') return;
            if (seenURLs.size >= MAX_TRACKED_URLS) return;
            const trimmed = rawUrl.trim();
            if (!trimmed || trimmed.startsWith('data:') || trimmed.startsWith('blob:') || trimmed.startsWith('javascript:') || trimmed.startsWith('about:')) {
                return;
            }
            try {
                const resolved = new URL(trimmed, document.baseURI);
                if (resolved.protocol !== 'http:' && resolved.protocol !== 'https:') return;
                const host = (resolved.hostname || '').toLowerCase();
                if (!host) return;
                // Skip same-origin IMG 404s so broken avatars do not inflate blocked-ad counts.
                if (tag === 'IMG' && host === currentHostname()) return;
                const href = resolved.href;
                if (seenURLs.has(href)) return;
                seenURLs.add(href);
                pendingHosts[host] = (pendingHosts[host] || 0) + 1;
                pendingTotal += 1;
                scheduleFlush();
            } catch (_) {}
        }

        window.addEventListener('error', function(e) {
            try {
                const target = e && e.target;
                if (!target || target === window || target.nodeType !== 1) return;
                const tag = target.tagName;
                if (!TRACKED_TAGS[tag]) return;
                const url = target.currentSrc || target.src || target.href
                    || (typeof target.getAttribute === 'function' && (target.getAttribute('src') || target.getAttribute('href')))
                    || '';
                if (url) recordURL(url, tag);
            } catch (_) {}
        }, { capture: true, passive: true });

        window.addEventListener('pagehide', flushNow, { passive: true });
    })();
    """#

    /// On-demand Element Zapper / Picker script (0 bytes until user activates).
    /// Evaluated in `.defaultClient`; renders a closed ShadowRoot highlight overlay; exposes:
    /// `window.__dysPickerStepParent()`, `window.__dysPickerStepChild()`,
    /// `window.__dysPickerUndoZap()`, `window.__dysPickerConfirm()`, `window.__dysPickerCancel()`.
    /// Posts `{ type: "pickerState", mode, selector, matchCount, canStepParent, canStepChild, zappedCount }`
    /// and `{ type: "pickerCommit", selector, host }` to `BrowserInjectedScripts.clientBridgeMessageHandlerName`.
    public static func makeElementPickerActivationScript(mode: String) -> String {
        let normalizedMode = (mode == "zapper") ? "zapper" : "picker"
        return #"""
        (function() {
            const MODE = '\#(normalizedMode)';
            try {
                if (typeof window.__dysPickerCancel === 'function') {
                    window.__dysPickerCancel(true);
                }
            } catch (_) {}

            const docEl = document.documentElement;
            if (!docEl) return;

            const host = document.createElement('div');
            host.setAttribute('data-dys-picker-host', '1');
            host.style.cssText = 'all:initial!important;position:fixed!important;inset:0!important;z-index:2147483647!important;pointer-events:none!important;';
            const shadow = host.attachShadow({ mode: 'closed' });

            const accentColor = MODE === 'zapper' ? '#FF453A' : '#0A84FF';
            const fillColor = MODE === 'zapper' ? 'rgba(255,69,58,0.18)' : 'rgba(10,132,255,0.18)';

            const styleEl = document.createElement('style');
            styleEl.textContent =
                '.hl{position:fixed;box-sizing:border-box;border:2px solid ' + accentColor + ';' +
                'background:' + fillColor + ';border-radius:4px;pointer-events:none;display:none;' +
                'transition:left 50ms linear,top 50ms linear,width 50ms linear,height 50ms linear;}' +
                '.tip{position:fixed;max-width:260px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;' +
                'padding:3px 7px;border-radius:6px;background:rgba(20,20,22,0.88);color:#fff;' +
                'font:600 11px/1.3 -apple-system,ui-monospace,SFMono-Regular,Menlo,monospace;' +
                'pointer-events:none;display:none;box-shadow:0 2px 8px rgba(0,0,0,0.28);}';
            const hlBox = document.createElement('div');
            hlBox.className = 'hl';
            const tipBox = document.createElement('div');
            tipBox.className = 'tip';
            shadow.appendChild(styleEl);
            shadow.appendChild(hlBox);
            shadow.appendChild(tipBox);
            docEl.appendChild(host);

            let active = true;
            let selectedEl = null;
            let hoveredEl = null;
            let currentSelector = '';
            let currentMatchCount = 0;
            const childTrail = [];
            const zappedStack = [];
            let rafHandle = 0;

            function cssEsc(str) {
                if (typeof CSS !== 'undefined' && typeof CSS.escape === 'function') {
                    return CSS.escape(str);
                }
                return String(str).replace(/([!"#$%&'()*+,./:;<=>?@[\\\]^`{|}~])/g, '\\$1');
            }

            function isSelectable(el) {
                if (!el || el.nodeType !== 1) return false;
                if (el === host || (host.contains && host.contains(el))) return false;
                const tag = el.tagName;
                if (!tag || tag === 'HTML' || tag === 'BODY') return false;
                return true;
            }

            function isStableToken(tok) {
                if (!tok || tok.length < 2 || tok.length > 48) return false;
                if (/^\d+$/.test(tok)) return false;
                if (/^(?:css|sc|jsx|styled|emotion|svelte|vue|ember)-[a-z0-9_-]{5,}$/i.test(tok)) return false;
                if (/[a-f0-9]{10,}/i.test(tok) && !/[g-z_-]/i.test(tok)) return false;
                return true;
            }

            function countMatches(sel) {
                if (!sel) return 0;
                try {
                    return document.querySelectorAll(sel).length;
                } catch (_) {
                    return 0;
                }
            }

            function localSegment(el) {
                const tag = (el.tagName || 'div').toLowerCase();
                if (el.id && isStableToken(el.id)) {
                    return '#' + cssEsc(el.id);
                }
                if (el.classList && el.classList.length) {
                    const classes = [];
                    for (let i = 0; i < el.classList.length && classes.length < 2; i++) {
                        const c = el.classList[i];
                        if (isStableToken(c) && c.indexOf(':') === -1) {
                            classes.push('.' + cssEsc(c));
                        }
                    }
                    if (classes.length) {
                        return tag + classes.join('');
                    }
                }
                const attrs = ['data-ad-slot', 'data-testid', 'data-ad', 'role', 'aria-label'];
                for (let i = 0; i < attrs.length; i++) {
                    const v = el.getAttribute && el.getAttribute(attrs[i]);
                    if (v && v.length > 0 && v.length <= 40 && v.indexOf('"') === -1 && v.indexOf('\n') === -1) {
                        return tag + '[' + attrs[i] + '="' + v.replace(/\\/g, '\\\\') + '"]';
                    }
                }
                return tag;
            }

            function computeSelector(el) {
                if (!isSelectable(el)) return '';
                if (el.id && isStableToken(el.id)) {
                    const idSel = '#' + cssEsc(el.id);
                    if (countMatches(idSel) > 0) return idSel;
                }
                const own = localSegment(el);
                const ownCount = countMatches(own);
                if (ownCount > 0 && ownCount <= 12 && own !== (el.tagName || '').toLowerCase()) {
                    return own;
                }
                const parts = [own];
                let cur = el.parentElement;
                let depth = 0;
                while (cur && isSelectable(cur) && depth < 3) {
                    const seg = localSegment(cur);
                    parts.unshift(seg);
                    const candidate = parts.join(' > ');
                    const m = countMatches(candidate);
                    if (m > 0 && m <= 8) return candidate;
                    if (seg.charAt(0) === '#') break;
                    cur = cur.parentElement;
                    depth++;
                }
                const joined = parts.join(' > ');
                if (countMatches(joined) > 0 && joined !== (el.tagName || '').toLowerCase()) {
                    return joined;
                }
                // Fallback: nth-of-type anchored to nearest identifiable ancestor
                const tag = (el.tagName || 'div').toLowerCase();
                let idx = 1;
                let sib = el.previousElementSibling;
                while (sib) {
                    if (sib.tagName === el.tagName) idx++;
                    sib = sib.previousElementSibling;
                }
                const parentSeg = (el.parentElement && isSelectable(el.parentElement)) ? localSegment(el.parentElement) + ' > ' : '';
                return parentSeg + tag + ':nth-of-type(' + idx + ')';
            }

            function postBridge(payload) {
                try {
                    const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dysprosiumClientBridge;
                    if (h) h.postMessage(payload);
                } catch (_) {}
            }

            function emitState(overrideMode) {
                const canParent = Boolean(selectedEl && isSelectable(selectedEl.parentElement));
                const canChild = Boolean(selectedEl && (childTrail.length > 0 || isSelectable(selectedEl.firstElementChild)));
                postBridge({
                    type: 'pickerState',
                    mode: overrideMode || MODE,
                    selector: currentSelector,
                    matchCount: currentMatchCount,
                    canStepParent: canParent,
                    canStepChild: canChild,
                    zappedCount: zappedStack.length
                });
            }

            function renderHighlight(el, labelText) {
                if (!el || !isSelectable(el)) {
                    hlBox.style.display = 'none';
                    tipBox.style.display = 'none';
                    return;
                }
                const r = el.getBoundingClientRect();
                if (!r || (r.width <= 0 && r.height <= 0)) {
                    hlBox.style.display = 'none';
                    tipBox.style.display = 'none';
                    return;
                }
                hlBox.style.display = 'block';
                hlBox.style.left = Math.max(0, r.left) + 'px';
                hlBox.style.top = Math.max(0, r.top) + 'px';
                hlBox.style.width = Math.max(2, r.width) + 'px';
                hlBox.style.height = Math.max(2, r.height) + 'px';

                tipBox.textContent = labelText || localSegment(el);
                tipBox.style.display = 'block';
                const tipTop = r.top > 28 ? (r.top - 24) : Math.min(window.innerHeight - 26, r.bottom + 4);
                const tipLeft = Math.max(6, Math.min(window.innerWidth - 266, r.left));
                tipBox.style.left = tipLeft + 'px';
                tipBox.style.top = Math.max(4, tipTop) + 'px';
            }

            function selectElement(el) {
                if (!isSelectable(el)) return;
                selectedEl = el;
                currentSelector = computeSelector(el);
                currentMatchCount = countMatches(currentSelector);
                renderHighlight(el, currentSelector + ' (' + currentMatchCount + ')');
                emitState();
            }

            function hitFromEvent(e) {
                if (typeof document.elementsFromPoint === 'function'
                    && isFinite(e.clientX) && isFinite(e.clientY)
                    && (e.clientX !== 0 || e.clientY !== 0)) {
                    const stack = document.elementsFromPoint(e.clientX, e.clientY);
                    for (let i = 0; i < stack.length; i++) {
                        if (isSelectable(stack[i])) return stack[i];
                    }
                }
                let t = e.target;
                if (t && t.nodeType === 3) t = t.parentElement;
                return isSelectable(t) ? t : null;
            }

            function onPointerMove(e) {
                if (!active || selectedEl) return;
                if (e.pointerType === 'touch') return;
                const hit = hitFromEvent(e);
                if (hit === hoveredEl) return;
                hoveredEl = hit;
                if (rafHandle) return;
                rafHandle = requestAnimationFrame(function() {
                    rafHandle = 0;
                    if (!active || selectedEl) return;
                    renderHighlight(hoveredEl, hoveredEl ? localSegment(hoveredEl) : '');
                });
            }

            function onClick(e) {
                if (!active) return;
                e.preventDefault();
                e.stopPropagation();
                if (typeof e.stopImmediatePropagation === 'function') e.stopImmediatePropagation();
                const hit = hitFromEvent(e);
                if (!hit) return;

                if (MODE === 'zapper') {
                    zappedStack.push({
                        el: hit,
                        prevDisplay: hit.style.getPropertyValue('display'),
                        prevPriority: hit.style.getPropertyPriority('display')
                    });
                    hit.style.setProperty('display', 'none', 'important');
                    hoveredEl = null;
                    hlBox.style.display = 'none';
                    tipBox.style.display = 'none';
                    emitState();
                    return;
                }

                childTrail.length = 0;
                selectElement(hit);
            }

            function onKeyDown(e) {
                if (!active) return;
                if (e.key === 'Escape') {
                    e.preventDefault();
                    e.stopPropagation();
                    window.__dysPickerCancel();
                }
            }

            function onViewportChange() {
                if (!active) return;
                const target = selectedEl || hoveredEl;
                if (!target || rafHandle) return;
                rafHandle = requestAnimationFrame(function() {
                    rafHandle = 0;
                    if (!active) return;
                    const t = selectedEl || hoveredEl;
                    renderHighlight(t, selectedEl ? (currentSelector + ' (' + currentMatchCount + ')') : (t ? localSegment(t) : ''));
                });
            }

            function teardown(silent) {
                if (!active) return;
                active = false;
                if (rafHandle) {
                    cancelAnimationFrame(rafHandle);
                    rafHandle = 0;
                }
                document.removeEventListener('pointermove', onPointerMove, true);
                document.removeEventListener('click', onClick, true);
                document.removeEventListener('keydown', onKeyDown, true);
                window.removeEventListener('scroll', onViewportChange, true);
                window.removeEventListener('resize', onViewportChange, true);
                try { host.remove(); } catch (_) {}
                try { delete window.__dysPickerStepParent; } catch (_) { window.__dysPickerStepParent = undefined; }
                try { delete window.__dysPickerStepChild; } catch (_) { window.__dysPickerStepChild = undefined; }
                try { delete window.__dysPickerUndoZap; } catch (_) { window.__dysPickerUndoZap = undefined; }
                try { delete window.__dysPickerConfirm; } catch (_) { window.__dysPickerConfirm = undefined; }
                try { delete window.__dysPickerCancel; } catch (_) { window.__dysPickerCancel = undefined; }
                if (!silent) {
                    currentSelector = '';
                    currentMatchCount = 0;
                    selectedEl = null;
                    emitState('none');
                }
            }

            document.addEventListener('pointermove', onPointerMove, true);
            document.addEventListener('click', onClick, true);
            document.addEventListener('keydown', onKeyDown, true);
            window.addEventListener('scroll', onViewportChange, { capture: true, passive: true });
            window.addEventListener('resize', onViewportChange, { capture: true, passive: true });

            window.__dysPickerStepParent = function() {
                if (!active || !selectedEl || !isSelectable(selectedEl.parentElement)) return false;
                childTrail.push(selectedEl);
                selectElement(selectedEl.parentElement);
                return true;
            };

            window.__dysPickerStepChild = function() {
                if (!active || !selectedEl) return false;
                const next = childTrail.length > 0 ? childTrail.pop() : selectedEl.firstElementChild;
                if (!isSelectable(next)) return false;
                selectElement(next);
                return true;
            };

            window.__dysPickerUndoZap = function() {
                if (!active || !zappedStack.length) return false;
                const item = zappedStack.pop();
                if (item && item.el) {
                    try {
                        if (item.prevDisplay) {
                            item.el.style.setProperty('display', item.prevDisplay, item.prevPriority || '');
                        } else {
                            item.el.style.removeProperty('display');
                        }
                    } catch (_) {}
                }
                emitState();
                return true;
            };

            window.__dysPickerConfirm = function() {
                if (!active) return false;
                if (MODE === 'picker') {
                    if (!currentSelector) return false;
                    const committedSel = currentSelector;
                    const committedHost = String((window.location && window.location.hostname) || '').toLowerCase();
                    try {
                        const nodes = document.querySelectorAll(committedSel);
                        for (let i = 0; i < nodes.length; i++) {
                            nodes[i].style.setProperty('display', 'none', 'important');
                        }
                    } catch (_) {}
                    teardown(true);
                    postBridge({
                        type: 'pickerCommit',
                        selector: committedSel,
                        host: committedHost
                    });
                    return true;
                }
                teardown(false);
                return true;
            };

            window.__dysPickerCancel = function(silent) {
                teardown(Boolean(silent));
                return true;
            };

            emitState();
        })();
        """#
    }
}
