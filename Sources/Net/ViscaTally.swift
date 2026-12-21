import Darwin
import Foundation

/// Lights the cameras' own tally lamps over VISCA over IP (UDP 52381):
/// red on program, green on preview.
///
///   red    8x 01 7E 01 0A 00 0p FF   (p: 2 on, 3 off)
///   green  8x 01 7E 04 1A 00 0p FF
///
/// A Sony camera turns a lamp off when it hasn't heard "on" for 15 s, so lamps
/// that are on are sent again every 10 s. The camera only follows this with
/// Tally Control set to External in its menu (FR7: Technical › Tally ›
/// Tally Control).
///
/// Everything goes out from one UDP socket, so `localPort` tells the RM-IP500
/// listener which captured packets are our own.
final class ViscaTally: @unchecked Sendable {
    enum Lamp: Equatable { case program, preview, off }

    private let fd: Int32
    private(set) var localPort: UInt16 = 0
    private let lock = NSLock()
    private var sequence: [String: UInt32] = [:]
    private var state: [String: Lamp] = [:]

    init?() {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { close(fd); return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        localPort = UInt16(bigEndian: local.sin_port)
    }

    deinit { close(fd) }

    /// Sets the lamps of the camera at `ip`. Sends only when the state changes;
    /// `refresh()` repeats the lamps that are on.
    func set(_ lamp: Lamp, for ip: String) {
        lock.lock()
        let old = state[ip]
        state[ip] = lamp
        let first = sequence[ip] == nil
        lock.unlock()
        guard old != lamp else { return }
        if first { reset(ip) }
        send(lamp, to: ip, includingOff: true)
    }

    /// Repeats "on" for every lamp that is on, before the camera's 15 s timeout.
    func refresh() {
        lock.lock()
        let lit = state.filter { $0.value != .off }
        lock.unlock()
        for (ip, lamp) in lit { send(lamp, to: ip, includingOff: false) }
    }

    /// Both lamps off on every camera we lit, and forget them (also on quit).
    func releaseAll() {
        lock.lock()
        let ips = Array(state.keys)
        state = [:]
        lock.unlock()
        for ip in ips { send(.off, to: ip, includingOff: true) }
    }

    /// Lamps off for cameras no longer in use (removed from the table).
    func forget(except keep: Set<String>) {
        lock.lock()
        let gone = state.keys.filter { !keep.contains($0) }
        for ip in gone { state[ip] = nil }
        lock.unlock()
        for ip in gone { send(.off, to: ip, includingOff: true) }
    }

    private func send(_ lamp: Lamp, to ip: String, includingOff: Bool) {
        let red = lamp == .program, green = lamp == .preview
        if red || includingOff { command([0x81, 0x01, 0x7E, 0x01, 0x0A, 0x00, red ? 0x02 : 0x03, 0xFF], to: ip) }
        if green || includingOff { command([0x81, 0x01, 0x7E, 0x04, 0x1A, 0x00, green ? 0x02 : 0x03, 0xFF], to: ip) }
    }

    /// VISCA over IP: payload type 01 00 (command), length, sequence number, payload.
    private func command(_ payload: [UInt8], to ip: String) {
        lock.lock()
        let seq = (sequence[ip] ?? 0) &+ 1
        sequence[ip] = seq
        lock.unlock()
        var packet: [UInt8] = [0x01, 0x00, 0x00, UInt8(payload.count)]
        packet += [UInt8(seq >> 24), UInt8((seq >> 16) & 0xFF), UInt8((seq >> 8) & 0xFF), UInt8(seq & 0xFF)]
        packet += payload
        transmit(packet, to: ip)
    }

    /// Control "reset": the camera starts our sequence numbers from 1 again.
    private func reset(_ ip: String) {
        lock.lock()
        sequence[ip] = 0
        lock.unlock()
        transmit([0x02, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x01], to: ip)
    }

    private func transmit(_ bytes: [UInt8], to ip: String) {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(52381).bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return }
        bytes.withUnsafeBytes { raw in
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(fd, raw.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
