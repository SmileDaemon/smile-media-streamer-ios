import Foundation
import Security
import WebKit

/// What the app keeps between runs. The page's own data (sign-in cookie, local storage) stays in the web view's storage.
enum Prefs {
    private static let d = UserDefaults.standard

    /// The PC's address, e.g. https://my-pc.tailnet.ts.net/ (always ends in /).
    static var server: String? {
        get { d.string(forKey: "server") }
        set { d.set(newValue, forKey: "server") }
    }

    /// The theme the page last used (true = day); nil before the first page.
    static var day: Bool? {
        get { d.object(forKey: "day") as? Bool }
        set { d.set(newValue, forKey: "day") }
    }

    /// The PC's Wake-on-LAN details from /api/wol, per address.
    static func wake(for server: String) -> String? { d.string(forKey: "wake:" + server) }
    static func setWake(_ json: String, for server: String) { d.set(json, forKey: "wake:" + server) }

    /// The alerts-only token for the background new-episode check. It can only read the new-episode list, but it
    /// is still a key, so it lives in the keychain.
    static var alertToken: String? {
        get { Keychain.get("alertToken") }
        set { Keychain.set("alertToken", newValue) }
    }

    /// Newest new-episode / announcement time already shown (ms since 1970).
    static var alertSince: Double {
        get { d.double(forKey: "alertSince") }
        set { d.set(newValue, forKey: "alertSince") }
    }
    static var annSince: Double {
        get { d.double(forKey: "annSince") }
        set { d.set(newValue, forKey: "annSince") }
    }

    /// Keychain items outlive the app, so a reinstalled app would still hold the token from before: drop it.
    static func firstRunCleanup() {
        guard !d.bool(forKey: "installed") else { return }
        d.set(true, forKey: "installed")
        Keychain.set("alertToken", nil)
    }
}

enum Keychain {
    private static let service = "SmileMediaStreamer"

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ key: String, _ value: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly // the background check runs while locked
        SecItemAdd(add as CFDictionary, nil)
    }
}

enum App {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    static let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
}

/// Small JSON helpers (JSONSerialization gives NSNumber / NSString / arrays / dictionaries).
enum Json {
    static func encode(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object), let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// A JavaScript string literal for s.
    static func quote(_ s: String) -> String {
        guard let array = encode([s]) else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    static func parse(_ s: String) -> [String: Any]? {
        guard let data = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func num(_ v: Any?) -> Double {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String, let n = Double(s) { return n }
        return 0
    }

    static func str(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }
}

extension String {
    /// A video id as the PC makes them (16 hex digits).
    var isVideoId: Bool { range(of: "^[a-f0-9]{16}$", options: .regularExpression) != nil }
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}

/// WKUserContentController keeps its message handlers alive; this keeps the controller from keeping the page's owner alive.
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
