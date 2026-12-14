import Foundation
import WebKit

/// The PC's address: tidying what was typed, comparing origins, and checking that it answers.
enum ServerAddress {
    /// "my-pc.tailnet.ts.net" → https://my-pc.tailnet.ts.net/, "100.1.2.3" → http://100.1.2.3:8420/
    static func normalize(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            let host = s.replacingOccurrences(of: "/.*$", with: "", options: .regularExpression)
            let tailnet = host.lowercased().hasSuffix(".ts.net")
            let hasPort = host.matches(":\\d+$")
            s = (tailnet ? "https://" : "http://") + s + (tailnet || hasPort || s.contains("/") ? "" : ":8420")
        }
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty else { return nil }
        return origin(scheme: scheme, host: host, port: c.port) + "/"
    }

    /// scheme://host[:port], the way a browser writes an origin (no default port).
    static func origin(scheme: String, host: String, port: Int?) -> String {
        let bare = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let hostPart = bare.contains(":") ? "[\(bare)]" : bare // IPv6
        let defaultPort = scheme == "https" ? 443 : 80
        guard let port, port != defaultPort, port > 0 else { return "\(scheme)://\(hostPart)" }
        return "\(scheme)://\(hostPart):\(port)"
    }

    static func origin(of url: URL?) -> String {
        guard let url, let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = c.scheme?.lowercased(), let host = c.host, !host.isEmpty else { return "" }
        return origin(scheme: scheme, host: host, port: c.port)
    }

    static func origin(of string: String?) -> String { origin(of: string.flatMap { URL(string: $0) }) }

    static func origin(of o: WKSecurityOrigin) -> String {
        origin(scheme: o.protocol.lowercased(), host: o.host, port: o.port == 0 ? nil : o.port)
    }

    /// A home-network address (iPhone asks first before the app may use those).
    static func isLocal(_ server: String) -> Bool {
        guard let host = URL(string: server)?.host?.lowercased() else { return false }
        return host.hasSuffix(".local") || host.matches("^(10\\.|192\\.168\\.|172\\.(1[6-9]|2\\d|3[01])\\.)")
    }

    /// nil when the address answers like a Smile Media Streamer server, else a message for the person.
    static func probe(_ server: String) async -> String? {
        guard let url = URL(string: server + "api/status") else { return "That isn't an address." }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 403 { return "The PC refused this phone. It only lets in devices on its home network or tailnet." }
            if code != 200 { return "That address answered, but it isn't Smile Media Streamer (error \(code))." }
            guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], o["version"] != nil else {
                return "That address answered, but it isn't Smile Media Streamer."
            }
            return nil
        } catch let e as URLError {
            switch e.code {
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
                return "Secure connection failed. On the PC, check that HTTPS certificates are turned on in the Tailscale admin console."
            case .cannotFindHost, .dnsLookupFailed:
                return "Couldn't find that address. Is Tailscale connected on this phone?"
            default:
                let local = isLocal(server)
                    ? " If iPhone asked whether the app may find devices on your local network, tap Allow (or turn it on in Settings → Smile Media Streamer), then try again."
                    : ""
                return "Couldn't reach \(server). Is the PC on and the app running, and is Tailscale connected on this phone?\(local) (\(e.localizedDescription))"
            }
        } catch {
            return "Couldn't reach \(server). (\(error.localizedDescription))"
        }
    }
}
