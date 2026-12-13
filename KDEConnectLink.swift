import Foundation
import Security

// What this Mac says about itself to KDE Connect devices. Built on the main actor and handed to the link threads.
struct KDEMe: @unchecked Sendable {
    static let protocolVersion = 8

    let deviceID: String
    let name: String
    let type: String
    let identity: SecIdentity
    let certificate: Data
    var tcpPort: UInt16
    var incoming: [String]
    var outgoing: [String]

    func identityBody(target: (id: String, version: Int)? = nil) -> [String: Any] {
        var body: [String: Any] = [
            "deviceId": deviceID, "deviceName": name, "deviceType": type, "protocolVersion": Self.protocolVersion,
            "incomingCapabilities": incoming, "outgoingCapabilities": outgoing, "tcpPort": Int(tcpPort),
        ]
        if let target {
            body["targetDeviceId"] = target.id
            body["targetProtocolVersion"] = target.version
        }
        return body
    }
}

enum KDEPacket {
    // Other computers pair through Gremlin's own link, so only phones and tablets are offered.
    static func handheld(_ type: Any?) -> Bool {
        ["phone", "tablet"].contains(type as? String)
    }

    static func encode(_ type: String, _ body: [String: Any], payload: KDEPayload? = nil) -> Data {
        var packet: [String: Any] = ["id": Int(Date().timeIntervalSince1970 * 1000), "type": type, "body": body]
        if let payload {
            packet["payloadSize"] = payload.size
            packet["payloadTransferInfo"] = ["port": Int(payload.port)]
        }
        var data = (try? JSONSerialization.data(withJSONObject: packet)) ?? Data()
        data.append(0x0A)
        return data
    }

    static func decode(_ line: Data) -> (type: String, body: [String: Any], payload: KDEPayload?)? {
        guard let packet = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = packet["type"] as? String else { return nil }
        var payload: KDEPayload?
        // The protocol's own share example calls it payloadInfo.
        let info = (packet["payloadTransferInfo"] ?? packet["payloadInfo"]) as? [String: Any]
        if let size = (packet["payloadSize"] as? NSNumber)?.int64Value, size >= 0,
           let port = (info?["port"] as? NSNumber)?.intValue, (1...65535).contains(port) {
            payload = KDEPayload(size: size, port: UInt16(port))
        }
        return (type, packet["body"] as? [String: Any] ?? [:], payload)
    }

    static func validID(_ id: String) -> Bool {
        (32...38).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    /// Names are shown to the user, so the characters the protocol rules out are dropped.
    static func cleanName(_ name: String) -> String {
        let banned = Set("\"',;:.!?()[]<>")
        let cleaned = String(name.filter { !banned.contains($0) }.prefix(32)).trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Device" : cleaned
    }
}

/// Bytes a device offers alongside a packet: it listens on `port` and sends `size` bytes to whoever connects.
struct KDEPayload: Sendable {
    let size: Int64
    let port: UInt16
}

struct KDEError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// One TLS connection to a device. KDE Connect starts each connection with a plaintext identity line, then upgrades
// it to TLS with the side that opened the TCP connection acting as the TLS server. Network.framework can't start TLS
// on an open connection, let alone with those roles, so this is BSD sockets and SecureTransport.
final class KDELink: @unchecked Sendable {
    let deviceID: String
    let address: String
    let certificate: Data
    // Set from the identity the device sends once TLS is up, before the link leaves the handshake.
    private(set) var name = ""
    private(set) var type = "phone"
    private(set) var incoming: [String] = []
    private(set) var outgoing: [String] = []

    private let fd: Int32
    private let context: SSLContext
    private let connection: UnsafeMutablePointer<Int32>
    private let lock = NSLock()
    private var closed = false
    private var buffer = Data()

    private init(fd: Int32, context: SSLContext, connection: UnsafeMutablePointer<Int32>, deviceID: String, address: String, certificate: Data) {
        self.fd = fd
        self.context = context
        self.connection = connection
        self.deviceID = deviceID
        self.address = address
        self.certificate = certificate
    }

    private func adopt(_ identity: [String: Any]) {
        name = KDEPacket.cleanName(identity["deviceName"] as? String ?? "")
        type = identity["deviceType"] as? String ?? "phone"
        incoming = identity["incomingCapabilities"] as? [String] ?? []
        outgoing = identity["outgoingCapabilities"] as? [String] ?? []
    }

