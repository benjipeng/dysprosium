import Foundation

extension BrowserInjectedScripts {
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
}
