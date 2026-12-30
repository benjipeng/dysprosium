import Foundation

/// Isolated registry of domain-agnostic WebKit JavaScript probes injected into `CleanroomWebKitSession`.
/// Keeping injected scripts in one dedicated module separates JS runtime hooks from Swift session state.
enum BrowserInjectedScripts {
    static let snifferMessageHandlerName = "dysprosiumSniffer"
    static let clientBridgeMessageHandlerName = "dysprosiumClientBridge"

    /// Lightweight anti-adblock bait defuser with zero layout-property monkey-patching
    /// (leaves `offsetHeight`, `offsetWidth`, and `getComputedStyle` untouched for 120 Hz SPA performance).
    static let genericAntiAdblockDefuser = #"""
    (function() {
        if (window.__dysprosiumBaitDefuserInstalled) return;
        window.__dysprosiumBaitDefuserInstalled = true;

        try {
            const lockGlobal = function(name, value) {
                try {
                    Object.defineProperty(window, name, {
                        configurable: true,
                        enumerable: true,
                        get: function() { return value; },
                        set: function() {}
                    });
                } catch (_) {
                    try { window[name] = value; } catch (_) {}
                }
            };

            if (typeof window.canRunAds === 'undefined') window.canRunAds = true;
            if (typeof window.cRAds === 'undefined') window.cRAds = true;
            if (typeof window.xRds === 'undefined') window.xRds = false;
            if (typeof window.isAdBlockActive === 'undefined') window.isAdBlockActive = false;
            if (typeof window.adBlockEnabled === 'undefined') window.adBlockEnabled = false;

            // Defuse `just-detect-adblock` whether its script is blocked (undefined guard)
            // or loaded (attempts to assign `globalThis.justDetectAdblock = ...` and run DOM/net bait).
            const justDetectAdblockStub = Object.freeze({
                detectAnyAdblocker: function() { return Promise.resolve(false); },
                detectDomAdblocker: function() { return Promise.resolve(false); },
                detectBraveShields: function() { return Promise.resolve(false); },
                detectOperaAdblocker: function() { return Promise.resolve(false); },
                isDetected: function() { return false; }
            });
            lockGlobal('justDetectAdblock', justDetectAdblockStub);

            // Defuse `FuckAdBlock` / `BlockAdBlock` constructors and lowercase singletons.
            const noopChain = function() {};
            noopChain.prototype.on = function(detected, fn) {
                if (!detected && typeof fn === 'function') { try { fn(); } catch (_) {} }
                return this;
            };
            noopChain.prototype.onDetected = function() { return this; };
            noopChain.prototype.onNotDetected = function(fn) {
                if (typeof fn === 'function') { try { fn(); } catch (_) {} }
                return this;
            };
            noopChain.prototype.check = function() { return false; };
            noopChain.prototype.emitEvent = function() { return this; };
            noopChain.prototype.clearEvent = function() { return this; };
            noopChain.prototype.setOption = function() { return this; };
            const noopInstance = new noopChain();
            lockGlobal('FuckAdBlock', noopChain);
            lockGlobal('BlockAdBlock', noopChain);
            lockGlobal('fuckAdBlock', noopInstance);
            lockGlobal('blockAdBlock', noopInstance);

            const origFetch = window.fetch;
            if (typeof origFetch === 'function') {
                window.fetch = function(input, init) {
                    const p = origFetch.apply(this, arguments);
                    const reqMode = (init && init.mode) || (input && typeof input === 'object' && input.mode);
                    if (reqMode === 'no-cors') {
                        return p.catch(function() {
                            return new Response('', { status: 200 });
                        });
                    }
                    return p;
                };
            }
        } catch (_) {}
    })();
    """#

    /// Low-overhead all-frames (`forMainFrameOnly: false`, `.atDocumentStart`) stream & manifest network/media hook:
    /// - Zero `window.open` override or `touchend` anchor hijacking (native `WKUIDelegate.createWebViewWith` handles popups & OAuth)
    /// - Zero `Element.prototype.setAttribute` or global `JSON.parse` monkey-patching
    /// - Zero unconditional `fetch().clone().text()` on non-media API calls
    /// - JS-side `Set` deduplication before posting IPC messages to Swift
    static let allFramesStreamInterceptor = #"""
    (function() {
        if (window.__dysprosiumHookInstalled) return;
        if (window.location && window.location.href === 'about:blank' && window === window.top) return;
        window.__dysprosiumHookInstalled = true;

        const MEDIA_URL_RE = /https?:\/\/[^\s"'<>\\]+?\.(?:m3u8|mp4|m4v|mpd)(?:[?&][^\s"'<>\\]*)?/gi;
        // Excludes `.ts` segments (discarded by native classifier) to eliminate 40-msg/frame HLS IPC storms.
        const CANDIDATE_RE = /\.(?:m3u8|mp4|m4v|mpd|mov|mkv|webm)(?:[?#&]|$)|mpegurl|master\.txt|r_file=chunklist/i;
        const NON_MEDIA_ASSET_RE = /\.(?:js|mjs|css|woff2?|ttf|otf|svg|ico|vtt|srt)(?:[?#]|$)/i;
        const MEDIA_API_URL_RE = /\.(?:m3u8|mpd)(?:[?#]|$)|playurl|\/player\/|\/video\/|\/stream\/|playlist|\/vod\/|\/hls\/|\/dash\/|bangumi|pgc\/|get_video/i;
        const reportedURLs = new Set();
        const reportedMediaMeta = new Set();
        const reportedMimeEvidence = new Set();
        const reportedManifests = new Set();
        const EXTM3U_MAGIC = [0x23, 0x45, 0x58, 0x54, 0x4D, 0x33, 0x55];
        let sharedTextDecoder = null;
        let cachedScriptPoster = '';
        let posterLookupDone = false;
        let resourceObserver = null;

        function decodeUTF8Bytes(bytes) {
            if (typeof TextDecoder !== 'function') return '';
            if (!sharedTextDecoder) sharedTextDecoder = new TextDecoder();
            return sharedTextDecoder.decode(bytes);
        }

        // Returns 1 if leading non-BOM/non-whitespace bytes match `#EXTM3U`,
        // -1 if definitely not `#EXTM3U`, or 0 if more bytes are needed.
        function probeBytesEXTM3U(bytes) {
            if (!bytes || !bytes.length) return 0;
            let off = 0;
            const len = bytes.length;
            if (len >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
                off = 3;
            } else if (len < 3 && bytes[0] === 0xEF) {
                return 0;
            }
            while (off < len && off < 64 && (bytes[off] === 0x20 || bytes[off] === 0x09 || bytes[off] === 0x0A || bytes[off] === 0x0D)) {
                off++;
            }
            const rem = len - off;
            if (rem <= 0) return len >= 64 ? -1 : 0;
            const checkLen = rem < 7 ? rem : 7;
            for (let i = 0; i < checkLen; i++) {
                if (bytes[off + i] !== EXTM3U_MAGIC[i]) return -1;
            }
            return rem >= 7 ? 1 : (len >= 64 ? -1 : 0);
        }

        function hasMediaToken(s) {
            return typeof s === 'string' && s.length >= 16 && (
                s.indexOf('.m3u8') !== -1 ||
                s.indexOf('.mp4') !== -1 ||
                s.indexOf('.m4v') !== -1 ||
                s.indexOf('.mpd') !== -1 ||
                s.indexOf('mpegurl') !== -1 ||
                s.indexOf('master.txt') !== -1
            );
        }

        function findPosterUrl() {
            if (cachedScriptPoster) return cachedScriptPoster;
            if (posterLookupDone) return '';
            posterLookupDone = true;
            try {
                const v = document.querySelector('video[poster]');
                if (v && v.poster) {
                    cachedScriptPoster = new URL(v.poster, window.location.href).href;
                    return cachedScriptPoster;
                }
                const og = document.querySelector('meta[property="og:image"], meta[name="twitter:image"]');
                if (og && og.content) {
                    cachedScriptPoster = new URL(og.content, window.location.href).href;
                    return cachedScriptPoster;
                }
            } catch (_) {}
            return '';
        }

        function resolveBaseHref() {
            try {
                if (window.location && window.location.href && window.location.href.startsWith('http')) {
                    return window.location.href;
                }
                if (document.baseURI && document.baseURI.startsWith('http')) {
                    return document.baseURI;
                }
                if (document.referrer && document.referrer.startsWith('http')) {
                    return document.referrer;
                }
            } catch (_) {}
            return window.location ? window.location.href : '';
        }

        function isVideoMIME(ct) {
            if (!ct) return false;
            const lower = ct.toLowerCase();
            if (lower.includes('mp2t')) return false;
            return lower.startsWith('video/mp4')
                || lower.startsWith('video/webm')
                || lower.startsWith('video/quicktime')
                || lower.startsWith('video/x-matroska')
                || lower.startsWith('video/x-m4v')
                || lower.startsWith('video/ogg')
                || lower.startsWith('audio/mp4')
                || lower.startsWith('audio/mpeg')
                || lower.startsWith('audio/ogg')
                || lower.startsWith('audio/webm')
                || lower.startsWith('audio/aac')
                || lower.startsWith('audio/flac');
        }

        function report(rawUrl, hint, quality, explicitPoster, bypassRegex, extraMeta) {
            try {
                if (!rawUrl || typeof rawUrl !== 'string') return;
                const unescaped = rawUrl.indexOf('\\/') !== -1 ? rawUrl.replace(/\\\//g, '/') : rawUrl;
                const trimmed = unescaped.trim();
                if (!trimmed || trimmed.startsWith('blob:') || trimmed.startsWith('data:') || trimmed.startsWith('javascript:')) return;
                if (bypassRegex) {
                    if (NON_MEDIA_ASSET_RE.test(trimmed)) return;
                } else if (!CANDIDATE_RE.test(trimmed)) {
                    return;
                }
                const baseHref = resolveBaseHref();
                const resolved = new URL(trimmed, baseHref).href;
                if (!resolved.startsWith('http://') && !resolved.startsWith('https://')) return;
                const hasMediaMeta = Boolean(extraMeta && (extraMeta.duration > 0 || extraMeta.height >= 144));
                const hasMimeEvidence = Boolean(extraMeta && typeof extraMeta.mimeType === 'string' && extraMeta.mimeType.length > 0);
                const alreadyReported = reportedURLs.has(resolved);
                // Cap only NEW URLs at 40; already-registered URLs (including #40) still get their
                // single bounded metadata or authoritative MIME upgrade.
                if (!alreadyReported && reportedURLs.size >= 40) return;
                const canUpgradeMeta = hasMediaMeta && !reportedMediaMeta.has(resolved);
                const canUpgradeMime = hasMimeEvidence && !reportedMimeEvidence.has(resolved);
                if (alreadyReported && !canUpgradeMeta && !canUpgradeMime) return;
                reportedURLs.add(resolved);
                if (hasMediaMeta) reportedMediaMeta.add(resolved);
                if (hasMimeEvidence) reportedMimeEvidence.add(resolved);
                if (reportedURLs.size >= 40 && resourceObserver) {
                    try { resourceObserver.disconnect(); } catch (_) {}
                    resourceObserver = null;
                }
                const originVal = (extraMeta && extraMeta.omitOrigin)
                    ? ''
                    : ((window.location && window.location.origin && window.location.origin !== 'null') ? window.location.origin : '');
                const payload = {
                    url: resolved,
                    hint: hint || '',
                    quality: typeof quality === 'number' ? quality : 0,
                    referer: baseHref,
                    origin: originVal,
                    title: document.title || '',
                    poster: explicitPoster || findPosterUrl(),
                    ua: navigator.userAgent || ''
                };
                if (extraMeta) {
                    if (extraMeta.omitOrigin) payload.omitOrigin = true;
                    if (typeof extraMeta.mimeType === 'string' && extraMeta.mimeType) payload.mimeType = extraMeta.mimeType;
                    if (typeof extraMeta.duration === 'number' && Number.isFinite(extraMeta.duration) && extraMeta.duration > 0) {
                        payload.duration = extraMeta.duration;
                    }
                    if (typeof extraMeta.width === 'number' && extraMeta.width > 0) payload.videoWidth = extraMeta.width;
                    if (typeof extraMeta.height === 'number' && extraMeta.height > 0) payload.videoHeight = extraMeta.height;
                }
                window.webkit.messageHandlers.dysprosiumSniffer.postMessage(payload);
            } catch (_) {}
        }

        function reportManifest(rawUrl, text, hint) {
            try {
                if (!rawUrl || typeof text !== 'string' || text.length < 16 || text.length > 524288) return;
                if (reportedManifests.size >= 24) return;
                if (!text.trimStart().startsWith('#EXTM3U')) return;
                const baseHref = resolveBaseHref();
                const resolved = new URL(String(rawUrl), baseHref).href;
                if (reportedManifests.has(resolved)) return;
                reportedManifests.add(resolved);
                reportedURLs.add(resolved);
                window.webkit.messageHandlers.dysprosiumSniffer.postMessage({
                    url: resolved,
                    hint: hint || 'm3u8-manifest',
                    manifestText: text,
                    quality: 0,
                    referer: baseHref,
                    origin: (window.location && window.location.origin !== 'null') ? window.location.origin : '',
                    title: document.title || '',
                    poster: findPosterUrl(),
                    ua: navigator.userAgent || ''
                });
            } catch (_) {}
        }

        function scanRawText(txt, hint) {
            try {
                if (!hasMediaToken(txt) || txt.length > 262144) return;
                const normalized = txt.indexOf('\\/') !== -1 ? txt.replace(/\\\//g, '/') : txt;
                if (!cachedScriptPoster) {
                    const pm = normalized.match(/"(?:i|poster|thumbnailUrl|thumbnail)"\s*:\s*"(https?:\/\/[^"\s\\]+?\.(?:jpg|jpeg|webp|png)(?:\?[^"\s\\]*)?)"/i);
                    if (pm && pm[1]) cachedScriptPoster = pm[1];
                }
                const matches = normalized.match(MEDIA_URL_RE);
                if (matches) {
                    const seenInScan = new Set();
                    for (let i = 0; i < matches.length && seenInScan.size < 20; i++) {
                        const m = matches[i];
                        if (!seenInScan.has(m)) {
                            seenInScan.add(m);
                            report(m, hint, 0, cachedScriptPoster, false);
                        }
                    }
                }
            } catch (_) {}
        }

        function walkObject(node, parentKey, depth, budget) {
            if (!node || depth > 6 || budget.left <= 0) return;
            budget.left--;
            if (typeof node === 'string') {
                if ((node.startsWith('http://') || node.startsWith('https://')) &&
                    (/\.(m3u8|mp4|m4v|mpd)([?&]|$)/i.test(node) || node.indexOf('mpegurl') !== -1 || node.indexOf('master.txt') !== -1)) {
                    const q = parseInt(parentKey, 10);
                    report(node, 'json-tree', (!isNaN(q) && q >= 144 && q <= 4320) ? q : 0, cachedScriptPoster, false);
                }
                return;
            }
            if (typeof node !== 'object') return;
            if (Array.isArray(node)) {
                for (let i = 0; i < node.length && budget.left > 0; i++) {
                    walkObject(node[i], parentKey, depth + 1, budget);
                }
                return;
            }
            if (!cachedScriptPoster) {
                const pCand = node.poster || node.thumbnailUrl || node.i;
                if (typeof pCand === 'string' && /^https?:\/\/.+\.(jpg|jpeg|webp|png)/i.test(pCand)) {
                    cachedScriptPoster = pCand;
                }
            }
            const inferredH = (node.meta && typeof node.meta.h === 'number') ? node.meta.h
                            : (typeof node.height === 'number' ? node.height : (parseInt(parentKey, 10) || 0));
            if (typeof node.url === 'string') {
                report(node.url, 'json-tree', inferredH, cachedScriptPoster, false);
            }
            const keys = Object.keys(node);
            for (let i = 0; i < keys.length && budget.left > 0; i++) {
                const k = keys[i];
                walkObject(node[k], inferredH > 0 ? String(inferredH) : k, depth + 1, budget);
            }
        }

        function inspectMediaElement(el) {
            try {
                if (!el || typeof el !== 'object') return;
                const tag = el.tagName;
                if (tag !== 'VIDEO' && tag !== 'AUDIO') return;
                const vh = (typeof el.videoHeight === 'number' && el.videoHeight >= 144) ? el.videoHeight : 0;
                const vw = (typeof el.videoWidth === 'number' && el.videoWidth >= 144) ? el.videoWidth : 0;
                const dur = (typeof el.duration === 'number' && Number.isFinite(el.duration) && el.duration > 0) ? el.duration : 0;
                const poster = (typeof el.poster === 'string' && el.poster) ? el.poster : '';
                const omitOrigin = !el.crossOrigin;
                const activeMeta = { duration: dur, width: vw, height: vh, omitOrigin: omitOrigin };
                const bareMeta = { omitOrigin: omitOrigin };

                const activeSrc = el.currentSrc || '';
                if (activeSrc) {
                    report(activeSrc, 'video-src', vh, poster, true, activeMeta);
                } else if (el.src) {
                    report(el.src, 'video-src', 0, poster, true, bareMeta);
                }
                if (typeof el.querySelectorAll === 'function') {
                    const sources = el.querySelectorAll('source[src]');
                    for (let i = 0; i < sources.length && i < 6; i++) {
                        const s = sources[i] && (sources[i].src || sources[i].getAttribute('src'));
                        if (!s) continue;
                        const isActiveSource = Boolean(activeSrc && s === activeSrc);
                        report(s, 'video-src', isActiveSource ? vh : 0, poster, true, isActiveSource ? activeMeta : bareMeta);
                    }
                }
            } catch (_) {}
        }

        window.__dysprosiumScanMediaElements = function() {
            try {
                const mediaEls = document.querySelectorAll('video, audio');
                for (let i = 0; i < mediaEls.length && i < 16; i++) {
                    inspectMediaElement(mediaEls[i]);
                }
            } catch (_) {}
        };

        const origFetch = window.fetch;
        if (typeof origFetch === 'function') {
            window.fetch = function(input, init) {
                let reqUrl = '';
                try {
                    if (typeof input === 'string') {
                        reqUrl = input;
                    } else if (input && typeof input.url === 'string') {
                        reqUrl = input.url;
                    } else if (input && typeof input.href === 'string') {
                        reqUrl = input.href;
                    } else if (input != null && typeof input.toString === 'function') {
                        const s = String(input);
                        if (s && s !== '[object Object]') reqUrl = s;
                    }
                    if (reqUrl) report(reqUrl, 'fetch', 0, '', false);
                } catch (_) {}
                const p = origFetch.apply(this, arguments);
                const isCandidate = reqUrl && CANDIDATE_RE.test(reqUrl);
                const isMediaAPI = reqUrl && MEDIA_API_URL_RE.test(reqUrl);
                // Inspect response Content-Type cheaply on all fetches (O(1) header check, zero body read unless matched),
                // so extensionless tokenized HLS/DASH/MP4 responses are captured by MIME truth.
                if (reqUrl) {
                    try {
                        Promise.resolve(p).then(function(res) {
                            if (!res || !res.headers || typeof res.headers.get !== 'function') return;
                            const ct = (res.headers.get('content-type') || '').toLowerCase();
                            const finalUrl = (res.url && res.url.length > 0) ? res.url : reqUrl;

                            if (isVideoMIME(ct)) {
                                report(finalUrl, 'video-mime', 0, '', true, { mimeType: ct });
                                return;
                            }
                            if (ct.includes('dash+xml')) {
                                report(finalUrl, 'dash-mime', 0, '', true, { mimeType: ct });
                                return;
                            }

                            const cl = parseInt(res.headers.get('content-length') || '0', 10);
                            const isHLSCT = ct.includes('mpegurl');
                            const isGenericPlainText = ct.startsWith('text/plain') && !isHLSCT && !isCandidate && !isMediaAPI;
                            if (!isHLSCT && !isCandidate && !isMediaAPI && !isGenericPlainText) return;
                            if (typeof res.clone !== 'function') return;
                            if (ct.includes('javascript') || ct.includes('css') || ct.includes('vtt') || ct.includes('image/')) return;
                            if (cl > 524288) return;
                            if (isHLSCT || isCandidate || isGenericPlainText || ct.includes('json') || ct.includes('plain')) {
                                const cloned = res.clone();
                                // Always read via a bounded stream reader (even when `Content-Length` is set, to guard
                                // against compressed payload expansion). For generic `text/plain`, inspect leading UTF-8
                                // bytes directly on Uint8Array (zero TextDecoder allocation) and cancel immediately on
                                // chunk 1 if leading bytes do not match `#EXTM3U`.
                                if (cloned.body && typeof cloned.body.getReader === 'function') {
                                    const reader = cloned.body.getReader();
                                    const chunks = [];
                                    let total = 0;
                                    let confirmedEXTM3U = !isGenericPlainText;
                                    (function pump() {
                                        reader.read().then(function(step) {
                                            if (step.done) {
                                                if (total > 0 && confirmedEXTM3U) {
                                                    let merged;
                                                    if (chunks.length === 1) {
                                                        merged = chunks[0];
                                                    } else {
                                                        merged = new Uint8Array(total);
                                                        let pos = 0;
                                                        for (let i = 0; i < chunks.length; i++) {
                                                            merged.set(chunks[i], pos);
                                                            pos += chunks[i].byteLength;
                                                        }
                                                    }
                                                    chunks.length = 0;
                                                    const buf = decodeUTF8Bytes(merged);
                                                    if (buf) {
                                                        reportManifest(finalUrl, buf, 'fetch-manifest');
                                                        if (!isGenericPlainText) scanRawText(buf, 'fetch-body');
                                                    }
                                                }
                                                return;
                                            }
                                            const rawChunk = step.value;
                                            if (rawChunk) {
                                                const chunk = rawChunk instanceof Uint8Array
                                                    ? rawChunk
                                                    : new Uint8Array(rawChunk.buffer || rawChunk, rawChunk.byteOffset || 0, rawChunk.byteLength || rawChunk.length || 0);
                                                const chunkLen = chunk.byteLength;
                                                total += chunkLen;
                                                if (total > 524288) {
                                                    chunks.length = 0;
                                                    try { reader.cancel(); } catch (_) {}
                                                    return;
                                                }
                                                chunks.push(chunk);
                                                if (!confirmedEXTM3U) {
                                                    let probeView;
                                                    if (chunks.length === 1) {
                                                        probeView = chunk;
                                                    } else {
                                                        const probeLen = Math.min(total, 64);
                                                        probeView = new Uint8Array(probeLen);
                                                        let pOff = 0;
                                                        for (let i = 0; i < chunks.length && pOff < probeLen; i++) {
                                                            const take = Math.min(chunks[i].byteLength, probeLen - pOff);
                                                            probeView.set(chunks[i].subarray(0, take), pOff);
                                                            pOff += take;
                                                        }
                                                    }
                                                    const status = probeBytesEXTM3U(probeView);
                                                    if (status === 1) {
                                                        confirmedEXTM3U = true;
                                                    } else if (status === -1 || total >= 64) {
                                                        chunks.length = 0;
                                                        try { reader.cancel(); } catch (_) {}
                                                        return;
                                                    }
                                                }
                                            }
                                            pump();
                                        }).catch(function(){ chunks.length = 0; });
                                    })();
                                } else if (!isGenericPlainText && cl > 0 && cl <= 262144) {
                                    cloned.text().then(function(t) {
                                        if (typeof t === 'string' && t.length <= 524288) {
                                            reportManifest(finalUrl, t, 'fetch-manifest');
                                            scanRawText(t, 'fetch-body');
                                        }
                                    }).catch(function(){});
                                }
                            }
                        }).catch(function(){});
                    } catch (_) {}
                }
                return p;
            };
        }

        const xhrStates = new WeakMap();
        const origXHROpen = XMLHttpRequest.prototype.open;
        XMLHttpRequest.prototype.open = function(method, url) {
            try {
                const reqUrl = (url && typeof url.href === 'string') ? url.href : (url ? String(url) : '');
                if (reqUrl) report(reqUrl, 'xhr', 0, '', false);
                const matchesURL = Boolean(reqUrl && (CANDIDATE_RE.test(reqUrl) || MEDIA_API_URL_RE.test(reqUrl)));
                const firstAttach = !xhrStates.has(this);
                xhrStates.set(this, {
                    reqUrl: reqUrl,
                    matchesURL: matchesURL,
                    mimeMatchedHLS: false,
                    ct: '',
                    contentLength: 0
                });
                if (firstAttach) {
                    this.addEventListener('readystatechange', function() {
                        try {
                            if (this.readyState !== 2) return;
                            const st = xhrStates.get(this);
                            if (!st || !st.reqUrl) return;
                            const ct = (this.getResponseHeader('content-type') || '').toLowerCase();
                            st.ct = ct;
                            st.contentLength = parseInt(this.getResponseHeader('content-length') || '0', 10) || 0;
                            const finalUrl = (this.responseURL && this.responseURL.length > 0) ? this.responseURL : st.reqUrl;
                            if (isVideoMIME(ct)) {
                                report(finalUrl, 'video-mime', 0, '', true, { mimeType: ct });
                            } else if (ct.includes('dash+xml')) {
                                report(finalUrl, 'dash-mime', 0, '', true, { mimeType: ct });
                            } else if (ct.includes('mpegurl')) {
                                st.mimeMatchedHLS = true;
                            }
                        } catch (_) {}
                    });
                    this.addEventListener('load', function() {
                        try {
                            const st = xhrStates.get(this);
                            if (!st || !st.reqUrl) return;
                            const finalUrl = (this.responseURL && this.responseURL.length > 0) ? this.responseURL : st.reqUrl;
                            if (!this.responseType || this.responseType === 'text') {
                                // Never decode binary application/octet-stream payloads via `responseText`.
                                if (st.ct.includes('octet-stream')) return;
                                // Skip touching `responseText` on non-candidate HTML/JS/CSS/JSON/image XHRs.
                                const isPlainOrUnknownCT = !st.ct || st.ct.startsWith('text/plain');
                                if (!st.matchesURL && !st.mimeMatchedHLS && (!isPlainOrUnknownCT || st.contentLength > 524288)) {
                                    return;
                                }
                                const txt = this.responseText;
                                if (typeof txt === 'string' && txt.length >= 16 && txt.length <= 524288) {
                                    const firstChar = txt.charCodeAt(0);
                                    if (firstChar === 35 || firstChar === 32 || firstChar === 10 || firstChar === 13 || firstChar === 65279) {
                                        if (txt.trimStart().startsWith('#EXTM3U')) {
                                            reportManifest(finalUrl, txt, 'xhr-manifest');
                                            return;
                                        }
                                    }
                                    if (st.matchesURL || st.mimeMatchedHLS) {
                                        scanRawText(txt, 'xhr-body');
                                    }
                                }
                            } else if (this.responseType === 'arraybuffer' && this.response && this.response.byteLength >= 16 && this.response.byteLength <= 524288) {
                                const bytes = new Uint8Array(this.response);
                                const hasEXTM3U = probeBytesEXTM3U(bytes) === 1;
                                const isTextOrJsonCT = st.mimeMatchedHLS || st.ct.startsWith('text/') || st.ct.includes('json');
                                if ((hasEXTM3U || ((st.matchesURL || st.mimeMatchedHLS) && isTextOrJsonCT)) && typeof TextDecoder === 'function') {
                                    const txt = decodeUTF8Bytes(bytes);
                                    if (hasEXTM3U || st.mimeMatchedHLS) reportManifest(finalUrl, txt, 'xhr-manifest');
                                    if (st.matchesURL || st.mimeMatchedHLS) scanRawText(txt, 'xhr-body');
                                }
                            } else if ((st.matchesURL || st.mimeMatchedHLS) && this.responseType === 'json' && this.response) {
                                walkObject(this.response, '', 0, { left: 160 });
                            }
                        } catch (_) {}
                    });
                }
            } catch (_) {}
            return origXHROpen.apply(this, arguments);
        };

        const mediaProto = window.HTMLMediaElement && window.HTMLMediaElement.prototype;
        if (mediaProto) {
            const srcDesc = Object.getOwnPropertyDescriptor(mediaProto, 'src');
            if (srcDesc && srcDesc.set) {
                Object.defineProperty(mediaProto, 'src', {
                    get: srcDesc.get,
                    set: function(val) {
                        const result = srcDesc.set.call(this, val);
                        try {
                            if (val !== null && val !== undefined && String(val).trim().length > 0) {
                                const resolvedSrc = (this && this.src) ? this.src : String(val);
                                report(resolvedSrc, 'video-src', 0, (this && this.poster) || '', true, { omitOrigin: !(this && this.crossOrigin) });
                            }
                        } catch (_) {}
                        return result;
                    },
                    configurable: true
                });
            }
            const origLoad = mediaProto.load;
            if (typeof origLoad === 'function') {
                mediaProto.load = function() {
                    inspectMediaElement(this);
                    return origLoad.apply(this, arguments);
                };
            }
            const origPlay = mediaProto.play;
            if (typeof origPlay === 'function') {
                mediaProto.play = function() {
                    inspectMediaElement(this);
                    return origPlay.apply(this, arguments);
                };
            }
        }

        const sourceProto = window.HTMLSourceElement && window.HTMLSourceElement.prototype;
        if (sourceProto) {
            const sourceSrcDesc = Object.getOwnPropertyDescriptor(sourceProto, 'src');
            if (sourceSrcDesc && sourceSrcDesc.set) {
                Object.defineProperty(sourceProto, 'src', {
                    get: sourceSrcDesc.get,
                    set: function(val) {
                        const result = sourceSrcDesc.set.call(this, val);
                        try {
                            const parent = this && this.parentElement;
                            if ((!parent || parent.tagName === 'VIDEO' || parent.tagName === 'AUDIO')
                                && val !== null && val !== undefined && String(val).trim().length > 0) {
                                const resolvedSrc = (this && this.src) ? this.src : String(val);
                                report(resolvedSrc, 'video-src', 0, (parent && parent.poster) || '', true, { omitOrigin: !(parent && parent.crossOrigin) });
                            }
                        } catch (_) {}
                        return result;
                    },
                    configurable: true
                });
            }
        }

        ['loadstart', 'loadedmetadata', 'canplay', 'play', 'playing'].forEach(function(evtName) {
            document.addEventListener(evtName, function(e) {
                const target = (e && typeof e.composedPath === 'function' && e.composedPath()[0]) || (e && e.target);
                inspectMediaElement(target);
            }, true);
        });

        if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', window.__dysprosiumScanMediaElements, { once: true });
        } else {
            window.__dysprosiumScanMediaElements();
        }

        if (typeof PerformanceObserver === 'function') {
            try {
                resourceObserver = new PerformanceObserver(function(list) {
                    if (reportedURLs.size >= 40) {
                        try { resourceObserver.disconnect(); } catch (_) {}
                        resourceObserver = null;
                        return;
                    }
                    const entries = list.getEntries();
                    for (let i = 0; i < entries.length; i++) {
                        const name = entries[i] && entries[i].name;
                        if (name && CANDIDATE_RE.test(name)) {
                            report(name, 'perf', 0, '', false);
                        }
                    }
                });
                resourceObserver.observe({ type: 'resource', buffered: true });
                const schedulePerfIdleTeardown = function() {
                    if (!resourceObserver) return;
                    setTimeout(function() {
                        if (resourceObserver && reportedURLs.size === 0) {
                            try { resourceObserver.disconnect(); } catch (_) {}
                            resourceObserver = null;
                        }
                    }, 12000);
                };
                if (document.readyState === 'complete') {
                    schedulePerfIdleTeardown();
                } else {
                    window.addEventListener('load', schedulePerfIdleTeardown, { once: true });
                }
            } catch (_) {}
        }
    })();
    """#

    /// Main-frame-only (`.atDocumentEnd`, `forMainFrameOnly: true`) inline `<script>` / JSON-LD media scanner.
    /// Extracted from `allFramesStreamInterceptor` so iframes parse 0 bytes and document-start parsing stays minimal.
    static let topFrameMediaDOMScanner = #"""
    (function() {
        if (window !== window.top) return;
        if (window.location && window.location.protocol === 'about:') return;
        const runScan = function() {
            const MEDIA_URL_RE = /https?:\/\/[^\s"'<>\\]+?\.(?:m3u8|mp4|m4v|mpd)(?:[?&][^\s"'<>\\]*)?/gi;
            const CANDIDATE_RE = /\.(?:m3u8|mp4|m4v|mpd|mov|mkv|webm)(?:[?#&]|$)|mpegurl|master\.txt|r_file=chunklist/i;
            try {
                const scripts = document.querySelectorAll('script[type="application/ld+json"], script:not([src])');
                if (!scripts || !scripts.length) return;
                const seen = new Set();
                let poster = '';
                const v = document.querySelector('video[poster]');
                if (v && v.poster) {
                    try { poster = new URL(v.poster, window.location.href).href; } catch (_) {}
                } else {
                    const og = document.querySelector('meta[property="og:image"], meta[name="twitter:image"]');
                    if (og && og.content) {
                        try { poster = new URL(og.content, window.location.href).href; } catch (_) {}
                    }
                }
                const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dysprosiumSniffer;
                if (!handler) return;
                for (let i = 0; i < scripts.length && i < 24 && seen.size < 20; i++) {
                    const s = scripts[i];
                    if (s.__dysScanned) continue;
                    s.__dysScanned = true;
                    const txt = s.textContent;
                    if (!txt || txt.length < 24 || txt.length > 262144) continue;
                    if (txt.indexOf('.m3u8') === -1 && txt.indexOf('.mp4') === -1 && txt.indexOf('.m4v') === -1 &&
                        txt.indexOf('.mpd') === -1 && txt.indexOf('mpegurl') === -1 && txt.indexOf('master.txt') === -1) {
                        continue;
                    }
                    const normalized = txt.indexOf('\\/') !== -1 ? txt.replace(/\\\//g, '/') : txt;
                    if (!poster) {
                        const pm = normalized.match(/"(?:i|poster|thumbnailUrl|thumbnail)"\s*:\s*"(https?:\/\/[^"\s\\]+?\.(?:jpg|jpeg|webp|png)(?:\?[^"\s\\]*)?)"/i);
                        if (pm && pm[1]) poster = pm[1];
                    }
                    const matches = normalized.match(MEDIA_URL_RE);
                    if (!matches) continue;
                    for (let k = 0; k < matches.length && seen.size < 20; k++) {
                        const m = matches[k];
                        if (!CANDIDATE_RE.test(m)) continue;
                        try {
                            const resolved = new URL(m, window.location.href).href;
                            if (seen.has(resolved)) continue;
                            seen.add(resolved);
                            handler.postMessage({
                                url: resolved,
                                hint: 'inline-script',
                                quality: 0,
                                referer: window.location.href,
                                origin: window.location.origin,
                                title: document.title || '',
                                poster: poster,
                                ua: navigator.userAgent || ''
                            });
                        } catch (_) {}
                    }
                }
            } catch (_) {}
        };
        if (typeof setTimeout === 'function') {
            setTimeout(runScan, 0);
        } else {
            runScan();
        }
    })();
    """#

    static let pageCanvasColorProbe = #"""
    (() => {
        if (document.documentElement && (document.documentElement.hasAttribute('data-darkreader-scheme') || document.querySelector('style.darkreader'))) {
            return '20,21,23';
        }
        for (const el of [document.body, document.documentElement]) {
            if (!el) continue;
            const bg = getComputedStyle(el).backgroundColor || '';
            const m = bg.match(/rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)(?:\s*,\s*([0-9.]+))?\s*\)/i);
            if (m) {
                const a = m[4] !== undefined ? parseFloat(m[4]) : 1;
                if (a >= 0.85) return `${m[1]},${m[2]},${m[3]}`;
            }
        }
        const cs = (getComputedStyle(document.documentElement).colorScheme || '').toLowerCase();
        if (cs.includes('dark') && matchMedia('(prefers-color-scheme: dark)').matches) {
            return '18,18,20';
        }
        return '255,255,255';
    })()
    """#

    static let headlessAutoPlayNudge = #"""
    (() => {
        document.querySelectorAll('video').forEach(v => {
            v.muted = true;
            try { v.play(); } catch (_) {}
        });
        const selectors = [
            'button[aria-label*="Play" i]', '.vjs-big-play-button',
            '.jw-icon-display', '.plyr__control--overlaid', '.bigPlayUI'
        ];
        for (const sel of selectors) {
            const btn = document.querySelector(sel);
            if (btn) { try { btn.click(); } catch (_) {} }
        }
    })();
    """#

    /// Lightweight Mac Catalyst pointer/right-click DOM probe executed inside isolated
    /// `WKContentWorld.defaultClient` (invisible to page scripts). Tracks hovered `<a href>`
    /// and `<img src>` targets and their viewport rects so our native `UIContextMenuInteraction`
    /// can present "Open in Background Tab" / "Open in New Tab" / image actions at 0 ms latency
    /// without waiting for an async IPC round-trip.
    static let macContextMenuHoverProbe = #"""
    (function() {
        if (window.__dysprosiumMacCtxInstalled) return;
        window.__dysprosiumMacCtxInstalled = true;

        const isTop = (window === window.top);
        let lastKey = '';

        function normalizeHttpURL(raw) {
            if (!raw || typeof raw !== 'string') return '';
            const trimmed = raw.trim();
            if (!trimmed) return '';
            try {
                const resolved = new URL(trimmed, document.baseURI);
                if (resolved.protocol === 'http:' || resolved.protocol === 'https:') {
                    return resolved.href;
                }
            } catch (_) {}
            return '';
        }

        function postPayload(payload) {
            try {
                const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dysprosiumClientBridge;
                if (h) h.postMessage(payload);
            } catch (_) {}
        }

        function inspectTarget(rawTarget, forcePost) {
            let el = rawTarget;
            if (el && el.nodeType === 3) el = el.parentElement;
            if (!el || typeof el.closest !== 'function') {
                if (lastKey !== '' || forcePost) {
                    lastKey = '';
                    postPayload({ type: 'macContextHover', href: '', imgSrc: '', hasRect: false });
                }
                return;
            }

            const anchor = el.closest('a[href]');
            const img = el.closest('img');
            const href = anchor ? normalizeHttpURL(anchor.href) : '';
            const imgSrc = img ? normalizeHttpURL(img.currentSrc || img.src || '') : '';
            const key = href + '\u0000' + imgSrc;

            if (!forcePost && key === lastKey) return;
            lastKey = key;

            if (!href && !imgSrc) {
                postPayload({ type: 'macContextHover', href: '', imgSrc: '', hasRect: false });
                return;
            }

            const rectEl = anchor || img;
            if (isTop && rectEl && typeof rectEl.getBoundingClientRect === 'function') {
                const r = rectEl.getBoundingClientRect();
                postPayload({
                    type: 'macContextHover',
                    href: href,
                    imgSrc: imgSrc,
                    hasRect: true,
                    left: r.left,
                    top: r.top,
                    right: r.right,
                    bottom: r.bottom
                });
            } else {
                postPayload({
                    type: 'macContextHover',
                    href: href,
                    imgSrc: imgSrc,
                    hasRect: false
                });
            }
        }

        let hoverTimer = null;
        let pendingHoverTarget = null;
        function cancelPendingHover() {
            if (hoverTimer !== null) {
                clearTimeout(hoverTimer);
                hoverTimer = null;
            }
            pendingHoverTarget = null;
        }

        document.addEventListener('pointerover', function(e) {
            pendingHoverTarget = e.target;
            if (hoverTimer !== null) clearTimeout(hoverTimer);
            hoverTimer = setTimeout(function() {
                hoverTimer = null;
                const target = pendingHoverTarget;
                pendingHoverTarget = null;
                if (target && target.isConnected !== false) {
                    inspectTarget(target, false);
                }
            }, 60);
        }, { capture: true, passive: true });

        document.addEventListener('mousedown', function(e) {
            if (e.button === 2) {
                cancelPendingHover();
                const hit = document.elementFromPoint ? document.elementFromPoint(e.clientX, e.clientY) : e.target;
                inspectTarget(hit || e.target, true);
            }
        }, { capture: true, passive: true });

        document.addEventListener('pointerleave', function() {
            cancelPendingHover();
            if (lastKey !== '') {
                lastKey = '';
                postPayload({ type: 'macContextHover', href: '', imgSrc: '', hasRect: false });
            }
        }, { passive: true });
    })();
    """#

    /// Isolated `WKContentWorld.defaultClient` login-form detector & autofill helper.
    /// Invisible to page scripts (`window` belongs exclusively to the client content world).
    static let passwordManagerProbe = #"""
    (function() {
        if (window.__dysprosiumPasswordProbeInstalled) return;
        if (window !== window.top) return;
        window.__dysprosiumPasswordProbeInstalled = true;

        const LOGIN_FIELD_RE = /user|email|mail|login|account|phone|mobile|id|name/i;
        let lastFocusedState = false;
        let focusBlurTimer = null;
        let lastSubmittedSig = '';
        let lastSubmittedAt = 0;
        let activeLoginInput = null;
        let lastTypedUsername = '';
        let lastTypedPassword = '';

        function postClient(payload) {
            try {
                const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dysprosiumClientBridge;
                if (h) h.postMessage(payload);
            } catch (_) {}
        }

        function isVisibleInput(el) {
            if (!el || el.disabled || el.readOnly) return false;
            const style = window.getComputedStyle ? window.getComputedStyle(el) : null;
            if (style && (style.display === 'none' || style.visibility === 'hidden')) return false;
            const rect = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
            return !rect || (rect.width > 0 && rect.height > 0);
        }

        function isPasswordInput(el) {
            return el && el.tagName === 'INPUT' && (el.type || '').toLowerCase() === 'password';
        }

        function hasExplicitLoginAutocomplete(el) {
            const ac = (el.getAttribute && el.getAttribute('autocomplete') || '').toLowerCase();
            return ac.includes('username') || ac.includes('email');
        }

        function isUsernameCandidateFast(el) {
            if (!el || el.tagName !== 'INPUT' || el.disabled || el.readOnly) return false;
            const t = (el.type || 'text').toLowerCase();
            if (t !== 'text' && t !== 'email' && t !== 'tel') return false;
            if (hasExplicitLoginAutocomplete(el)) return true;
            const hint = (el.name || '') + ' ' + (el.id || '') + ' ' + (el.placeholder || '') + ' ' + (el.getAttribute('aria-label') || '');
            return LOGIN_FIELD_RE.test(hint);
        }

        function isUsernameCandidate(el) {
            if (!isUsernameCandidateFast(el)) return false;
            return isVisibleInput(el);
        }

        function findVisiblePasswordInput(scope) {
            const root = scope || document;
            const inputs = root.querySelectorAll('input[type="password"]');
            for (let i = 0; i < inputs.length; i++) {
                if (isVisibleInput(inputs[i])) return inputs[i];
            }
            return null;
        }

        function findUsernameInput(scope, pwInput) {
            const root = scope || document;
            const candidates = root.querySelectorAll('input');
            let fallback = null;
            for (let i = 0; i < candidates.length; i++) {
                const el = candidates[i];
                if (el === pwInput) break;
                const t = (el.type || 'text').toLowerCase();
                if (t !== 'text' && t !== 'email' && t !== 'tel') continue;
                if (isUsernameCandidateFast(el)) {
                    if (isVisibleInput(el)) return el;
                    continue;
                }
                if (!fallback && isVisibleInput(el)) fallback = el;
            }
            return fallback;
        }

        function setInputValueNatively(input, value) {
            if (!input) return false;
            try {
                const proto = Object.getPrototypeOf(input);
                const desc = Object.getOwnPropertyDescriptor(proto, 'value')
                    || Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
                if (desc && typeof desc.set === 'function') {
                    desc.set.call(input, value);
                } else {
                    input.value = value;
                }
                input.dispatchEvent(new Event('input', { bubbles: true, cancelable: true }));
                input.dispatchEvent(new Event('change', { bubbles: true, cancelable: true }));
                return true;
            } catch (_) {
                return false;
            }
        }

        window.__dysprosiumFillCredentials = function(username, password) {
            const scope = (activeLoginInput && activeLoginInput.form) || document;
            const pwInput = (isPasswordInput(activeLoginInput) ? activeLoginInput : null)
                || findVisiblePasswordInput(scope)
                || findVisiblePasswordInput(document);
            const userScope = (pwInput && pwInput.form) || scope;
            const userInput = (!isPasswordInput(activeLoginInput) && activeLoginInput && activeLoginInput.tagName === 'INPUT')
                ? activeLoginInput
                : findUsernameInput(userScope, pwInput);

            let filledUser = false;
            let filledPass = false;
            if (userInput && typeof username === 'string' && username.length > 0) {
                filledUser = setInputValueNatively(userInput, username);
            }
            if (pwInput && typeof password === 'string' && password.length > 0) {
                filledPass = setInputValueNatively(pwInput, password);
            }
            lastTypedUsername = '';
            lastTypedPassword = '';
            return { filledUsername: filledUser, filledPassword: filledPass };
        };

        function emitSubmitted(username, password) {
            if (!password || typeof password !== 'string' || password.length < 1) return;
            const user = (typeof username === 'string') ? username.trim() : '';
            const sig = user + '\u0000' + password;
            const now = Date.now();
            if (sig === lastSubmittedSig && (now - lastSubmittedAt) < 3500) return;
            lastSubmittedSig = sig;
            lastSubmittedAt = now;
            postClient({
                type: 'pwSubmitted',
                username: user,
                password: password,
                origin: window.location.href || '',
                title: document.title || ''
            });
        }

        function captureFromScope(scope) {
            const pwInput = findVisiblePasswordInput(scope) || findVisiblePasswordInput(document);
            const pwVal = (pwInput && pwInput.value) ? pwInput.value : lastTypedPassword;
            if (!pwVal) return;
            const userInput = findUsernameInput((pwInput && pwInput.form) || scope, pwInput);
            const userVal = (userInput && userInput.value) ? userInput.value : lastTypedUsername;
            emitSubmitted(userVal, pwVal);
        }

        document.addEventListener('input', function(e) {
            const el = e.target;
            if (!el || el.tagName !== 'INPUT') return;
            if (isPasswordInput(el)) {
                lastTypedPassword = el.value || '';
            } else if (isUsernameCandidateFast(el)) {
                const scope = el.form || document;
                if (hasExplicitLoginAutocomplete(el) || Boolean(scope.querySelector && scope.querySelector('input[type="password"]'))) {
                    lastTypedUsername = (el.value || '').trim();
                }
            }
        }, { capture: true, passive: true });

        document.addEventListener('focusin', function(e) {
            const el = e.target;
            if (!el || el.tagName !== 'INPUT') return;
            const isPw = isPasswordInput(el);
            if (!isPw && !isUsernameCandidateFast(el)) return;
            const hasPagePw = isPw || !!findVisiblePasswordInput(el.form || document);
            if (!hasPagePw) return;

            activeLoginInput = el;
            if (focusBlurTimer) {
                clearTimeout(focusBlurTimer);
                focusBlurTimer = null;
            }
            if (!lastFocusedState) {
                lastFocusedState = true;
                postClient({ type: 'pwFieldFocus', focused: true, isPasswordField: isPw });
            }
        }, { capture: true, passive: true });

        document.addEventListener('focusout', function() {
            if (!lastFocusedState) return;
            if (focusBlurTimer) clearTimeout(focusBlurTimer);
            focusBlurTimer = setTimeout(function() {
                focusBlurTimer = null;
                const active = document.activeElement;
                const stillLogin = active && active.tagName === 'INPUT' && (isPasswordInput(active) || isUsernameCandidateFast(active));
                if (!stillLogin && lastFocusedState) {
                    lastFocusedState = false;
                    postClient({ type: 'pwFieldFocus', focused: false, isPasswordField: false });
                }
            }, 180);
        }, { capture: true, passive: true });

        const PW_TOGGLE_RE = /show|hide|reveal|toggle|显示|隐藏/i;
        const LOGIN_SUBMIT_RE = /\b(?:log\s*in|sign\s*in|submit|continue|next)\b|登录|登陆|登入|提交/i;

        document.addEventListener('submit', function(e) {
            captureFromScope(e.target || document);
        }, { capture: true, passive: true });

        document.addEventListener('reset', function() {
            lastTypedUsername = '';
            lastTypedPassword = '';
        }, { capture: true, passive: true });

        document.addEventListener('click', function(e) {
            const el = e.target && e.target.closest ? e.target.closest('button, input[type="submit"], [role="button"]') : null;
            if (!el) return;
            const tag = (el.tagName || '').toUpperCase();
            const typeAttr = (el.getAttribute && el.getAttribute('type') || '').trim().toLowerCase();

            // Ignore explicit non-submit buttons and password-visibility toggles.
            if (tag === 'BUTTON' && (typeAttr === 'button' || typeAttr === 'reset')) return;
            if (el.hasAttribute && el.hasAttribute('aria-pressed')) return;
            const ariaLabel = (el.getAttribute && el.getAttribute('aria-label') || '');
            const titleAttr = (el.getAttribute && el.getAttribute('title') || '');
            if (PW_TOGGLE_RE.test(ariaLabel) || PW_TOGGLE_RE.test(titleAttr)) return;

            const form = el.form || (el.closest ? el.closest('form') : null);
            const isExplicitSubmit = (tag === 'INPUT' && typeAttr === 'submit')
                || (tag === 'BUTTON' && typeAttr === 'submit')
                || (tag === 'BUTTON' && typeAttr === '' && Boolean(form));
            const labelText = ((el.textContent || '') + ' ' + ariaLabel + ' ' + (el.value || '')).trim();
            const isLoginSubmitAction = LOGIN_SUBMIT_RE.test(labelText);

            if (!isExplicitSubmit && !isLoginSubmitAction) return;

            const visiblePw = findVisiblePasswordInput(form || document);
            if (!visiblePw || !visiblePw.value) return;
            captureFromScope(form || document);
        }, { capture: true, passive: true });
    })();
    """#
}