    deinit {
        connection.deallocate()
    }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    @discardableResult
    func send(_ type: String, _ body: [String: Any], payload: KDEPayload? = nil) -> Bool {
        let data = KDEPacket.encode(type, body, payload: payload)
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return false }
        return data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                var written = 0
                let status = SSLWrite(context, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, &written)
                offset += written
                if status != noErr && status != errSSLWouldBlock { return false }
            }
            return true
        }
    }

    /// Reads packets until the connection ends. Runs on the link's own thread.
    func read(_ packet: (Data) -> Void) {
        while let line = readLine() { packet(line) }
        close()
    }

    func close() {
        lock.lock()
        guard !closed else { return lock.unlock() }
        closed = true
        lock.unlock()
        // Shutting the socket down first unblocks the read thread, which may be inside SSLRead.
        shutdown(fd, SHUT_RDWR)
        SSLClose(context)
        Darwin.close(fd)
    }

    private func readLine() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 16384)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                if line.isEmpty { continue }
                return line
            }
            // A device has no business sending a line this long.
            if buffer.count > 8 << 20 { return nil }
            var count = 0
            let status = SSLRead(context, &chunk, chunk.count, &count)
            if count > 0 { buffer.append(contentsOf: chunk[0..<count]) }
            if status != noErr && status != errSSLWouldBlock && count == 0 { return nil }
        }
    }

    // MARK: Handshakes

    /// "Device A" in the protocol: this Mac heard the device's UDP announcement, so it connects and is the TLS server.
    static func connect(to address: String, port: UInt16, me: KDEMe, peer: (id: String, version: Int), pinned: Data?) throws -> KDELink {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw KDEError("no socket") }
        do {
            prepare(fd)
            try connectWithTimeout(fd, address: address, port: port, seconds: 5)
            try writeAll(fd, KDEPacket.encode("kdeconnect.identity", me.identityBody(target: peer)))
            return try establish(fd, server: true, address: address, me: me, expected: peer, pinned: pinned)
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    /// "Device B": the device connected and sends its identity in plain text first, and this Mac is the TLS client.
    static func accept(_ fd: Int32, from address: String, me: KDEMe, pinned: (String) -> Data?) throws -> KDELink {
        do {
            prepare(fd)
            guard let (type, body, _) = KDEPacket.decode(try readPlainLine(fd)), type == "kdeconnect.identity",
                  let id = body["deviceId"] as? String, KDEPacket.validID(id) else { throw KDEError("didn't start with an identity") }
            if let target = body["targetDeviceId"] as? String, target != me.deviceID { throw KDEError("was looking for another device") }
            let version = body["protocolVersion"] as? Int ?? 7
            return try establish(fd, server: false, address: address, me: me, expected: (id, version), pinned: pinned(id))
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    private static func establish(_ fd: Int32, server: Bool, address: String, me: KDEMe, expected: (id: String, version: Int), pinned: Data?) throws -> KDELink {
        let (context, connection, certificate) = try handshake(fd, server: server, me: me, expected: expected.id, pinned: pinned)
        let link = KDELink(fd: fd, context: context, connection: connection, deviceID: expected.id, address: address, certificate: certificate)
        guard link.send("kdeconnect.identity", me.identityBody()),
              let line = link.readLine(), let (type, body, _) = KDEPacket.decode(line), type == "kdeconnect.identity" else {
            link.close()
            throw KDEError("didn't say who it is after TLS")
        }
        guard body["deviceId"] as? String == expected.id, body["protocolVersion"] as? Int ?? 7 == expected.version else {
            link.close()
            throw KDEError("said it's someone else after TLS")
        }
        setReadTimeout(fd, seconds: 0)
        link.adopt(body)
        return link
    }

    /// Fetches a payload into `file`. The device listens and this Mac connects as the TLS client; no identities are
    /// sent on a payload connection, so the pinned certificate is all that says who's on the other end.
    static func fetch(_ payload: KDEPayload, from address: String, deviceID: String, pinned: Data, me: KDEMe,
                      into file: FileHandle, progress: (Int64) -> Bool) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw KDEError("no socket") }
        defer { Darwin.close(fd) }
        prepare(fd)
        try connectWithTimeout(fd, address: address, port: payload.port, seconds: 10)
        let (context, connection, _) = try handshake(fd, server: false, me: me, expected: deviceID, pinned: pinned)
        defer {
            SSLClose(context)
            connection.deallocate()
        }
        var chunk = [UInt8](repeating: 0, count: 1 << 18)
        var received: Int64 = 0
        while received < payload.size {
            var count = 0
            let status = SSLRead(context, &chunk, min(chunk.count, Int(payload.size - received)), &count)
            if count > 0 {
                try file.write(contentsOf: Data(chunk[0..<count]))
                received += Int64(count)
                guard progress(received) else { throw KDEError("stopped") }
            } else if status != noErr && status != errSSLWouldBlock {
                throw KDEError("the device stopped sending at \(received) of \(payload.size) bytes (\(status))")
            }
        }
    }

    /// Opens a port for a payload in the range the protocol sets aside for them.
    static func listenForPayload() throws -> (fd: Int32, port: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw KDEError("no socket") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        guard let port = (UInt16(1739)...1764).first(where: { KDESockets.bind(fd, port: $0) }), listen(fd, 1) == 0 else {
            Darwin.close(fd)
            throw KDEError("no free port in 1739–1764")
        }
        return (fd, port)
    }

    /// Hands a payload to the device that comes for it on `listener`, which this closes. The device connects, so this
    /// Mac is the TLS server.
    static func serve(_ listener: Int32, size: Int64, deviceID: String, pinned: Data, me: KDEMe,
                      from file: FileHandle, progress: (Int64) -> Bool) throws {
        var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let ready = poll(&poller, 1, 60_000)
        let fd = ready == 1 ? Darwin.accept(listener, nil, nil) : -1
        Darwin.close(listener)
        guard fd >= 0 else { throw KDEError("the device didn't come for the file") }
        defer { Darwin.close(fd) }
        prepare(fd)
        let (context, connection, _) = try handshake(fd, server: true, me: me, expected: deviceID, pinned: pinned)
        defer {
            SSLClose(context)
            connection.deallocate()
        }
        var sent: Int64 = 0
        while sent < size {
            guard let chunk = try file.read(upToCount: Int(min(1 << 18, size - sent))), !chunk.isEmpty else {
                throw KDEError("the file got shorter while it was being sent")
            }
            try chunk.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    var written = 0
                    let status = SSLWrite(context, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, &written)
                    offset += written
                    if status != noErr && status != errSSLWouldBlock && written == 0 {
                        throw KDEError("the device stopped taking it at \(sent + Int64(offset)) of \(size) bytes (\(status))")
                    }
                }
            }
            sent += Int64(chunk.count)
            guard progress(sent) else { throw KDEError("stopped") }
        }
        // The device reads until the stream ends rather than counting bytes, so this ends it, then waits for the device
        // to hang up: closing with its reply unread would reset the connection and could cut off the last bytes.
        SSLClose(context)
        shutdown(fd, SHUT_WR)
        var scrap = [UInt8](repeating: 0, count: 4096)
        while Darwin.read(fd, &scrap, scrap.count) > 0 {}
    }

    private static func handshake(_ fd: Int32, server: Bool, me: KDEMe, expected: String, pinned: Data?) throws
        -> (SSLContext, UnsafeMutablePointer<Int32>, Data) {
        let connection = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
        connection.pointee = fd
        guard let context = SSLCreateContext(nil, server ? .serverSide : .clientSide, .streamType) else {
            connection.deallocate()
            throw KDEError("no TLS context")
        }
        SSLSetIOFuncs(context, tlsRead, tlsWrite)
        SSLSetConnection(context, UnsafeRawPointer(connection))
        SSLSetCertificate(context, [me.identity] as CFArray)
        SSLSetProtocolVersionMin(context, .tlsProtocol12)
        // Devices use self-signed certificates, so the handshake stops where it would check them and this checks
        // the pin instead.
        if server {
            SSLSetClientSideAuthenticate(context, .alwaysAuthenticate)
            SSLSetSessionOption(context, .breakOnClientAuth, true)
        } else {
            SSLSetSessionOption(context, .breakOnServerAuth, true)
        }
        var status: OSStatus
        repeat { status = SSLHandshake(context) } while status == errSSLPeerAuthCompleted || status == errSSLWouldBlock
        var trust: SecTrust?
        SSLCopyPeerTrust(context, &trust)
        guard status == noErr, let trust, let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let peer = chain.first else {
            SSLClose(context)
            connection.deallocate()
            throw KDEError(status == noErr ? "sent no certificate" : "TLS failed (\(status))")
        }
        let certificate = SecCertificateCopyData(peer) as Data
        let commonName: String? = {
            var name: CFString?
            SecCertificateCopyCommonName(peer, &name)
            return name as String?
        }()
        guard pinned == nil || pinned == certificate, commonName == expected else {
            SSLClose(context)
            connection.deallocate()
            throw KDEError(commonName == expected ? "its certificate isn't the one it paired with" : "its certificate is for another device")
        }
        return (context, connection, certificate)
    }

    // MARK: Sockets

    private static func prepare(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, socklen_t(MemoryLayout<Int32>.size))
        // A device that went away without closing, like a phone leaving Wi-Fi, shows as away in about 35 seconds.
        var idle: Int32 = 20, interval: Int32 = 5, count: Int32 = 3
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &interval, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &count, socklen_t(MemoryLayout<Int32>.size))
        setReadTimeout(fd, seconds: 10)
    }

    private static func setReadTimeout(_ fd: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func connectWithTimeout(_ fd: Int32, address: String, port: UInt16, seconds: Int) throws {
        var target = KDESockets.address(address, port: port)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let result = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if result != 0 {
            guard errno == EINPROGRESS else { throw KDEError("couldn't connect (\(errno))") }
            var poller = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&poller, 1, Int32(seconds * 1000)) == 1 else { throw KDEError("didn't answer") }
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
            guard error == 0 else { throw KDEError("couldn't connect (\(error))") }
        }
        _ = fcntl(fd, F_SETFL, flags)
    }

    private static func readPlainLine(_ fd: Int32) throws -> Data {
        var line = Data()
        var byte: UInt8 = 0
        while line.count < 65536 {
            guard Darwin.read(fd, &byte, 1) == 1 else { throw KDEError("hung up before saying who it is") }
            if byte == 0x0A { return line }
            line.append(byte)
        }
        throw KDEError("sent too long an identity")
    }

    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard written > 0 else { throw KDEError("hung up") }
                offset += written
            }
        }
    }
}

