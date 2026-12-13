import AppKit
import UserNotifications

/// What a phone shares to this Mac: files land in Downloads, links go through Links, and text goes on the clipboard.
@MainActor
final class PhoneFiles: NSObject, ObservableObject {
    struct Transfer: Equatable {
        var from: String
        var name: String
        var done: Int64
        var total: Int64
        var files: Int
        var received: Int
    }

    /// Shares coming in now, by device.
    @Published private(set) var transfers: [String: Transfer] = [:]

    private struct Batch {
        var expected = 1
        var total: Int64 = 0
        var done: Int64 = 0
        var saved: [URL] = []
        var failed: [String] = []
        var running = 0
    }

    private let phones: KDEConnect
    private let links: Links
    private let clipboard: PhoneClipboard
    private var batches: [String: Batch] = [:]
    private var lastShown: [String: Date] = [:]

    private static let revealKey = "gremlinReveal"

    init(phones: KDEConnect, links: Links, clipboard: PhoneClipboard) {
        self.phones = phones
        self.links = links
        self.clipboard = clipboard
    }

    func start() {
        phones.declare(incoming: ["kdeconnect.share.request", "kdeconnect.share.request.update"])
        phones.on("kdeconnect.share.request", withPayload: { [weak self] id, body, payload in
            self?.received(body, payload: payload, from: id)
        })
        phones.on("kdeconnect.share.request.update") { [weak self] id, body in
            self?.announced(body, from: id)
        }
        UNUserNotificationCenter.current().delegate = self
    }

    private func received(_ body: [String: Any], payload: KDEPayload?, from id: String) {
        if let filename = body["filename"] as? String, let payload {
            announced(body, from: id)
            Task { await save(filename, body: body, payload: payload, from: id) }
        } else if let link = (body["url"] as? String).flatMap(URL.init(string:)) {
            Log.write("KDE Connect: \(phones.name(of: id)) shared a link to \(link.host ?? "somewhere")")
            links.receiveFromPhone([link])
        } else if let text = body["text"] as? String, !text.isEmpty {
            Log.write("KDE Connect: \(phones.name(of: id)) shared \(text.count) characters of text")
            clipboard.put(text)
            notify("Text from \(phones.name(of: id)) is on the clipboard", text.count > 120 ? String(text.prefix(120)) + "…" : text)
        }
    }

    /// Phones say how many files a share has, and how big it is, before and with each file.
    private func announced(_ body: [String: Any], from id: String) {
        var batch = batches[id] ?? Batch()
        if let count = (body["numberOfFiles"] as? NSNumber)?.intValue, count > 0 { batch.expected = max(count, batch.saved.count + batch.failed.count + batch.running) }
        if let total = (body["totalPayloadSize"] as? NSNumber)?.int64Value, total > 0 { batch.total = total }
        batches[id] = batch
    }

    private func save(_ filename: String, body: [String: Any], payload: KDEPayload, from id: String) async {
        let name = Self.safeName(filename)
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let partial = downloads.appendingPathComponent(".\(name).\(UUID().uuidString.prefix(8)).gremlin-part")
        batches[id, default: Batch()].running += 1
        if batches[id]?.total == 0 { batches[id]?.total = payload.size }
        let before = batches[id]?.done ?? 0
        show(id, name: name)
        Log.write("KDE Connect: receiving \(name), \(payload.size) bytes, from \(phones.name(of: id))")

        var result: Result<URL, Error>
        do {
            guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw KDEError("couldn't write to Downloads") }
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            try await phones.fetch(payload, from: id, into: handle) { [weak self] bytes in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.progress(id, name: name, bytes: before + bytes) }
                }
                return true
            }
            let final = Self.unique(downloads.appendingPathComponent(name))
            try FileManager.default.moveItem(at: partial, to: final)
            Self.stamp(final, body: body)
            result = .success(final)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            result = .failure(error)
        }

        var batch = batches[id] ?? Batch()
        batch.running -= 1
        batch.done = before + payload.size
        switch result {
        case .success(let url):
            batch.saved.append(url)
            Log.write("KDE Connect: saved \(url.lastPathComponent)")
        case .failure(let error):
            batch.failed.append(name)
            Log.write("KDE Connect: couldn't receive \(name): \(error)")
        }
        batches[id] = batch
        if batch.running == 0 && batch.saved.count + batch.failed.count >= batch.expected {
            finish(id, batch)
        } else {
            show(id, name: name)
        }
    }

    private func show(_ id: String, name: String) {
        guard let batch = batches[id] else { return }
        transfers[id] = Transfer(from: phones.name(of: id), name: name, done: batch.done, total: max(batch.total, batch.done),
                                 files: batch.expected, received: batch.saved.count + batch.failed.count)
    }

    private func progress(_ id: String, name: String, bytes: Int64) {
        guard var batch = batches[id] else { return }
        batch.done = max(batch.done, bytes)
        batches[id] = batch
        // Redrawing for every chunk of a large video would keep the page busy.
        if let last = lastShown[id], Date().timeIntervalSince(last) < 0.25 { return }
        lastShown[id] = Date()
        show(id, name: name)
    }

    private func finish(_ id: String, _ batch: Batch) {
        batches[id] = nil
        transfers[id] = nil
        let from = phones.name(of: id)
        if !batch.saved.isEmpty {
            let title = batch.saved.count == 1 ? "\(batch.saved[0].lastPathComponent) from \(from)" : "\(batch.saved.count) files from \(from)"
            notify(title, "In Downloads. Click to show it in Finder.", reveal: batch.saved)
        }
        if !batch.failed.isEmpty {
            notify("\(batch.failed.count == 1 ? batch.failed[0] : "\(batch.failed.count) files") didn't arrive from \(from)",
                   "The phone stopped sending. Share again to retry.")
        }
    }

    private func notify(_ title: String, _ body: String, reveal: [URL] = []) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if !reveal.isEmpty { content.userInfo = [Self.revealKey: reveal.map(\.path)] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Files

    /// A phone picks the name, so it can't point outside Downloads or hide the file.
    static func safeName(_ filename: String) -> String {
        var name = (filename as NSString).lastPathComponent
            .replacingOccurrences(of: ":", with: "-")
            .filter { !$0.isNewline && $0 != "\0" }
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "From the phone" : String(name.prefix(200))
    }

    static func unique(_ url: URL) -> URL {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        for n in 2... {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            if !manager.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }

    /// Keeps the phone's dates, and marks the file as downloaded so Gatekeeper checks it before it runs.
    private static func stamp(_ url: URL, body: [String: Any]) {
        var attributes: [FileAttributeKey: Any] = [:]
        if let ms = (body["lastModified"] as? NSNumber)?.doubleValue, ms > 0 { attributes[.modificationDate] = Date(timeIntervalSince1970: ms / 1000) }
        if let ms = (body["creationTime"] as? NSNumber)?.doubleValue, ms > 0 { attributes[.creationDate] = Date(timeIntervalSince1970: ms / 1000) }
        if !attributes.isEmpty { try? FileManager.default.setAttributes(attributes, ofItemAtPath: url.path) }
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Gremlin", kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        var target = url
        try? target.setResourceValues(values)
    }
}

extension PhoneFiles: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let paths = response.notification.request.content.userInfo[Self.revealKey] as? [String] else { return }
        let urls = paths.map(URL.init(fileURLWithPath:)).filter { FileManager.default.fileExists(atPath: $0.path) }
        await MainActor.run {
            if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        }
    }
}
