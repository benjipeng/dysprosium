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

    // MARK: - Data-Driven uBlock Origin / AdGuard Scriptlet Runtime Builder

    nonisolated static func buildScriptletRuntimeScript(
        rules: [WebKitRuleCompiler.CompiledScriptletRule],
        excludeClickElement: Bool = false
    ) -> String {
        let effectiveRules = excludeClickElement
            ? rules.filter { $0.primitive != "trusted-click-element" }
            : rules
        guard !effectiveRules.isEmpty else { return "" }

        var defs: [[Any]] = []
        var defIndexByKey: [String: Int] = [:]
        var hostMap: [String: [Int]] = [:]
        var wildcardMap: [String: [Int]] = [:]
        var hasWildcardExclusions = false
        var usedPrimitives = Set<String>()

        for rule in effectiveRules {
            usedPrimitives.insert(rule.primitive)
            if rule.excludedDomains.contains(where: { $0.hasSuffix(".*") }) {
                hasWildcardExclusions = true
            }
            let sigKey = "\(rule.primitive)\u{0000}\(rule.args.joined(separator: "\u{0001}"))\u{0000}\(rule.excludedDomains.joined(separator: ","))"
            let defIdx: Int
            if let existing = defIndexByKey[sigKey] {
                defIdx = existing
            } else {
                defIdx = defs.count
                defIndexByKey[sigKey] = defIdx
                let tuple: [Any] = rule.excludedDomains.isEmpty
                    ? [rule.primitive, rule.args]
                    : [rule.primitive, rule.args, rule.excludedDomains]
                defs.append(tuple)
            }
            for domain in rule.positiveDomains {
                if domain.hasSuffix(".*") {
                    let prefix = String(domain.dropLast(2))
                    if !prefix.isEmpty {
                        wildcardMap[prefix, default: []].append(defIdx)
                    }
                } else {
                    hostMap[domain, default: []].append(defIdx)
                }
            }
        }

        let packObject: [String: Any] = wildcardMap.isEmpty
            ? ["d": defs, "h": hostMap]
            : ["d": defs, "h": hostMap, "w": wildcardMap]
        guard !hostMap.isEmpty || !wildcardMap.isEmpty,
              JSONSerialization.isValidJSONObject(packObject),
              let packData = try? JSONSerialization.data(withJSONObject: packObject, options: [.sortedKeys]),
              let packJSONString = String(data: packData, encoding: .utf8),
              let jsStringLiteralData = try? JSONEncoder().encode(packJSONString),
              var jsStringLiteral = String(data: jsStringLiteralData, encoding: .utf8) else {
            return ""
        }

        jsStringLiteral = jsStringLiteral
            .replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")

        // Feature-gated runtime: emit only JS helpers & switch cases required by `usedPrimitives`
        let needsWildcardMatcher = !wildcardMap.isEmpty || hasWildcardExclusions
        let needsMatchers = !usedPrimitives.isDisjoint(with: [
            "abort-current-inline-script", "abort-on-stack-trace", "addEventListener-defuser",
            "no-setTimeout-if", "no-setInterval-if", "adjust-setTimeout", "adjust-setInterval",
            "no-window-open-if", "no-fetch-if", "no-xhr-if",
            "json-prune-fetch-response", "json-prune-xhr-response",
            "remove-node-text", "replace-node-text", "trusted-replace-node-text",
            "remove-cookie", "prevent-element-src-loading", "noeval-if",
            "prevent-constructor", "prevent-navigation",
            "trusted-replace-argument", "trusted-suppress-native-method",
            "trusted-replace-fetch-response", "trusted-replace-xhr-response",
            "xml-prune", "m3u-prune"
        ])
        let needsDelayMatcher = !usedPrimitives.isDisjoint(with: [
            "no-setTimeout-if", "no-setInterval-if", "adjust-setTimeout", "adjust-setInterval"
        ])
        let needsRequestMatcher = !usedPrimitives.isDisjoint(with: [
            "no-fetch-if", "no-xhr-if", "json-prune-fetch-response", "json-prune-xhr-response",
            "trusted-replace-fetch-response", "trusted-replace-xhr-response",
            "xml-prune", "m3u-prune"
        ])
        let needsChainObserver = !usedPrimitives.isDisjoint(with: [
            "set-constant", "trusted-set-constant", "abort-on-property-read", "abort-on-property-write",
            "abort-current-inline-script", "abort-on-stack-trace",
            "trusted-replace-argument", "trusted-suppress-native-method", "trusted-prevent-dom-bypass"
        ])
        let needsConstantHelpers = !usedPrimitives.isDisjoint(with: [
            "set-constant", "trusted-set-constant", "trusted-replace-argument"
        ])
        let needsTrustedConstantHelper = !usedPrimitives.isDisjoint(with: [
            "trusted-set-constant", "trusted-replace-argument"
        ])
        let needsJsonPrune = !usedPrimitives.isDisjoint(with: [
            "json-prune", "json-prune-fetch-response", "json-prune-xhr-response"
        ])
        let needsStorage = !usedPrimitives.isDisjoint(with: [
            "set-local-storage-item", "trusted-set-local-storage-item",
            "set-session-storage-item", "trusted-set-session-storage-item"
        ])
        let needsCookies = !usedPrimitives.isDisjoint(with: [
            "set-cookie", "set-cookie-reload", "trusted-set-cookie", "trusted-set-cookie-reload", "remove-cookie"
        ])
        let needsDomAttrClass = !usedPrimitives.isDisjoint(with: [
            "remove-attr", "remove-class", "set-attr", "trusted-set-attr"
        ])
        let needsFabHelpers = !usedPrimitives.isDisjoint(with: [
            "prevent-fab-3.2.0", "prevent-bab"
        ])
        let needsReplaceHelpers = !usedPrimitives.isDisjoint(with: [
            "replace-node-text", "trusted-replace-node-text",
            "trusted-replace-fetch-response", "trusted-replace-xhr-response", "m3u-prune"
        ])
        let needsShadowDOMHelpers = !usedPrimitives.isDisjoint(with: [
            "hide-in-shadow-dom", "inject-css-in-shadow-dom", "remove-in-shadow-dom"
        ])

        var helpers = ""
        var switchCases = ""

        if needsChainObserver {
            helpers += #"""
                const abortToken = 'Dysprosium_' + Math.random().toString(36).slice(2, 10);
                function makeAbortError() { return new ReferenceError(abortToken); }
                const throwFn = function() { throw makeAbortError(); };
                function findDescriptor(obj, prop) {
                    let cur = obj;
                    while (cur) {
                        const d = Object.getOwnPropertyDescriptor(cur, prop);
                        if (d) return { desc: d, isOwn: cur === obj };
                        cur = Object.getPrototypeOf(cur);
                    }
                    return null;
                }
                function splitChain(rawPath) {
                    const cleaned = String(rawPath || '').trim().replace(/^window\./, '');
                    return cleaned ? cleaned.split('.').filter(Boolean) : [];
                }
                function observeChain(owner, parts, installLeaf) {
                    if (!owner || (typeof owner !== 'object' && typeof owner !== 'function') || !parts.length) return;
                    if (parts.length === 1) {
                        try { installLeaf(owner, parts[0]); } catch (_) {}
                        return;
                    }
                    const head = parts[0], tail = parts.slice(1);
                    let existingVal;
                    try { existingVal = owner[head]; } catch (_) {}
                    if (existingVal && (typeof existingVal === 'object' || typeof existingVal === 'function')) {
                        observeChain(existingVal, tail, installLeaf);
                    }
                    const ownDesc = Object.getOwnPropertyDescriptor(owner, head);
                    if (ownDesc && ownDesc.configurable === false) return;
                    const prevGet = ownDesc && ownDesc.get, prevSet = ownDesc && ownDesc.set;
                    let stored = existingVal;
                    try {
                        Object.defineProperty(owner, head, {
                            configurable: true,
                            enumerable: ownDesc ? ownDesc.enumerable : true,
                            get: function() { return prevGet ? prevGet.call(this) : stored; },
                            set: function(v) {
                                if (prevSet) { prevSet.call(this, v); } else { stored = v; }
                                let effective = v;
                                if (prevGet) { try { effective = prevGet.call(this); } catch (_) {} }
                                if (effective && (typeof effective === 'object' || typeof effective === 'function')) {
                                    observeChain(effective, tail, installLeaf);
                                }
                            }
                        });
                    } catch (_) {}
                }
            """# + "\n"
        }

        if needsConstantHelpers {
            helpers += #"""
                const trueFn = function() { return true; };
                const falseFn = function() { return false; };
                const resolvePromiseFn = function() { return Promise.resolve(); };
                const rejectPromiseFn = function() { return Promise.reject(); };
                const noopCallbackFn = function() { return noopFn; };
                function resolveConstant(rawVal) {
                    const token = rawVal === undefined || rawVal === null ? '' : String(rawVal);
                    switch (token) {
                        case 'true': return { ok: true, get: function() { return true; } };
                        case 'false': return { ok: true, get: function() { return false; } };
                        case 'null': return { ok: true, get: function() { return null; } };
                        case 'undefined': return { ok: true, get: function() { return undefined; } };
                        case '': case "''": case '""': case 'emptyStr': return { ok: true, get: function() { return ''; } };
                        case '0': return { ok: true, get: function() { return 0; } };
                        case '1': return { ok: true, get: function() { return 1; } };
                        case '-1': return { ok: true, get: function() { return -1; } };
                        case 'NaN': return { ok: true, get: function() { return NaN; } };
                        case 'Infinity': return { ok: true, get: function() { return Infinity; } };
                        case '-Infinity': return { ok: true, get: function() { return -Infinity; } };
                        case 'noopFunc': return { ok: true, get: function() { return noopFn; } };
                        case 'noopCallbackFunc': return { ok: true, get: function() { return noopCallbackFn; } };
                        case 'trueFunc': return { ok: true, get: function() { return trueFn; } };
                        case 'falseFunc': return { ok: true, get: function() { return falseFn; } };
                        case 'throwFunc': return { ok: true, get: function() { return throwFn; } };
                        case 'noopPromiseResolve': return { ok: true, get: function() { return resolvePromiseFn; } };
                        case 'noopPromiseReject': return { ok: true, get: function() { return rejectPromiseFn; } };
                        case 'emptyObj': { const o = {}; return { ok: true, get: function() { return o; } }; }
                        case 'emptyArr': { const a = []; return { ok: true, get: function() { return a; } }; }
                        case 'yes': return { ok: true, get: function() { return 'yes'; } };
                        case 'no': return { ok: true, get: function() { return 'no'; } };
                        case 'on': return { ok: true, get: function() { return 'on'; } };
                        case 'off': return { ok: true, get: function() { return 'off'; } };
                        default: {
                            if (/^-?\d+$/.test(token)) {
                                const num = parseInt(token, 10);
                                if (!isNaN(num) && Math.abs(num) <= 32767) return { ok: true, get: function() { return num; } };
                            }
                            return { ok: false };
                        }
                    }
                }
            """# + "\n"
        }

        if usedPrimitives.contains("set-constant") {
            switchCases += #"""
                            case 'set-constant': {
                                const parts = splitChain(args[0]);
                                const resolved = resolveConstant(args.length > 1 ? args[1] : '');
                                if (!parts.length || !resolved.ok) break;
                                observeChain(root, parts, function(leafOwner, prop) {
                                    const own = Object.getOwnPropertyDescriptor(leafOwner, prop);
                                    if (own && own.configurable === false) return;
                                    Object.defineProperty(leafOwner, prop, {
                                        configurable: true, enumerable: own ? own.enumerable : true,
                                        get: resolved.get, set: noopFn
                                    });
                                });
                                break;
                            }
            """# + "\n"
        }

        if needsTrustedConstantHelper {
            helpers += #"""
                function resolveTrustedConstant(rawVal, asMode, asType) {
                    const base = resolveConstant(rawVal);
                    if (base.ok) {
                        if (asMode === 'as' && asType === 'function') {
                            const innerGet = base.get;
                            const wrappedFn = function() { return innerGet(); };
                            return { ok: true, get: function() { return wrappedFn; } };
                        }
                        return base;
                    }
                    const s = rawVal === undefined || rawVal === null ? '' : String(rawVal);
                    let val = s;
                    if (s.indexOf('json:') === 0) {
                        try { val = JSON.parse(s.slice(5)); } catch (_) { return { ok: false }; }
                    } else if ((s.charAt(0) === '{' && s.charAt(s.length - 1) === '}') ||
                               (s.charAt(0) === '[' && s.charAt(s.length - 1) === ']') ||
                               (s.charAt(0) === '"' && s.charAt(s.length - 1) === '"')) {
                        try {
                            const parsed = JSON.parse(s);
                            if (parsed && typeof parsed === 'object' && Object.prototype.hasOwnProperty.call(parsed, 'value') && Object.keys(parsed).length === 1) {
                                val = parsed.value;
                            } else {
                                val = parsed;
                            }
                        } catch (_) { val = s; }
                    } else if (/^-?\d+(?:\.\d+)?$/.test(s)) {
                        const n = Number(s);
                        if (isFinite(n)) val = n;
                    }
                    if (asMode === 'as' && asType === 'function') {
                        const fnRet = function() { return val; };
                        return { ok: true, get: function() { return fnRet; } };
                    }
                    return { ok: true, get: function() { return val; } };
                }
            """# + "\n"
        }

        if usedPrimitives.contains("trusted-set-constant") {
            switchCases += #"""
                            case 'trusted-set-constant': {
                                const parts = splitChain(args[0]);
                                const resolved = resolveTrustedConstant(args.length > 1 ? args[1] : '', args[2], args[3]);
                                if (!parts.length || !resolved.ok) break;
                                observeChain(root, parts, function(leafOwner, prop) {
                                    const own = Object.getOwnPropertyDescriptor(leafOwner, prop);
                                    if (own && own.configurable === false) return;
                                    Object.defineProperty(leafOwner, prop, {
                                        configurable: true, enumerable: own ? own.enumerable : true,
                                        get: resolved.get, set: noopFn
                                    });
                                });
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("abort-on-property-read") {
            switchCases += #"""
                            case 'abort-on-property-read': {
                                const parts = splitChain(args[0]);
                                if (!parts.length) break;
                                observeChain(root, parts, function(leafOwner, prop) {
                                    const own = Object.getOwnPropertyDescriptor(leafOwner, prop);
                                    if (own && own.configurable === false) return;
                                    Object.defineProperty(leafOwner, prop, {
                                        configurable: true, enumerable: own ? own.enumerable : true,
                                        get: throwFn, set: noopFn
                                    });
                                });
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("abort-on-property-write") {
            switchCases += #"""
                            case 'abort-on-property-write': {
                                const parts = splitChain(args[0]);
                                if (!parts.length) break;
                                observeChain(root, parts, function(leafOwner, prop) {
                                    const own = Object.getOwnPropertyDescriptor(leafOwner, prop);
                                    if (own && own.configurable === false) return;
                                    let currentVal;
                                    try { currentVal = leafOwner[prop]; } catch (_) {}
                                    Object.defineProperty(leafOwner, prop, {
                                        configurable: true, enumerable: own ? own.enumerable : true,
                                        get: function() { return currentVal; }, set: throwFn
                                    });
                                });
                                break;
                            }
            """# + "\n"
        }

        if needsMatchers {
            helpers += #"""
                function compileMatcher(pattern) {
                    if (pattern === undefined || pattern === null || pattern === '') return function() { return true; };
                    const str = String(pattern);
                    const rxMatch = /^\/(.+)\/([gimsuy]*)$/.exec(str);
                    if (rxMatch) {
                        try {
                            const re = new RegExp(rxMatch[1], rxMatch[2].replace(/[gy]/g, ''));
                            return function(haystack) { return re.test(String(haystack || '')); };
                        } catch (_) { return function() { return false; }; }
                    }
                    return function(haystack) { return String(haystack || '').indexOf(str) !== -1; };
                }
                function compilePolarizedMatcher(pattern) {
                    if (pattern === undefined || pattern === null || pattern === '') return function() { return true; };
                    const str = String(pattern);
                    if (str.length > 1 && str.charAt(0) === '!') {
                        const inner = compileMatcher(str.slice(1));
                        return function(haystack) { return !inner(haystack); };
                    }
                    return compileMatcher(str);
                }
            """# + "\n"
        }

        if needsDelayMatcher {
            helpers += #"""
                let syntheticTimerID = 900000;
                function compileDelayMatcher(rawDelay) {
                    if (rawDelay === undefined || rawDelay === null || rawDelay === '' || rawDelay === '*') {
                        return function() { return true; };
                    }
                    const str = String(rawDelay).trim();
                    if (str.charAt(0) === '!') {
                        const inv = parseInt(str.slice(1), 10);
                        return isNaN(inv) ? function() { return true; } : function(d) { return d !== inv; };
                    }
                    const target = parseInt(str, 10);
                    return isNaN(target) ? function() { return false; } : function(d) { return d === target; };
                }
            """# + "\n"
        }

        if needsRequestMatcher {
            helpers += #"""
                function compileRequestMatcher(rawSpec) {
                    if (!rawSpec || rawSpec === '*') return function() { return true; };
                    const trimmed = String(rawSpec).trim();
                    if (!trimmed) return function() { return true; };
                    if (trimmed.charAt(0) === '/') {
                        const m = compilePolarizedMatcher(trimmed);
                        return function(req) { return m(req.url) || m('url:' + req.url + ' method:' + req.method); };
                    }
                    const parts = trimmed.split(/\s+/);
                    const checks = [];
                    for (let i = 0; i < parts.length; i++) {
                        const tok = parts[i];
                        const colon = tok.indexOf(':');
                        if (colon > 0) {
                            const k = tok.slice(0, colon).toLowerCase(), v = tok.slice(colon + 1);
                            if (k === 'url' || k === 'method' || k === 'body' || k === 'credentials' || k === 'mode') {
                                const pm = compilePolarizedMatcher(v);
                                checks.push(function(req) { return pm(req[k] || ''); });
                                continue;
                            }
                        }
                        const um = compilePolarizedMatcher(tok);
                        checks.push(function(req) { return um(req.url); });
                    }
                    return function(req) {
                        for (let i = 0; i < checks.length; i++) { if (!checks[i](req)) return false; }
                        return true;
                    };
                }
            """# + "\n"
        }

        if usedPrimitives.contains("abort-current-inline-script") {
            switchCases += #"""
                            case 'abort-current-inline-script': {
                                const parts = splitChain(args[0]);
                                if (!parts.length) break;
                                const needleMatcher = compilePolarizedMatcher(args.length > 1 ? args[1] : '');
                                const checkInlineScript = function() {
                                    const doc = root.document, cs = doc && doc.currentScript;
                                    if (cs && !cs.src && needleMatcher(cs.textContent || '')) throw makeAbortError();
                                };
                                observeChain(root, parts, function(leafOwner, prop) {
                                    const own = Object.getOwnPropertyDescriptor(leafOwner, prop);
                                    if (own && own.configurable === false) return;
                                    const found = findDescriptor(leafOwner, prop);
                                    const protoGet = found && found.desc.get, protoSet = found && found.desc.set;
                                    let currentVal;
                                    if (!protoGet) { try { currentVal = leafOwner[prop]; } catch (_) {} }
                                    Object.defineProperty(leafOwner, prop, {
                                        configurable: true, enumerable: own ? own.enumerable : true,
                                        get: function() { checkInlineScript(); return protoGet ? protoGet.call(this) : currentVal; },
                                        set: function(v) { checkInlineScript(); if (protoSet) { protoSet.call(this, v); } else { currentVal = v; } }
                                    });
                                });
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("abort-on-stack-trace") {
            switchCases += #"""
                            case 'abort-on-stack-trace': {
                                const parts = splitChain(args[0]);
                                const stackArg = args.length > 1 ? args[1] : '';
                                if (!parts.length || !stackArg) break;
                                const stackMatcher = compilePolarizedMatcher(stackArg);
                                const checkStack = function() {
                                    let st = '';
                                    try { st = String((new Error()).stack || ''); } catch (_) {}
                                    if (st && stackMatcher(st)) throw makeAbortError();
                                };
                                observeChain(root, parts, function(leafOwner, prop) {
                                    const own = Object.getOwnPropertyDescriptor(leafOwner, prop);
                                    if (own && own.configurable === false) return;
                                    const found = findDescriptor(leafOwner, prop);
                                    const protoGet = found && found.desc.get, protoSet = found && found.desc.set;
                                    let currentVal;
                                    if (!protoGet) { try { currentVal = leafOwner[prop]; } catch (_) {} }
                                    Object.defineProperty(leafOwner, prop, {
                                        configurable: true, enumerable: own ? own.enumerable : true,
                                        get: function() { checkStack(); return protoGet ? protoGet.call(this) : currentVal; },
                                        set: function(v) { checkStack(); if (protoSet) { protoSet.call(this, v); } else { currentVal = v; } }
                                    });
                                });
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("addEventListener-defuser") {
            helpers += #"""
                const aeldFilters = [];
                let aeldInstalled = false;
                function ensureAeldInstalled() {
                    if (aeldInstalled) return;
                    aeldInstalled = true;
                    const fnToStr = Function.prototype.toString;
                    function wrapAddEventListener(targetObj) {
                        if (!targetObj || typeof targetObj.addEventListener !== 'function') return;
                        const orig = targetObj.addEventListener;
                        targetObj.addEventListener = function(type, listener) {
                            try {
                                const typeStr = String(type || '');
                                let listenerStr = null;
                                for (let i = 0; i < aeldFilters.length; i++) {
                                    const f = aeldFilters[i];
                                    if (!f.typeMatch(typeStr)) continue;
                                    if (listenerStr === null) {
                                        listenerStr = typeof listener === 'function'
                                            ? fnToStr.call(listener)
                                            : (listener && typeof listener.handleEvent === 'function' ? fnToStr.call(listener.handleEvent) : '');
                                    }
                                    if (f.fnMatch(listenerStr)) return undefined;
                                }
                            } catch (_) {}
                            return orig.apply(this, arguments);
                        };
                    }
                    if (root.EventTarget && root.EventTarget.prototype) wrapAddEventListener(root.EventTarget.prototype);
                    else { wrapAddEventListener(root); if (root.document) wrapAddEventListener(root.document); }
                }
            """# + "\n"
            switchCases += #"""
                            case 'addEventListener-defuser': {
                                const typeArg = args.length > 0 ? args[0] : '', fnArg = args.length > 1 ? args[1] : '';
                                if (typeArg === '' && fnArg === '') break;
                                aeldFilters.push({ typeMatch: compilePolarizedMatcher(typeArg), fnMatch: compilePolarizedMatcher(fnArg) });
                                ensureAeldInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("no-setTimeout-if") {
            helpers += #"""
                const nostifFilters = [];
                let nostifInstalled = false;
                function ensureNostifInstalled() {
                    if (nostifInstalled || typeof root.setTimeout !== 'function') return;
                    nostifInstalled = true;
                    const orig = root.setTimeout, fnToStr = Function.prototype.toString;
                    root.setTimeout = function(cb, delay) {
                        try {
                            const numDelay = delay === undefined ? 0 : Number(delay);
                            let cbStr = null;
                            for (let i = 0; i < nostifFilters.length; i++) {
                                const f = nostifFilters[i];
                                if (!f.delayMatch(numDelay)) continue;
                                if (cbStr === null) cbStr = typeof cb === 'function' ? fnToStr.call(cb) : String(cb || '');
                                if (f.cbMatch(cbStr)) return ++syntheticTimerID;
                            }
                        } catch (_) {}
                        return orig.apply(this, arguments);
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'no-setTimeout-if': {
                                const cbArg = args.length > 0 ? args[0] : '', delayArg = args.length > 1 ? args[1] : '';
                                if (cbArg === '' && delayArg === '') break;
                                nostifFilters.push({ cbMatch: compilePolarizedMatcher(cbArg), delayMatch: compileDelayMatcher(delayArg) });
                                ensureNostifInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("no-setInterval-if") {
            helpers += #"""
                const nosiifFilters = [];
                let nosiifInstalled = false;
                function ensureNosiifInstalled() {
                    if (nosiifInstalled || typeof root.setInterval !== 'function') return;
                    nosiifInstalled = true;
                    const orig = root.setInterval, fnToStr = Function.prototype.toString;
                    root.setInterval = function(cb, delay) {
                        try {
                            const numDelay = delay === undefined ? 0 : Number(delay);
                            let cbStr = null;
                            for (let i = 0; i < nosiifFilters.length; i++) {
                                const f = nosiifFilters[i];
                                if (!f.delayMatch(numDelay)) continue;
                                if (cbStr === null) cbStr = typeof cb === 'function' ? fnToStr.call(cb) : String(cb || '');
                                if (f.cbMatch(cbStr)) return ++syntheticTimerID;
                            }
                        } catch (_) {}
                        return orig.apply(this, arguments);
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'no-setInterval-if': {
                                const cbArg = args.length > 0 ? args[0] : '', delayArg = args.length > 1 ? args[1] : '';
                                if (cbArg === '' && delayArg === '') break;
                                nosiifFilters.push({ cbMatch: compilePolarizedMatcher(cbArg), delayMatch: compileDelayMatcher(delayArg) });
                                ensureNosiifInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("adjust-setTimeout") {
            helpers += #"""
                const boostStFilters = [];
                let boostStInstalled = false;
                function ensureBoostStInstalled() {
                    if (boostStInstalled || typeof root.setTimeout !== 'function') return;
                    boostStInstalled = true;
                    const orig = root.setTimeout, fnToStr = Function.prototype.toString;
                    root.setTimeout = function(cb, delay) {
                        try {
                            const numDelay = delay === undefined ? 0 : Number(delay);
                            if (isFinite(numDelay) && numDelay >= 20) {
                                let cbStr = null;
                                for (let i = 0; i < boostStFilters.length; i++) {
                                    const f = boostStFilters[i];
                                    if (!f.delayMatch(numDelay)) continue;
                                    if (cbStr === null) cbStr = typeof cb === 'function' ? fnToStr.call(cb) : String(cb || '');
                                    if (f.cbMatch(cbStr)) {
                                        const argsCopy = Array.prototype.slice.call(arguments);
                                        argsCopy[1] = Math.max(1, Math.floor(numDelay * f.boost));
                                        return orig.apply(this, argsCopy);
                                    }
                                }
                            }
                        } catch (_) {}
                        return orig.apply(this, arguments);
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'adjust-setTimeout': {
                                const cbArg = args.length > 0 ? args[0] : '';
                                const delayArg = args.length > 1 ? args[1] : (cbArg === '' ? '1000' : '*');
                                const rawBoost = args.length > 2 ? parseFloat(args[2]) : 0.05;
                                const boost = isFinite(rawBoost) ? Math.min(50, Math.max(0.001, rawBoost)) : 0.05;
                                boostStFilters.push({ cbMatch: compilePolarizedMatcher(cbArg), delayMatch: compileDelayMatcher(delayArg), boost: boost });
                                ensureBoostStInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("adjust-setInterval") {
            helpers += #"""
                const boostSiFilters = [];
                let boostSiInstalled = false;
                function ensureBoostSiInstalled() {
                    if (boostSiInstalled || typeof root.setInterval !== 'function') return;
                    boostSiInstalled = true;
                    const orig = root.setInterval, fnToStr = Function.prototype.toString;
                    root.setInterval = function(cb, delay) {
                        try {
                            const numDelay = delay === undefined ? 0 : Number(delay);
                            if (isFinite(numDelay) && numDelay >= 20) {
                                let cbStr = null;
                                for (let i = 0; i < boostSiFilters.length; i++) {
                                    const f = boostSiFilters[i];
                                    if (!f.delayMatch(numDelay)) continue;
                                    if (cbStr === null) cbStr = typeof cb === 'function' ? fnToStr.call(cb) : String(cb || '');
                                    if (f.cbMatch(cbStr)) {
                                        const argsCopy = Array.prototype.slice.call(arguments);
                                        argsCopy[1] = Math.max(10, Math.floor(numDelay * f.boost));
                                        return orig.apply(this, argsCopy);
                                    }
                                }
                            }
                        } catch (_) {}
                        return orig.apply(this, arguments);
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'adjust-setInterval': {
                                const cbArg = args.length > 0 ? args[0] : '';
                                const delayArg = args.length > 1 ? args[1] : (cbArg === '' ? '1000' : '*');
                                const rawBoost = args.length > 2 ? parseFloat(args[2]) : 0.05;
                                const boost = isFinite(rawBoost) ? Math.min(50, Math.max(0.001, rawBoost)) : 0.05;
                                boostSiFilters.push({ cbMatch: compilePolarizedMatcher(cbArg), delayMatch: compileDelayMatcher(delayArg), boost: boost });
                                ensureBoostSiInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("no-window-open-if") {
            helpers += #"""
                const nowoifFilters = [];
                let nowoifInstalled = false;
                function makeDecoyWindow(closeAfterSec) {
                    const decoy = {
                        closed: false, opener: null, innerWidth: 1024, innerHeight: 768,
                        focus: noopFn, blur: noopFn, postMessage: noopFn,
                        addEventListener: noopFn, removeEventListener: noopFn, dispatchEvent: function() { return true; },
                        close: function() { decoy.closed = true; },
                        document: { open: noopFn, write: noopFn, writeln: noopFn, close: noopFn, body: {} },
                        location: { href: 'about:blank', assign: noopFn, replace: noopFn }
                    };
                    if (closeAfterSec > 0 && typeof root.setTimeout === 'function') {
                        root.setTimeout(function() { decoy.closed = true; }, Math.min(30000, closeAfterSec * 1000));
                    }
                    return decoy;
                }
                function ensureNowoifInstalled() {
                    if (nowoifInstalled || typeof root.open !== 'function') return;
                    nowoifInstalled = true;
                    const origOpen = root.open;
                    root.open = function(url, target, features) {
                        try {
                            const urlStr = String(url || '');
                            const combined = urlStr + ' ' + String(target || '') + ' ' + String(features || '');
                            for (let i = 0; i < nowoifFilters.length; i++) {
                                const f = nowoifFilters[i];
                                if (f.match(urlStr) || (target && f.match(combined))) {
                                    return f.returnDecoy ? makeDecoyWindow(f.closeSec) : null;
                                }
                            }
                        } catch (_) {}
                        return origOpen.apply(this, arguments);
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'no-window-open-if': {
                                let pat = args.length > 0 ? String(args[0] || '') : '';
                                let delayRaw = args.length > 1 ? String(args[1] || '') : '';
                                const thirdRaw = args.length > 2 ? String(args[2] || '') : '';
                                if ((pat === '0' || pat === '1') && args.length > 1) {
                                    const legacyPat = String(args[1] || '');
                                    pat = pat === '0' && legacyPat && legacyPat.charAt(0) !== '!' ? ('!' + legacyPat) : legacyPat;
                                    delayRaw = thirdRaw;
                                }
                                const closeSec = parseFloat(delayRaw);
                                const hasDelay = isFinite(closeSec) && closeSec > 0;
                                const wantObj = hasDelay || delayRaw === 'true' || delayRaw.indexOf('obj') !== -1 || thirdRaw.indexOf('obj') !== -1;
                                nowoifFilters.push({ match: compilePolarizedMatcher(pat), returnDecoy: wantObj, closeSec: hasDelay ? closeSec : 0 });
                                ensureNowoifInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("no-fetch-if") {
            helpers += #"""
                const noFetchFilters = [];
                let noFetchInstalled = false;
                function ensureNoFetchInstalled() {
                    if (noFetchInstalled || typeof root.fetch !== 'function') return;
                    noFetchInstalled = true;
                    const origFetch = root.fetch;
                    root.fetch = function(input, init) {
                        try {
                            const url = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : String(input || ''));
                            const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                            const body = init && typeof init.body === 'string' ? init.body : '';
                            const credentials = String((init && init.credentials) || (input && input.credentials) || '');
                            const mode = String((init && init.mode) || (input && init.mode) || '');
                            const reqInfo = { url: url, method: method, body: body, credentials: credentials, mode: mode };
                            for (let i = 0; i < noFetchFilters.length; i++) {
                                if (noFetchFilters[i](reqInfo)) {
                                    const fakeRes = typeof Response === 'function'
                                        ? new Response('', { status: 200, statusText: 'OK' })
                                        : { ok: true, status: 200, statusText: 'OK', text: function() { return Promise.resolve(''); }, json: function() { return Promise.resolve({}); }, clone: function() { return this; } };
                                    return Promise.resolve(fakeRes);
                                }
                            }
                        } catch (_) {}
                        return origFetch.apply(this, arguments);
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'no-fetch-if': {
                                noFetchFilters.push(compileRequestMatcher(args.length > 0 ? args[0] : ''));
                                ensureNoFetchInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("no-xhr-if") {
            helpers += #"""
                const noXhrFilters = [];
                let noXhrInstalled = false;
                function ensureNoXhrInstalled() {
                    if (noXhrInstalled || !root.XMLHttpRequest || !root.XMLHttpRequest.prototype) return;
                    noXhrInstalled = true;
                    const proto = root.XMLHttpRequest.prototype;
                    const origOpen = proto.open, origSend = proto.send, origSetHeader = proto.setRequestHeader;
                    proto.open = function(method, url) {
                        this.__dysBlockedXHR = false;
                        try {
                            const urlStr = String(url || ''), methodStr = String(method || 'GET').toUpperCase();
                            const reqInfo = { url: urlStr, method: methodStr, body: '', credentials: '', mode: '' };
                            for (let i = 0; i < noXhrFilters.length; i++) {
                                if (noXhrFilters[i](reqInfo)) {
                                    this.__dysBlockedXHR = true;
                                    this.__dysXHRUrl = urlStr;
                                    break;
                                }
                            }
                        } catch (_) {}
                        try { return origOpen.apply(this, arguments); } catch (_) { return undefined; }
                    };
                    if (typeof origSetHeader === 'function') {
                        proto.setRequestHeader = function() {
                            if (this.__dysBlockedXHR) return undefined;
                            return origSetHeader.apply(this, arguments);
                        };
                    }
                    proto.send = function() {
                        if (this.__dysBlockedXHR) {
                            const self = this;
                            try {
                                const resVal = self.responseType === 'json' ? null : (self.responseType === 'arraybuffer' && typeof ArrayBuffer === 'function' ? new ArrayBuffer(0) : '');
                                Object.defineProperty(self, 'readyState', { configurable: true, get: function() { return 4; } });
                                Object.defineProperty(self, 'status', { configurable: true, get: function() { return 200; } });
                                Object.defineProperty(self, 'statusText', { configurable: true, get: function() { return 'OK'; } });
                                Object.defineProperty(self, 'responseText', { configurable: true, get: function() { return ''; } });
                                Object.defineProperty(self, 'response', { configurable: true, get: function() { return resVal; } });
                                Object.defineProperty(self, 'responseURL', { configurable: true, get: function() { return self.__dysXHRUrl || ''; } });
                            } catch (_) {}
                            const notifyDone = function() {
                                try {
                                    if (typeof Event === 'function' && typeof self.dispatchEvent === 'function') {
                                        self.dispatchEvent(new Event('readystatechange'));
                                        self.dispatchEvent(new Event('load'));
                                        self.dispatchEvent(new Event('loadend'));
                                    } else {
                                        if (typeof self.onreadystatechange === 'function') self.onreadystatechange();
                                        if (typeof self.onload === 'function') self.onload();
                                        if (typeof self.onloadend === 'function') self.onloadend();
                                    }
                                } catch (_) {}
                            };
                            if (typeof Promise === 'function') Promise.resolve().then(notifyDone);
                            else if (typeof root.setTimeout === 'function') root.setTimeout(notifyDone, 0);
                            return undefined;
                        }
                        return origSend.apply(this, arguments);
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'no-xhr-if': {
                                noXhrFilters.push(compileRequestMatcher(args.length > 0 ? args[0] : ''));
                                ensureNoXhrInstalled();
                                break;
                            }
            """# + "\n"
        }

        if needsJsonPrune {
            helpers += #"""
                function hasNestedPath(node, segs, idx) {
                    if (node === null || node === undefined || typeof node !== 'object') return false;
                    const seg = segs[idx], isLast = idx === segs.length - 1;
                    if (seg === '*' || seg === '[]') {
                        if (seg === '[]' && !Array.isArray(node)) return false;
                        if (Array.isArray(node)) {
                            if (!node.length) return false;
                            if (isLast) return true;
                            for (let i = 0; i < node.length; i++) { if (hasNestedPath(node[i], segs, idx + 1)) return true; }
                            return false;
                        }
                        const keys = Object.keys(node);
                        if (!keys.length) return false;
                        if (isLast) return true;
                        for (let i = 0; i < keys.length; i++) { if (hasNestedPath(node[keys[i]], segs, idx + 1)) return true; }
                        return false;
                    }
                    if (!(seg in node)) return false;
                    return isLast ? true : hasNestedPath(node[seg], segs, idx + 1);
                }
                function pruneNestedPath(node, segs, idx) {
                    if (node === null || node === undefined || typeof node !== 'object') return;
                    const seg = segs[idx], isLast = idx === segs.length - 1;
                    if (seg === '*' || seg === '[]') {
                        if (seg === '[]' && !Array.isArray(node)) return;
                        if (isLast) {
                            if (Array.isArray(node)) node.length = 0;
                            else { const keys = Object.keys(node); for (let i = 0; i < keys.length; i++) delete node[keys[i]]; }
                            return;
                        }
                        if (Array.isArray(node)) { for (let i = 0; i < node.length; i++) pruneNestedPath(node[i], segs, idx + 1); return; }
                        const keys = Object.keys(node);
                        for (let i = 0; i < keys.length; i++) pruneNestedPath(node[keys[i]], segs, idx + 1);
                        return;
                    }
                    if (!(seg in node)) return;
                    if (isLast) delete node[seg];
                    else pruneNestedPath(node[seg], segs, idx + 1);
                }
                function applyPruneRuleList(val, list, reqContext) {
                    if (!val || typeof val !== 'object') return { val: val, mutated: false };
                    let mutated = false;
                    try {
                        for (let i = 0; i < list.length; i++) {
                            const rule = list[i];
                            if (rule.urlMatch && reqContext && !rule.urlMatch(reqContext)) continue;
                            let ok = true;
                            for (let r = 0; r < rule.required.length; r++) {
                                if (!hasNestedPath(val, rule.required[r], 0)) { ok = false; break; }
                            }
                            if (!ok) continue;
                            for (let p = 0; p < rule.paths.length; p++) {
                                if (hasNestedPath(val, rule.paths[p], 0)) {
                                    pruneNestedPath(val, rule.paths[p], 0);
                                    mutated = true;
                                }
                            }
                        }
                    } catch (_) {}
                    return { val: val, mutated: mutated };
                }
                function parsePrunePaths(raw) {
                    const s = String(raw || '').trim();
                    if (!s || s.indexOf('$..') !== -1 || s.indexOf('[-') !== -1) return [];
                    return s.split(/\s+/).filter(Boolean).map(function(p) { return p.split('.'); });
                }
            """# + "\n"
        }

        if usedPrimitives.contains("json-prune") {
            helpers += #"""
                const jsonPruneRules = [];
                let jsonPruneInstalled = false;
                function ensureJsonPruneInstalled() {
                    if (jsonPruneInstalled) return;
                    jsonPruneInstalled = true;
                    if (root.JSON && typeof root.JSON.parse === 'function') {
                        const origParse = root.JSON.parse;
                        root.JSON.parse = function() {
                            const parsed = origParse.apply(this, arguments);
                            return applyPruneRuleList(parsed, jsonPruneRules, null).val;
                        };
                    }
                    if (root.Response && root.Response.prototype && typeof root.Response.prototype.json === 'function') {
                        const origResJson = root.Response.prototype.json;
                        root.Response.prototype.json = function() {
                            return origResJson.apply(this, arguments).then(function(v) { return applyPruneRuleList(v, jsonPruneRules, null).val; });
                        };
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'json-prune': {
                                const paths = parsePrunePaths(args[0]);
                                if (!paths.length) break;
                                const required = parsePrunePaths(args.length > 1 ? args[1] : '');
                                jsonPruneRules.push({ paths: paths, required: required, urlMatch: null });
                                ensureJsonPruneInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("json-prune-fetch-response") {
            helpers += #"""
                const jsonPruneFetchRules = [];
                let jsonPruneFetchInstalled = false;
                function extractUrlFilterFromArgs(args) {
                    if (args.length <= 2) return '';
                    if (args[2] === 'propsToMatch') return args.length > 3 ? String(args[3] || '') : '';
                    return String(args[2] || '');
                }
                function ensureJsonPruneFetchInstalled() {
                    if (jsonPruneFetchInstalled || typeof root.fetch !== 'function') return;
                    jsonPruneFetchInstalled = true;
                    const origFetch = root.fetch;
                    root.fetch = function(input, init) {
                        const url = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : String(input || ''));
                        const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                        const reqInfo = { url: url, method: method, body: '', credentials: '', mode: '' };
                        return origFetch.apply(this, arguments).then(function(res) {
                            try {
                                let anyHit = false;
                                for (let i = 0; i < jsonPruneFetchRules.length; i++) {
                                    const r = jsonPruneFetchRules[i];
                                    if (!r.urlMatch || r.urlMatch(reqInfo)) { anyHit = true; break; }
                                }
                                if (!anyHit || !res || typeof res.clone !== 'function') return res;
                                return res.clone().text().then(function(txt) {
                                    const parsed = JSON.parse(txt);
                                    const out = applyPruneRuleList(parsed, jsonPruneFetchRules, reqInfo);
                                    if (!out.mutated) return res;
                                    return new Response(JSON.stringify(out.val), { status: res.status, statusText: res.statusText, headers: res.headers });
                                }).catch(function() { return res; });
                            } catch (_) { return res; }
                        });
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'json-prune-fetch-response': {
                                const paths = parsePrunePaths(args[0]);
                                if (!paths.length) break;
                                const required = parsePrunePaths(args.length > 1 ? args[1] : '');
                                const urlSpec = extractUrlFilterFromArgs(args);
                                jsonPruneFetchRules.push({ paths: paths, required: required, urlMatch: urlSpec ? compileRequestMatcher(urlSpec) : null });
                                ensureJsonPruneFetchInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("json-prune-xhr-response") {
            helpers += #"""
                const jsonPruneXhrRules = [];
                let jsonPruneXhrInstalled = false;
                function ensureJsonPruneXhrInstalled() {
                    if (jsonPruneXhrInstalled || !root.XMLHttpRequest || !root.XMLHttpRequest.prototype) return;
                    jsonPruneXhrInstalled = true;
                    const proto = root.XMLHttpRequest.prototype;
                    const origOpen = proto.open;
                    const rtDesc = Object.getOwnPropertyDescriptor(proto, 'responseText');
                    const rDesc = Object.getOwnPropertyDescriptor(proto, 'response');
                    const xhrPruneCache = typeof WeakMap === 'function' ? new WeakMap() : null;
                    function hasMatchingJsonPruneXhrRule(reqInfo) {
                        for (let i = 0; i < jsonPruneXhrRules.length; i++) {
                            const r = jsonPruneXhrRules[i];
                            if (!r.urlMatch || r.urlMatch(reqInfo)) return true;
                        }
                        return false;
                    }
                    function pruneXhrString(xhr, raw, reqInfo) {
                        if (xhrPruneCache) {
                            const cached = xhrPruneCache.get(xhr);
                            if (cached && cached.raw === raw) return cached.val;
                        }
                        let result = raw;
                        try {
                            const out = applyPruneRuleList(JSON.parse(raw), jsonPruneXhrRules, reqInfo);
                            if (out.mutated) result = JSON.stringify(out.val);
                        } catch (_) {}
                        if (xhrPruneCache) xhrPruneCache.set(xhr, { raw: raw, val: result });
                        return result;
                    }
                    proto.open = function(method, url) {
                        if (xhrPruneCache) xhrPruneCache.delete(this);
                        const reqInfo = { url: String(url || ''), method: String(method || 'GET').toUpperCase(), body: '', credentials: '', mode: '' };
                        this.__dysPruneReq = hasMatchingJsonPruneXhrRule(reqInfo) ? reqInfo : null;
                        return origOpen.apply(this, arguments);
                    };
                    if (rtDesc && typeof rtDesc.get === 'function') {
                        Object.defineProperty(proto, 'responseText', {
                            configurable: true, enumerable: rtDesc.enumerable,
                            get: function() {
                                const raw = rtDesc.get.call(this);
                                if (!this.__dysPruneReq || !raw || typeof raw !== 'string') return raw;
                                return pruneXhrString(this, raw, this.__dysPruneReq);
                            }
                        });
                    }
                    if (rDesc && typeof rDesc.get === 'function') {
                        Object.defineProperty(proto, 'response', {
                            configurable: true, enumerable: rDesc.enumerable,
                            get: function() {
                                const raw = rDesc.get.call(this);
                                if (!this.__dysPruneReq || !raw) return raw;
                                try {
                                    if (typeof raw === 'string') {
                                        return pruneXhrString(this, raw, this.__dysPruneReq);
                                    }
                                    if (typeof raw === 'object') {
                                        return applyPruneRuleList(raw, jsonPruneXhrRules, this.__dysPruneReq).val;
                                    }
                                } catch (_) {}
                                return raw;
                            }
                        });
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'json-prune-xhr-response': {
                                const paths = parsePrunePaths(args[0]);
                                if (!paths.length) break;
                                const required = parsePrunePaths(args.length > 1 ? args[1] : '');
                                const urlSpec = (args.length > 2 ? (args[2] === 'propsToMatch' ? (args[3] || '') : args[2]) : '');
                                jsonPruneXhrRules.push({ paths: paths, required: required, urlMatch: urlSpec ? compileRequestMatcher(String(urlSpec)) : null });
                                ensureJsonPruneXhrInstalled();
                                break;
                            }
            """# + "\n"
        }

        if needsStorage {
            helpers += #"""
                const SAFE_STORAGE_LITERALS = new Set([
                    'true','false','yes','no','on','off','accept','accepted','reject','rejected',
                    'denied','granted','allow','allowed','disallow','done','hide','hidden','close','closed',
                    'dismiss','dismissed','ok','none','null','undefined','{}','[]',''
                ]);
                function applyStorageItem(storeObj, key, rawVal, trusted) {
                    if (!storeObj || !key) return;
                    const strVal = rawVal === undefined || rawVal === null ? '' : String(rawVal);
                    if (strVal === '$remove$') { try { storeObj.removeItem(key); } catch (_) {} return; }
                    let mapped = strVal;
                    if (strVal === 'emptyObj') mapped = '{}';
                    else if (strVal === 'emptyArr') mapped = '[]';
                    else if (strVal === 'emptyStr') mapped = '';
                    if (!trusted) {
                        const lower = mapped.toLowerCase();
                        const isSmallInt = /^-?\d{1,5}$/.test(mapped);
                        if (!isSmallInt && !SAFE_STORAGE_LITERALS.has(lower) && !SAFE_STORAGE_LITERALS.has(mapped)) return;
                    }
                    try { storeObj.setItem(key, mapped); } catch (_) {}
                }
            """# + "\n"
            if usedPrimitives.contains("set-local-storage-item") {
                switchCases += #"""
                            case 'set-local-storage-item': {
                                try { applyStorageItem(root.localStorage, String(args[0] || ''), args[1], false); } catch (_) {}
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("trusted-set-local-storage-item") {
                switchCases += #"""
                            case 'trusted-set-local-storage-item': {
                                try { applyStorageItem(root.localStorage, String(args[0] || ''), args[1], true); } catch (_) {}
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("set-session-storage-item") {
                switchCases += #"""
                            case 'set-session-storage-item': {
                                try { applyStorageItem(root.sessionStorage, String(args[0] || ''), args[1], false); } catch (_) {}
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("trusted-set-session-storage-item") {
                switchCases += #"""
                            case 'trusted-set-session-storage-item': {
                                try { applyStorageItem(root.sessionStorage, String(args[0] || ''), args[1], true); } catch (_) {}
                                break;
                            }
                """# + "\n"
            }
        }

        if needsCookies {
            helpers += #"""
                const SAFE_COOKIE_LITERALS = new Set([
                    'true','false','yes','no','on','off','accept','accepted','reject','rejected',
                    'denied','granted','allow','allowed','disallow','done','hide','hidden','close','closed',
                    'dismiss','dismissed','ok','none','all'
                ]);
                function writeCookieRule(name, rawVal, rawPath, trusted, reloadAfter, offsetExpiresSec) {
                    if (!root.document || !name || /[;\r\n=]/.test(name)) return;
                    const strVal = rawVal === undefined || rawVal === null ? '' : String(rawVal);
                    if (/[;\r\n]/.test(strVal)) return;
                    if (!trusted) {
                        const lower = strVal.toLowerCase();
                        if (!/^-?\d{1,5}$/.test(strVal) && !SAFE_COOKIE_LITERALS.has(lower)) return;
                    }
                    const cookiePath = (rawPath && rawPath !== 'none') ? String(rawPath) : '/';
                    if (/[;\r\n]/.test(cookiePath)) return;
                    const currentCookies = String(root.document.cookie || '');
                    const needle = name + '=' + strVal;
                    if (currentCookies.indexOf(needle) !== -1) return;
                    let maxAge = 31536000;
                    if (offsetExpiresSec !== undefined && offsetExpiresSec !== null && String(offsetExpiresSec).trim() !== '') {
                        const parsedOffset = parseInt(String(offsetExpiresSec), 10);
                        if (isFinite(parsedOffset) && parsedOffset > 0) maxAge = parsedOffset;
                    }
                    try {
                        root.document.cookie = name + '=' + strVal + '; path=' + cookiePath + '; max-age=' + maxAge + '; SameSite=Lax';
                        if (reloadAfter && root.sessionStorage) {
                            const guardKey = '__dys_ck_rl_' + name;
                            if (!root.sessionStorage.getItem(guardKey)) {
                                root.sessionStorage.setItem(guardKey, '1');
                                if (root.location && typeof root.location.reload === 'function') root.location.reload();
                            }
                        }
                    } catch (_) {}
                }
                function expireMatchingCookies(pattern) {
                    if (!root.document) return;
                    const m = compilePolarizedMatcher(pattern);
                    const pairs = String(root.document.cookie || '').split(';');
                    for (let i = 0; i < pairs.length; i++) {
                        const eq = pairs[i].indexOf('=');
                        const cName = (eq === -1 ? pairs[i] : pairs[i].slice(0, eq)).trim();
                        if (cName && m(cName)) {
                            try {
                                root.document.cookie = cName + '=; expires=Thu, 01 Jan 1970 00:00:00 GMT; max-age=0; path=/';
                            } catch (_) {}
                        }
                    }
                }
            """# + "\n"
            if usedPrimitives.contains("set-cookie") {
                switchCases += #"""
                            case 'set-cookie': {
                                writeCookieRule(String(args[0] || ''), args[1], args[2], false, false);
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("set-cookie-reload") {
                switchCases += #"""
                            case 'set-cookie-reload': {
                                writeCookieRule(String(args[0] || ''), args[1], args[2], false, true);
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("trusted-set-cookie") {
                switchCases += #"""
                            case 'trusted-set-cookie': {
                                writeCookieRule(String(args[0] || ''), args[1], args[3] || '/', true, false, args[2]);
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("trusted-set-cookie-reload") {
                switchCases += #"""
                            case 'trusted-set-cookie-reload': {
                                writeCookieRule(String(args[0] || ''), args[1], args[3] || '/', true, true, args[2]);
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("remove-cookie") {
                switchCases += #"""
                            case 'remove-cookie': {
                                const pat = String(args[0] || '');
                                expireMatchingCookies(pat);
                                if (root.document && root.document.readyState === 'loading') {
                                    root.addEventListener('DOMContentLoaded', function() { expireMatchingCookies(pat); }, { once: true });
                                }
                                break;
                            }
                """# + "\n"
            }
        }

        if needsDomAttrClass {
            helpers += #"""
                const domScrubTasks = [];
                const domSetAttrTasks = [];
                let domScrubScheduled = false;
                let domScrubLastRunAt = 0;
                let domScrubObserverStarted = false;
                function resolveSetAttrValue(el, attr, rawVal, trusted) {
                    const str = rawVal === undefined || rawVal === null ? '' : String(rawVal);
                    const copyMatch = /^\[([^\]]+)\]$/.exec(str);
                    let nextVal = str;
                    if (copyMatch) {
                        const srcVal = el.getAttribute(copyMatch[1]);
                        if (srcVal === null || srcVal === undefined) return null;
                        nextVal = srcVal;
                    }
                    if (!trusted) {
                        const lowAttr = attr.toLowerCase();
                        if (lowAttr.indexOf('on') === 0 || lowAttr === 'srcdoc') return null;
                        const trimmedVal = String(nextVal).trim().toLowerCase();
                        if (trimmedVal.indexOf('javascript:') === 0 || trimmedVal.indexOf('vbscript:') === 0 || trimmedVal.indexOf('data:text/html') === 0) return null;
                    }
                    return String(nextVal);
                }
                function runDomScrub() {
                    domScrubScheduled = false;
                    const doc = root.document;
                    if (!doc) return;
                    const nowMs = (typeof performance !== 'undefined' && typeof performance.now === 'function') ? performance.now() : Date.now();
                    domScrubLastRunAt = nowMs;
                    for (let i = 0; i < domScrubTasks.length; i++) {
                        if (nowMs && ((typeof performance !== 'undefined' && typeof performance.now === 'function' ? performance.now() : Date.now()) - nowMs) > 4.0) break;
                        const t = domScrubTasks[i];
                        try {
                            const nodes = doc.querySelectorAll(t.selector);
                            for (let n = 0; n < nodes.length; n++) {
                                const el = nodes[n];
                                if (t.isClass) {
                                    for (let k = 0; k < t.tokens.length; k++) {
                                        if (el.classList.contains(t.tokens[k])) el.classList.remove(t.tokens[k]);
                                    }
                                } else {
                                    for (let k = 0; k < t.tokens.length; k++) {
                                        if (el.hasAttribute(t.tokens[k])) el.removeAttribute(t.tokens[k]);
                                    }
                                }
                            }
                        } catch (_) {}
                    }
                    for (let i = 0; i < domSetAttrTasks.length; i++) {
                        if (nowMs && ((typeof performance !== 'undefined' && typeof performance.now === 'function' ? performance.now() : Date.now()) - nowMs) > 4.0) break;
                        const t = domSetAttrTasks[i];
                        try {
                            const nodes = doc.querySelectorAll(t.selector);
                            for (let n = 0; n < nodes.length; n++) {
                                const el = nodes[n];
                                const nextVal = resolveSetAttrValue(el, t.attr, t.val, t.trusted);
                                if (nextVal !== null && el.getAttribute(t.attr) !== nextVal) {
                                    el.setAttribute(t.attr, nextVal);
                                }
                            }
                        } catch (_) {}
                    }
                }
                function scheduleDomScrub() {
                    if (domScrubScheduled) return;
                    domScrubScheduled = true;
                    const nowMs = (typeof performance !== 'undefined' && typeof performance.now === 'function') ? performance.now() : Date.now();
                    const waitMs = Math.max(0, 50 - (nowMs - domScrubLastRunAt));
                    const doc = root.document;
                    const triggerFrame = function() {
                        if ((!doc || !doc.hidden) && typeof root.requestAnimationFrame === 'function') root.requestAnimationFrame(runDomScrub);
                        else if (typeof root.setTimeout === 'function') root.setTimeout(runDomScrub, 16);
                        else runDomScrub();
                    };
                    if (waitMs > 16 && typeof root.setTimeout === 'function') {
                        root.setTimeout(triggerFrame, waitMs);
                    } else {
                        triggerFrame();
                    }
                }
                function startDomScrubObserver() {
                    if (domScrubObserverStarted || (!domScrubTasks.length && !domSetAttrTasks.length)) return;
                    domScrubObserverStarted = true;
                    runDomScrub();
                    const doc = root.document;
                    if (!doc || typeof MutationObserver !== 'function') return;
                    const attrSet = new Set();
                    for (let i = 0; i < domScrubTasks.length; i++) {
                        const t = domScrubTasks[i];
                        if (t.isClass) attrSet.add('class');
                        else for (let k = 0; k < t.tokens.length; k++) attrSet.add(t.tokens[k]);
                    }
                    const obs = new MutationObserver(scheduleDomScrub);
                    const obsOpts = attrSet.size > 0
                        ? { childList: true, subtree: true, attributes: true, attributeFilter: Array.from(attrSet) }
                        : { childList: true, subtree: true };
                    obs.observe(doc, obsOpts);
                    if (doc.readyState === 'loading') {
                        root.addEventListener('DOMContentLoaded', runDomScrub, { once: true });
                    }
                }
            """# + "\n"
            if usedPrimitives.contains("remove-attr") {
                switchCases += #"""
                            case 'remove-attr': {
                                const tokens = String(args[0] || '').split('|').map(function(s) { return s.trim(); }).filter(Boolean);
                                if (!tokens.length) break;
                                const esc = (typeof CSS !== 'undefined' && typeof CSS.escape === 'function') ? function(x) { return CSS.escape(x); } : function(x) { return x; };
                                const fallbackSel = tokens.map(function(a) { return '[' + esc(a) + ']'; }).join(',');
                                const sel = (args.length > 1 && String(args[1] || '').trim()) ? String(args[1]).trim() : fallbackSel;
                                domScrubTasks.push({ isClass: false, tokens: tokens, selector: sel });
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("remove-class") {
                switchCases += #"""
                            case 'remove-class': {
                                const tokens = String(args[0] || '').split('|').map(function(s) { return s.trim(); }).filter(Boolean);
                                if (!tokens.length) break;
                                const esc = (typeof CSS !== 'undefined' && typeof CSS.escape === 'function') ? function(x) { return CSS.escape(x); } : function(x) { return x; };
                                const fallbackSel = tokens.map(function(c) { return '.' + esc(c); }).join(',');
                                const sel = (args.length > 1 && String(args[1] || '').trim()) ? String(args[1]).trim() : fallbackSel;
                                domScrubTasks.push({ isClass: true, tokens: tokens, selector: sel });
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("set-attr") {
                switchCases += #"""
                            case 'set-attr': {
                                const sel = String(args[0] || '').trim();
                                const attr = String(args[1] || '').trim();
                                if (!sel || !attr) break;
                                domSetAttrTasks.push({ selector: sel, attr: attr, val: args.length > 2 ? String(args[2] || '') : '', trusted: false });
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("trusted-set-attr") {
                switchCases += #"""
                            case 'trusted-set-attr': {
                                const sel = String(args[0] || '').trim();
                                const attr = String(args[1] || '').trim();
                                if (!sel || !attr) break;
                                domSetAttrTasks.push({ selector: sel, attr: attr, val: args.length > 2 ? String(args[2] || '') : '', trusted: true });
                                break;
                            }
                """# + "\n"
            }
        }

        if usedPrimitives.contains("remove-node-text") {
            helpers += #"""
                const rmntRules = [];
                const rmntPendingNodes = [];
                let rmntFlushScheduled = false;
                let rmntInstalled = false;
                function scrubSingleNode(node) {
                    if (!node) return;
                    for (let i = 0; i < rmntRules.length; i++) {
                        const r = rmntRules[i];
                        if (r.nodeMatch(node.nodeName || '') && r.textMatch(node.textContent || '')) {
                            try { node.textContent = ''; } catch (_) {}
                        }
                    }
                }
                function scrubNodeTree(node, deadlineMs) {
                    if (!node) return;
                    const stack = [node];
                    while (stack.length) {
                        if (deadlineMs && (typeof performance !== 'undefined' && typeof performance.now === 'function') && performance.now() > deadlineMs) {
                            for (let k = 0; k < stack.length && rmntPendingNodes.length < 256; k++) {
                                rmntPendingNodes.push(stack[k]);
                            }
                            scheduleRmntFlush();
                            return;
                        }
                        const cur = stack.pop();
                        scrubSingleNode(cur);
                        if (cur.childNodes && cur.childNodes.length) {
                            for (let c = cur.childNodes.length - 1; c >= 0; c--) {
                                stack.push(cur.childNodes[c]);
                            }
                        }
                    }
                }
                function flushRmntQueue() {
                    rmntFlushScheduled = false;
                    if (!rmntPendingNodes.length) return;
                    const doc = root.document;
                    if (doc && doc.hidden === true) {
                        return;
                    }
                    const nowMs = (typeof performance !== 'undefined' && typeof performance.now === 'function') ? performance.now() : 0;
                    const deadlineMs = nowMs ? (nowMs + 4.0) : 0;
                    while (rmntPendingNodes.length) {
                        const n = rmntPendingNodes.shift();
                        scrubNodeTree(n, deadlineMs);
                        if (deadlineMs && performance.now() > deadlineMs) break;
                    }
                    if (rmntPendingNodes.length) scheduleRmntFlush();
                }
                function scheduleRmntFlush() {
                    const doc = root.document;
                    if (rmntFlushScheduled || (doc && doc.hidden === true)) return;
                    rmntFlushScheduled = true;
                    if (typeof root.requestAnimationFrame === 'function') root.requestAnimationFrame(flushRmntQueue);
                    else if (typeof root.setTimeout === 'function') root.setTimeout(flushRmntQueue, 16);
                    else flushRmntQueue();
                }
                function ensureRmntInstalled() {
                    if (rmntInstalled) return;
                    rmntInstalled = true;
                    const doc = root.document;
                    if (!doc) return;
                    if (doc.documentElement) scrubNodeTree(doc.documentElement, 0);
                    if (doc.readyState === 'loading') {
                        root.addEventListener('DOMContentLoaded', function() {
                            if (doc.documentElement) scrubNodeTree(doc.documentElement, 0);
                        }, { once: true });
                    }
                    if (typeof doc.addEventListener === 'function') {
                        doc.addEventListener('visibilitychange', function() {
                            if (!doc.hidden && rmntPendingNodes.length > 0) scheduleRmntFlush();
                        });
                    }
                    if (typeof MutationObserver === 'function') {
                        const obs = new MutationObserver(function(muts) {
                            for (let m = 0; m < muts.length; m++) {
                                const added = muts[m].addedNodes;
                                for (let a = 0; a < added.length; a++) {
                                    if (rmntPendingNodes.length < 256) {
                                        rmntPendingNodes.push(added[a]);
                                    } else {
                                        rmntPendingNodes.length = 0;
                                        if (doc.documentElement) rmntPendingNodes.push(doc.documentElement);
                                        break;
                                    }
                                }
                            }
                            if (rmntPendingNodes.length) scheduleRmntFlush();
                        });
                        obs.observe(doc, { childList: true, subtree: true });
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'remove-node-text': {
                                const nodePat = String(args[0] || '');
                                const textPat = args.length > 1 ? String(args[1] || '') : '';
                                if (!nodePat && !textPat) break;
                                const nm = nodePat.charAt(0) === '/' ? compilePolarizedMatcher(nodePat) : function(n) { return String(n || '').toLowerCase() === nodePat.toLowerCase(); };
                                rmntRules.push({ nodeMatch: nm, textMatch: compilePolarizedMatcher(textPat) });
                                ensureRmntInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("href-sanitizer") {
            helpers += #"""
                const hrefRules = [];
                let hrefSanitizerInstalled = false;
                function sanitizeAnchor(el, rule) {
                    try {
                        const rawHref = el.getAttribute('href') || '';
                        if (!rawHref) return;
                        let extracted = '';
                        const srcSpec = rule.source;
                        if (!srcSpec || srcSpec.charAt(0) === '?') {
                            const paramName = srcSpec ? srcSpec.slice(1) : '';
                            const u = new URL(rawHref, root.location.href);
                            if (paramName) {
                                extracted = u.searchParams.get(paramName) || '';
                            } else {
                                const qIdx = rawHref.indexOf('?http');
                                if (qIdx !== -1) extracted = rawHref.slice(qIdx + 1);
                            }
                        } else if (srcSpec.charAt(0) === '[' && srcSpec.charAt(srcSpec.length - 1) === ']') {
                            extracted = el.getAttribute(srcSpec.slice(1, -1)) || '';
                        } else if (srcSpec === 'text') {
                            extracted = (el.textContent || '').trim();
                        }
                        if (!extracted) return;
                        if (rule.transform.indexOf('base64') !== -1 && typeof root.atob === 'function') {
                            try { extracted = root.atob(extracted); } catch (_) {}
                        }
                        if (rule.transform.indexOf('urldecode') !== -1) {
                            try { extracted = decodeURIComponent(extracted); } catch (_) {}
                        }
                        if (/^https?:\/\//i.test(extracted)) {
                            el.setAttribute('href', extracted);
                        }
                    } catch (_) {}
                }
                function runHrefSanitizerPass() {
                    const doc = root.document;
                    if (!doc) return;
                    for (let i = 0; i < hrefRules.length; i++) {
                        try {
                            const list = doc.querySelectorAll(hrefRules[i].selector);
                            for (let k = 0; k < list.length; k++) sanitizeAnchor(list[k], hrefRules[i]);
                        } catch (_) {}
                    }
                }
                function ensureHrefSanitizerInstalled() {
                    if (hrefSanitizerInstalled) return;
                    hrefSanitizerInstalled = true;
                    root.addEventListener('click', function(ev) {
                        const target = ev && ev.target && typeof ev.target.closest === 'function' ? ev.target.closest('a[href]') : null;
                        if (!target) return;
                        for (let i = 0; i < hrefRules.length; i++) {
                            try { if (target.matches(hrefRules[i].selector)) sanitizeAnchor(target, hrefRules[i]); } catch (_) {}
                        }
                    }, true);
                    if (root.document && root.document.readyState !== 'loading') runHrefSanitizerPass();
                    else root.addEventListener('DOMContentLoaded', runHrefSanitizerPass, { once: true });
                }
            """# + "\n"
            switchCases += #"""
                            case 'href-sanitizer': {
                                const sel = String(args[0] || '').trim();
                                if (!sel) break;
                                hrefRules.push({ selector: sel, source: String(args[1] || '').trim(), transform: String(args[2] || '').toLowerCase() });
                                ensureHrefSanitizerInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("prevent-element-src-loading") {
            helpers += #"""
                const preventSrcRules = [];
                let preventSrcInstalled = false;
                function shouldBlockElementSrc(tagName, val) {
                    const t = String(tagName || '').toLowerCase(), s = String(val || '');
                    if (!s) return false;
                    for (let i = 0; i < preventSrcRules.length; i++) {
                        const r = preventSrcRules[i];
                        if ((r.tag === '*' || r.tag === t) && r.match(s)) return true;
                    }
                    return false;
                }
                function ensurePreventSrcInstalled() {
                    if (preventSrcInstalled) return;
                    preventSrcInstalled = true;
                    if (root.Element && root.Element.prototype && typeof root.Element.prototype.setAttribute === 'function') {
                        const origSetAttr = root.Element.prototype.setAttribute;
                        root.Element.prototype.setAttribute = function(name, val) {
                            if (String(name || '').toLowerCase() === 'src' && shouldBlockElementSrc(this.tagName, val)) {
                                const el = this;
                                if (typeof root.setTimeout === 'function') root.setTimeout(function() { try { el.dispatchEvent(new Event('load')); } catch (_) {} }, 1);
                                return;
                            }
                            return origSetAttr.apply(this, arguments);
                        };
                    }
                    const protos = [root.HTMLScriptElement, root.HTMLIFrameElement, root.HTMLImageElement, root.HTMLEmbedElement];
                    for (let p = 0; p < protos.length; p++) {
                        const Ctor = protos[p];
                        if (!Ctor || !Ctor.prototype) continue;
                        const d = Object.getOwnPropertyDescriptor(Ctor.prototype, 'src');
                        if (!d || typeof d.set !== 'function' || d.configurable === false) continue;
                        Object.defineProperty(Ctor.prototype, 'src', {
                            configurable: true, enumerable: d.enumerable,
                            get: d.get,
                            set: function(val) {
                                if (shouldBlockElementSrc(this.tagName, val)) {
                                    const el = this;
                                    if (typeof root.setTimeout === 'function') root.setTimeout(function() { try { el.dispatchEvent(new Event('load')); } catch (_) {} }, 1);
                                    return;
                                }
                                d.set.call(this, val);
                            }
                        });
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'prevent-element-src-loading': {
                                const rawTag = String(args[0] || '').trim().toLowerCase() || '*';
                                const matchSpec = String(args[1] || '');
                                if (!matchSpec) break;
                                preventSrcRules.push({ tag: rawTag, match: compilePolarizedMatcher(matchSpec) });
                                ensurePreventSrcInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("noeval-if") {
            helpers += #"""
                const noEvalFilters = [];
                let noEvalInstalled = false;
                function ensureNoEvalInstalled() {
                    if (noEvalInstalled || typeof root.eval !== 'function') return;
                    noEvalInstalled = true;
                    const origEval = root.eval;
                    root.eval = function(code) {
                        const str = String(code || '');
                        for (let i = 0; i < noEvalFilters.length; i++) {
                            if (noEvalFilters[i](str)) return undefined;
                        }
                        return origEval.call(this, code);
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'noeval-if': {
                                noEvalFilters.push(compilePolarizedMatcher(args.length > 0 ? args[0] : ''));
                                ensureNoEvalInstalled();
                                break;
                            }
            """# + "\n"
        }

        if needsFabHelpers {
            helpers += #"""
                let fabInstalled = false;
                let babInstalled = false;
                let sharedFabInstance = null;
                function ensureFabInstalled() {
                    if (fabInstalled) return;
                    fabInstalled = true;
                    function FabClass() {
                        return (this instanceof FabClass) ? this : sharedFabInstance;
                    }
                    const proto = FabClass.prototype;
                    proto.check = function() { return false; };
                    proto.clearEvent = function() { return this; };
                    proto.emitEvent = function() { return this; };
                    proto.on = function(detected, fn) {
                        if (typeof fn === 'function' && (!detected || detected === 'notDetected')) {
                            try { fn(); } catch (_) {}
                        }
                        return this;
                    };
                    proto.onDetected = function() { return this; };
                    proto.onNotDetected = function(fn) {
                        if (typeof fn === 'function') { try { fn(); } catch (_) {} }
                        return this;
                    };
                    proto.setOption = function() { return this; };
                    sharedFabInstance = new FabClass();
                    FabClass.on = proto.on;
                    FabClass.onDetected = proto.onDetected;
                    FabClass.onNotDetected = proto.onNotDetected;
                    FabClass.check = proto.check;
                    FabClass.emitEvent = proto.emitEvent;
                    FabClass.clearEvent = proto.clearEvent;
                    FabClass.setOption = proto.setOption;
                    const ctors = ['FuckAdBlock', 'BlockAdBlock', 'SniffAdBlock'];
                    for (let i = 0; i < ctors.length; i++) {
                        try {
                            Object.defineProperty(root, ctors[i], {
                                configurable: true, enumerable: true,
                                get: function() { return FabClass; }, set: noopFn
                            });
                        } catch (_) { try { root[ctors[i]] = FabClass; } catch (_) {} }
                    }
                    const insts = ['fuckAdBlock', 'blockAdBlock', 'sniffAdBlock'];
                    for (let i = 0; i < insts.length; i++) {
                        try {
                            Object.defineProperty(root, insts[i], {
                                configurable: true, enumerable: true,
                                get: function() { return sharedFabInstance; }, set: noopFn
                            });
                        } catch (_) { try { root[insts[i]] = sharedFabInstance; } catch (_) {} }
                    }
                }
                function ensureBabInstalled() {
                    ensureFabInstalled();
                    if (babInstalled) return;
                    babInstalled = true;
                    try {
                        Object.defineProperty(root, 'bab', {
                            configurable: true, enumerable: true,
                            get: function() { return undefined; }, set: noopFn
                        });
                    } catch (_) {}
                    if (typeof root.setTimeout === 'function') {
                        const origST = root.setTimeout;
                        const fnToStr = Function.prototype.toString;
                        const babRe = /BlockAdBlock|FuckAdBlock|babasbm|\bbab\b.*adblock/i;
                        let babTimerId = 980000;
                        root.setTimeout = function(cb) {
                            try {
                                const cbStr = typeof cb === 'function' ? fnToStr.call(cb) : String(cb || '');
                                if (babRe.test(cbStr)) return ++babTimerId;
                            } catch (_) {}
                            return origST.apply(this, arguments);
                        };
                    }
                }
            """# + "\n"
            if usedPrimitives.contains("prevent-fab-3.2.0") {
                switchCases += #"""
                            case 'prevent-fab-3.2.0': {
                                ensureFabInstalled();
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("prevent-bab") {
                switchCases += #"""
                            case 'prevent-bab': {
                                ensureBabInstalled();
                                break;
                            }
                """# + "\n"
            }
        }

        if usedPrimitives.contains("spoof-css") {
            helpers += #"""
                const spoofCssRules = [];
                let spoofCssInstalled = false;
                function toCamelProp(kebab) {
                    return String(kebab || '').toLowerCase().replace(/-([a-z])/g, function(_, c) { return c.toUpperCase(); });
                }
                function toKebabProp(prop) {
                    return String(prop || '').replace(/[A-Z]/g, function(m) { return '-' + m.toLowerCase(); }).toLowerCase();
                }
                function ensureSpoofCssInstalled() {
                    if (spoofCssInstalled || typeof root.getComputedStyle !== 'function') return;
                    spoofCssInstalled = true;
                    const origGCS = root.getComputedStyle;
                    root.getComputedStyle = function(el, pseudo) {
                        const styleObj = origGCS.apply(this, arguments);
                        if (!el || el.nodeType !== 1 || !styleObj) return styleObj;
                        let overrides = null;
                        for (let i = 0; i < spoofCssRules.length; i++) {
                            const r = spoofCssRules[i];
                            try {
                                if (typeof el.matches === 'function' && el.matches(r.selector)) {
                                    if (!overrides) overrides = Object.create(null);
                                    for (let k = 0; k < r.pairs.length; k++) {
                                        overrides[r.pairs[k].kebab] = r.pairs[k].val;
                                        overrides[r.pairs[k].camel] = r.pairs[k].val;
                                    }
                                }
                            } catch (_) {}
                        }
                        if (!overrides || typeof Proxy !== 'function') return styleObj;
                        const map = overrides;
                        return new Proxy(styleObj, {
                            get: function(target, prop) {
                                if (prop === 'getPropertyValue') {
                                    return function(name) {
                                        const low = toKebabProp(name);
                                        if (Object.prototype.hasOwnProperty.call(map, low)) return map[low];
                                        return target.getPropertyValue(name);
                                    };
                                }
                                if (typeof prop === 'string' && Object.prototype.hasOwnProperty.call(map, prop)) {
                                    return map[prop];
                                }
                                const v = target[prop];
                                return typeof v === 'function' ? v.bind(target) : v;
                            }
                        });
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'spoof-css': {
                                const sel = String(args[0] || '').trim();
                                if (!sel || args.length < 3) break;
                                const pairs = [];
                                for (let p = 1; p + 1 < args.length; p += 2) {
                                    const rawProp = String(args[p] || '').trim();
                                    if (!rawProp || rawProp === 'debug') break;
                                    const rawVal = String(args[p + 1] || '');
                                    pairs.push({ kebab: toKebabProp(rawProp), camel: toCamelProp(rawProp), val: rawVal });
                                }
                                if (!pairs.length) break;
                                spoofCssRules.push({ selector: sel, pairs: pairs });
                                ensureSpoofCssInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("prevent-constructor") {
            helpers += #"""
                const preventCtorMap = Object.create(null);
                function installPreventConstructor(ctorName, argMatcher) {
                    if (!ctorName || typeof Proxy !== 'function') return;
                    const cleanName = String(ctorName).trim();
                    if (!cleanName) return;
                    if (!preventCtorMap[cleanName]) {
                        const OrigCtor = root[cleanName];
                        if (typeof OrigCtor !== 'function') return;
                        const matchers = [];
                        preventCtorMap[cleanName] = matchers;
                        const fnToStr = Function.prototype.toString;
                        const wrapped = new Proxy(OrigCtor, {
                            apply: function(Target, thisArg, argList) {
                                try {
                                    const parts = [];
                                    for (let i = 0; i < argList.length; i++) {
                                        const a = argList[i];
                                        parts.push(typeof a === 'function' ? fnToStr.call(a) : String(a || ''));
                                    }
                                    const joined = parts.join(' ');
                                    for (let i = 0; i < matchers.length; i++) {
                                        if (matchers[i](joined)) {
                                            throw new ReferenceError('Dysprosium_' + cleanName);
                                        }
                                    }
                                } catch (e) {
                                    if (e instanceof ReferenceError && String(e.message || '').indexOf('Dysprosium_') === 0) throw e;
                                }
                                return Reflect.apply(Target, thisArg, argList);
                            },
                            construct: function(Target, argList, newTarget) {
                                try {
                                    const parts = [];
                                    for (let i = 0; i < argList.length; i++) {
                                        const a = argList[i];
                                        parts.push(typeof a === 'function' ? fnToStr.call(a) : String(a || ''));
                                    }
                                    const joined = parts.join(' ');
                                    for (let i = 0; i < matchers.length; i++) {
                                        if (matchers[i](joined)) {
                                            throw new ReferenceError('Dysprosium_' + cleanName);
                                        }
                                    }
                                } catch (e) {
                                    if (e instanceof ReferenceError && String(e.message || '').indexOf('Dysprosium_') === 0) throw e;
                                }
                                return Reflect.construct(Target, argList, newTarget);
                            }
                        });
                        try { root[cleanName] = wrapped; } catch (_) {}
                    }
                    preventCtorMap[cleanName].push(argMatcher);
                }
            """# + "\n"
            switchCases += #"""
                            case 'prevent-constructor': {
                                const ctorName = String(args[0] || '').trim();
                                const pat = args.length > 1 ? String(args[1] || '') : '';
                                if (!ctorName) break;
                                installPreventConstructor(ctorName, compilePolarizedMatcher(pat));
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("prevent-navigation") {
            helpers += #"""
                const preventNavMatchers = [];
                let preventNavInstalled = false;
                function shouldBlockNavURL(rawUrl) {
                    const s = String(rawUrl || '');
                    if (!s) return false;
                    for (let i = 0; i < preventNavMatchers.length; i++) {
                        if (preventNavMatchers[i](s)) return true;
                    }
                    return false;
                }
                function ensurePreventNavInstalled() {
                    if (preventNavInstalled) return;
                    preventNavInstalled = true;
                    try {
                        if (root.navigation && typeof root.navigation.addEventListener === 'function') {
                            root.navigation.addEventListener('navigate', function(ev) {
                                try {
                                    const dest = ev && ev.destination && ev.destination.url;
                                    if (dest && ev.cancelable && shouldBlockNavURL(dest)) ev.preventDefault();
                                } catch (_) {}
                            });
                        }
                    } catch (_) {}
                    try {
                        const locProto = root.Location && root.Location.prototype;
                        if (locProto) {
                            ['assign', 'replace'].forEach(function(fnName) {
                                const orig = locProto[fnName];
                                if (typeof orig === 'function') {
                                    try {
                                        locProto[fnName] = function(url) {
                                            if (shouldBlockNavURL(url)) return undefined;
                                            return orig.apply(this, arguments);
                                        };
                                    } catch (_) {}
                                }
                            });
                        }
                    } catch (_) {}
                    if (typeof root.open === 'function') {
                        const origOpen = root.open;
                        root.open = function(url) {
                            if (shouldBlockNavURL(url)) return null;
                            return origOpen.apply(this, arguments);
                        };
                    }
                    if (root.document && typeof root.document.addEventListener === 'function') {
                        root.document.addEventListener('click', function(ev) {
                            try {
                                const a = ev && ev.target && typeof ev.target.closest === 'function' ? ev.target.closest('a[href]') : null;
                                if (a && shouldBlockNavURL(a.href || a.getAttribute('href') || '')) {
                                    ev.preventDefault();
                                    ev.stopImmediatePropagation();
                                }
                            } catch (_) {}
                        }, true);
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'prevent-navigation': {
                                const pat = args.length > 0 ? String(args[0] || '') : '';
                                preventNavMatchers.push(compilePolarizedMatcher(pat));
                                ensurePreventNavInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("prevent-refresh") {
            helpers += #"""
                let preventRefreshMinDelay = Infinity;
                let preventRefreshInstalled = false;
                function checkRefreshMeta(m) {
                    if (!m || m.nodeType !== 1) return;
                    const eq = (m.getAttribute('http-equiv') || '').toLowerCase();
                    if (eq !== 'refresh') return;
                    const content = m.getAttribute('content') || '';
                    const delay = parseFloat(content);
                    const effDelay = isFinite(delay) ? delay : 0;
                    if (effDelay >= preventRefreshMinDelay) {
                        try { m.parentNode && m.parentNode.removeChild(m); } catch (_) {}
                        try { if (typeof root.stop === 'function') root.stop(); } catch (_) {}
                    }
                }
                function scrubRefreshMetas() {
                    const doc = root.document;
                    if (!doc || typeof doc.querySelectorAll !== 'function') return;
                    const metas = doc.querySelectorAll('meta[http-equiv]');
                    for (let i = 0; i < metas.length; i++) {
                        checkRefreshMeta(metas[i]);
                    }
                }
                function ensurePreventRefreshInstalled() {
                    if (preventRefreshInstalled) return;
                    preventRefreshInstalled = true;
                    scrubRefreshMetas();
                    const doc = root.document;
                    if (!doc) return;
                    if (doc.readyState === 'loading') {
                        root.addEventListener('DOMContentLoaded', scrubRefreshMetas, { once: true });
                    }
                    if (typeof MutationObserver === 'function') {
                        const obs = new MutationObserver(function(muts) {
                            for (let i = 0; i < muts.length; i++) {
                                const added = muts[i].addedNodes;
                                for (let j = 0; j < added.length; j++) {
                                    const n = added[j];
                                    if (!n || n.nodeType !== 1) continue;
                                    if (n.tagName === 'META') {
                                        checkRefreshMeta(n);
                                    } else if (n.tagName === 'HEAD' && typeof n.querySelectorAll === 'function') {
                                        const metas = n.querySelectorAll('meta[http-equiv]');
                                        for (let k = 0; k < metas.length; k++) checkRefreshMeta(metas[k]);
                                    }
                                }
                            }
                        });
                        obs.observe(doc, { childList: true, subtree: true });
                        if (typeof root.setTimeout === 'function') {
                            root.setTimeout(function() { try { obs.disconnect(); } catch (_) {} }, 5000);
                        }
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'prevent-refresh': {
                                const rawSec = args.length > 0 ? parseFloat(String(args[0] || '')) : 0;
                                const delaySec = (isFinite(rawSec) && rawSec >= 0) ? rawSec : 0;
                                if (delaySec < preventRefreshMinDelay) preventRefreshMinDelay = delaySec;
                                ensurePreventRefreshInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("google-ima3") {
            helpers += #"""
                let ima3Installed = false;
                function ensureGoogleIma3Installed() {
                    if (ima3Installed) return;
                    ima3Installed = true;
                    const scheduleAsync = function(fn) {
                        if (typeof Promise === 'function') Promise.resolve().then(fn);
                        else if (typeof root.setTimeout === 'function') root.setTimeout(fn, 1);
                    };
                    const ImaEventType = {
                        ADS_MANAGER_LOADED: 'adsManagerLoaded',
                        AD_ERROR: 'adError',
                        ALL_ADS_COMPLETED: 'allAdsCompleted',
                        COMPLETE: 'complete',
                        CONTENT_PAUSE_REQUESTED: 'contentPauseRequested',
                        CONTENT_RESUME_REQUESTED: 'contentResumeRequested',
                        LOADED: 'loaded',
                        STARTED: 'started',
                        SKIPPED: 'skipped'
                    };
                    function ImaAdsManager() { this._l = {}; }
                    ImaAdsManager.prototype.addEventListener = function(t, fn) {
                        (this._l[t] = this._l[t] || []).push(fn);
                    };
                    ImaAdsManager.prototype.removeEventListener = noopFn;
                    ImaAdsManager.prototype._emit = function(t) {
                        const list = this._l[t] || [];
                        for (let i = 0; i < list.length; i++) { try { list[i]({ type: t, getAd: function() { return { getDuration: function() { return 0; }, isLinear: function() { return true; }, getSkipTimeOffset: function() { return 0; } }; } }); } catch (_) {} }
                    };
                    ImaAdsManager.prototype.init = noopFn;
                    ImaAdsManager.prototype.start = function() {
                        const self = this;
                        scheduleAsync(function() {
                            self._emit(ImaEventType.LOADED);
                            self._emit(ImaEventType.STARTED);
                            self._emit(ImaEventType.CONTENT_RESUME_REQUESTED);
                            self._emit(ImaEventType.ALL_ADS_COMPLETED);
                        });
                    };
                    ImaAdsManager.prototype.destroy = noopFn;
                    ImaAdsManager.prototype.resize = noopFn;
                    ImaAdsManager.prototype.pause = noopFn;
                    ImaAdsManager.prototype.resume = noopFn;
                    ImaAdsManager.prototype.stop = noopFn;
                    ImaAdsManager.prototype.skip = noopFn;
                    ImaAdsManager.prototype.setVolume = noopFn;
                    ImaAdsManager.prototype.getVolume = function() { return 1; };
                    ImaAdsManager.prototype.getRemainingTime = function() { return 0; };
                    ImaAdsManager.prototype.getCuePoints = function() { return []; };
                    ImaAdsManager.prototype.collapse = noopFn;
                    ImaAdsManager.prototype.discardAdBreak = noopFn;
                    function ImaAdsLoader() { this._l = {}; this._s = new ImaSdkSettings(); }
                    ImaAdsLoader.prototype.addEventListener = function(t, fn) { (this._l[t] = this._l[t] || []).push(fn); };
                    ImaAdsLoader.prototype.removeEventListener = noopFn;
                    ImaAdsLoader.prototype.contentComplete = noopFn;
                    ImaAdsLoader.prototype.destroy = noopFn;
                    ImaAdsLoader.prototype.getSettings = function() { return this._s; };
                    ImaAdsLoader.prototype.requestAds = function(req) {
                        const self = this;
                        const mgr = new ImaAdsManager();
                        const ev = {
                            type: ImaEventType.ADS_MANAGER_LOADED,
                            getAdsManager: function() { return mgr; },
                            getUserRequestContext: function() { return req && req.userRequestContext; }
                        };
                        scheduleAsync(function() {
                            const list = self._l[ImaEventType.ADS_MANAGER_LOADED] || [];
                            for (let i = 0; i < list.length; i++) { try { list[i](ev); } catch (_) {} }
                        });
                    };
                    function ImaSdkSettings() {}
                    ImaSdkSettings.prototype.setLocale = noopFn;
                    ImaSdkSettings.prototype.setVpaidMode = noopFn;
                    ImaSdkSettings.prototype.setPlayerType = noopFn;
                    ImaSdkSettings.prototype.setPlayerVersion = noopFn;
                    ImaSdkSettings.prototype.setDisableCustomPlaybackForIOS10Plus = noopFn;
                    ImaSdkSettings.prototype.setAutoPlayAdBreaks = noopFn;
                    function AdDisplayContainer() {}
                    AdDisplayContainer.prototype.initialize = noopFn;
                    AdDisplayContainer.prototype.destroy = noopFn;
                    function AdsRequest() {}
                    const imaObj = {
                        VERSION: '3.600.0',
                        ImaSdkSettings: ImaSdkSettings,
                        AdDisplayContainer: AdDisplayContainer,
                        AdsLoader: ImaAdsLoader,
                        AdsManager: ImaAdsManager,
                        AdsRequest: AdsRequest,
                        AdsRenderingSettings: function() {},
                        AdsManagerLoadedEvent: { Type: { ADS_MANAGER_LOADED: ImaEventType.ADS_MANAGER_LOADED } },
                        AdEvent: { Type: ImaEventType },
                        AdErrorEvent: { Type: { AD_ERROR: ImaEventType.AD_ERROR } },
                        AdError: { ErrorCode: {} },
                        ViewMode: { NORMAL: 'normal', FULLSCREEN: 'fullscreen' },
                        OmidAccessMode: { FULL: 'full', DOMAIN: 'domain', LIMITED: 'limited' },
                        settings: new ImaSdkSettings()
                    };
                    if (!root.google || typeof root.google !== 'object') root.google = {};
                    try {
                        Object.defineProperty(root.google, 'ima', {
                            configurable: true, enumerable: true,
                            get: function() { return imaObj; }, set: noopFn
                        });
                    } catch (_) { root.google.ima = imaObj; }
                }
            """# + "\n"
            switchCases += #"""
                            case 'google-ima3': {
                                ensureGoogleIma3Installed();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("googletagservices-gpt") {
            helpers += #"""
                let gptInstalled = false;
                function ensureGptInstalled() {
                    if (gptInstalled) return;
                    gptInstalled = true;
                    const chainObj = function() {
                        const o = {};
                        const methods = ['addService','setTargeting','clearTargeting','setCollapseEmptyDiv','defineSizeMapping','addSize','build','set','get','setCategoryExclusion','enableSingleRequest','collapseEmptyDivs','disableInitialLoad','enableLazyLoad','refresh','clear','addEventListener','removeEventListener','setCentering','setForceSafeFrame','setPrivacySettings','getSlots'];
                        for (let i = 0; i < methods.length; i++) {
                            o[methods[i]] = methods[i] === 'getSlots' ? function() { return []; } : function() { return o; };
                        }
                        return o;
                    };
                    const pubadsObj = chainObj();
                    const gptObj = {
                        apiReady: true,
                        pubadsReady: true,
                        cmd: { push: function(fn) { if (typeof fn === 'function') { try { fn(); } catch (_) {} } return 1; } },
                        pubads: function() { return pubadsObj; },
                        companionAds: function() { return chainObj(); },
                        content: function() { return chainObj(); },
                        defineSlot: function() { return chainObj(); },
                        defineOutOfPageSlot: function() { return chainObj(); },
                        sizeMapping: function() { return chainObj(); },
                        enableServices: noopFn,
                        display: noopFn,
                        destroySlots: function() { return true; },
                        setAdIframeTitle: noopFn
                    };
                    const existing = root.googletag && Array.isArray(root.googletag.cmd) ? root.googletag.cmd.slice() : [];
                    try {
                        Object.defineProperty(root, 'googletag', {
                            configurable: true, enumerable: true,
                            get: function() { return gptObj; }, set: noopFn
                        });
                    } catch (_) { root.googletag = gptObj; }
                    for (let i = 0; i < existing.length; i++) {
                        if (typeof existing[i] === 'function') { try { existing[i](); } catch (_) {} }
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'googletagservices-gpt': {
                                ensureGptInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("googletagmanager-gtm") {
            helpers += #"""
                let gtmInstalled = false;
                function ensureGtmInstalled() {
                    if (gtmInstalled) return;
                    gtmInstalled = true;
                    const scheduleAsync = function(fn) {
                        if (typeof Promise === 'function') Promise.resolve().then(fn);
                        else if (typeof root.setTimeout === 'function') root.setTimeout(fn, 0);
                    };
                    const dlHelper = { set: noopFn, get: noopFn, reset: noopFn };
                    if (!root.google_tag_manager || typeof root.google_tag_manager !== 'object') {
                        root.google_tag_manager = { dataLayer: dlHelper };
                    } else if (!root.google_tag_manager.dataLayer) {
                        root.google_tag_manager.dataLayer = dlHelper;
                    }
                    const firedItems = typeof WeakSet === 'function' ? new WeakSet() : null;
                    const invokeItemCallbacks = function(item) {
                        if (!item || typeof item !== 'object') return;
                        const cb = typeof item.eventCallback === 'function'
                            ? item.eventCallback
                            : (typeof item.event_callback === 'function'
                                ? item.event_callback
                                : (item[0] === 'event' && item[2] && typeof item[2].event_callback === 'function' ? item[2].event_callback : null));
                        if (!cb) return;
                        if (firedItems) {
                            if (firedItems.has(item)) return;
                            firedItems.add(item);
                        }
                        scheduleAsync(function() { try { cb(''); } catch (_) {} });
                    };
                    const wrapDataLayerArray = function(arr) {
                        if (!arr || typeof arr !== 'object' || arr.__dysGtmWrapped) return arr;
                        try {
                            Object.defineProperty(arr, '__dysGtmWrapped', { value: true, configurable: true, enumerable: false });
                        } catch (_) {}
                        const origPush = typeof arr.push === 'function' ? arr.push : Array.prototype.push;
                        arr.push = function() {
                            const res = origPush.apply(this, arguments);
                            for (let i = 0; i < arguments.length; i++) {
                                invokeItemCallbacks(arguments[i]);
                            }
                            return res;
                        };
                        if (Array.isArray(arr)) {
                            for (let i = 0; i < arr.length; i++) {
                                invokeItemCallbacks(arr[i]);
                            }
                        }
                        return arr;
                    };
                    let currentDL = wrapDataLayerArray(Array.isArray(root.dataLayer) ? root.dataLayer : []);
                    const dlDesc = Object.getOwnPropertyDescriptor(root, 'dataLayer');
                    if (!dlDesc || dlDesc.configurable !== false) {
                        try {
                            Object.defineProperty(root, 'dataLayer', {
                                configurable: true, enumerable: true,
                                get: function() { return currentDL; },
                                set: function(next) {
                                    currentDL = wrapDataLayerArray(Array.isArray(next) ? next : (next && typeof next === 'object' ? next : []));
                                }
                            });
                            return;
                        } catch (_) {}
                    }
                    root.dataLayer = currentDL;
                }
            """# + "\n"
            switchCases += #"""
                            case 'googletagmanager-gtm': {
                                ensureGtmInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("google-analytics-ga") {
            helpers += #"""
                let gaInstalled = false;
                function ensureGaInstalled() {
                    if (gaInstalled) return;
                    gaInstalled = true;
                    const scheduleAsync = function(fn) {
                        if (typeof Promise === 'function') Promise.resolve().then(fn);
                        else if (typeof root.setTimeout === 'function') root.setTimeout(fn, 0);
                    };
                    const tracker = {
                        get: function(k) { return k === 'clientId' ? '0.0' : ''; },
                        set: noopFn,
                        send: noopFn
                    };
                    const gaName = (typeof root.GoogleAnalyticsObject === 'string' && root.GoogleAnalyticsObject) ? root.GoogleAnalyticsObject : 'ga';
                    if (!root.GoogleAnalyticsObject) {
                        try { root.GoogleAnalyticsObject = gaName; } catch (_) {}
                    }
                    const prevQueue = (root[gaName] && Array.isArray(root[gaName].q)) ? root[gaName].q.slice() : [];
                    const gaFn = function() {
                        const len = arguments.length;
                        if (len === 1 && typeof arguments[0] === 'function') {
                            const readyCb = arguments[0];
                            scheduleAsync(function() { try { readyCb(tracker); } catch (_) {} });
                            return;
                        }
                        for (let i = 0; i < len; i++) {
                            const arg = arguments[i];
                            if (arg && typeof arg === 'object' && typeof arg.hitCallback === 'function') {
                                const hitCb = arg.hitCallback;
                                scheduleAsync(function() { try { hitCb(); } catch (_) {} });
                            }
                        }
                    };
                    gaFn.l = Date.now();
                    gaFn.loaded = true;
                    gaFn.answer = 42;
                    gaFn.create = function() { return tracker; };
                    gaFn.remove = noopFn;
                    gaFn.getAll = function() { return [tracker]; };
                    gaFn.getByName = function() { return tracker; };
                    try {
                        Object.defineProperty(root, gaName, {
                            configurable: true, enumerable: true,
                            get: function() { return gaFn; },
                            set: noopFn
                        });
                    } catch (_) { root[gaName] = gaFn; }
                    if (gaName !== 'ga' && !root.ga) {
                        try { root.ga = gaFn; } catch (_) {}
                    }
                    for (let i = 0; i < prevQueue.length; i++) {
                        try { gaFn.apply(root, prevQueue[i]); } catch (_) {}
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'google-analytics-ga': {
                                ensureGaInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("fingerprint2-stub") {
            helpers += #"""
                let fp2Installed = false;
                function ensureFingerprint2Installed() {
                    if (fp2Installed) return;
                    fp2Installed = true;
                    const scheduleAsync = function(fn) {
                        if (typeof Promise === 'function') Promise.resolve().then(fn);
                        else if (typeof root.setTimeout === 'function') root.setTimeout(fn, 0);
                    };
                    const x64hash128 = function(key, seed) {
                        const s = String(key || '');
                        let h1 = (seed >>> 0) ^ 0x9e3779b9;
                        let h2 = ((seed >>> 0) + 0x85ebca6b) >>> 0;
                        let h3 = 0xc2b2ae35;
                        let h4 = 0x27d4eb2f;
                        for (let i = 0; i < s.length; i++) {
                            const c = s.charCodeAt(i);
                            h1 = Math.imul(h1 ^ c, 0x85ebca6b) >>> 0;
                            h2 = Math.imul(h2 ^ (c + i), 0xc2b2ae35) >>> 0;
                            h3 = (h3 ^ ((h1 << 7) | (h1 >>> 25))) >>> 0;
                            h4 = (h4 + h2 + 0x165667b1) >>> 0;
                        }
                        const hex = function(n) { return ('00000000' + (n >>> 0).toString(16)).slice(-8); };
                        return hex(h1) + hex(h2) + hex(h3) + hex(h4);
                    };
                    const getComponents = function() {
                        return [{ key: 'userAgent', value: String((root.navigator && root.navigator.userAgent) || '') }];
                    };
                    function Fingerprint2Ctor() {
                        if (!(this instanceof Fingerprint2Ctor)) return new Fingerprint2Ctor();
                    }
                    Fingerprint2Ctor.prototype.get = function(optionsOrCb, maybeCb) {
                        const cb = typeof optionsOrCb === 'function' ? optionsOrCb : maybeCb;
                        if (typeof cb === 'function') {
                            scheduleAsync(function() {
                                try {
                                    const comps = getComponents();
                                    cb(x64hash128(comps[0].value, 31), comps);
                                } catch (_) {}
                            });
                        }
                    };
                    Fingerprint2Ctor.VERSION = '2.1.4';
                    Fingerprint2Ctor.x64hash128 = x64hash128;
                    Fingerprint2Ctor.get = function(optionsOrCb, maybeCb) {
                        const cb = typeof optionsOrCb === 'function' ? optionsOrCb : maybeCb;
                        if (typeof cb === 'function') {
                            scheduleAsync(function() {
                                try { cb(getComponents()); } catch (_) {}
                            });
                        }
                    };
                    Fingerprint2Ctor.getV18 = function(optionsOrCb, maybeCb) {
                        const cb = typeof optionsOrCb === 'function' ? optionsOrCb : maybeCb;
                        if (typeof cb === 'function') {
                            scheduleAsync(function() {
                                try {
                                    const comps = getComponents();
                                    cb(x64hash128(comps[0].value, 31), comps);
                                } catch (_) {}
                            });
                        }
                    };
                    Fingerprint2Ctor.getPromise = function() {
                        return typeof Promise === 'function'
                            ? Promise.resolve(getComponents())
                            : { then: function(fn) { if (typeof fn === 'function') fn(getComponents()); return this; } };
                    };
                    try {
                        Object.defineProperty(root, 'Fingerprint2', {
                            configurable: true, enumerable: true,
                            get: function() { return Fingerprint2Ctor; },
                            set: noopFn
                        });
                    } catch (_) { root.Fingerprint2 = Fingerprint2Ctor; }
                }
            """# + "\n"
            switchCases += #"""
                            case 'fingerprint2-stub': {
                                ensureFingerprint2Installed();
                                break;
                            }
            """# + "\n"
        }

        if needsReplaceHelpers {
            helpers += #"""
                function compileReplacePattern(patternStr) {
                    const s = String(patternStr || '');
                    const m = /^\/(.+)\/([gimsuy]*)$/.exec(s);
                    if (m) {
                        try { return { isRegex: true, re: new RegExp(m[1], m[2].replace(/y/g, '')) }; } catch (_) {}
                    }
                    return { isRegex: false, str: s };
                }
                function applyReplaceRule(inputStr, pat, repl) {
                    if (typeof inputStr !== 'string') return inputStr;
                    if (pat.isRegex) return inputStr.replace(pat.re, repl);
                    if (!pat.str) return inputStr;
                    return inputStr.split(pat.str).join(repl);
                }
            """# + "\n"
        }

        if usedPrimitives.contains("replace-node-text") || usedPrimitives.contains("trusted-replace-node-text") {
            helpers += #"""
                const rpntRules = [];
                const rpntPending = [];
                let rpntScheduled = false;
                let rpntInstalled = false;
                function runRpntOnNode(node) {
                    if (!node) return;
                    const name = node.nodeName || '';
                    for (let i = 0; i < rpntRules.length; i++) {
                        const r = rpntRules[i];
                        if (!r.nodeMatch(name)) continue;
                        const txt = node.textContent;
                        if (!txt || !r.textMatch(txt)) continue;
                        if (r.condMatch && !r.condMatch(txt)) continue;
                        const updated = applyReplaceRule(txt, r.searchPat, r.repl);
                        if (updated !== txt) {
                            try { node.textContent = updated; } catch (_) {}
                        }
                    }
                }
                function scanRpntTree(node, deadlineMs) {
                    if (!node) return;
                    const stack = [node];
                    while (stack.length) {
                        if (deadlineMs && typeof performance !== 'undefined' && performance.now && performance.now() > deadlineMs) {
                            for (let k = 0; k < stack.length && rpntPending.length < 256; k++) rpntPending.push(stack[k]);
                            scheduleRpntFlush();
                            return;
                        }
                        const cur = stack.pop();
                        runRpntOnNode(cur);
                        if (cur.childNodes && cur.childNodes.length) {
                            for (let c = cur.childNodes.length - 1; c >= 0; c--) stack.push(cur.childNodes[c]);
                        }
                    }
                }
                function flushRpntQueue() {
                    rpntScheduled = false;
                    if (!rpntPending.length) return;
                    const nowMs = (typeof performance !== 'undefined' && performance.now) ? performance.now() : 0;
                    const deadlineMs = nowMs ? (nowMs + 4.0) : 0;
                    while (rpntPending.length) {
                        scanRpntTree(rpntPending.shift(), deadlineMs);
                        if (deadlineMs && performance.now() > deadlineMs) break;
                    }
                    if (rpntPending.length) scheduleRpntFlush();
                }
                function scheduleRpntFlush() {
                    if (rpntScheduled) return;
                    rpntScheduled = true;
                    if (typeof root.requestAnimationFrame === 'function') root.requestAnimationFrame(flushRpntQueue);
                    else if (typeof root.setTimeout === 'function') root.setTimeout(flushRpntQueue, 16);
                    else flushRpntQueue();
                }
                function ensureRpntInstalled() {
                    if (rpntInstalled) return;
                    rpntInstalled = true;
                    const doc = root.document;
                    if (!doc) return;
                    if (doc.documentElement) scanRpntTree(doc.documentElement, 0);
                    if (doc.readyState === 'loading') {
                        root.addEventListener('DOMContentLoaded', function() {
                            if (doc.documentElement) scanRpntTree(doc.documentElement, 0);
                        }, { once: true });
                    }
                    if (typeof MutationObserver === 'function') {
                        const obs = new MutationObserver(function(muts) {
                            for (let m = 0; m < muts.length; m++) {
                                const added = muts[m].addedNodes;
                                for (let a = 0; a < added.length; a++) {
                                    const n = added[a];
                                    if (n && n.nodeName === 'SCRIPT') {
                                        runRpntOnNode(n);
                                    } else if (rpntPending.length < 256) {
                                        rpntPending.push(n);
                                    } else {
                                        rpntPending.length = 0;
                                        if (doc.documentElement) rpntPending.push(doc.documentElement);
                                        break;
                                    }
                                }
                            }
                            if (rpntPending.length) scheduleRpntFlush();
                        });
                        obs.observe(doc, { childList: true, subtree: true });
                    }
                }
            """# + "\n"
            let rpntCase = #"""
                                const nodePat = String(args[0] || '');
                                const textPat = args.length > 1 ? String(args[1] || '') : '';
                                const searchRaw = args.length > 2 ? String(args[2] || '') : '';
                                const replRaw = args.length > 3 ? String(args[3] || '') : '';
                                const condRaw = (args.length > 5 && args[4] === 'condition') ? String(args[5] || '') : (args.length > 4 ? String(args[4] || '') : '');
                                if (!nodePat || !searchRaw) break;
                                const nm = nodePat.charAt(0) === '/' ? compilePolarizedMatcher(nodePat) : function(n) { return String(n || '').toLowerCase() === nodePat.toLowerCase(); };
                                rpntRules.push({
                                    nodeMatch: nm,
                                    textMatch: compilePolarizedMatcher(textPat),
                                    searchPat: compileReplacePattern(searchRaw),
                                    repl: replRaw,
                                    condMatch: condRaw ? compilePolarizedMatcher(condRaw) : null
                                });
                                ensureRpntInstalled();
                                break;
            """#
            if usedPrimitives.contains("replace-node-text") {
                switchCases += "case 'replace-node-text': {\n\(rpntCase)\n}\n"
            }
            if usedPrimitives.contains("trusted-replace-node-text") {
                switchCases += "case 'trusted-replace-node-text': {\n\(rpntCase)\n}\n"
            }
        }

        if needsShadowDOMHelpers {
            helpers += #"""
                const shadowHideRules = [];
                const shadowCssRules = [];
                const shadowRemoveRules = [];
                const trackedShadowHosts = [];
                const trackedShadowSet = typeof WeakSet === 'function' ? new WeakSet() : null;
                const hasWeakRef = typeof WeakRef === 'function';
                let shadowHookInstalled = false;
                let shadowRemoveScheduled = false;
                function isSafeShadowSelector(sel) {
                    const s = String(sel || '').trim();
                    if (!s || s.length > 1000) return false;
                    if (/\\|\/\*|\*\/|<|\{|\}|\r|\n|@import|@charset|@namespace/i.test(s)) return false;
                    let q = null;
                    for (let i = 0; i < s.length; i++) {
                        const c = s.charAt(i);
                        if (q) { if (c === q) q = null; continue; }
                        if (c === '"' || c === '\'') { q = c; continue; }
                        if (c === ';') return false;
                    }
                    return q === null;
                }
                function isSafeShadowCSS(cssText, maxLen) {
                    const s = String(cssText || '');
                    const limit = maxLen || 1200;
                    const low = s.toLowerCase();
                    if (!s || s.length > limit) return false;
                    if (/\\|\/\*|\*\/|<|@import|@charset|@namespace|expression\(|javascript:|vbscript:|-moz-binding|behavior:|image-set\(|-webkit-image-set\(|src\(|cross-fade\(/i.test(low)) return false;
                    let depth = 0, seenBrace = false, q = null;
                    for (let i = 0; i < s.length; i++) {
                        const c = s.charAt(i);
                        if (q) { if (c === q) q = null; continue; }
                        if (c === '"' || c === '\'') { q = c; continue; }
                        if (c === '{') {
                            if (depth !== 0) return false;
                            depth = 1;
                            seenBrace = true;
                        } else if (c === '}') {
                            if (depth !== 1) return false;
                            depth = 0;
                        } else if (c === '>') {
                            if (depth !== 0) return false;
                        }
                    }
                    if (q !== null || depth !== 0) return false;
                    if (!seenBrace && s.indexOf('>') !== -1) return false;
                    let urlPos = 0;
                    while (true) {
                        const uIdx = low.indexOf('url(', urlPos);
                        if (uIdx === -1) break;
                        const closeIdx = low.indexOf(')', uIdx + 4);
                        if (closeIdx === -1) return false;
                        let inner = s.slice(uIdx + 4, closeIdx).trim();
                        if ((inner.startsWith('"') && inner.endsWith('"') && inner.length >= 2) ||
                            (inner.startsWith("'") && inner.endsWith("'") && inner.length >= 2)) {
                            inner = inner.slice(1, -1).trim();
                        }
                        if (!/^data:image\/(?:png|gif|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$/i.test(inner)) return false;
                        urlPos = closeIdx + 1;
                    }
                    return true;
                }
                function applyShadowStyles(hostEl, sr) {
                    if (!sr) return;
                    const cssParts = [];
                    for (let i = 0; i < shadowHideRules.length; i++) {
                        const r = shadowHideRules[i];
                        if (!r.base || (hostEl && typeof hostEl.matches === 'function' && hostEl.matches(r.base))) {
                            cssParts.push(r.selector + ' { display: none !important; }');
                        }
                    }
                    for (let i = 0; i < shadowCssRules.length; i++) {
                        const r = shadowCssRules[i];
                        if (!r.base || (hostEl && typeof hostEl.matches === 'function' && hostEl.matches(r.base))) {
                            cssParts.push(r.css);
                        }
                    }
                    if (cssParts.length && !sr.__dysShadowStyled) {
                        const joined = cssParts.join('\n');
                        if (isSafeShadowCSS(joined, 8192)) {
                            sr.__dysShadowStyled = true;
                            try {
                                if (sr.adoptedStyleSheets !== undefined && typeof CSSStyleSheet === 'function') {
                                    const sheet = new CSSStyleSheet();
                                    sheet.replaceSync(joined);
                                    sr.adoptedStyleSheets = sr.adoptedStyleSheets.concat([sheet]);
                                } else if (root.document && typeof root.document.createElement === 'function') {
                                    const st = root.document.createElement('style');
                                    st.textContent = joined;
                                    sr.appendChild(st);
                                }
                            } catch (_) {}
                        }
                    }
                }
                function runShadowRemovals() {
                    shadowRemoveScheduled = false;
                    if (!shadowRemoveRules.length) return;
                    let writeIdx = 0;
                    for (let i = 0; i < trackedShadowHosts.length; i++) {
                        const entry = trackedShadowHosts[i];
                        const sr = hasWeakRef ? entry.sr.deref() : entry.sr;
                        const hostEl = hasWeakRef ? (entry.host ? entry.host.deref() : null) : entry.host;
                        if (!sr || (hasWeakRef && entry.host && !hostEl)) {
                            if (entry.obs) { try { entry.obs.disconnect(); } catch (_) {} entry.obs = null; }
                            continue;
                        }
                        if (hostEl) {
                            if (hostEl.isConnected) {
                                entry.wasConnected = true;
                            } else if (entry.wasConnected) {
                                if (entry.obs) { try { entry.obs.disconnect(); } catch (_) {} entry.obs = null; }
                                continue;
                            }
                        }
                        trackedShadowHosts[writeIdx++] = entry;
                        for (let rIdx = 0; rIdx < shadowRemoveRules.length; rIdx++) {
                            const r = shadowRemoveRules[rIdx];
                            if (r.base && hostEl && typeof hostEl.matches === 'function' && !hostEl.matches(r.base)) continue;
                            try {
                                const nodes = sr.querySelectorAll(r.selector);
                                for (let k = 0; k < nodes.length; k++) nodes[k].remove();
                            } catch (_) {}
                        }
                    }
                    trackedShadowHosts.length = writeIdx;
                }
                function scheduleShadowRemovals() {
                    if (shadowRemoveScheduled || !shadowRemoveRules.length) return;
                    shadowRemoveScheduled = true;
                    if (typeof root.requestAnimationFrame === 'function') root.requestAnimationFrame(runShadowRemovals);
                    else if (typeof root.setTimeout === 'function') root.setTimeout(runShadowRemovals, 16);
                    else runShadowRemovals();
                }
                function registerShadowRoot(hostEl, sr) {
                    if (!sr) return;
                    if (!trackedShadowSet || !trackedShadowSet.has(sr)) {
                        if (trackedShadowSet) trackedShadowSet.add(sr);
                        let sObs = null;
                        if (shadowRemoveRules.length && typeof MutationObserver === 'function') {
                            try {
                                sObs = new MutationObserver(scheduleShadowRemovals);
                                sObs.observe(sr, { childList: true, subtree: true });
                            } catch (_) { sObs = null; }
                        }
                        trackedShadowHosts.push({
                            host: hasWeakRef && hostEl ? new WeakRef(hostEl) : hostEl,
                            sr: hasWeakRef ? new WeakRef(sr) : sr,
                            obs: sObs,
                            wasConnected: Boolean(hostEl && hostEl.isConnected)
                        });
                    }
                    applyShadowStyles(hostEl, sr);
                    if (shadowRemoveRules.length) scheduleShadowRemovals();
                }
                function scanExistingShadows() {
                    const doc = root.document;
                    if (!doc || typeof doc.querySelectorAll !== 'function') return;
                    const all = doc.querySelectorAll('*');
                    for (let i = 0; i < all.length && i < 2000; i++) {
                        if (all[i].shadowRoot) registerShadowRoot(all[i], all[i].shadowRoot);
                    }
                }
                function ensureShadowHookInstalled() {
                    if (shadowHookInstalled) return;
                    shadowHookInstalled = true;
                    const elProto = root.Element && root.Element.prototype;
                    if (elProto && typeof elProto.attachShadow === 'function') {
                        const origAttach = elProto.attachShadow;
                        elProto.attachShadow = function() {
                            const sr = origAttach.apply(this, arguments);
                            registerShadowRoot(this, sr);
                            return sr;
                        };
                    }
                    scanExistingShadows();
                    if (root.document && root.document.readyState === 'loading') {
                        root.addEventListener('DOMContentLoaded', scanExistingShadows, { once: true });
                    }
                }
            """# + "\n"
            if usedPrimitives.contains("hide-in-shadow-dom") {
                switchCases += #"""
                            case 'hide-in-shadow-dom': {
                                const sel = String(args[0] || '').trim();
                                if (!sel || !isSafeShadowSelector(sel)) break;
                                shadowHideRules.push({ selector: sel, base: args.length > 1 ? String(args[1] || '').trim() : '' });
                                ensureShadowHookInstalled();
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("inject-css-in-shadow-dom") {
                switchCases += #"""
                            case 'inject-css-in-shadow-dom': {
                                const cssRule = String(args[0] || '').trim();
                                if (!cssRule || !isSafeShadowCSS(cssRule)) break;
                                shadowCssRules.push({ css: cssRule, base: args.length > 1 ? String(args[1] || '').trim() : '' });
                                ensureShadowHookInstalled();
                                break;
                            }
                """# + "\n"
            }
            if usedPrimitives.contains("remove-in-shadow-dom") {
                switchCases += #"""
                            case 'remove-in-shadow-dom': {
                                const sel = String(args[0] || '').trim();
                                if (!sel) break;
                                shadowRemoveRules.push({ selector: sel, base: args.length > 1 ? String(args[1] || '').trim() : '' });
                                ensureShadowHookInstalled();
                                break;
                            }
                """# + "\n"
            }
        }

        if usedPrimitives.contains("trusted-replace-argument") {
            helpers += #"""
                const replaceArgMap = Object.create(null);
                function installReplaceArgument(methodPath, argIndex, newValGetter, condMatcher) {
                    const parts = splitChain(methodPath);
                    if (!parts.length || typeof Proxy !== 'function') return;
                    const key = parts.join('.');
                    if (!replaceArgMap[key]) {
                        replaceArgMap[key] = [];
                        observeChain(root, parts, function(leafOwner, prop) {
                            const orig = leafOwner[prop];
                            if (typeof orig !== 'function') return;
                            const rules = replaceArgMap[key];
                            const fnToStr = Function.prototype.toString;
                            const rewriteArgs = function(argList) {
                                const out = Array.prototype.slice.call(argList);
                                for (let i = 0; i < rules.length; i++) {
                                    const r = rules[i];
                                    if (r.idx < 0 || r.idx >= out.length) continue;
                                    if (r.cond) {
                                        const curArg = out[r.idx];
                                        const argStr = typeof curArg === 'function' ? fnToStr.call(curArg) : String(curArg || '');
                                        const allStr = out.map(function(x) { return typeof x === 'function' ? fnToStr.call(x) : String(x || ''); }).join(' ');
                                        if (!r.cond(argStr) && !r.cond(allStr)) continue;
                                    }
                                    out[r.idx] = r.get();
                                }
                                return out;
                            };
                            const wrapped = new Proxy(orig, {
                                apply: function(Target, thisArg, argList) {
                                    return Reflect.apply(Target, thisArg, rewriteArgs(argList));
                                },
                                construct: function(Target, argList, newTarget) {
                                    return Reflect.construct(Target, rewriteArgs(argList), newTarget);
                                }
                            });
                            try { leafOwner[prop] = wrapped; } catch (_) {}
                        });
                    }
                    replaceArgMap[key].push({ idx: argIndex, get: newValGetter, cond: condMatcher });
                }
            """# + "\n"
            switchCases += #"""
                            case 'trusted-replace-argument': {
                                const path = String(args[0] || '').trim();
                                const idx = parseInt(String(args[1] || '0'), 10);
                                const resolved = resolveTrustedConstant(args.length > 2 ? args[2] : '', undefined, undefined);
                                const condRaw = (args.length > 4 && args[3] === 'condition') ? String(args[4] || '') : (args.length > 3 ? String(args[3] || '') : '');
                                if (!path || isNaN(idx) || idx < 0 || !resolved.ok) break;
                                installReplaceArgument(path, idx, resolved.get, condRaw ? compilePolarizedMatcher(condRaw) : null);
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("trusted-suppress-native-method") {
            helpers += #"""
                const suppressMethodMap = Object.create(null);
                function compileNativeArgSig(sigStr) {
                    if (!sigStr || sigStr === '*') return function() { return true; };
                    const trimmed = String(sigStr).trim();
                    if (!trimmed || trimmed === '*') return function() { return true; };
                    if (trimmed.charAt(0) === '{') {
                        try {
                            const objPat = JSON.parse(trimmed);
                            const keys = Object.keys(objPat);
                            const vals = keys.map(function(k) { return String(objPat[k]); });
                            return function(argList) {
                                const arg0 = argList[0];
                                if (!arg0 || typeof arg0 !== 'object') return false;
                                for (let i = 0; i < keys.length; i++) {
                                    if (String(arg0[keys[i]] || '') !== vals[i]) return false;
                                }
                                return true;
                            };
                        } catch (_) {}
                    }
                    const m = compilePolarizedMatcher(trimmed);
                    return function(argList) {
                        const joined = Array.prototype.map.call(argList, function(a) {
                            if (a === undefined || a === null) return String(a);
                            if (typeof a === 'object') { try { return JSON.stringify(a); } catch (_) { return String(a); } }
                            return String(a);
                        }).join(' ');
                        return m(joined);
                    };
                }
                function installSuppressNativeMethod(methodPath, sigStr, mode, stackMatcher) {
                    const parts = splitChain(methodPath);
                    if (!parts.length || typeof Proxy !== 'function') return;
                    const key = parts.join('.');
                    if (!suppressMethodMap[key]) {
                        suppressMethodMap[key] = [];
                        observeChain(root, parts, function(leafOwner, prop) {
                            const orig = leafOwner[prop];
                            if (typeof orig !== 'function') return;
                            const rules = suppressMethodMap[key];
                            const wrapped = new Proxy(orig, {
                                apply: function(Target, thisArg, argList) {
                                    for (let i = 0; i < rules.length; i++) {
                                        const r = rules[i];
                                        if (!r.sigMatch(argList)) continue;
                                        if (r.stack) {
                                            let st = '';
                                            try { st = String((new Error()).stack || ''); } catch (_) {}
                                            if (!r.stack(st)) continue;
                                        }
                                        if (r.mode === 'abort') throw makeAbortError();
                                        return undefined;
                                    }
                                    return Reflect.apply(Target, thisArg, argList);
                                }
                            });
                            try { leafOwner[prop] = wrapped; } catch (_) {}
                        });
                    }
                    suppressMethodMap[key].push({ sigMatch: compileNativeArgSig(sigStr), mode: mode, stack: stackMatcher });
                }
            """# + "\n"
            switchCases += #"""
                            case 'trusted-suppress-native-method': {
                                const path = String(args[0] || '').trim();
                                const sig = args.length > 1 ? String(args[1] || '') : '';
                                const mode = args.length > 2 ? String(args[2] || 'prevent').trim().toLowerCase() : 'prevent';
                                const stackPat = args.length > 3 ? String(args[3] || '') : '';
                                if (!path) break;
                                installSuppressNativeMethod(path, sig, mode, stackPat ? compilePolarizedMatcher(stackPat) : null);
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("trusted-prevent-dom-bypass") {
            helpers += #"""
                const domBypassInstalled = Object.create(null);
                function installPreventDomBypass(methodPath, propsToMirror) {
                    const parts = splitChain(methodPath);
                    if (!parts.length || !propsToMirror.length) return;
                    const key = parts.join('.');
                    if (!domBypassInstalled[key]) {
                        domBypassInstalled[key] = propsToMirror.slice();
                        observeChain(root, parts, function(leafOwner, prop) {
                            const orig = leafOwner[prop];
                            if (typeof orig !== 'function') return;
                            const propList = domBypassInstalled[key];
                            leafOwner[prop] = function() {
                                const res = orig.apply(this, arguments);
                                try {
                                    const candidate = arguments[0];
                                    const cw = candidate && candidate.tagName === 'IFRAME' && candidate.contentWindow;
                                    if (cw) {
                                        for (let i = 0; i < propList.length; i++) {
                                            const pName = propList[i];
                                            if (pName && typeof root[pName] !== 'undefined') {
                                                try { cw[pName] = root[pName]; } catch (_) {}
                                            }
                                        }
                                    }
                                } catch (_) {}
                                return res;
                            };
                        });
                    } else {
                        for (let i = 0; i < propsToMirror.length; i++) {
                            if (domBypassInstalled[key].indexOf(propsToMirror[i]) === -1) domBypassInstalled[key].push(propsToMirror[i]);
                        }
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'trusted-prevent-dom-bypass': {
                                const path = String(args[0] || '').trim();
                                const props = args.slice(1).map(function(x) { return String(x || '').trim(); }).filter(Boolean);
                                if (!path || !props.length) break;
                                installPreventDomBypass(path, props);
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("trusted-replace-fetch-response") {
            helpers += #"""
                const replaceFetchRules = [];
                let replaceFetchInstalled = false;
                function ensureReplaceFetchInstalled() {
                    if (replaceFetchInstalled || typeof root.fetch !== 'function') return;
                    replaceFetchInstalled = true;
                    const origFetch = root.fetch;
                    root.fetch = function(input, init) {
                        const url = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : String(input || ''));
                        const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                        const reqInfo = { url: url, method: method, body: '', credentials: '', mode: '' };
                        return origFetch.apply(this, arguments).then(function(res) {
                            try {
                                let anyHit = false;
                                for (let i = 0; i < replaceFetchRules.length; i++) {
                                    const r = replaceFetchRules[i];
                                    if (!r.urlMatch || r.urlMatch(reqInfo)) { anyHit = true; break; }
                                }
                                if (!anyHit || !res || typeof res.clone !== 'function') return res;
                                return res.clone().text().then(function(txt) {
                                    let out = txt;
                                    let mutated = false;
                                    for (let i = 0; i < replaceFetchRules.length; i++) {
                                        const r = replaceFetchRules[i];
                                        if (r.urlMatch && !r.urlMatch(reqInfo)) continue;
                                        const next = applyReplaceRule(out, r.pat, r.repl);
                                        if (next !== out) { out = next; mutated = true; }
                                    }
                                    if (!mutated) return res;
                                    return new Response(out, { status: res.status, statusText: res.statusText, headers: res.headers });
                                }).catch(function() { return res; });
                            } catch (_) { return res; }
                        });
                    };
                }
            """# + "\n"
            switchCases += #"""
                            case 'trusted-replace-fetch-response': {
                                const patRaw = String(args[0] || '');
                                const repl = args.length > 1 ? String(args[1] || '') : '';
                                const urlSpec = args.length > 2 ? (args[2] === 'propsToMatch' ? String(args[3] || '') : String(args[2] || '')) : '';
                                if (!patRaw) break;
                                replaceFetchRules.push({ pat: compileReplacePattern(patRaw), repl: repl, urlMatch: urlSpec ? compileRequestMatcher(urlSpec) : null });
                                ensureReplaceFetchInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("trusted-replace-xhr-response") {
            helpers += #"""
                const replaceXhrRules = [];
                let replaceXhrInstalled = false;
                function ensureReplaceXhrInstalled() {
                    if (replaceXhrInstalled || !root.XMLHttpRequest || !root.XMLHttpRequest.prototype) return;
                    replaceXhrInstalled = true;
                    const proto = root.XMLHttpRequest.prototype;
                    const origOpen = proto.open;
                    const rtDesc = Object.getOwnPropertyDescriptor(proto, 'responseText');
                    const rDesc = Object.getOwnPropertyDescriptor(proto, 'response');
                    proto.open = function(method, url) {
                        this.__dysReplaceXhrReq = { url: String(url || ''), method: String(method || 'GET').toUpperCase(), body: '', credentials: '', mode: '' };
                        return origOpen.apply(this, arguments);
                    };
                    function rewriteXhrText(raw, reqInfo) {
                        if (typeof raw !== 'string') return raw;
                        let out = raw;
                        for (let i = 0; i < replaceXhrRules.length; i++) {
                            const r = replaceXhrRules[i];
                            if (r.urlMatch && !r.urlMatch(reqInfo)) continue;
                            out = applyReplaceRule(out, r.pat, r.repl);
                        }
                        return out;
                    }
                    if (rtDesc && typeof rtDesc.get === 'function' && rtDesc.configurable !== false) {
                        Object.defineProperty(proto, 'responseText', {
                            configurable: true, enumerable: rtDesc.enumerable,
                            get: function() {
                                const raw = rtDesc.get.call(this);
                                return this.__dysReplaceXhrReq ? rewriteXhrText(raw, this.__dysReplaceXhrReq) : raw;
                            }
                        });
                    }
                    if (rDesc && typeof rDesc.get === 'function' && rDesc.configurable !== false) {
                        Object.defineProperty(proto, 'response', {
                            configurable: true, enumerable: rDesc.enumerable,
                            get: function() {
                                const raw = rDesc.get.call(this);
                                if (!this.__dysReplaceXhrReq || typeof raw !== 'string') return raw;
                                return rewriteXhrText(raw, this.__dysReplaceXhrReq);
                            }
                        });
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'trusted-replace-xhr-response': {
                                const patRaw = String(args[0] || '');
                                const repl = args.length > 1 ? String(args[1] || '') : '';
                                const urlSpec = args.length > 2 ? (args[2] === 'propsToMatch' ? String(args[3] || '') : String(args[2] || '')) : '';
                                if (!patRaw) break;
                                replaceXhrRules.push({ pat: compileReplacePattern(patRaw), repl: repl, urlMatch: urlSpec ? compileRequestMatcher(urlSpec) : null });
                                ensureReplaceXhrInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("xml-prune") {
            helpers += #"""
                const xmlPruneRules = [];
                let xmlPruneInstalled = false;
                function pruneXmlDocument(xmlDoc, rule) {
                    if (!xmlDoc) return false;
                    let mutated = false;
                    try {
                        if (rule.checkSel && !xmlDoc.querySelector(rule.checkSel)) return false;
                        const sel = rule.sel;
                        if (sel.indexOf('xpath(') === 0 && sel.charAt(sel.length - 1) === ')' && typeof xmlDoc.evaluate === 'function') {
                            const expr = sel.slice(6, -1);
                            const snap = xmlDoc.evaluate(expr, xmlDoc, null, 7, null);
                            for (let i = 0; i < snap.snapshotLength; i++) {
                                const node = snap.snapshotItem(i);
                                if (!node) continue;
                                if (node.nodeType === 2 && node.ownerElement) {
                                    node.ownerElement.removeAttribute(node.name);
                                    mutated = true;
                                } else if (node.parentNode) {
                                    node.parentNode.removeChild(node);
                                    mutated = true;
                                }
                            }
                        } else if (typeof xmlDoc.querySelectorAll === 'function') {
                            const nodes = xmlDoc.querySelectorAll(sel);
                            for (let i = 0; i < nodes.length; i++) {
                                if (nodes[i].parentNode) { nodes[i].parentNode.removeChild(nodes[i]); mutated = true; }
                            }
                        }
                    } catch (_) {}
                    return mutated;
                }
                function applyXmlPruneText(rawTxt, reqInfo) {
                    if (typeof rawTxt !== 'string' || rawTxt.indexOf('<') === -1 || typeof DOMParser !== 'function') return rawTxt;
                    let anyRule = false;
                    for (let i = 0; i < xmlPruneRules.length; i++) {
                        if (!xmlPruneRules[i].urlMatch || xmlPruneRules[i].urlMatch(reqInfo)) { anyRule = true; break; }
                    }
                    if (!anyRule) return rawTxt;
                    try {
                        const doc = (new DOMParser()).parseFromString(rawTxt, 'text/xml');
                        if (!doc || doc.querySelector('parsererror')) return rawTxt;
                        let mutated = false;
                        for (let i = 0; i < xmlPruneRules.length; i++) {
                            const r = xmlPruneRules[i];
                            if (r.urlMatch && !r.urlMatch(reqInfo)) continue;
                            if (pruneXmlDocument(doc, r)) mutated = true;
                        }
                        if (mutated && typeof XMLSerializer === 'function') {
                            return (new XMLSerializer()).serializeToString(doc);
                        }
                    } catch (_) {}
                    return rawTxt;
                }
                function ensureXmlPruneInstalled() {
                    if (xmlPruneInstalled) return;
                    xmlPruneInstalled = true;
                    if (typeof root.fetch === 'function') {
                        const origFetch = root.fetch;
                        root.fetch = function(input, init) {
                            const url = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : String(input || ''));
                            const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                            const reqInfo = { url: url, method: method, body: '', credentials: '', mode: '' };
                            return origFetch.apply(this, arguments).then(function(res) {
                                try {
                                    let hit = false;
                                    for (let i = 0; i < xmlPruneRules.length; i++) {
                                        if (!xmlPruneRules[i].urlMatch || xmlPruneRules[i].urlMatch(reqInfo)) { hit = true; break; }
                                    }
                                    if (!hit || !res || typeof res.clone !== 'function') return res;
                                    return res.clone().text().then(function(txt) {
                                        const next = applyXmlPruneText(txt, reqInfo);
                                        if (next === txt) return res;
                                        return new Response(next, { status: res.status, statusText: res.statusText, headers: res.headers });
                                    }).catch(function() { return res; });
                                } catch (_) { return res; }
                            });
                        };
                    }
                    if (root.XMLHttpRequest && root.XMLHttpRequest.prototype) {
                        const proto = root.XMLHttpRequest.prototype;
                        const origOpen = proto.open;
                        const rtDesc = Object.getOwnPropertyDescriptor(proto, 'responseText');
                        const rDesc = Object.getOwnPropertyDescriptor(proto, 'response');
                        proto.open = function(method, url) {
                            this.__dysXmlPruneReq = { url: String(url || ''), method: String(method || 'GET').toUpperCase(), body: '', credentials: '', mode: '' };
                            return origOpen.apply(this, arguments);
                        };
                        if (rtDesc && typeof rtDesc.get === 'function' && rtDesc.configurable !== false) {
                            Object.defineProperty(proto, 'responseText', {
                                configurable: true, enumerable: rtDesc.enumerable,
                                get: function() {
                                    const raw = rtDesc.get.call(this);
                                    return this.__dysXmlPruneReq ? applyXmlPruneText(raw, this.__dysXmlPruneReq) : raw;
                                }
                            });
                        }
                        if (rDesc && typeof rDesc.get === 'function' && rDesc.configurable !== false) {
                            Object.defineProperty(proto, 'response', {
                                configurable: true, enumerable: rDesc.enumerable,
                                get: function() {
                                    const raw = rDesc.get.call(this);
                                    if (!this.__dysXmlPruneReq) return raw;
                                    if (typeof raw === 'string') return applyXmlPruneText(raw, this.__dysXmlPruneReq);
                                    if (raw && typeof raw === 'object' && raw.nodeType === 9) {
                                        for (let i = 0; i < xmlPruneRules.length; i++) {
                                            const r = xmlPruneRules[i];
                                            if (!r.urlMatch || r.urlMatch(this.__dysXmlPruneReq)) pruneXmlDocument(raw, r);
                                        }
                                    }
                                    return raw;
                                }
                            });
                        }
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'xml-prune': {
                                const sel = String(args[0] || '').trim();
                                const checkSel = args.length > 1 ? String(args[1] || '').trim() : '';
                                const urlSpec = args.length > 2 ? String(args[2] || '').trim() : '';
                                if (!sel) break;
                                xmlPruneRules.push({ sel: sel, checkSel: checkSel, urlMatch: urlSpec ? compileRequestMatcher(urlSpec) : null });
                                ensureXmlPruneInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("m3u-prune") {
            helpers += #"""
                const m3uPruneRules = [];
                let m3uPruneInstalled = false;
                function pruneM3uText(rawTxt, reqInfo) {
                    if (typeof rawTxt !== 'string' || rawTxt.indexOf('#EXTM3U') === -1) return rawTxt;
                    let rules = [];
                    for (let i = 0; i < m3uPruneRules.length; i++) {
                        if (!m3uPruneRules[i].urlMatch || m3uPruneRules[i].urlMatch(reqInfo)) rules.push(m3uPruneRules[i].linePat);
                    }
                    if (!rules.length) return rawTxt;
                    const lines = rawTxt.split(/\r?\n/);
                    const drop = new Uint8Array(lines.length);
                    let mutated = false;
                    for (let i = 0; i < lines.length; i++) {
                        const ln = lines[i];
                        let hit = false;
                        for (let r = 0; r < rules.length; r++) {
                            const p = rules[r];
                            if (p.isRegex ? p.re.test(ln) : (ln.indexOf(p.str) !== -1)) { hit = true; break; }
                        }
                        if (hit) {
                            drop[i] = 1;
                            mutated = true;
                            if (ln.indexOf('#EXT') === 0) {
                                if (i + 1 < lines.length && lines[i + 1] && lines[i + 1].charAt(0) !== '#') drop[i + 1] = 1;
                            } else if (i > 0 && lines[i - 1].indexOf('#EXTINF') === 0) {
                                drop[i - 1] = 1;
                            }
                        }
                    }
                    if (!mutated) return rawTxt;
                    const out = [];
                    for (let i = 0; i < lines.length; i++) {
                        if (!drop[i]) out.push(lines[i]);
                    }
                    return out.join('\n');
                }
                function ensureM3uPruneInstalled() {
                    if (m3uPruneInstalled) return;
                    m3uPruneInstalled = true;
                    if (typeof root.fetch === 'function') {
                        const origFetch = root.fetch;
                        root.fetch = function(input, init) {
                            const url = typeof input === 'string' ? input : (input && typeof input.url === 'string' ? input.url : String(input || ''));
                            const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                            const reqInfo = { url: url, method: method, body: '', credentials: '', mode: '' };
                            return origFetch.apply(this, arguments).then(function(res) {
                                try {
                                    let hit = false;
                                    for (let i = 0; i < m3uPruneRules.length; i++) {
                                        if (!m3uPruneRules[i].urlMatch || m3uPruneRules[i].urlMatch(reqInfo)) { hit = true; break; }
                                    }
                                    if (!hit || !res || typeof res.clone !== 'function') return res;
                                    return res.clone().text().then(function(txt) {
                                        const next = pruneM3uText(txt, reqInfo);
                                        if (next === txt) return res;
                                        return new Response(next, { status: res.status, statusText: res.statusText, headers: res.headers });
                                    }).catch(function() { return res; });
                                } catch (_) { return res; }
                            });
                        };
                    }
                    if (root.XMLHttpRequest && root.XMLHttpRequest.prototype) {
                        const proto = root.XMLHttpRequest.prototype;
                        const origOpen = proto.open;
                        const rtDesc = Object.getOwnPropertyDescriptor(proto, 'responseText');
                        const rDesc = Object.getOwnPropertyDescriptor(proto, 'response');
                        proto.open = function(method, url) {
                            this.__dysM3uPruneReq = { url: String(url || ''), method: String(method || 'GET').toUpperCase(), body: '', credentials: '', mode: '' };
                            return origOpen.apply(this, arguments);
                        };
                        if (rtDesc && typeof rtDesc.get === 'function' && rtDesc.configurable !== false) {
                            Object.defineProperty(proto, 'responseText', {
                                configurable: true, enumerable: rtDesc.enumerable,
                                get: function() {
                                    const raw = rtDesc.get.call(this);
                                    return this.__dysM3uPruneReq ? pruneM3uText(raw, this.__dysM3uPruneReq) : raw;
                                }
                            });
                        }
                        if (rDesc && typeof rDesc.get === 'function' && rDesc.configurable !== false) {
                            Object.defineProperty(proto, 'response', {
                                configurable: true, enumerable: rDesc.enumerable,
                                get: function() {
                                    const raw = rDesc.get.call(this);
                                    if (!this.__dysM3uPruneReq || typeof raw !== 'string') return raw;
                                    return pruneM3uText(raw, this.__dysM3uPruneReq);
                                }
                            });
                        }
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'm3u-prune': {
                                const patRaw = String(args[0] || '');
                                const urlSpec = args.length > 1 ? String(args[1] || '') : '';
                                if (!patRaw) break;
                                m3uPruneRules.push({ linePat: compileReplacePattern(patRaw), urlMatch: urlSpec ? compileRequestMatcher(urlSpec) : null });
                                ensureM3uPruneInstalled();
                                break;
                            }
            """# + "\n"
        }

        if usedPrimitives.contains("trusted-click-element") {
            helpers += #"""
                const clickElementTasks = [];
                let clickElementObserverStarted = false;
                let clickObserver = null;
                function splitClickSelectors(rawSel) {
                    const out = [];
                    let cur = '', p = 0, b = 0, q = null;
                    for (let i = 0; i < rawSel.length; i++) {
                        const c = rawSel.charAt(i);
                        if (q) { if (c === '\\' && i + 1 < rawSel.length) { cur += c + rawSel.charAt(++i); continue; } if (c === q) q = null; cur += c; continue; }
                        if (c === '\'' || c === '"') { q = c; cur += c; continue; }
                        if (c === '(') p++; else if (c === ')') p = Math.max(0, p - 1);
                        else if (c === '[') b++; else if (c === ']') b = Math.max(0, b - 1);
                        if (c === ',' && p === 0 && b === 0) { const s = cur.trim(); if (s) out.push(s); cur = ''; continue; }
                        cur += c;
                    }
                    const tail = cur.trim();
                    if (tail) out.push(tail);
                    return out;
                }
                function splitClickExtraTokens(spec) {
                    const out = [];
                    let cur = '', inRegex = false, q = null;
                    for (let i = 0; i < spec.length; i++) {
                        const c = spec.charAt(i);
                        if (q) {
                            if (c === '\\' && i + 1 < spec.length) { cur += c + spec.charAt(++i); continue; }
                            if (c === q) q = null;
                            cur += c;
                            continue;
                        }
                        if (inRegex) {
                            if (c === '\\' && i + 1 < spec.length) { cur += c + spec.charAt(++i); continue; }
                            if (c === '/') inRegex = false;
                            cur += c;
                            continue;
                        }
                        if (c === '\'' || c === '"') { q = c; cur += c; continue; }
                        if (c === '/') {
                            const colonIdx = cur.indexOf(':');
                            if (colonIdx !== -1 && cur.slice(colonIdx + 1).trim() === '') {
                                inRegex = true; cur += c; continue;
                            }
                        }
                        if (c === ',') {
                            const s = cur.trim();
                            if (s) out.push(s);
                            cur = '';
                            continue;
                        }
                        cur += c;
                    }
                    const tail = cur.trim();
                    if (tail) out.push(tail);
                    return out;
                }
                function compileClickTokenMatcher(spec) {
                    if (spec.charAt(0) === '/') {
                        const m = /^\/(.+)\/([gimsuy]*)$/.exec(spec);
                        if (m) {
                            try {
                                const re = new RegExp(m[1], m[2].replace(/[gy]/g, ''));
                                return function(v) { return re.test(String(v || '')); };
                            } catch (_) {
                                return function() { return false; };
                            }
                        }
                    }
                    return function(v) { return String(v || '').indexOf(spec) !== -1; };
                }
                function compileClickExtra(extraSpec) {
                    const trimmed = String(extraSpec || '').trim();
                    if (!trimmed) return { alwaysFail: false, checks: [], textMatch: null };
                    const parts = splitClickExtraTokens(trimmed);
                    const checks = [];
                    let textMatch = null;
                    let alwaysFail = false;
                    for (let i = 0; i < parts.length; i++) {
                        const tok = parts[i];
                        if (!tok) continue;
                        if (tok.indexOf('!cookie:') === 0) {
                            const spec = tok.slice(8).trim();
                            if (!spec) { alwaysFail = true; break; }
                            checks.push({ kind: 'cookie', neg: true, match: compileClickTokenMatcher(spec) });
                        } else if (tok.indexOf('cookie:') === 0) {
                            const spec = tok.slice(7).trim();
                            if (!spec) { alwaysFail = true; break; }
                            checks.push({ kind: 'cookie', neg: false, match: compileClickTokenMatcher(spec) });
                        } else if (tok.indexOf('!localStorage:') === 0) {
                            const k = tok.slice(14);
                            if (!k) { alwaysFail = true; break; }
                            checks.push({ kind: 'ls', neg: true, key: k });
                        } else if (tok.indexOf('localStorage:') === 0) {
                            const k = tok.slice(13);
                            if (!k) { alwaysFail = true; break; }
                            checks.push({ kind: 'ls', neg: false, key: k });
                        } else if (tok.indexOf('containsText:') === 0) {
                            const spec = tok.slice(13);
                            if (!spec) { alwaysFail = true; break; }
                            textMatch = compileClickTokenMatcher(spec);
                        } else {
                            alwaysFail = true;
                            break;
                        }
                    }
                    return { alwaysFail: alwaysFail, checks: checks, textMatch: textMatch };
                }
                function evalClickExtra(parsedExtra) {
                    if (!parsedExtra) return true;
                    if (parsedExtra.alwaysFail) return false;
                    const checks = parsedExtra.checks;
                    for (let i = 0; i < checks.length; i++) {
                        const c = checks[i];
                        if (c.kind === 'cookie') {
                            const cookies = String((root.document && root.document.cookie) || '');
                            const hit = c.match(cookies);
                            if (c.neg ? hit : !hit) return false;
                        } else if (c.kind === 'ls') {
                            try {
                                const has = Boolean(root.localStorage && root.localStorage.getItem(c.key) !== null);
                                if (c.neg ? has : !has) return false;
                            } catch (_) {
                                if (!c.neg) return false;
                            }
                        }
                    }
                    return true;
                }
                function isClickableElement(el) {
                    if (!el || el.nodeType !== 1) return false;
                    if (el.disabled || (typeof el.hasAttribute === 'function' && el.hasAttribute('disabled'))) return false;
                    if (typeof el.getAttribute === 'function' && el.getAttribute('aria-disabled') === 'true') return false;
                    if (el.hidden || (typeof el.hasAttribute === 'function' && el.hasAttribute('hidden'))) return false;
                    if (el.isConnected === false) return false;
                    if (typeof root.getComputedStyle === 'function') {
                        try {
                            const cs = root.getComputedStyle(el);
                            if (cs && (cs.display === 'none' || cs.visibility === 'hidden' || cs.pointerEvents === 'none')) return false;
                        } catch (_) {}
                    }
                    if (typeof el.getClientRects === 'function') {
                        try { if (el.getClientRects().length === 0) return false; } catch (_) {}
                    }
                    return true;
                }
                function runClickTasks() {
                    const doc = root.document;
                    if (!doc) return;
                    const nowMs = Date.now();
                    let anyPending = false;
                    for (let i = 0; i < clickElementTasks.length; i++) {
                        const t = clickElementTasks[i];
                        if (t.done || nowMs > t.deadline || t.attempts >= 20) continue;
                        anyPending = true;
                        if (nowMs < t.nextAt) continue;
                        if (!evalClickExtra(t.parsedExtra)) { t.done = true; continue; }
                        const sel = t.steps[t.stepIdx];
                        if (!sel) { t.done = true; continue; }
                        try {
                            const matches = doc.querySelectorAll(sel);
                            for (let k = 0; k < matches.length; k++) {
                                const el = matches[k];
                                if (!isClickableElement(el)) continue;
                                if (t.parsedExtra.textMatch && !t.parsedExtra.textMatch(el.textContent || '')) continue;
                                t.attempts++;
                                try { el.click(); } catch (_) {}
                                t.stepIdx++;
                                if (t.stepIdx >= t.steps.length) t.done = true;
                                break;
                            }
                        } catch (_) {}
                    }
                    if (!anyPending && clickObserver) {
                        try { clickObserver.disconnect(); } catch (_) {}
                        clickObserver = null;
                    }
                }
                function ensureClickElementInstalled() {
                    if (clickElementObserverStarted || !clickElementTasks.length) return;
                    clickElementObserverStarted = true;
                    const doc = root.document;
                    if (!doc) return;
                    if (typeof root.setTimeout === 'function') root.setTimeout(runClickTasks, 50);
                    if (doc.readyState === 'loading') root.addEventListener('DOMContentLoaded', runClickTasks, { once: true });
                    else runClickTasks();
                    if (typeof MutationObserver === 'function') {
                        let scheduled = false;
                        clickObserver = new MutationObserver(function() {
                            if (scheduled) return;
                            scheduled = true;
                            const fire = function() { scheduled = false; runClickTasks(); };
                            if (typeof root.setTimeout === 'function') root.setTimeout(fire, 60);
                        });
                        clickObserver.observe(doc, { childList: true, subtree: true });
                        if (typeof root.setTimeout === 'function') {
                            root.setTimeout(function() {
                                if (clickObserver) { try { clickObserver.disconnect(); } catch (_) {} clickObserver = null; }
                            }, 10500);
                        }
                    }
                }
            """# + "\n"
            switchCases += #"""
                            case 'trusted-click-element': {
                                const steps = splitClickSelectors(String(args[0] || ''));
                                if (!steps.length) break;
                                const delay = args.length > 2 ? (parseInt(String(args[2] || '0'), 10) || 0) : 0;
                                const nowMs = Date.now();
                                clickElementTasks.push({
                                    steps: steps,
                                    parsedExtra: compileClickExtra(args.length > 1 ? String(args[1] || '') : ''),
                                    nextAt: nowMs + Math.max(0, Math.min(5000, delay)),
                                    deadline: nowMs + 10000,
                                    stepIdx: 0,
                                    attempts: 0,
                                    done: false
                                });
                                ensureClickElementInstalled();
                                if (delay > 0 && typeof root.setTimeout === 'function') {
                                    root.setTimeout(runClickTasks, Math.min(5050, delay + 16));
                                }
                                break;
                            }
            """# + "\n"
        }

        let wildcardHelperJS = needsWildcardMatcher ? #"""
                const COMPOUND_PSL = new Set([
                    'co.uk','org.uk','ac.uk','gov.uk','me.uk','net.uk',
                    'com.cn','net.cn','org.cn','gov.cn','edu.cn',
                    'co.jp','ne.jp','or.jp','ac.jp','go.jp',
                    'com.au','net.au','org.au','edu.au',
                    'com.tw','org.tw','edu.tw','com.hk','org.hk','edu.hk',
                    'co.kr','or.kr','ac.kr','com.sg','com.br','net.br','org.br','gov.br',
                    'com.mx','co.in','net.in','org.in','co.nz','net.nz','org.nz',
                    'co.za','com.tr','com.ua','co.il','org.il','net.il',
                    'com.ar','com.co','com.pe','com.vn','co.id','com.my','com.ph','com.pk'
                ]);
                function matchesWildcardTLD(host, pat) {
                    if (!pat) return false;
                    if (pat.slice(-2) !== '.*') return host === pat || host.endsWith('.' + pat);
                    const prefix = pat.slice(0, -2);
                    if (!prefix) return false;
                    const hLabels = host.split('.');
                    const pLabels = prefix.split('.');
                    if (hLabels.length <= pLabels.length) return false;
                    const maxStart = hLabels.length - pLabels.length - 1;
                    for (let s = 0; s <= maxStart; s++) {
                        let ok = true;
                        for (let k = 0; k < pLabels.length; k++) {
                            if (hLabels[s + k] !== pLabels[k]) { ok = false; break; }
                        }
                        if (!ok) continue;
                        const sufStart = s + pLabels.length;
                        const sufCount = hLabels.length - sufStart;
                        if (sufCount === 1) return true;
                        if (sufCount === 2 && COMPOUND_PSL.has(hLabels[sufStart] + '.' + hLabels[sufStart + 1])) return true;
                    }
                    return false;
                }
        """# : ""

        let wildcardPrecheckJS = needsWildcardMatcher ? #"""
                if (!anySuffixHit && RAW_PACK.indexOf('"w":{') !== -1) {
                    const hLabels = rawHost.split('.');
                    for (let dropN = 1; dropN <= 2 && !anySuffixHit; dropN++) {
                        if (hLabels.length <= dropN) continue;
                        const endIdx = hLabels.length - dropN;
                        for (let startIdx = 0; startIdx < endIdx; startIdx++) {
                            const cand = hLabels.slice(startIdx, endIdx).join('.');
                            if (RAW_PACK.indexOf('"' + cand + '":[') !== -1) {
                                anySuffixHit = true;
                                break;
                            }
                        }
                    }
                }
        """# : ""

        let wildcardLookupJS = needsWildcardMatcher ? #"""
                const WILDCARD_RULES = PACK.w;
                if (WILDCARD_RULES) {
                    const hLabels = rawHost.split('.');
                    for (let dropN = 1; dropN <= 2; dropN++) {
                        if (hLabels.length <= dropN) continue;
                        const endIdx = hLabels.length - dropN;
                        for (let startIdx = 0; startIdx < endIdx; startIdx++) {
                            const cand = hLabels.slice(startIdx, endIdx).join('.');
                            if (!hasOwn.call(WILDCARD_RULES, cand)) continue;
                            if (!matchesWildcardTLD(rawHost, cand + '.*')) continue;
                            const wBucket = WILDCARD_RULES[cand];
                            for (let i = 0; i < wBucket.length; i++) {
                                const defIdx = wBucket[i];
                                if (seenDefs.has(defIdx)) continue;
                                const entry = DEFS[defIdx];
                                if (!entry || isHostExcluded(rawHost, entry[2])) continue;
                                seenDefs.add(defIdx);
                                matched.push(entry);
                            }
                        }
                    }
                }
        """# : ""

        let exclusionCheckJS = needsWildcardMatcher
            ? "if (ex.slice(-2) === '.*' ? matchesWildcardTLD(host, ex) : (host === ex || host.endsWith('.' + ex))) return true;"
            : "if (host === ex || host.endsWith('.' + ex)) return true;"

        let rawScript = #"""
        (function() {
            try {
                const root = typeof window !== 'undefined' ? window : globalThis;
                if (!root) return;

                const rawHost = String((root.location && root.location.hostname) || '')
                    .toLowerCase()
                    .replace(/^\.+|\.+$/g, '');
                if (!rawHost) return;

                const RAW_PACK = \#(jsStringLiteral);
                let anySuffixHit = false;
                let probe = rawHost;
                while (probe) {
                    if (RAW_PACK.indexOf('"' + probe + '":[') !== -1) {
                        anySuffixHit = true;
                        break;
                    }
                    const pDot = probe.indexOf('.');
                    if (pDot === -1) break;
                    probe = probe.slice(pDot + 1);
                }
        \#(wildcardPrecheckJS)
                if (!anySuffixHit) return;

                const PACK = JSON.parse(RAW_PACK);
                const DEFS = PACK.d;
                const RULES = PACK.h;
                const hasOwn = Object.prototype.hasOwnProperty;
        \#(wildcardHelperJS)
                function isHostExcluded(host, excl) {
                    if (!excl || !excl.length) return false;
                    for (let i = 0; i < excl.length; i++) {
                        const ex = excl[i];
                        \#(exclusionCheckJS)
                    }
                    return false;
                }

                const matched = [];
                const seenDefs = new Set();
                let suffix = rawHost;
                while (suffix) {
                    if (hasOwn.call(RULES, suffix)) {
                        const bucket = RULES[suffix];
                        for (let i = 0; i < bucket.length; i++) {
                            const defIdx = bucket[i];
                            if (seenDefs.has(defIdx)) continue;
                            const entry = DEFS[defIdx];
                            if (!entry || isHostExcluded(rawHost, entry[2])) continue;
                            seenDefs.add(defIdx);
                            matched.push(entry);
                        }
                    }
                    const dotIdx = suffix.indexOf('.');
                    if (dotIdx === -1) break;
                    suffix = suffix.slice(dotIdx + 1);
                }
        \#(wildcardLookupJS)
                if (!matched.length) return;

                let appliedKeys = root.__dysprosiumAppliedScriptletKeys;
                if (!appliedKeys || typeof appliedKeys !== 'object') {
                    appliedKeys = Object.create(null);
                    try {
                        Object.defineProperty(root, '__dysprosiumAppliedScriptletKeys', {
                            value: appliedKeys,
                            configurable: true,
                            enumerable: false,
                            writable: true
                        });
                    } catch (_) {
                        root.__dysprosiumAppliedScriptletKeys = appliedKeys;
                    }
                }

                const pending = [];
                for (let i = 0; i < matched.length; i++) {
                    const entry = matched[i];
                    const ruleKey = entry[0] + '\u0000' + (entry[1] ? entry[1].join('\u0001') : '');
                    if (appliedKeys[ruleKey]) continue;
                    appliedKeys[ruleKey] = true;
                    pending.push(entry);
                }
                if (!pending.length) return;

                try {
                    Object.defineProperty(root, '__dysprosiumScriptletsApplied', {
                        value: true,
                        configurable: true,
                        enumerable: false,
                        writable: true
                    });
                } catch (_) {
                    root.__dysprosiumScriptletsApplied = true;
                }

                const noopFn = function() {};
        \#(helpers)
                for (let i = 0; i < pending.length; i++) {
                    try {
                        const prim = pending[i][0];
                        const args = pending[i][1] || [];
                        switch (prim) {
        \#(switchCases)
                            default:
                                break;
                        }
                    } catch (_) {}
                }
        \#(needsDomAttrClass ? "startDomScrubObserver();" : "")
            } catch (_) {}
        })();
        """#
        return rawScript
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.drop(while: { $0 == " " || $0 == "\t" }) }
            .joined(separator: "\n")
    }

    // MARK: - Isolated .defaultClient CSS Injection (#$#) & 120 Hz Procedural Engine (#?#)

    nonisolated static func buildCSSInjectionScript(rules: [WebKitRuleCompiler.CompiledCSSInjectionRule]) -> String {
        guard !rules.isEmpty else { return "" }
        let entries: [[Any]] = rules.map { rule in
            [rule.positiveDomains, rule.excludedDomains, "\(rule.selector) { \(rule.declarations) }"]
        }
        guard JSONSerialization.isValidJSONObject(entries),
              let packData = try? JSONSerialization.data(withJSONObject: entries),
              let packJSON = String(data: packData, encoding: .utf8),
              let jsLiteralData = try? JSONEncoder().encode(packJSON),
              var jsStringLiteral = String(data: jsLiteralData, encoding: .utf8) else {
            return ""
        }
        jsStringLiteral = jsStringLiteral
            .replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")

        let rawScript = #"""
        (function() {
            try {
                const rawHost = String((location && location.hostname) || '').toLowerCase().replace(/^\.+|\.+$/g, '');
                if (!rawHost) return;
                const COMPOUND_PSL = new Set([
                    'co.uk','org.uk','ac.uk','gov.uk','me.uk','net.uk',
                    'com.cn','net.cn','org.cn','gov.cn','edu.cn',
                    'co.jp','ne.jp','or.jp','ac.jp','go.jp',
                    'com.au','net.au','org.au','edu.au',
                    'com.tw','org.tw','edu.tw','com.hk','org.hk','edu.hk',
                    'co.kr','or.kr','ac.kr','com.sg','com.br','net.br','org.br','gov.br',
                    'com.mx','co.in','net.in','org.in','co.nz','net.nz','org.nz',
                    'co.za','com.tr','com.ua','co.il','org.il','net.il',
                    'com.ar','com.co','com.pe','com.vn','co.id','com.my','com.ph','com.pk'
                ]);
                function matchDom(host, pat) {
                    if (!pat) return false;
                    if (pat.slice(-2) !== '.*') return host === pat || host.endsWith('.' + pat);
                    const prefix = pat.slice(0, -2);
                    if (!prefix) return false;
                    const hL = host.split('.'), pL = prefix.split('.');
                    if (hL.length <= pL.length) return false;
                    const maxS = hL.length - pL.length - 1;
                    for (let s = 0; s <= maxS; s++) {
                        let ok = true;
                        for (let k = 0; k < pL.length; k++) { if (hL[s + k] !== pL[k]) { ok = false; break; } }
                        if (!ok) continue;
                        const sufC = hL.length - (s + pL.length);
                        if (sufC === 1) return true;
                        if (sufC === 2 && COMPOUND_PSL.has(hL[s + pL.length] + '.' + hL[s + pL.length + 1])) return true;
                    }
                    return false;
                }
                const ENTRIES = JSON.parse(\#(jsStringLiteral));
                const cssList = [];
                for (let i = 0; i < ENTRIES.length; i++) {
                    const e = ENTRIES[i], pos = e[0], excl = e[1];
                    if (pos && pos.length) {
                        let hit = false;
                        for (let k = 0; k < pos.length; k++) { if (matchDom(rawHost, pos[k])) { hit = true; break; } }
                        if (!hit) continue;
                    }
                    if (excl && excl.length) {
                        let exHit = false;
                        for (let k = 0; k < excl.length; k++) { if (matchDom(rawHost, excl[k])) { exHit = true; break; } }
                        if (exHit) continue;
                    }
                    cssList.push(e[2]);
                }
                if (!cssList.length) return;
                const cssText = cssList.join('\n');
                const applied = window.__dysAppliedCSSKeys || (window.__dysAppliedCSSKeys = Object.create(null));
                if (applied[cssText]) return;
                applied[cssText] = true;
                let injectedViaAdopted = false;
                try {
                    if (document.adoptedStyleSheets !== undefined && typeof CSSStyleSheet === 'function') {
                        const sheet = new CSSStyleSheet();
                        sheet.replaceSync(cssText);
                        document.adoptedStyleSheets = document.adoptedStyleSheets.concat([sheet]);
                        injectedViaAdopted = true;
                    }
                } catch (_) {}
                if (!injectedViaAdopted) {
                    const appendFallback = function() {
                        const parent = document.head || document.documentElement;
                        if (!parent) return false;
                        const st = document.createElement('style');
                        st.textContent = cssText;
                        parent.appendChild(st);
                        return true;
                    };
                    if (!appendFallback()) {
                        document.addEventListener('DOMContentLoaded', appendFallback, { once: true });
                    }
                }
            } catch (_) {}
        })();
        """#
        return rawScript
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.drop(while: { $0 == " " || $0 == "\t" }) }
            .joined(separator: "\n")
    }

    nonisolated static func buildProceduralRuntimeScript(
        proceduralRules: [WebKitRuleCompiler.CompiledProceduralRule],
        clickRules: [WebKitRuleCompiler.CompiledScriptletRule] = []
    ) -> String {
        let activeProcRules = proceduralRules.filter { !($0.isGeneric && ($0.baseSelector.isEmpty || $0.baseSelector == "*")) }
        guard !activeProcRules.isEmpty || !clickRules.isEmpty else { return "" }

        let procPayload: [[Any]] = activeProcRules.map { rule in
            let stepsArr: [[String]] = rule.steps.map { [$0.op, $0.arg] }
            return [
                rule.positiveDomains,
                rule.excludedDomains,
                rule.baseSelector,
                stepsArr,
                [rule.action.kind, rule.action.value ?? ""],
                rule.isGeneric ? 1 : 0
            ]
        }
        let clickPayload: [[Any]] = clickRules.map { rule in
            [rule.positiveDomains, rule.excludedDomains, rule.args]
        }
        let packObj: [String: Any] = ["p": procPayload, "c": clickPayload]
        guard JSONSerialization.isValidJSONObject(packObj),
              let packData = try? JSONSerialization.data(withJSONObject: packObj),
              let packJSON = String(data: packData, encoding: .utf8),
              let jsLiteralData = try? JSONEncoder().encode(packJSON),
              var jsStringLiteral = String(data: jsLiteralData, encoding: .utf8) else {
            return ""
        }
        jsStringLiteral = jsStringLiteral
            .replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")

        let rawScript = #"""
        (function() {
            try {
                const rawHost = String((location && location.hostname) || '').toLowerCase().replace(/^\.+|\.+$/g, '');
                if (!rawHost) return;
                const COMPOUND_PSL = new Set([
                    'co.uk','org.uk','ac.uk','gov.uk','me.uk','net.uk',
                    'com.cn','net.cn','org.cn','gov.cn','edu.cn',
                    'co.jp','ne.jp','or.jp','ac.jp','go.jp',
                    'com.au','net.au','org.au','edu.au',
                    'com.tw','org.tw','edu.tw','com.hk','org.hk','edu.hk',
                    'co.kr','or.kr','ac.kr','com.sg','com.br','net.br','org.br','gov.br',
                    'com.mx','co.in','net.in','org.in','co.nz','net.nz','org.nz',
                    'co.za','com.tr','com.ua','co.il','org.il','net.il',
                    'com.ar','com.co','com.pe','com.vn','co.id','com.my','com.ph','com.pk'
                ]);
                function matchDom(host, pat) {
                    if (!pat) return false;
                    if (pat.slice(-2) !== '.*') return host === pat || host.endsWith('.' + pat);
                    const prefix = pat.slice(0, -2);
                    if (!prefix) return false;
                    const hL = host.split('.'), pL = prefix.split('.');
                    if (hL.length <= pL.length) return false;
                    const maxS = hL.length - pL.length - 1;
                    for (let s = 0; s <= maxS; s++) {
                        let ok = true;
                        for (let k = 0; k < pL.length; k++) { if (hL[s + k] !== pL[k]) { ok = false; break; } }
                        if (!ok) continue;
                        const sufC = hL.length - (s + pL.length);
                        if (sufC === 1) return true;
                        if (sufC === 2 && COMPOUND_PSL.has(hL[s + pL.length] + '.' + hL[s + pL.length + 1])) return true;
                    }
                    return false;
                }
                function hostMatchesRule(pos, excl) {
                    if (pos && pos.length) {
                        let hit = false;
                        for (let i = 0; i < pos.length; i++) { if (matchDom(rawHost, pos[i])) { hit = true; break; } }
                        if (!hit) return false;
                    }
                    if (excl && excl.length) {
                        for (let i = 0; i < excl.length; i++) { if (matchDom(rawHost, excl[i])) return false; }
                    }
                    return true;
                }
                function splitClickSelectors(rawSel) {
                    const out = [];
                    let cur = '', p = 0, b = 0, q = null;
                    for (let i = 0; i < rawSel.length; i++) {
                        const c = rawSel.charAt(i);
                        if (q) { if (c === '\\' && i + 1 < rawSel.length) { cur += c + rawSel.charAt(++i); continue; } if (c === q) q = null; cur += c; continue; }
                        if (c === '\'' || c === '"') { q = c; cur += c; continue; }
                        if (c === '(') p++; else if (c === ')') p = Math.max(0, p - 1);
                        else if (c === '[') b++; else if (c === ']') b = Math.max(0, b - 1);
                        if (c === ',' && p === 0 && b === 0) { const s = cur.trim(); if (s) out.push(s); cur = ''; continue; }
                        cur += c;
                    }
                    const tail = cur.trim();
                    if (tail) out.push(tail);
                    return out;
                }
                function splitClickExtraTokens(spec) {
                    const out = [];
                    let cur = '', inRegex = false, q = null;
                    for (let i = 0; i < spec.length; i++) {
                        const c = spec.charAt(i);
                        if (q) {
                            if (c === '\\' && i + 1 < spec.length) { cur += c + spec.charAt(++i); continue; }
                            if (c === q) q = null;
                            cur += c;
                            continue;
                        }
                        if (inRegex) {
                            if (c === '\\' && i + 1 < spec.length) { cur += c + spec.charAt(++i); continue; }
                            if (c === '/') inRegex = false;
                            cur += c;
                            continue;
                        }
                        if (c === '\'' || c === '"') { q = c; cur += c; continue; }
                        if (c === '/') {
                            const colonIdx = cur.indexOf(':');
                            if (colonIdx !== -1 && cur.slice(colonIdx + 1).trim() === '') {
                                inRegex = true; cur += c; continue;
                            }
                        }
                        if (c === ',') {
                            const s = cur.trim();
                            if (s) out.push(s);
                            cur = '';
                            continue;
                        }
                        cur += c;
                    }
                    const tail = cur.trim();
                    if (tail) out.push(tail);
                    return out;
                }
                function compileClickTokenMatcher(spec) {
                    if (spec.charAt(0) === '/') {
                        const m = /^\/(.+)\/([gimsuy]*)$/.exec(spec);
                        if (m) {
                            try {
                                const re = new RegExp(m[1], m[2].replace(/[gy]/g, ''));
                                return function(v) { return re.test(String(v || '')); };
                            } catch (_) {
                                return function() { return false; };
                            }
                        }
                    }
                    return function(v) { return String(v || '').indexOf(spec) !== -1; };
                }
                function compileClickExtra(extraSpec) {
                    const trimmed = String(extraSpec || '').trim();
                    if (!trimmed) return { alwaysFail: false, checks: [], textMatch: null };
                    const parts = splitClickExtraTokens(trimmed);
                    const checks = [];
                    let textMatch = null;
                    let alwaysFail = false;
                    for (let i = 0; i < parts.length; i++) {
                        const tok = parts[i];
                        if (!tok) continue;
                        if (tok.indexOf('!cookie:') === 0) {
                            const spec = tok.slice(8).trim();
                            if (!spec) { alwaysFail = true; break; }
                            checks.push({ kind: 'cookie', neg: true, match: compileClickTokenMatcher(spec) });
                        } else if (tok.indexOf('cookie:') === 0) {
                            const spec = tok.slice(7).trim();
                            if (!spec) { alwaysFail = true; break; }
                            checks.push({ kind: 'cookie', neg: false, match: compileClickTokenMatcher(spec) });
                        } else if (tok.indexOf('!localStorage:') === 0) {
                            const k = tok.slice(14);
                            if (!k) { alwaysFail = true; break; }
                            checks.push({ kind: 'ls', neg: true, key: k });
                        } else if (tok.indexOf('localStorage:') === 0) {
                            const k = tok.slice(13);
                            if (!k) { alwaysFail = true; break; }
                            checks.push({ kind: 'ls', neg: false, key: k });
                        } else if (tok.indexOf('containsText:') === 0) {
                            const spec = tok.slice(13);
                            if (!spec) { alwaysFail = true; break; }
                            textMatch = compileClickTokenMatcher(spec);
                        } else {
                            alwaysFail = true;
                            break;
                        }
                    }
                    return { alwaysFail: alwaysFail, checks: checks, textMatch: textMatch };
                }
                function evalClickExtra(parsedExtra) {
                    if (!parsedExtra) return true;
                    if (parsedExtra.alwaysFail) return false;
                    const checks = parsedExtra.checks;
                    for (let i = 0; i < checks.length; i++) {
                        const c = checks[i];
                        if (c.kind === 'cookie') {
                            const cookies = String(document.cookie || '');
                            const hit = c.match(cookies);
                            if (c.neg ? hit : !hit) return false;
                        } else if (c.kind === 'ls') {
                            try {
                                const has = Boolean(localStorage && localStorage.getItem(c.key) !== null);
                                if (c.neg ? has : !has) return false;
                            } catch (_) {
                                if (!c.neg) return false;
                            }
                        }
                    }
                    return true;
                }
                function isClickableElement(el) {
                    if (!el || el.nodeType !== 1) return false;
                    if (el.disabled || (typeof el.hasAttribute === 'function' && el.hasAttribute('disabled'))) return false;
                    if (typeof el.getAttribute === 'function' && el.getAttribute('aria-disabled') === 'true') return false;
                    if (el.hidden || (typeof el.hasAttribute === 'function' && el.hasAttribute('hidden'))) return false;
                    if (el.isConnected === false) return false;
                    if (typeof getComputedStyle === 'function') {
                        try {
                            const cs = getComputedStyle(el);
                            if (cs && (cs.display === 'none' || cs.visibility === 'hidden' || cs.pointerEvents === 'none')) return false;
                        } catch (_) {}
                    }
                    if (typeof el.getClientRects === 'function') {
                        try { if (el.getClientRects().length === 0) return false; } catch (_) {}
                    }
                    return true;
                }

                const PACK = JSON.parse(\#(jsStringLiteral));
                const activeProc = [];
                let hasSpecificProc = false;
                let hasGenericProc = false;
                const seenProcSig = window.__dysProcRuleSigs || (window.__dysProcRuleSigs = Object.create(null));
                for (let i = 0; i < (PACK.p || []).length; i++) {
                    const r = PACK.p[i];
                    const isGeneric = Boolean(r[5]);
                    if (isGeneric && (!r[2] || r[2] === '*')) continue;
                    if (!hostMatchesRule(r[0], r[1])) continue;
                    const sig = r[2] + '\u0000' + JSON.stringify(r[3]) + '\u0000' + JSON.stringify(r[4]);
                    if (seenProcSig[sig]) continue;
                    seenProcSig[sig] = true;
                    if (isGeneric) hasGenericProc = true;
                    else hasSpecificProc = true;
                    activeProc.push({ base: r[2], steps: r[3], action: r[4], isGeneric: isGeneric, applied: new WeakSet() });
                }
                const activeClick = [];
                const seenClickSig = window.__dysClickRuleSigs || (window.__dysClickRuleSigs = Object.create(null));
                const bootMs = Date.now();
                for (let i = 0; i < (PACK.c || []).length; i++) {
                    const c = PACK.c[i];
                    if (!hostMatchesRule(c[0], c[1])) continue;
                    const args = c[2] || [];
                    const sig = args.join('\u0001');
                    if (seenClickSig[sig]) continue;
                    seenClickSig[sig] = true;
                    const steps = splitClickSelectors(String(args[0] || ''));
                    if (!steps.length) continue;
                    const delay = args.length > 2 ? (parseInt(String(args[2] || '0'), 10) || 0) : 0;
                    activeClick.push({
                        steps: steps,
                        parsedExtra: compileClickExtra(args.length > 1 ? String(args[1] || '') : ''),
                        nextAt: bootMs + Math.max(0, Math.min(5000, delay)),
                        deadline: bootMs + 10000,
                        stepIdx: 0,
                        attempts: 0,
                        done: false
                    });
                }
                if (!activeProc.length && !activeClick.length) return;
                const isGenericOnlyProc = !hasSpecificProc && !activeClick.length;

                function compilePattern(pattern) {
                    if (pattern === undefined || pattern === null || pattern === '') return function() { return true; };
                    const str = String(pattern);
                    if (str.length > 1 && str.charAt(0) === '!') {
                        const inner = compilePattern(str.slice(1));
                        return function(v) { return !inner(v); };
                    }
                    const rx = /^\/(.+)\/([gimsuy]*)$/.exec(str);
                    if (rx) {
                        try {
                            const re = new RegExp(rx[1], rx[2].replace(/[gy]/g, ''));
                            return function(v) { return re.test(String(v || '')); };
                        } catch (_) { return function() { return false; }; }
                    }
                    return function(v) { return String(v || '').indexOf(str) !== -1; };
                }

                const PSEUDO_TOKENS = [
                    [':has-text(', 'hasText'], [':contains(', 'hasText'], [':-abp-contains(', 'hasText'],
                    [':-abp-has(', 'has'], [':has(', 'has'], [':not(', 'not'],
                    [':matches-css-before(', 'matchesCSSBefore'], [':matches-css-after(', 'matchesCSSAfter'],
                    [':matches-css(', 'matchesCSS'], [':matches-attr(', 'matchesAttr'],
                    [':matches-property(', 'matchesProp'], [':min-text-length(', 'minTextLength']
                ];
                function hasProcToken(s) {
                    const low = s.toLowerCase();
                    for (let i = 0; i < PSEUDO_TOKENS.length; i++) {
                        if (PSEUDO_TOKENS[i][1] !== 'has' && PSEUDO_TOKENS[i][1] !== 'not' && low.indexOf(PSEUDO_TOKENS[i][0]) !== -1) return true;
                    }
                    return low.indexOf(':-abp-has(') !== -1;
                }
                function normalizeTrailingCombinatorJS(raw) {
                    const t = String(raw || '').trim();
                    if (!t) return '';
                    const last = t.charAt(t.length - 1);
                    if (last === '>' || last === '+' || last === '~') return t + ' *';
                    return t;
                }
                function parseSubExpr(expr) {
                    const steps = [];
                    let idx = 0, p = 0, b = 0, q = null, baseEnd = -1, litStart = 0;
                    const len = expr.length;
                    while (idx < len) {
                        const ch = expr.charAt(idx);
                        if (q) { if (ch === '\\' && idx + 1 < len) { idx += 2; continue; } if (ch === q) q = null; idx++; continue; }
                        if (ch === '\'' || ch === '"') { q = ch; idx++; continue; }
                        if (ch === '[') { b++; idx++; continue; }
                        if (ch === ']') { b = Math.max(0, b - 1); idx++; continue; }
                        if (b === 0 && p === 0 && ch === ':') {
                            const tailLow = expr.slice(idx).toLowerCase();
                            let found = null;
                            for (let t = 0; t < PSEUDO_TOKENS.length; t++) {
                                if (tailLow.indexOf(PSEUDO_TOKENS[t][0]) === 0) { found = PSEUDO_TOKENS[t]; break; }
                            }
                            if (found) {
                                let openP = idx + found[0].length - 1, d = 0, sq = null, cur = openP, closeP = -1;
                                while (cur < len) {
                                    const sc = expr.charAt(cur);
                                    if (sq) { if (sc === '\\' && cur + 1 < len) { cur += 2; continue; } if (sc === sq) sq = null; }
                                    else if (sc === '\'' || sc === '"') { sq = sc; }
                                    else if (sc === '(') d++;
                                    else if (sc === ')') { d--; if (d === 0) { closeP = cur; break; } }
                                    cur++;
                                }
                                if (closeP !== -1) {
                                    const inner = expr.slice(openP + 1, closeP).trim();
                                    const treatProc = (found[1] !== 'has' && found[1] !== 'not') || found[0] === ':-abp-has(' || hasProcToken(inner);
                                    if (treatProc) {
                                        if (baseEnd === -1) baseEnd = idx;
                                        else {
                                            const rawInter = expr.slice(litStart, idx);
                                            const inter = normalizeTrailingCombinatorJS(rawInter);
                                            if (inter) {
                                                const c0 = inter.charAt(0);
                                                const isChain = c0 === '>' || c0 === '+' || c0 === '~' || /\s/.test(rawInter.charAt(0));
                                                steps.push([isChain ? 'childChain' : 'matches', inter]);
                                            }
                                        }
                                        steps.push([found[1], inner]);
                                        idx = closeP + 1;
                                        litStart = idx;
                                        continue;
                                    }
                                }
                            }
                        }
                        if (ch === '(') p++; else if (ch === ')') p = Math.max(0, p - 1);
                        idx++;
                    }
                    const base = normalizeTrailingCombinatorJS(baseEnd === -1 ? expr : expr.slice(0, baseEnd));
                    if (baseEnd !== -1 && litStart < len) {
                        const rawTail = expr.slice(litStart);
                        const tail = normalizeTrailingCombinatorJS(rawTail);
                        if (tail) {
                            const c0 = tail.charAt(0);
                            const isChain = c0 === '>' || c0 === '+' || c0 === '~' || /\s/.test(rawTail.charAt(0));
                            steps.push([isChain ? 'childChain' : 'matches', tail]);
                        }
                    }
                    return { base: base, steps: steps };
                }

                const subExprCache = new Map();
                function getSubExpr(expr) {
                    let cached = subExprCache.get(expr);
                    if (cached) return cached;
                    cached = parseSubExpr(expr);
                    if (subExprCache.size >= 256) subExprCache.clear();
                    subExprCache.set(expr, cached);
                    return cached;
                }
                const branchListCache = new Map();
                function getBranches(arg) {
                    let cached = branchListCache.get(arg);
                    if (cached) return cached;
                    cached = splitClickSelectors(arg);
                    if (branchListCache.size >= 256) branchListCache.clear();
                    branchListCache.set(arg, cached);
                    return cached;
                }
                const compiledMatcherCache = new Map();
                function getMatcher(pat) {
                    let fn = compiledMatcherCache.get(pat);
                    if (!fn) { fn = compilePattern(pat); compiledMatcherCache.set(pat, fn); }
                    return fn;
                }
                function unquote(s) {
                    const t = String(s || '').trim();
                    if (t.length >= 2 && ((t.charAt(0) === '"' && t.charAt(t.length - 1) === '"') || (t.charAt(0) === '\'' && t.charAt(t.length - 1) === '\''))) {
                        return t.slice(1, -1);
                    }
                    return t;
                }
                const attrSpecCache = new Map();
                function getParsedAttrSpec(spec) {
                    let parsed = attrSpecCache.get(spec);
                    if (parsed) return parsed;
                    let eq = -1, q = null;
                    for (let i = 0; i < spec.length; i++) {
                        const c = spec.charAt(i);
                        if (q) { if (c === q) q = null; continue; }
                        if (c === '\'' || c === '"') { q = c; continue; }
                        if (c === '=') { eq = i; break; }
                    }
                    const rawName = unquote(eq === -1 ? spec : spec.slice(0, eq));
                    const valSpec = eq === -1 ? null : unquote(spec.slice(eq + 1));
                    const nameRe = rawName.indexOf('*') !== -1
                        ? new RegExp('^' + rawName.replace(/[.+?^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*') + '$', 'i')
                        : null;
                    const nameLower = nameRe ? '' : rawName.toLowerCase();
                    const valMatcher = valSpec !== null ? getMatcher(valSpec) : null;
                    parsed = { nameRe: nameRe, nameLower: nameLower, valMatcher: valMatcher };
                    if (attrSpecCache.size >= 256) attrSpecCache.clear();
                    attrSpecCache.set(spec, parsed);
                    return parsed;
                }
                function evalAttrMatch(el, spec) {
                    if (!el || !el.attributes) return false;
                    const p = getParsedAttrSpec(spec);
                    const attrs = el.attributes;
                    for (let i = 0; i < attrs.length; i++) {
                        const a = attrs[i];
                        const nameHit = p.nameRe ? p.nameRe.test(a.name) : (a.name.toLowerCase() === p.nameLower);
                        if (!nameHit) continue;
                        if (!p.valMatcher || p.valMatcher(a.value || '')) return true;
                    }
                    return false;
                }
                function evalPropMatch(el, spec) {
                    const eq = spec.indexOf('=');
                    const path = (eq === -1 ? spec : spec.slice(0, eq)).trim();
                    const valSpec = eq === -1 ? null : unquote(spec.slice(eq + 1));
                    const segs = path.split('.').filter(Boolean);
                    let cur = el;
                    for (let i = 0; i < segs.length; i++) {
                        if (cur === null || cur === undefined) return false;
                        cur = cur[segs[i]];
                    }
                    if (cur === undefined) return false;
                    if (valSpec === null) return true;
                    return getMatcher(valSpec)(String(cur));
                }
                function runSubSteps(cands, steps, styleCache) {
                    let cur = cands;
                    for (let s = 0; s < steps.length && cur.length; s++) {
                        const op = steps[s][0], arg = steps[s][1];
                        if (op === 'childChain') {
                            const next = [];
                            for (let k = 0; k < cur.length; k++) {
                                try {
                                    const ch = cur[k].querySelectorAll(':scope ' + arg);
                                    for (let j = 0; j < ch.length; j++) next.push(ch[j]);
                                } catch (_) {}
                            }
                            cur = next;
                        } else {
                            const next = [];
                            for (let k = 0; k < cur.length; k++) {
                                const res = evalNonLayoutStep(cur[k], op, arg, styleCache);
                                if (res) next.push(res);
                            }
                            cur = next;
                        }
                    }
                    return cur.length > 0;
                }
                function evalNonLayoutStep(el, op, arg, styleCache) {
                    if (!el || el.nodeType !== 1) return null;
                    switch (op) {
                        case 'hasText': return getMatcher(arg)(el.textContent || '') ? el : null;
                        case 'minTextLength': {
                            const n = parseInt(arg, 10) || 0;
                            return String(el.textContent || '').trim().length >= n ? el : null;
                        }
                        case 'matchesAttr': return evalAttrMatch(el, arg) ? el : null;
                        case 'matchesProp': return evalPropMatch(el, arg) ? el : null;
                        case 'matches': try { return el.matches(arg) ? el : null; } catch (_) { return null; }
                        case 'matchesCSS':
                        case 'matchesCSSBefore':
                        case 'matchesCSSAfter':
                            return evalCSSPredicate(el, op, arg, styleCache) ? el : null;
                        case 'upward': {
                            if (/^\d+$/.test(arg)) {
                                const stepsUp = Math.min(32, parseInt(arg, 10) || 0);
                                let cur = el;
                                for (let k = 0; k < stepsUp && cur; k++) cur = cur.parentElement;
                                return cur || null;
                            }
                            try { return el.parentElement ? el.parentElement.closest(arg) : null; } catch (_) { return null; }
                        }
                        case 'has': {
                            const branches = getBranches(arg);
                            for (let bIdx = 0; bIdx < branches.length; bIdx++) {
                                const br = branches[bIdx];
                                if (!hasProcToken(br)) {
                                    try { if (el.querySelector(':scope ' + br)) return el; } catch (_) {}
                                    continue;
                                }
                                const sub = getSubExpr(br);
                                let cands = [el];
                                if (sub.base) {
                                    try { cands = Array.from(el.querySelectorAll(':scope ' + sub.base)); } catch (_) { cands = []; }
                                }
                                if (cands.length && runSubSteps(cands, sub.steps, styleCache)) return el;
                            }
                            return null;
                        }
                        case 'not': {
                            const branches = getBranches(arg);
                            for (let bIdx = 0; bIdx < branches.length; bIdx++) {
                                const br = branches[bIdx];
                                if (!hasProcToken(br)) {
                                    try { if (el.matches(br)) return null; } catch (_) {}
                                    continue;
                                }
                                const sub = getSubExpr(br);
                                if (sub.base) {
                                    try { if (!el.matches(sub.base)) continue; } catch (_) { continue; }
                                }
                                if (runSubSteps([el], sub.steps, styleCache)) return null;
                            }
                            return el;
                        }
                        default: return null;
                    }
                }
                function evalCSSPredicate(el, op, arg, styleCache) {
                    const colon = arg.indexOf(':');
                    if (colon <= 0) return false;
                    const prop = arg.slice(0, colon).trim().toLowerCase();
                    const valSpec = unquote(arg.slice(colon + 1));
                    const pseudo = op === 'matchesCSSBefore' ? '::before' : (op === 'matchesCSSAfter' ? '::after' : null);
                    let mapForPseudo = styleCache.get(pseudo || '');
                    if (!mapForPseudo) { mapForPseudo = new WeakMap(); styleCache.set(pseudo || '', mapForPseudo); }
                    let cs = mapForPseudo.get(el);
                    if (!cs) {
                        try { cs = getComputedStyle(el, pseudo); mapForPseudo.set(el, cs); } catch (_) { return false; }
                    }
                    return getMatcher(valSpec)(cs.getPropertyValue(prop) || '');
                }

                const hiddenMemo = new WeakSet();
                let pendingHiddenDelta = 0;
                let statsTimer = null;
                function postBridgeDelta(delta) {
                    if (delta <= 0) return;
                    try {
                        const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dysprosiumClientBridge;
                        if (h) h.postMessage({ type: 'shieldStatsDelta', cosmeticHiddenCount: delta });
                    } catch (_) {}
                }
                function flushTelemetry() {
                    statsTimer = null;
                    if (pendingHiddenDelta > 0) {
                        const d = pendingHiddenDelta;
                        pendingHiddenDelta = 0;
                        postBridgeDelta(d);
                    }
                }
                function queueHiddenTelemetry(count) {
                    if (count <= 0) return;
                    pendingHiddenDelta += count;
                    if (!statsTimer) statsTimer = setTimeout(flushTelemetry, 500);
                }

                const dirtyRoots = new Set();
                let dirtyOverflowed = false;
                let genericSettled = false;
                let lastFullDocScanAt = 0;
                let lastScrollAt = 0;
                let scanTimer = null;
                let scanScheduled = false;
                let listenersTornDown = false;
                let obs = null;
                let settleTimer = null;
                let ceilingTimer = null;
                let clickDeadlineTimer = null;
                const startPerfAt = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();

                const scrollHandler = function() {
                    lastScrollAt = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
                };
                const visHandler = function() {
                    if (!document.hidden && (dirtyRoots.size || dirtyOverflowed)) scheduleScan(false);
                };

                function teardownProceduralListeners(flushRemaining) {
                    if (listenersTornDown) return;
                    listenersTornDown = true;
                    if (settleTimer) { clearTimeout(settleTimer); settleTimer = null; }
                    if (ceilingTimer) { clearTimeout(ceilingTimer); ceilingTimer = null; }
                    if (clickDeadlineTimer) { clearTimeout(clickDeadlineTimer); clickDeadlineTimer = null; }
                    if (scanTimer) { clearTimeout(scanTimer); scanTimer = null; }
                    scanScheduled = false;
                    if (flushRemaining && !document.hidden && (dirtyRoots.size || dirtyOverflowed)) {
                        const roots = (dirtyOverflowed || dirtyRoots.size > 64 || dirtyRoots.has(document)) ? [document] : Array.from(dirtyRoots);
                        dirtyRoots.clear();
                        dirtyOverflowed = false;
                        if (roots.length) runTick(roots);
                    } else {
                        dirtyRoots.clear();
                        dirtyOverflowed = false;
                    }
                    if (obs) { try { obs.disconnect(); } catch (_) {} obs = null; }
                    window.removeEventListener('scroll', scrollHandler, { capture: true });
                    document.removeEventListener('visibilitychange', visHandler);
                }

                function runTick(roots) {
                    const t0 = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
                    const styleCache = new Map();
                    const phase1Matched = []; // { rule, el, cssChecks[] }
                    const pendingWrites = [];

                    for (let rIdx = 0; rIdx < activeProc.length; rIdx++) {
                        if (((typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now()) - t0 > 4.0) break;
                        const rule = activeProc[rIdx];
                        if (genericSettled && rule.isGeneric) continue;
                        for (let rtIdx = 0; rtIdx < roots.length; rtIdx++) {
                            const rootNode = roots[rtIdx];
                            if (!rootNode || typeof rootNode.querySelectorAll !== 'function') continue;
                            const nodes = [];
                            if (rootNode.nodeType === 1 && typeof rootNode.matches === 'function') {
                                try {
                                    if (rootNode.matches(rule.base)) nodes.push(rootNode);
                                } catch (_) { continue; }
                            }
                            try {
                                const descendants = rootNode.querySelectorAll(rule.base);
                                for (let dIdx = 0; dIdx < descendants.length && nodes.length < 500; dIdx++) {
                                    nodes.push(descendants[dIdx]);
                                }
                            } catch (_) {
                                if (!nodes.length) continue;
                            }
                            for (let nIdx = 0; nIdx < nodes.length && nIdx < 500; nIdx++) {
                                if (((typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now()) - t0 > 4.0) break;
                                let targets = [{ el: nodes[nIdx], checks: [] }];
                                for (let sIdx = 0; sIdx < rule.steps.length && targets.length; sIdx++) {
                                    const stOp = rule.steps[sIdx][0], stArg = rule.steps[sIdx][1];
                                    if (stOp === 'childChain') {
                                        const nextT = [];
                                        for (let k = 0; k < targets.length; k++) {
                                            const parentItem = targets[k];
                                            try {
                                                const ch = parentItem.el.querySelectorAll(':scope ' + stArg);
                                                for (let j = 0; j < ch.length; j++) {
                                                    nextT.push({ el: ch[j], checks: parentItem.checks.slice() });
                                                }
                                            } catch (_) {}
                                        }
                                        targets = nextT;
                                    } else if (stOp === 'matchesCSS' || stOp === 'matchesCSSBefore' || stOp === 'matchesCSSAfter') {
                                        for (let k = 0; k < targets.length; k++) {
                                            const item = targets[k];
                                            item.checks.push([item.el, stOp, stArg]);
                                        }
                                    } else {
                                        const nextT = [];
                                        for (let k = 0; k < targets.length; k++) {
                                            const item = targets[k];
                                            const res = evalNonLayoutStep(item.el, stOp, stArg, styleCache);
                                            if (res) nextT.push({ el: res, checks: item.checks });
                                        }
                                        targets = nextT;
                                    }
                                }
                                for (let k = 0; k < targets.length; k++) {
                                    const item = targets[k];
                                    if (rule.applied.has(item.el)) continue;
                                    if (item.checks.length) phase1Matched.push({ rule: rule, el: item.el, cssChecks: item.checks });
                                    else pendingWrites.push({ rule: rule, el: item.el });
                                }
                            }
                        }
                    }

                    // Phase 2: Single batched getComputedStyle pass ONLY for surviving :matches-css* candidates
                    if (phase1Matched.length) {
                        for (let i = 0; i < phase1Matched.length; i++) {
                            if (((typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now()) - t0 > 4.0) break;
                            const item = phase1Matched[i];
                            let ok = true;
                            for (let k = 0; k < item.cssChecks.length; k++) {
                                const c = item.cssChecks[k];
                                if (!evalCSSPredicate(c[0], c[1], c[2], styleCache)) { ok = false; break; }
                            }
                            if (ok) pendingWrites.push({ rule: item.rule, el: item.el });
                        }
                    }

                    // Phase 3: Single batched DOM write pass
                    let newlyHidden = 0;
                    for (let i = 0; i < pendingWrites.length; i++) {
                        const w = pendingWrites[i];
                        const el = w.el, rule = w.rule;
                        if (!el || rule.applied.has(el)) continue;
                        rule.applied.add(el);
                        const kind = rule.action[0], val = rule.action[1];
                        try {
                            if (kind === 'hide') {
                                el.style.setProperty('display', 'none', 'important');
                                if (!hiddenMemo.has(el)) { hiddenMemo.add(el); newlyHidden++; }
                            } else if (kind === 'remove') {
                                el.remove();
                                if (!hiddenMemo.has(el)) { hiddenMemo.add(el); newlyHidden++; }
                            } else if (kind === 'style' && val) {
                                const decls = val.split(';');
                                for (let d = 0; d < decls.length; d++) {
                                    const part = decls[d].trim();
                                    const colon = part.indexOf(':');
                                    if (colon <= 0) continue;
                                    const pName = part.slice(0, colon).trim();
                                    let pVal = part.slice(colon + 1).trim();
                                    let prio = '';
                                    if (/!important\s*$/i.test(pVal)) { prio = 'important'; pVal = pVal.replace(/!important\s*$/i, '').trim(); }
                                    el.style.setProperty(pName, pVal, prio);
                                }
                                if (/display\s*:\s*none|visibility\s*:\s*hidden|opacity\s*:\s*0(?:\s|!|;|$)/i.test(val) && !hiddenMemo.has(el)) {
                                    hiddenMemo.add(el); newlyHidden++;
                                }
                            } else if (kind === 'removeAttr' && val) {
                                val.split('|').forEach(function(a) { const t = a.trim(); if (t) el.removeAttribute(t); });
                            } else if (kind === 'removeClass' && val) {
                                val.split('|').forEach(function(c) { const t = c.trim(); if (t) el.classList.remove(t); });
                            }
                        } catch (_) {}
                    }
                    if (newlyHidden > 0) queueHiddenTelemetry(newlyHidden);

                    // Execute active trusted-click-element steps (10s cap)
                    if (activeClick.length) {
                        const wallNow = Date.now();
                        let anyClickRemaining = false;
                        for (let i = 0; i < activeClick.length; i++) {
                            const t = activeClick[i];
                            if (t.done || wallNow > t.deadline || t.attempts >= 20) continue;
                            anyClickRemaining = true;
                            if (wallNow < t.nextAt) continue;
                            if (!evalClickExtra(t.parsedExtra)) { t.done = true; continue; }
                            const sel = t.steps[t.stepIdx];
                            if (!sel) { t.done = true; continue; }
                            try {
                                const nodes = document.querySelectorAll(sel);
                                for (let k = 0; k < nodes.length; k++) {
                                    const el = nodes[k];
                                    if (!isClickableElement(el)) continue;
                                    if (t.parsedExtra.textMatch && !t.parsedExtra.textMatch(el.textContent || '')) continue;
                                    t.attempts++;
                                    try { el.click(); } catch (_) {}
                                    t.stepIdx++;
                                    if (t.stepIdx >= t.steps.length) t.done = true;
                                    break;
                                }
                            } catch (_) {}
                        }
                        if (!activeProc.length && !anyClickRemaining) {
                            teardownProceduralListeners(false);
                        }
                    }
                }

                function scheduleScan(fullScan) {
                    if (listenersTornDown) return;
                    if (fullScan) dirtyRoots.add(document);
                    if (scanScheduled || document.hidden) return;
                    scanScheduled = true;
                    const nowMs = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
                    const scrollAge = nowMs - lastScrollAt;
                    if (scrollAge < 120) {
                        scanTimer = setTimeout(function() { scanScheduled = false; scheduleScan(false); }, 125 - scrollAge);
                        return;
                    }
                    const minDelay = (nowMs - startPerfAt) < 3000 ? 50 : 200;
                    const exec = function() {
                        scanScheduled = false;
                        if (listenersTornDown || document.hidden) return;
                        const execNow = (typeof performance !== 'undefined' && performance.now) ? performance.now() : Date.now();
                        if ((execNow - lastScrollAt) < 120) {
                            scheduleScan(false);
                            return;
                        }
                        let roots;
                        if (dirtyRoots.has(document)) {
                            roots = [document];
                            lastFullDocScanAt = execNow;
                        } else if (dirtyOverflowed && ((execNow - startPerfAt) < 3000 || (execNow - lastFullDocScanAt) >= 1500)) {
                            roots = [document];
                            lastFullDocScanAt = execNow;
                        } else {
                            roots = [];
                            dirtyRoots.forEach(function(n) {
                                if (n && n.isConnected !== false && roots.length < 64) roots.push(n);
                            });
                        }
                        dirtyRoots.clear();
                        dirtyOverflowed = false;
                        if (roots.length) runTick(roots);
                    };
                    scanTimer = setTimeout(function() {
                        if (typeof requestAnimationFrame === 'function') requestAnimationFrame(exec);
                        else exec();
                    }, minDelay);
                }

                window.addEventListener('scroll', scrollHandler, { passive: true, capture: true });
                document.addEventListener('visibilitychange', visHandler);
                window.addEventListener('pagehide', flushTelemetry);

                // Initial immediate scan at document_end + delayed click wakeups
                lastFullDocScanAt = startPerfAt;
                runTick([document]);
                for (let i = 0; i < activeClick.length; i++) {
                    const waitMs = activeClick[i].nextAt - Date.now();
                    if (waitMs > 0) setTimeout(function() { if (!listenersTornDown) runTick([document]); }, Math.min(5050, waitMs + 16));
                }

                if (typeof MutationObserver === 'function' && !listenersTornDown) {
                    obs = new MutationObserver(function(muts) {
                        if (listenersTornDown) return;
                        for (let i = 0; i < muts.length; i++) {
                            const added = muts[i].addedNodes;
                            if (added && added.length) {
                                for (let a = 0; a < added.length; a++) {
                                    const node = added[a];
                                    if (node && node.nodeType === 1 && !hiddenMemo.has(node)) {
                                        if (dirtyRoots.size < 64) dirtyRoots.add(node);
                                        else dirtyOverflowed = true;
                                    }
                                }
                            } else if (muts[i].target && muts[i].target.nodeType === 1 && !hiddenMemo.has(muts[i].target)) {
                                if (dirtyRoots.size < 64) dirtyRoots.add(muts[i].target);
                                else dirtyOverflowed = true;
                            }
                        }
                        if (dirtyRoots.size || dirtyOverflowed) scheduleScan(false);
                    });
                    obs.observe(document, { childList: true, subtree: true });
                }

                if (isGenericOnlyProc) {
                    const scheduleSettleTeardown = function() {
                        if (listenersTornDown || settleTimer) return;
                        settleTimer = setTimeout(function() { teardownProceduralListeners(true); }, 3000);
                    };
                    if (document.readyState === 'complete') {
                        scheduleSettleTeardown();
                    } else {
                        window.addEventListener('load', scheduleSettleTeardown, { once: true });
                        ceilingTimer = setTimeout(function() { teardownProceduralListeners(true); }, 8000);
                    }
                } else {
                    if (hasGenericProc) {
                        const settleGenericRules = function() {
                            genericSettled = true;
                            if (settleTimer) { clearTimeout(settleTimer); settleTimer = null; }
                            if (ceilingTimer) { clearTimeout(ceilingTimer); ceilingTimer = null; }
                        };
                        const scheduleGenericSettle = function() {
                            if (listenersTornDown || genericSettled || settleTimer) return;
                            settleTimer = setTimeout(settleGenericRules, 3000);
                        };
                        if (document.readyState === 'complete') {
                            scheduleGenericSettle();
                        } else {
                            window.addEventListener('load', scheduleGenericSettle, { once: true });
                            ceilingTimer = setTimeout(settleGenericRules, 8000);
                        }
                    }
                    if (!activeProc.length && activeClick.length) {
                        clickDeadlineTimer = setTimeout(function() { teardownProceduralListeners(false); }, 10500);
                    }
                }
            } catch (_) {}
        })();
        """#
        return rawScript
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.drop(while: { $0 == " " || $0 == "\t" }) }
            .joined(separator: "\n")
    }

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