private func tlsRead(_ connection: SSLConnectionRef, _ data: UnsafeMutableRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
    let fd = connection.load(as: Int32.self)
    let wanted = length.pointee
    var got = 0
    while got < wanted {
        let count = Darwin.read(fd, data.advanced(by: got), wanted - got)
        if count > 0 {
            got += count
            continue
        }
        if count < 0 && errno == EINTR { continue }
        length.pointee = got
        return count == 0 ? errSSLClosedGraceful : errSSLClosedAbort
    }
    length.pointee = got
    return noErr
}

private func tlsWrite(_ connection: SSLConnectionRef, _ data: UnsafeRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
    let fd = connection.load(as: Int32.self)
    let wanted = length.pointee
    var sent = 0
    while sent < wanted {
        let count = Darwin.write(fd, data.advanced(by: sent), wanted - sent)
        if count > 0 {
            sent += count
            continue
        }
        if count < 0 && errno == EINTR { continue }
        length.pointee = sent
        return errSSLClosedAbort
    }
    length.pointee = sent
    return noErr
}

enum KDESockets {
    static let port: UInt16 = 1716

    static func address(_ ip: String, port: UInt16) -> sockaddr_in {
        sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: port.bigEndian,
                    sin_addr: in_addr(s_addr: inet_addr(ip)), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    }

    static func bind(_ fd: Int32, port: UInt16) -> Bool {
        var local = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: port.bigEndian,
                                sin_addr: in_addr(s_addr: INADDR_ANY), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        return withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    static func ip(of address: sockaddr_in) -> String {
        String(cString: inet_ntoa(address.sin_addr))
    }

    /// IPv4 only: KDE Connect on Android announces and listens on IPv4.
    static func resolve(_ host: String) -> String? {
        if inet_addr(host) != INADDR_NONE { return host }
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil,
                             ai_addr: nil, ai_next: nil)
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &found) == 0, let first = found else { return nil }
        defer { freeaddrinfo(found) }
        return first.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ip(of: $0.pointee) }
    }

    /// Tailscale hands out addresses in 100.64.0.0/10.
    static func isTailnet(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }
}
