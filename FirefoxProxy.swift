import Foundation

struct FirefoxProxyState: Equatable {
    struct Exit: Equatable {
        var ip: String
        var country: String

        var place: String { Locale.current.localizedString(forRegionCode: country) ?? country }
    }

    var servers: [String] = []
    var current: String?
    var exit: Exit?
    var exitChecked = false
    var unavailable: String?
}

// Firefox alone goes out through wireproxy, a userspace WireGuard client behind a SOCKS proxy on 127.0.0.1:1080, and the
// WGConfig line in its config picks the server. The wg-firefox-*.conf files hold private keys, so only their names are read.
enum FirefoxProxy {
    static let label = "com.ali.wireproxy"
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    static let binary = home.appending(path: ".local/bin/wireproxy").path
    static let folder = home.appending(path: ".config/wireproxy")
    static let config = folder.appending(path: "wireproxy.conf")
    static let agent = home.appending(path: "Library/LaunchAgents/\(label).plist")
    private static var domain: String { "gui/\(getuid())" }
    private static var service: String { "\(domain)/\(label)" }

    static func title(of server: String) -> String {
        switch server {
        case "null": "Germany (nullsector)"
        case "ca": "Canada (Toronto)"
        default: server
        }
    }

    static func read() -> FirefoxProxyState {
        var state = FirefoxProxyState()
        let files = FileManager.default
        if !files.isExecutableFile(atPath: binary) {
            state.unavailable = "wireproxy isn't installed"
        } else if !files.fileExists(atPath: config.path) {
            state.unavailable = "wireproxy.conf is missing"
        } else if !files.fileExists(atPath: agent.path) {
            state.unavailable = "wireproxy's LaunchAgent is missing"
        }
        guard state.unavailable == nil else { return state }
        state.servers = ((try? files.contentsOfDirectory(atPath: folder.path)) ?? [])
            .compactMap(serverName(in:))
            .sorted { title(of: $0).localizedStandardCompare(title(of: $1)) == .orderedAscending }
        if let text = try? String(contentsOf: config, encoding: .utf8) {
            let lines = text.components(separatedBy: "\n")
            state.current = wgConfigIndex(lines).flatMap { serverName(in: value(of: lines[$0])) }
        }
        return state
    }

    /// Points wireproxy at `server` and restarts it. Whenever wireproxy rejects the config or can't reach the internet
    /// through the new server, the old WGConfig line goes back, so the previous server keeps running.
    static func use(_ server: String) async -> (exit: FirefoxProxyState.Exit?, problem: String?) {
        let target = folder.appending(path: "wg-firefox-\(server).conf").path
        guard FileManager.default.fileExists(atPath: target) else { return (nil, "\(title(of: server)) is no longer in ~/.config/wireproxy.") }
        let old: String
        do { old = try String(contentsOf: config, encoding: .utf8) } catch { return (nil, "Couldn't read wireproxy.conf: \(error.localizedDescription)") }
        var lines = old.components(separatedBy: "\n")
        guard let index = wgConfigIndex(lines) else { return (nil, "wireproxy.conf has no WGConfig line.") }
        let previous = serverName(in: value(of: lines[index])).map(title(of:)) ?? "the previous server"
        lines[index] = "WGConfig = \(target)"
        do { try write(lines.joined(separator: "\n")) } catch { return (nil, "Couldn't write wireproxy.conf: \(error.localizedDescription)") }

        let check = await Command.run(binary, ["-n", "-c", config.path])
        guard check.ok else {
            try? write(old)
            // wireproxy's message can quote the server file, private key included, so it isn't shown.
            return (nil, "wireproxy rejected the config for \(title(of: server)). Firefox stays on \(previous).")
        }
        await restart()
        if let exit = await trace() { return (exit, nil) }

        try? write(old)
        await restart()
        return (await trace(), "Firefox couldn't reach the internet through \(title(of: server)), so it's back on \(previous).")
    }

    static func trace(attempts: Int = 3) async -> FirefoxProxyState.Exit? {
        for attempt in 0..<attempts {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1.5)) }
            let result = await Command.run("/usr/bin/curl", ["-s", "-m", "10", "--socks5-hostname", "127.0.0.1:1080",
                                                             "https://www.cloudflare.com/cdn-cgi/trace"], timeout: 15)
            guard result.ok else { continue }
            var fields: [String: String] = [:]
            for line in result.output.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1)
                if parts.count == 2 { fields[String(parts[0])] = String(parts[1]) }
            }
            if let ip = fields["ip"], let country = fields["loc"] { return .init(ip: ip, country: country) }
        }
        return nil
    }

    /// Brings wireproxy back if it's not running, loading (and enabling) its LaunchAgent when it was taken out.
    /// Returns what it did, or nil when wireproxy was already running.
    static func keepRunning() async -> String? {
        let printed = await Command.run("/bin/launchctl", ["print", service])
        if printed.ok {
            if printed.output.contains("state = running") { return nil }
            let kick = await Command.run("/bin/launchctl", ["kickstart", service])
            return kick.ok ? "Started wireproxy, which had stopped" : "Couldn't start wireproxy: \(Command.firstLine(kick.output))"
        }
        _ = await Command.run("/bin/launchctl", ["enable", service])
        let boot = await Command.run("/bin/launchctl", ["bootstrap", domain, agent.path])
        return boot.ok ? "Loaded wireproxy's LaunchAgent, which wasn't loaded" : "Couldn't load wireproxy's LaunchAgent: \(Command.firstLine(boot.output))"
    }

    private static func restart() async {
        let result = await Command.run("/bin/launchctl", ["kickstart", "-k", service])
        if !result.ok { Log.write("Restarting wireproxy failed: \(Command.firstLine(result.output))") }
    }

    private static func serverName(in path: String) -> String? {
        let file = (path as NSString).lastPathComponent
        guard file.hasPrefix("wg-firefox-"), file.hasSuffix(".conf"), file.count > 16 else { return nil }
        return String(file.dropFirst(11).dropLast(5))
    }

    private static func wgConfigIndex(_ lines: [String]) -> Int? {
        lines.firstIndex { line in
            let parts = line.split(separator: "=", maxSplits: 1)
            return parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces) == "WGConfig"
        }
    }

    private static func value(of line: String) -> String {
        line.split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    }

    // Written beside the config and renamed over it, so wireproxy never sees half a file and the mode stays 0600.
    private static func write(_ text: String) throws {
        let temp = folder.appending(path: ".wireproxy.conf.\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, config.path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }
}
