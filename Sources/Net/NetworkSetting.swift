import Darwin
import Foundation

/// Sony's VISCA over IP "network setting" protocol (UDP 52380), as described in
/// the technical manuals of Sony's IP PTZ cameras and used for RM-IP
/// controllers too. Messages are STX (0x02), "KEY:value" fields each ended by
/// 0xFF, then ETX (0x03):
///
///   inquiry   02 "ENQ:network" FF 03                       (broadcast)
///   reply     02 "MAC:…" FF "MODEL:…" FF "IPADR:…" FF … "WRITE:on" FF 03
///   setting   02 "MAC:…" FF "IPADR:…" FF "MASK:…" FF "GATEWAY:…" FF "NAME:…" FF 03
///   answer    02 "ACK:…" FF 03  or  02 "NAK:…" FF 03
///
/// Devices answer by broadcast to port 52380, so we listen on that port.
enum NetworkSetting {
    static let port: UInt16 = 52380

    static func encode(_ fields: [(String, String)]) -> Data {
        var data = Data([0x02])
        for (key, value) in fields {
            data.append(contentsOf: Array("\(key):\(value)".utf8))
            data.append(0xFF)
        }
        data.append(0x03)
        return data
    }

    static let inquiry = Data([0x02]) + Data("ENQ:network".utf8) + Data([0xFF, 0x03])

    /// Fields in order of appearance; keys are upper-cased.
    static func decode(_ data: Data) -> [(key: String, value: String)]? {
        guard data.first == 0x02 else { return nil }
        let body = data.dropFirst().prefix { $0 != 0x03 }
        var fields: [(String, String)] = []
        for chunk in body.split(separator: 0xFF) where !chunk.isEmpty {
            let text = String(decoding: chunk, as: UTF8.self)
            guard let colon = text.firstIndex(of: ":") else { fields.append((text.uppercased(), "")); continue }
            fields.append((String(text[..<colon]).uppercased(), String(text[text.index(after: colon)...])))
        }
        return fields
    }

    /// Every IPv4 broadcast address of this Mac's active interfaces, plus the
    /// limited broadcast unless `includeLimited` is false.
    static func broadcastAddresses(includeLimited: Bool = true) -> [String] {
        var result = includeLimited ? ["255.255.255.255"] : []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return result }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
                  let addr = entry.pointee.ifa_dstaddr, addr.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { String(cString: inet_ntoa($0.pointee.sin_addr)) }
            if !result.contains(ip) { result.append(ip) }
        }
        return result.isEmpty ? ["255.255.255.255"] : result
    }

    /// Every host address in this Mac's own IPv4 subnets (up to /22 each),
    /// except the Mac itself. The RM-IP500 ignores broadcast inquiries and
    /// only answers one sent straight to its address.
    static func subnetHosts() -> [String] {
        var hosts: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return hosts }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = entry.pointee.ifa_netmask
            else { continue }
            let own = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let bits = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let size = ~bits
            // Skip link-local and anything bigger than a /22.
            guard size >= 3, size <= 1023, own >> 16 != 0xA9FE else { continue }
            let network = own & bits
            for host in 1..<size where network + host != own {
                let a = network + host
                hosts.append("\(a >> 24).\((a >> 16) & 255).\((a >> 8) & 255).\(a & 255)")
            }
        }
        return hosts
    }
}

/// A UDP socket bound to port 52380 that can broadcast. Blocking; use it off
/// the main thread.
final class NetworkSettingSocket {
    private let fd: Int32

    init() throws {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw NetworkSettingError.socket(errno) }
        var on: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, size)
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, size)
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, size)
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = NetworkSetting.port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { let e = errno; close(fd); throw NetworkSettingError.bind(e) }
    }

    deinit { close(fd) }

    func send(_ data: Data, to ip: String, port: UInt16 = NetworkSetting.port) {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, ip, &addr.sin_addr)
        data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(fd, bytes.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// Next datagram, or nil after the 200 ms receive timeout.
    func receive() -> (data: Data, from: String)? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var addr = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
        }
        guard count > 0 else { return nil }
        return (Data(buffer[0..<count]), String(cString: inet_ntoa(addr.sin_addr)))
    }
}

enum NetworkSettingError: LocalizedError {
    case socket(Int32), bind(Int32)

    var errorDescription: String? {
        switch self {
        case .socket(let e): return "Could not open a UDP socket (\(String(cString: strerror(e))))"
        case .bind(let e): return "Could not listen on UDP port 52380 (\(String(cString: strerror(e)))). Is the Sony RM-IP Setup Tool or another app using it?"
        }
    }
}
