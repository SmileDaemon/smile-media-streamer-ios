import Darwin
import Foundation
import Network

/// Wake-on-LAN: the PC's network cards (MAC, address, broadcast address) come from /api/wol while connected
/// (bridge saveWake). A magic packet only travels on the PC's home network; Tailscale can't carry it.
///
/// iOS only lets apps send to a broadcast address with Apple's multicast networking entitlement, which a
/// sideloaded app doesn't have. So the packet also goes straight to the PC's own address: most network cards
/// still answer for that address while the PC sleeps, which is enough for the packet to arrive.
enum WakeOnLan {
    private static let monitor = NWPathMonitor()
    private static var known = false

    static func startWatching() {
        monitor.pathUpdateHandler = { _ in known = true }
        monitor.start(queue: DispatchQueue(label: "wol.path"))
    }

    /// On Wi-Fi or a cable, where the PC's home network could be (not mobile data). True while unknown.
    static var onLocalNetwork: Bool {
        guard known else { return true }
        let path = monitor.currentPath
        return path.status == .satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
    }

    /// Sends the magic packet to every saved network card, three times; returns how many cards it was sent for.
    /// Blocks for about a second: call it off the main thread.
    @discardableResult
    static func send(_ json: String?) -> Int {
        guard let json, let o = Json.parse(json), let cards = o["cards"] as? [[String: Any]] else { return 0 }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return 0 }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var sent = 0
        for round in 0..<3 {
            for card in cards {
                let parts = Json.str(card["mac"]).split(whereSeparator: { $0 == ":" || $0 == "-" })
                let mac = parts.compactMap { UInt8($0, radix: 16) }
                guard parts.count == 6, mac.count == 6 else { continue }
                var packet = [UInt8](repeating: 0xFF, count: 6)
                for _ in 0..<16 { packet += mac }
                let destinations = [Json.str(card["ip"]), Json.str(card["broadcast"]), "255.255.255.255"].filter { !$0.isEmpty }
                for dest in destinations {
                    for port: UInt16 in [9, 7] { sendPacket(fd, packet, to: dest, port: port) }
                }
                if round == 0 { sent += 1 }
            }
            usleep(250_000)
        }
        return sent
    }

    private static func sendPacket(_ fd: Int32, _ packet: [UInt8], to ip: String, port: UInt16) {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return }
        packet.withUnsafeBytes { bytes in
            withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    _ = sendto(fd, bytes.baseAddress, bytes.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
