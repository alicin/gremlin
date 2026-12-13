import AppKit
import UserNotifications

/// Files to and from phones. What a phone shares lands in Downloads, its links go through Links and its text goes on
/// the clipboard; files dropped on the paw or the shelf go to the phone.
@MainActor
final class PhoneFiles: NSObject, ObservableObject {
    struct Transfer: Equatable {
        var device: String
        var name: String
        var done: Int64
        var total: Int64
        var files: Int
        var received: Int
    }

    /// Shares coming in now, by device.
    @Published private(set) var transfers: [String: Transfer] = [:]
    /// Files going out now, by device.
    @Published private(set) var outgoing: [String: Transfer] = [:]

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
    private var queues: [String: Task<Void, Never>] = [:]

    private static let revealKey = "gremlinReveal"

    init(phones: KDEConnect, links: Links, clipboard: PhoneClipboard) {
        self.phones = phones
        self.links = links
        self.clipboard = clipboard
    }

    func start() {
        let types = ["kdeconnect.share.request", "kdeconnect.share.request.update"]
        phones.declare(incoming: types, outgoing: types)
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
        transfers[id] = Transfer(device: phones.name(of: id), name: name, done: batch.done, total: max(batch.total, batch.done),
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

    // MARK: Sending

    /// Sends to the one phone that's connected, or asks which when there are several, with a menu under `view`.
    func send(_ urls: [URL], near view: NSView?) {
        let online = phones.pairedOnline
        guard !urls.isEmpty else { return }
        guard let first = online.first else {
            return notify("No phone is connected", "Open KDE Connect on the phone, on the same Wi-Fi or on Tailscale.")
        }
        guard online.count > 1, let view else { return send(urls, to: first.id) }
        let menu = NSMenu()
        menu.addItem(withTitle: urls.count == 1 ? "Send “\(urls[0].lastPathComponent)” to" : "Send \(urls.count) files to", action: nil, keyEquivalent: "")
            .isEnabled = false
        for phone in online {
            let item = MenuAction(title: phone.name) { [weak self] in self?.send(urls, to: phone.id) }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    /// Sends files to a phone one after another, after anything still going to it.
    func send(_ urls: [URL], to id: String) {
        let previous = queues[id]
        queues[id] = Task { [weak self] in
            await previous?.value
            await self?.deliver(urls, to: id)
        }
    }

    private func deliver(_ urls: [URL], to id: String) async {
        let to = phones.name(of: id)
        var files: [(url: URL, size: Int64, attributes: [FileAttributeKey: Any])] = []
        var skipped: [String] = []
        for url in Self.expand(urls) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular else {
                skipped.append(url.lastPathComponent)
                continue
            }
            files.append((url, (attributes[.size] as? NSNumber)?.int64Value ?? 0, attributes))
        }
        if !skipped.isEmpty { Log.write("KDE Connect: not sending \(skipped.joined(separator: ", ")), which aren't plain files") }
        guard !files.isEmpty else {
            return notify("Nothing to send to \(to)", "Apps and other packages don't go as they are. Compress them first.")
        }
        guard phones.accepts("kdeconnect.share.request", id) else {
            return notify("\(to) isn't taking files", "Check that KDE Connect is connected on the phone and its Share plugin is on.")
        }
        let total = files.reduce(0) { $0 + $1.size }
        phones.send("kdeconnect.share.request.update", ["numberOfFiles": files.count, "totalPayloadSize": total], to: id)
        outgoing[id] = Transfer(device: to, name: files[0].url.lastPathComponent, done: 0, total: total, files: files.count, received: 0)
        Log.write("KDE Connect: sending \(files.count) file\(files.count == 1 ? "" : "s"), \(total) bytes, to \(to)")

        var done: Int64 = 0
        var sent: [String] = []
        var failure: (name: String, error: Error)?
        for file in files {
            outgoing[id]?.name = file.url.lastPathComponent
            var body: [String: Any] = ["filename": file.url.lastPathComponent, "numberOfFiles": files.count, "totalPayloadSize": total, "open": false]
            if let date = file.attributes[.modificationDate] as? Date { body["lastModified"] = Int(date.timeIntervalSince1970 * 1000) }
            if let date = file.attributes[.creationDate] as? Date { body["creationTime"] = Int(date.timeIntervalSince1970 * 1000) }
            let before = done
            do {
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                try await phones.offer("kdeconnect.share.request", body, size: file.size, from: handle, to: id) { [weak self] bytes in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.sending(id, bytes: before + bytes) }
                    }
                    return true
                }
            } catch {
                failure = (file.url.lastPathComponent, error)
                break
            }
            done += file.size
            sent.append(file.url.lastPathComponent)
            outgoing[id]?.done = done
            outgoing[id]?.received = sent.count
        }
        outgoing[id] = nil
        if let failure {
            Log.write("KDE Connect: couldn't send \(failure.name) to \(to): \(failure.error)")
            let rest = sent.isEmpty ? "" : " \(sent.count) of \(files.count) went before it."
            notify("Couldn't send \(failure.name) to \(to)", "\(failure.error).\(rest)")
        } else {
            Log.write("KDE Connect: sent \(sent.joined(separator: ", ")) to \(to)")
            notify(sent.count == 1 ? "Sent \(sent[0]) to \(to)" : "Sent \(sent.count) files to \(to)", "It's in the phone's Downloads.")
        }
    }

    /// A folder sends the files in it, since the phone puts everything in one Downloads folder. Hidden files are left out,
    /// and an app or other package is left whole for the caller to skip.
    private static func expand(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        for url in urls.map({ $0.resolvingSymlinksInPath() }) {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            guard values?.isDirectory == true, values?.isPackage != true,
                  let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
                result.append(url)
                continue
            }
            let inside = walker.compactMap { $0 as? URL }
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            result += inside.isEmpty ? [url] : inside
        }
        return result
    }

    private func sending(_ id: String, bytes: Int64) {
        guard outgoing[id] != nil else { return }
        if let last = lastShown["out-" + id], Date().timeIntervalSince(last) < 0.25 { return }
        lastShown["out-" + id] = Date()
        outgoing[id]?.done = max(outgoing[id]?.done ?? 0, bytes)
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

private final class MenuAction: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(chosen), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func chosen() { run() }
}

/// Files dropped on the paw go to the phone. The status item's window takes drags for its button.
@MainActor
final class PawDrop: NSObject, NSWindowDelegate, NSDraggingDestination {
    weak var button: NSStatusBarButton?
    private let dropped: ([URL]) -> Void

    init(dropped: @escaping ([URL]) -> Void) {
        self.dropped = dropped
    }

    private static func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Self.files(sender).isEmpty else { return [] }
        button?.highlight(true)
        return .copy
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        button?.highlight(false)
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        let urls = Self.files(sender)
        guard !urls.isEmpty else { return false }
        dropped(urls)
        return true
    }
}

/// Answers the Services menu: links go to Links, and files to the phone.
@MainActor
final class ServicesProvider: NSObject {
    private let links: Links
    private let files: PhoneFiles

    init(links: Links, files: PhoneFiles) {
        self.links = links
        self.files = files
    }

    @objc func openLinks(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        links.openLinks(pasteboard, userData: userData, error: error)
    }

    @objc func sendToPhone(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else {
            error.pointee = "There are no files in the selection."
            return
        }
        files.send(urls, near: nil)
    }
}
