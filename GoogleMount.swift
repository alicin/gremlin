import Foundation

struct GoogleMountError: Error {
    let message: String
    var signIn = false
}

// Google Drive goes through the rclone that install.sh puts in the app, serving SFTP on its stdin and stdout, so it
// mounts through the same NFS server as an SSH drive. Only one runs at a time: two on one cache can corrupt it.
final class RcloneDrive: @unchecked Sendable {
    static let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/rclone").path
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Gremlin/rclone")
    private static var socket: String { folder.appendingPathComponent("rc.sock").path }
    private static let gate = NSLock()
    nonisolated(unsafe) private static var current: SFTPClient?

    private struct Credentials {
        let client: GoogleClient
        let refresh: String
    }

    private let readOnly: Bool
    private let lock = NSLock()
    private var credentials: Credentials?

    init(readOnly: Bool) {
        self.readOnly = readOnly
    }

    // Checked before anything mounts, so a refused sign-in or no network is a message on the card, not a hung Finder.
    func prepare() async throws {
        guard FileManager.default.isExecutableFile(atPath: Self.executable) else {
            throw GoogleMountError(message: "Gremlin's copy of rclone is missing. Run install.sh again.")
        }
        guard let client = GoogleAccount.client(), let refresh = GoogleAccount.refreshToken() else {
            throw GoogleMountError(message: "Sign in to Google in Settings to mount your Drive.", signIn: true)
        }
        let tokens: GoogleTokens
        do {
            tokens = try await GoogleTokenEndpoint.request(
                ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": client.id, "client_secret": client.secret])
        } catch let error as DriveError {
            throw error.signedOut ? Self.signedOut : GoogleMountError(message: error.message, signIn: true)
        } catch is URLError {
            throw GoogleMountError(message: "Couldn't reach Google. Gremlin tries again when the network comes back.")
        }
        guard tokens.accessToken != nil else { throw Self.signedOut }
        guard tokens.reachesWholeDrive else {
            throw GoogleMountError(message: "Gremlin's Google sign-in only reaches the files it made. Sign in again in Settings to mount your whole Drive.",
                                   signIn: true)
        }
        lock.withLock { credentials = Credentials(client: client, refresh: refresh) }
    }

    private static let signedOut = GoogleMountError(message: "Google signed Gremlin out. Sign in again in Settings.", signIn: true)

    func launch() -> SFTPClient {
        Self.gate.withLock {
            if let previous = Self.current {
                previous.terminate()
                if !previous.waitForExit(timeout: 10) { Log.write("Google Drive: the last rclone is still running") }
            }
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            chmod(Self.folder.path, 0o700)
            unlink(Self.socket)
            let client = SFTPClient(executable: Self.executable, arguments: arguments(), environment: environment())
            Self.current = client
            return client
        }
    }

    // --config "" keeps rclone off the user's own rclone.conf, and the remote lives only in this environment.
    private func arguments() -> [String] {
        [
            "serve", "sftp", "--stdio", "--config", "", "gremlin:",
            "--vfs-cache-mode", "full", "--cache-dir", Self.folder.path, "--vfs-cache-max-size", "20G", "--vfs-cache-max-age", "720h",
            // An exported Doc has no size until it's downloaded, so over NFS it would read as empty. A link has one.
            "--drive-export-formats", "webloc",
            "--poll-interval", "30s",
            // Short, so a dropped network fails a read in seconds instead of holding Finder.
            "--contimeout", "10s", "--timeout", "30s", "--low-level-retries", "3",
            "--rc", "--rc-addr", "unix://" + Self.socket, "--rc-no-auth",
            "--log-level", "NOTICE",
        ] + (readOnly ? ["--read-only"] : [])
    }

    // rclone names its cache after a hash of these settings, so they must be the same every launch, or files still
    // waiting to upload are left in the last launch's cache. So no access token: rclone fetches its own.
    private func environment() -> [String: String] {
        var environment = ["HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(), "PATH": "/usr/bin:/bin"]
        guard let credentials = lock.withLock({ credentials }) else { return environment }
        let token = ["access_token": "", "token_type": "Bearer", "refresh_token": credentials.refresh, "expiry": "2000-01-01T00:00:00Z"]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = (try? encoder.encode(token)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        environment["RCLONE_CONFIG_GREMLIN_TYPE"] = "drive"
        environment["RCLONE_CONFIG_GREMLIN_SCOPE"] = "drive"
        environment["RCLONE_CONFIG_GREMLIN_CLIENT_ID"] = credentials.client.id
        environment["RCLONE_CONFIG_GREMLIN_CLIENT_SECRET"] = credentials.client.secret
        environment["RCLONE_CONFIG_GREMLIN_TOKEN"] = json
        return environment
    }

    /// Saved files still on their way to Google, or nil when rclone isn't answering.
    static func pendingUploads() async -> Int? {
        struct Stats: Decodable {
            struct Cache: Decodable {
                let uploadsInProgress: Int?
                let uploadsQueued: Int?
            }
            let diskCache: Cache?
        }
        guard let output = await rc("vfs/stats"), let stats = try? JSONDecoder().decode(Stats.self, from: output),
              let cache = stats.diskCache else { return nil }
        return (cache.uploadsInProgress ?? 0) + (cache.uploadsQueued ?? 0)
    }

    /// Files saved under an earlier sign-in that never reached Google. A new sign-in changes the cache's name, so the
    /// rclone running now can't see them.
    static func leftBehind() async -> Int {
        struct Listing: Decodable { let vfses: [String] }
        guard let output = await rc("vfs/list"), let listing = try? JSONDecoder().decode(Listing.self, from: output),
              let current = listing.vfses.first?.split(separator: ":").first.map(String.init) else { return 0 }
        let meta = folder.appendingPathComponent("vfsMeta")
        let manager = FileManager.default
        var count = 0
        for name in (try? manager.contentsOfDirectory(atPath: meta.path)) ?? [] where name != current && name.hasPrefix("gremlin") {
            let files = manager.enumerator(at: meta.appendingPathComponent(name), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard let data = try? Data(contentsOf: file),
                      let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any], item["Dirty"] as? Bool == true else { continue }
                count += 1
            }
        }
        return count
    }

    private static func rc(_ command: String) async -> Data? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["rc", "--config", "", "--unix-socket", socket, "--timeout", "5s", command]
            process.environment = ["HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: process.terminationStatus == 0 ? data : nil)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }

    static func explain(_ message: String) -> (text: String, signIn: Bool) {
        let line = message.split(whereSeparator: \.isNewline).last.map(String.init) ?? message
        if line.contains("invalid_grant") { return (signedOut.message, true) }
        if line.contains("invalid_client") || line.contains("unauthorized_client") {
            return ("Google didn't accept Gremlin's client ID and secret. Check them in Settings.", true)
        }
        if ["no such host", "network is unreachable", "dial tcp", "i/o timeout", "connection refused"].contains(where: line.contains) {
            return ("Couldn't reach Google. Files already here still open, and the rest come back with the network.", false)
        }
        if line.contains("accessNotConfigured") { return ("The Google Drive API isn't turned on for this Google Cloud project.", false) }
        return (line.trimmingCharacters(in: .whitespaces), false)
    }
}
