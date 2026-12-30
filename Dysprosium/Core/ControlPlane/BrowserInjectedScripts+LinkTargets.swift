import Foundation

extension BrowserInjectedScripts {
    /// Resolve only explicit destinations on the actual event path. The event target
    /// seen outside a shadow tree may be its host rather than the link inside it.
    static let contextMenuTargetResolver = #"""
        function httpURL(raw) {
            if (!raw || !raw.trim() || raw.trim() === '#') return '';
            try {
                const url = new URL(raw, document.baseURI);
                return url.protocol === 'http:' || url.protocol === 'https:' ? url.href : '';
            } catch (_) { return ''; }
        }

        function contextTarget(path) {
            let link = null, image = null, raw = '';
            for (const node of path) {
                if (!node || node.nodeType !== 1) continue;
                if (!image && node.localName === 'img') image = node;
                if (node.localName === 'a' || node.localName === 'area') {
                    // SVGAnchorElement.href is an SVGAnimatedString.
                    raw = node.getAttribute('href') ?? node.getAttribute('xlink:href');
                    if (raw !== null) { link = node; break; }
                }
                if (node.getAttribute('role') === 'link') {
                    raw = node.getAttribute('data-href') || node.getAttribute('data-url');
                    if (raw) { link = node; break; }
                }
                if (node.hasAttribute('contenteditable') || ['input', 'textarea', 'button', 'select'].includes(node.localName)) break;
            }
            const href = httpURL(raw);
            const imgSrc = image ? httpURL(image.currentSrc || image.getAttribute('src')) : '';
            if (!href && !imgSrc) return null;
            return { href, imgSrc, element: href ? link : image };
        }
    """#

    // Store the last genuine press in the isolated world. Normal taps and scrolling
    // need no native messages or layout reads. WebKit's own link URL takes priority.
    static let contextMenuTargetProbe: String = {
        #if targetEnvironment(macCatalyst)
        let pointerSupport = macContextMenuPointerSupport
        #else
        let pointerSupport = ""
        #endif
        return #"""
        (() => {
            if (window.__dysprosiumTakePressedLink) return;
            \#(contextMenuTargetResolver)
            const passive = { capture: true, passive: true };
            let press = null;
            function rememberPress(event) {
                if (!event.isTrusted) return;
                press = null;
                if (event.pointerType === 'mouse' && event.button !== 2 && !event.ctrlKey) return;
                const hit = contextTarget(event.composedPath());
                if (!hit || !hit.href) return;
                press = { href: hit.href, element: new WeakRef(hit.element), time: performance.now() };
                document.addEventListener('scroll', clearPress, { ...passive, once: true });
            }
            window.__dysprosiumTakePressedLink = () => {
                const p = press;
                press = null;
                if (!p || performance.now() - p.time > 1600) return '';
                const element = p.element.deref();
                if (!element || !element.isConnected) return '';
                return contextTarget([element])?.href === p.href ? p.href : '';
            };
            document.addEventListener('pointerdown', rememberPress, passive);
            function clearPress() { press = null; }
            window.addEventListener('pagehide', clearPress, passive);
            \#(pointerSupport)
        })();
        """#
    }()

    #if targetEnvironment(macCatalyst)
    /// Catalyst requests a menu synchronously. Coalesce hover geometry reads, but
    /// refresh the exact target immediately on a secondary click or Control-click.
    private static let macContextMenuPointerSupport = #"""
        let scheduled = 0, lastHit = null;
        function post(payload) {
            try { window.webkit.messageHandlers.dysprosiumClientBridge.postMessage(payload); } catch (_) {}
        }
        function clearHover() {
            if (scheduled) cancelAnimationFrame(scheduled);
            scheduled = 0;
            if (lastHit) post({ type: 'macContextHover', href: '', imgSrc: '' });
            lastHit = null;
        }
        function inspect(path, x, y, force) {
            const hit = contextTarget(path);
            if (!hit || !hit.element.isConnected) { clearHover(); return; }
            // Two cards can share a URL and still have different hit rectangles.
            let rect = hit.element.getBoundingClientRect();
            if (!rect.width || !rect.height || x < rect.left || x > rect.right || y < rect.top || y > rect.bottom) {
                // Image-map areas and display:contents anchors have no box of their own.
                rect = { left: x - 1, top: y - 1, right: x + 1, bottom: y + 1 };
            }
            if (!force && lastHit && lastHit.href === hit.href && lastHit.imgSrc === hit.imgSrc &&
                lastHit.left === rect.left && lastHit.top === rect.top &&
                lastHit.right === rect.right && lastHit.bottom === rect.bottom) return;
            lastHit = { type: 'macContextHover', href: hit.href, imgSrc: hit.imgSrc, hasRect: true,
                        left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom };
            post(lastHit);
            document.addEventListener('scroll', clearHover, { ...passive, once: true });
        }
        document.addEventListener('pointerover', event => {
            if (!event.isTrusted || event.pointerType !== 'mouse') return;
            if (scheduled) cancelAnimationFrame(scheduled);
            const path = event.composedPath(), x = event.clientX, y = event.clientY;
            scheduled = requestAnimationFrame(() => { scheduled = 0; inspect(path, x, y, false); });
        }, passive);
        document.addEventListener('pointerdown', event => {
            if (!event.isTrusted || (event.button !== 2 && !event.ctrlKey)) return;
            if (scheduled) cancelAnimationFrame(scheduled);
            scheduled = 0;
            inspect(event.composedPath(), event.clientX, event.clientY, true);
        }, passive);
        document.addEventListener('pointerleave', clearHover, { passive: true });
        window.addEventListener('pagehide', clearHover, passive);
    """#
    #endif
}
