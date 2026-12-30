import Foundation
import WebKit

public enum BrowserUserAgentProfile: String, CaseIterable, Codable, Identifiable, Sendable {
    case iosSafari
    case macosSafari

    public var id: String { rawValue }

    public static let defaultsKey = "dysprosium.browser.userAgentProfile"

    public static var platformDefault: BrowserUserAgentProfile {
        #if targetEnvironment(macCatalyst)
        return .macosSafari
        #else
        return .iosSafari
        #endif
    }

    public static var persistedCurrent: BrowserUserAgentProfile {
        let raw = CleanroomBrowserStore.readSharedString(forKey: defaultsKey) ?? ""
        return BrowserUserAgentProfile(rawValue: raw) ?? .platformDefault
    }

    public var title: String {
        switch self {
        case .iosSafari: return L("iOS Safari (Mobile)")
        case .macosSafari: return L("macOS Safari (Desktop)")
        }
    }

    public var shortLabel: String {
        switch self {
        case .iosSafari: return "iOS"
        case .macosSafari: return "macOS"
        }
    }

    public var systemImage: String {
        switch self {
        case .iosSafari: return "iphone"
        case .macosSafari: return "laptopcomputer"
        }
    }

    public var userAgentString: String {
        switch self {
        case .iosSafari: return HLSStreamEngine.iosSafariUserAgent
        case .macosSafari: return HLSStreamEngine.macosSafariUserAgent
        }
    }

    @MainActor
    public var preferredContentMode: WKWebpagePreferences.ContentMode {
        switch self {
        case .iosSafari: return .mobile
        case .macosSafari: return .desktop
        }
    }
}

public enum BrowserSearchEngine: String, CaseIterable, Codable, Identifiable, Sendable {
    case duckDuckGo
    case google
    case kagi
    case brave
    case startpage
    case custom

    public var id: String { rawValue }

    public static let defaultsKey = "dysprosium.browser.searchEngine"
    public static let customTemplateDefaultsKey = "dysprosium.browser.customSearchTemplate"
    public static let defaultCustomTemplate = "https://duckduckgo.com/?q=%s"

    public static var persistedCurrent: BrowserSearchEngine {
        let raw = CleanroomBrowserStore.readSharedString(forKey: defaultsKey) ?? ""
        return BrowserSearchEngine(rawValue: raw) ?? .duckDuckGo
    }

    public static var persistedCustomTemplate: String {
        let saved = CleanroomBrowserStore.readSharedString(forKey: customTemplateDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultCustomTemplate : saved
    }

    public var title: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo"
        case .google: return "Google"
        case .kagi: return "Kagi"
        case .brave: return L("Brave Search")
        case .startpage: return "Startpage"
        case .custom: return L("Custom")
        }
    }

    public var host: String {
        switch self {
        case .duckDuckGo: return "duckduckgo.com"
        case .google: return "www.google.com"
        case .kagi: return "kagi.com"
        case .brave: return "search.brave.com"
        case .startpage: return "www.startpage.com"
        case .custom: return URL(string: Self.persistedCustomTemplate)?.host() ?? "custom"
        }
    }

    public var systemImage: String {
        switch self {
        case .duckDuckGo: return "shield.lefthalf.filled"
        case .google: return "magnifyingglass"
        case .kagi: return "sparkles"
        case .brave: return "flame"
        case .startpage: return "eye.slash"
        case .custom: return "slider.horizontal.3"
        }
    }

    private var queryBaseURLString: String {
        switch self {
        case .duckDuckGo: return "https://duckduckgo.com/"
        case .google: return "https://www.google.com/search"
        case .kagi: return "https://kagi.com/search"
        case .brave: return "https://search.brave.com/search"
        case .startpage: return "https://www.startpage.com/sp/search"
        case .custom: return "https://duckduckgo.com/"
        }
    }

    private var queryParamName: String {
        switch self {
        case .startpage: return "query"
        case .duckDuckGo, .google, .kagi, .brave, .custom: return "q"
        }
    }

    /// Strict RFC 3986 query-value character set that percent-encodes `+`, `&`, `=`, `#`, `;`, `/`, `?`, `:`
    /// so queries like `"C++ & a=b #1"` are never mangled into spaces or broken parameters.
    private static let strictQueryValueAllowed: CharacterSet = {
        var cs = CharacterSet.urlQueryAllowed
        cs.remove(charactersIn: "+&=#;/?:")
        return cs
    }()

    public func searchURL(for query: String, customTemplate: String? = nil) -> URL? {
        let encodedValue = query.addingPercentEncoding(withAllowedCharacters: Self.strictQueryValueAllowed) ?? query

        if self == .custom {
            let template = (customTemplate ?? Self.persistedCustomTemplate)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !template.isEmpty {
                if template.contains("%s") {
                    let substituted = template.replacingOccurrences(of: "%s", with: encodedValue)
                    if let url = URL(string: substituted),
                       let scheme = url.scheme?.lowercased(),
                       scheme == "http" || scheme == "https" {
                        return url
                    }
                } else if template.contains("{searchTerms}") {
                    let substituted = template.replacingOccurrences(of: "{searchTerms}", with: encodedValue)
                    if let url = URL(string: substituted),
                       let scheme = url.scheme?.lowercased(),
                       scheme == "http" || scheme == "https" {
                        return url
                    }
                } else if var comps = URLComponents(string: template),
                          let scheme = comps.scheme?.lowercased(),
                          scheme == "http" || scheme == "https" {
                    var items = comps.percentEncodedQueryItems ?? []
                    items.append(URLQueryItem(name: "q", value: encodedValue))
                    comps.percentEncodedQueryItems = items
                    if let url = comps.url {
                        return url
                    }
                }
            }
        }

        guard var comps = URLComponents(string: queryBaseURLString) else {
            return nil
        }
        comps.percentEncodedQueryItems = [URLQueryItem(name: queryParamName, value: encodedValue)]
        return comps.url
    }
}

/// Alias matching ergonomic naming across views and tests.
public typealias SearchEngine = BrowserSearchEngine
