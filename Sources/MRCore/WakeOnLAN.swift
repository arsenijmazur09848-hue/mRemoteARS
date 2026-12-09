// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import Foundation
import Network

// MARK: - Per-connection settings

extension MRNGNode {
    /// Wake-on-LAN settings live in confCons.xml as attributes of our own, like the jump
    /// host: the serializer writes unknown attributes back untouched and mRemoteNG ignores
    /// them (saving the file from mRemoteNG on Windows drops them).
    public static let wakeMACAttribute = "ARSWakeMAC"
    public static let wakeBroadcastAttribute = "ARSWakeBroadcast"
    public static let wakeOnConnectAttribute = "ARSWakeOnConnect"

    /// The network card's MAC address as typed, or "".
    public var wakeMAC: String { attributes[MRNGNode.wakeMACAttribute] ?? "" }
    /// Where the magic packet goes: a broadcast address, or a host/IP for waking across the
    /// internet through a router forwarding UDP. "" means 255.255.255.255.
    public var wakeBroadcast: String { attributes[MRNGNode.wakeBroadcastAttribute] ?? "" }
    /// Wake the machine (and wait for it) before every connect.
    public var wakeOnConnect: Bool { attributes[MRNGNode.wakeOnConnectAttribute] == "True" }

    /// The parsed MAC when one is set and valid.
    public var wakeMACBytes: [UInt8]? { WakeOnLAN.parseMAC(wakeMAC) }
}

// MARK: - Magic packet

public enum WakeOnLAN {
    public static let defaultBroadcast = "255.255.255.255"
    /// The ports WOL listeners use; the packet goes to both.
    public static let ports: [UInt16] = [9, 7]

    public enum Failure: Error, Equatable {
        case badMAC
        case cannotResolve(String)
        case socket(Int32)
    }

    /// "AA:BB:CC:DD:EE:FF", "aa-bb-cc-dd-ee-ff", "aabb.ccdd.eeff" or "AABBCCDDEEFF".
    public static func parseMAC(_ text: String) -> [UInt8]? {
        let hex = text.filter { !":-. \t".contains($0) }
        guard hex.count == 12, hex.allSatisfy(\.isHexDigit) else { return nil }
        var bytes: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        return bytes
    }

    /// "AA:BB:CC:DD:EE:FF".
    public static func format(_ mac: [UInt8]) -> String {
        mac.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// Six 0xFF bytes, then the MAC sixteen times: 102 bytes.
    public static func magicPacket(_ mac: [UInt8]) -> [UInt8] {
        precondition(mac.count == 6)
        return [UInt8](repeating: 0xFF, count: 6) + Array([[UInt8]](repeating: mac, count: 16).joined())
    }

    /// Sends the magic packet over UDP to `target` (broadcast address, IP or host name) on
    /// ports 9 and 7, `repeats` times each: it is a single unacknowledged datagram, and a
    /// sleeping card can miss one.
    public static func send(mac: [UInt8], to target: String = defaultBroadcast, repeats: Int = 3) throws {
        guard mac.count == 6 else { throw Failure.badMAC }
        let host = target.trimmingCharacters(in: .whitespaces).isEmpty ? defaultBroadcast
            : target.trimmingCharacters(in: .whitespaces)
        guard let address = ipv4(host) else { throw Failure.cannotResolve(host) }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw Failure.socket(errno) }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))

        let packet = magicPacket(mac)
        var lastError: Int32 = 0, sent = 0
        for _ in 0..<max(1, repeats) {
            for port in ports {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                addr.sin_addr = address
                let n = packet.withUnsafeBytes { buf in
                    withUnsafePointer(to: &addr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                if n < 0 { lastError = errno } else { sent += 1 }
            }
        }
        if sent == 0 { throw Failure.socket(lastError) }
    }

    /// The IPv4 address of a dotted quad or a host name.
    static func ipv4(_ host: String) -> in_addr? {
        var addr = in_addr()
        if inet_pton(AF_INET, host, &addr) == 1 { return addr }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(result) }
        guard let sa = first.pointee.ai_addr else { return nil }
        return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
    }

    // MARK: - Is it up yet?

    /// True once a TCP connection to host:port succeeds within `timeout` seconds: the
    /// machine is awake and the service (RDP, sshd) is listening.
    public static func isListening(host: String, port: Int, timeout: TimeInterval) async -> Bool {
        guard !host.isEmpty, let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        let queue = DispatchQueue(label: "mRemoteARS.wol.probe")
        return await withCheckedContinuation { continuation in
            let done = Once()
            let finish: @Sendable (Bool) -> Void = { ok in
                guard done.claim() else { return }
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: ok)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                case .waiting: break     // no route / refused for now: keep waiting until the timeout
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    /// The MAC the Mac's ARP table holds for a host on the same network (it must be on and
    /// have been talked to recently: call after a successful `isListening`). nil when the
    /// host is behind a router, which is where ARP stops.
    public static func lookupMAC(host: String) -> String? {
        guard let addr = ipv4(host) else { return nil }
        var a = addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &a, &buf, socklen_t(buf.count)) != nil else { return nil }
        let ip = String(cString: buf)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
        process.arguments = ["-n", ip]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        process.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        // "? (192.168.1.20) at 1c:2b:3a:4d:5e:6f on en0 ifscope [ethernet]"
        guard let at = out.range(of: " at ") else { return nil }
        let token = out[at.upperBound...].prefix { !$0.isWhitespace }
        // arp drops leading zeros ("1c:2:3a…"): pad each part before parsing.
        let parts = token.split(separator: ":").map { $0.count == 1 ? "0" + $0 : String($0) }
        guard parts.count == 6, let mac = parseMAC(parts.joined()) else { return nil }
        return format(mac)
    }
}

/// A flag that can be claimed once, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
