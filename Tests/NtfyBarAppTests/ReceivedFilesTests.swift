import AppKit
import NtfyBarCore
import UserNotifications
import XCTest
@testable import NtfyBarApp

final class ReceivedFilesTests: QACase {
    @MainActor
    func testSentRowMenuAndTopicSearch() throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Notes", "Home server"])
        defer { app.close() }
        var sent = app.add("outgoing", body: "hello\nnext line", store: false)
        sent.sent = true
        sent.read = true
        sent.ntfy.title = app.engine.config.publish.title
        let row = HistoryRow(message: sent, label: "Notes", senderName: app.engine.config.publish.title)
        XCTAssertTrue(row.spoken.contains("sent from here"))
        XCTAssertEqual(row.rowTitle, "hello")
        XCTAssertEqual(app.model.recentTitle(sent), "Sent · Notes · hello")
        sent.ntfy.title = "Photo update"
        XCTAssertEqual(app.model.recentTitle(sent), "Sent · Notes · Photo update")
        sent.ntfy.title = app.engine.config.publish.title
        sent.ntfy.message = ""
        sent.ntfy.attachment = NtfyAttachment(name: "photo.jpg")
        XCTAssertEqual(sent.displayTitle(senderName: app.engine.config.publish.title), "photo.jpg")
        XCTAssertFalse(app.list().menu(sent).items.contains { $0.title == "Mark Unread" || $0.title == "Mark Read" })

        app.add("notes", topic: 0)
        let ordinary = app.add("home", topic: 1)
        XCTAssertTrue(app.list().menu(ordinary).items.contains { $0.title == "Mark Read" })
        let list = app.list()
        list.filter.text = "HOME SERVER"
        XCTAssertEqual(list.messages.map(\.ntfy.id), ["home"])
        XCTAssertEqual(list.unread, 1)
        XCTAssertTrue(try JSONDecoder().decode(HistoryFilter.self, from: JSONEncoder().encode(list.scope)).matchingTopicIds.isEmpty)
        XCTAssertEqual(app.engine.history.markRead(matching: list.scope).count, 1)
        list.filter.topicId = app.topics[0].id
        XCTAssertTrue(list.messages.isEmpty)
    }

    @MainActor
    func testRecentSubmenusAndDownloadsEntry() async throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Notes"])
        defer { app.close() }
        let plain = app.add("plain")
        var link = app.add("link", store: false)
        link.ntfy.click = "https://example.com"
        link.raw = String(decoding: try JSONEncoder().encode(link.ntfy), as: UTF8.self)
        app.engine.history.insert(link)
        var picture = app.add("picture", store: false)
        picture.ntfy.attachment = NtfyAttachment(name: "photo.png", url: "https://example.com/photo.png")
        picture.raw = String(decoding: try JSONEncoder().encode(picture.ntfy), as: UTF8.self)
        app.engine.history.insert(picture)
        app.engine.refreshCounters()
        let file = try png("photo")
        var fetched = 0
        app.model.performer.fetchAttachment = { _, _, _ in fetched += 1; return file }
        let menu = StatusItem.makeMenu(app.model)
        XCTAssertEqual(menu.items[try XCTUnwrap(menu.items.firstIndex { $0.title == "History…" }) + 1].title, "Open Downloads")
        let recent = try XCTUnwrap(menu.item(withTitle: "Recent")?.submenu)
        XCTAssertEqual(recent.item(withTitle: app.model.recentTitle(plain))?.submenu?.items.map(\.title), ["Copy", "Copy for Agent", "Open"])
        for message in [link, picture] {
            XCTAssertEqual(recent.item(withTitle: app.model.recentTitle(message))?.submenu?.items.map(\.title),
                           ["Copy", "Copy for Agent", "Open", "Show Its Popup Again"])
        }
        let copy = try XCTUnwrap(recent.item(withTitle: app.model.recentTitle(picture))?.submenu?.item(withTitle: "Copy"))
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(copy.action), to: copy.target, from: copy))
        let copied = await qaEventually { app.model.performer.savedFile(id: picture.id) == file && app.pasteboard.types?.contains(.fileURL) == true }
        XCTAssertTrue(copied)
        XCTAssertEqual(fetched, 1)
        XCTAssertTrue(app.posted.isEmpty)
    }

    @MainActor
    func testDeferredNoticesSharedDownloadBurstAndPicture() async throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Notes"]) { $0.downloadDir = self.sandbox.path }
        defer { app.close() }
        let file = try png("photo")
        let performer = app.model.performer
        var requests: [(UNNotificationRequest, [UNNotificationAction], String?)] = []
        app.model.notifier.requestSink = { requests.append(($0, $1, $2)) }
        let gate = Gate()
        var fetched = 0
        performer.fetchAttachment = { _, _, dir in
            XCTAssertEqual(dir.path, self.sandbox.path)
            fetched += 1
            if fetched == 1 { await gate.wait() }
            return file
        }
        let first = attachment(in: app, id: "one")
        let state = app.list().state(first)
        let download = PopupContent.Button(id: "download", label: "Download", action: .attachment(copy: false))
        performer.perform([.attachment(first, copyAfterSec: nil), .notify(first, label: "Notes"), .notify(first, label: "Notes")])
        performer.handle(download, in: state)
        let started = await qaEventually { gate.release != nil }
        XCTAssertTrue(started)
        XCTAssertTrue(requests.isEmpty)
        XCTAssertNil(state.picture)
        gate.release?()
        let saved = await qaEventually { requests.count == 1 && state.picture != nil && state.flashed == "download" }
        XCTAssertTrue(saved)
        XCTAssertEqual(fetched, 1)
        let single = try XCTUnwrap(requests.first)
        XCTAssertTrue(single.0.identifier.hasPrefix("file-"))
        XCTAssertEqual(single.0.content.categoryIdentifier, Notifier.fileCategory)
        XCTAssertEqual(single.0.content.title, "Title one")
        XCTAssertEqual(single.0.content.body, "photo.png saved")
        XCTAssertNotNil(single.0.content.sound)
        XCTAssertEqual(single.0.content.userInfo["path"] as? String, file.path)
        XCTAssertEqual(single.1.map(\.title), ["Open", "Open folder"])
        XCTAssertEqual(state.content.attachment?.label, "photo.png")
        XCTAssertEqual(state.picture?.width, 800)
        XCTAssertEqual(Notifier.fileTarget(action: "open", category: Notifier.fileCategory, path: file.path), .file(file))
        XCTAssertNil(Notifier.fileTarget(action: "open", category: Notifier.fileCategory, path: sandbox.appendingPathComponent("missing.png").path))

        let second = attachment(in: app, id: "two")
        performer.perform([.notify(second, label: "Notes"), .attachment(second, copyAfterSec: 0)])
        let combined = await qaEventually { requests.count == 2 }
        XCTAssertTrue(combined)
        let burst = try XCTUnwrap(requests.last)
        XCTAssertTrue(burst.0.identifier.hasPrefix("files-"))
        XCTAssertEqual(burst.2, single.0.identifier)
        XCTAssertEqual(burst.0.content.categoryIdentifier, Notifier.filesCategory)
        XCTAssertEqual(burst.0.content.title, "2 files saved")
        XCTAssertEqual(burst.0.content.body, "The last one is on the clipboard.")
        XCTAssertNil(burst.0.content.sound)
        XCTAssertEqual(burst.1.map(\.title), ["Open folder"])
        XCTAssertEqual(Notifier.fileTarget(action: UNNotificationDefaultActionIdentifier, category: Notifier.filesCategory,
                                           path: burst.0.content.userInfo["path"] as? String), .folder(file.deletingLastPathComponent()))
        XCTAssertNotNil(app.pasteboard.data(forType: .tiff))
    }

    @MainActor
    func testFailureReasonsAndPopupOnlyFailure() async throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Notes"])
        defer { app.close() }
        let performer = app.model.performer
        let m = attachment(in: app, id: "failure")
        for (failure, reason) in [(AttachmentFile.DownloadError.http(404), "attachment expired on the server"),
                                  (.http(410), "attachment expired on the server"), (.tooLarge, "attachment too large, not downloaded"),
                                  (.http(401), "download not allowed (HTTP 401)"), (.http(403), "download not allowed (HTTP 403)"),
                                  (.http(500), "download failed")] {
            app.clearPosted()
            performer.fetchAttachment = { _, _, _ in throw failure }
            performer.perform([.attachment(m, copyAfterSec: nil), .notify(m, label: "Notes")])
            let posted = await qaEventually { !app.posted.isEmpty }
            XCTAssertTrue(posted)
            XCTAssertEqual(app.posted.map(\.body), ["Body failure\nphoto.png: \(reason)"])
        }
        app.clearPosted()
        let state = app.list().state(m)
        let button = PopupContent.Button(id: "download", label: "Download", action: .attachment(copy: false))
        performer.perform([.attachment(m, copyAfterSec: nil)])
        let shown = await qaEventually { state.failed == "attach-download" }  // without a click
        XCTAssertTrue(shown)
        performer.handle(button, in: state)
        let failed = await qaEventually { state.failed == "download" }
        XCTAssertTrue(failed)
        XCTAssertTrue(app.posted.isEmpty)
    }

    @MainActor
    func testCopyClaimAndEffectPairingByMessageID() async throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Notes"])
        defer { app.close() }
        let first = attachment(in: app, id: "one")
        let second = attachment(in: app, id: "two")
        let third = attachment(in: app, id: "three")
        let ordinary = app.add("ordinary")
        let file = try png("photo")
        var fetched = 0
        app.model.performer.fetchAttachment = { _, _, _ in fetched += 1; return file }
        app.model.performer.perform([.attachment(first, copyAfterSec: 0), .notify(first, label: "Notes")])
        let copied = await qaEventually { app.posted.count == 1 }
        XCTAssertTrue(copied)
        XCTAssertEqual(app.posted.first?.body, "photo.png saved and copied")
        XCTAssertTrue(app.engine.claimCopy(for: third))
        app.model.performer.perform([.notify(second, label: "Notes"), .attachment(second, copyAfterSec: 0),
                                     .attachment(third, copyAfterSec: nil), .notify(ordinary, label: "Notes"),
                                     .notify(ordinary, label: "Notes")])
        let finished = await qaEventually { app.posted.count == 3 && fetched == 3 }
        XCTAssertTrue(finished)
        XCTAssertEqual(app.posted.map(\.title), ["Title one", "Title ordinary", "2 files saved"])
        XCTAssertEqual(app.posted.last?.body, "")
    }

    @MainActor
    func testRendererIncludesSentMessagesAndSavedPicture() throws {
        let store = ConfigStore(directory: sandbox.appendingPathComponent("demo"))
        try DemoData.write(to: store)
        let history = try HistoryStore(url: store.historyURL)
        XCTAssertEqual(history.recent(limit: 10).filter(\.sent).count, 1)
        XCTAssertEqual(history.message(topicId: DemoData.home, id: DemoData.pictureID)?.ntfy.attachment?.name, "photo.png")
        XCTAssertNotNil(PopupPicture.load(store.directory.appendingPathComponent("photo.png")))
        let renderDir = ProcessInfo.processInfo.environment["NTFYBAR_EXTRAS_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
        let dir = renderDir ?? sandbox
        let menus = dir.appendingPathComponent("menus.txt")
        XCTAssertTrue(Renderer.run("--render-menus", to: menus))
        let contents = try String(contentsOf: menus, encoding: .utf8)
        XCTAssertTrue(contents.contains("Sent · Home server · Thanks for the update."))
        XCTAssertTrue(contents.contains("History…\nOpen Downloads"))
        guard renderDir != nil else { return }
        XCTAssertTrue(Renderer.run("--render-panel", to: dir.appendingPathComponent("panel.png")))
        XCTAssertTrue(Renderer.run("--render-history", to: dir.appendingPathComponent("history.png")))
        XCTAssertTrue(Renderer.run("--render-popups", to: dir.appendingPathComponent("popups")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("popups/saved-picture.png").path))
    }

    @MainActor
    func testMutePauseAndQuitWhileLoading() async throws {
        for mode in ["mute", "pause", "quit"] {
            let app = try QAApp(sandbox: sandbox, topics: ["Notes"]) { $0.servers = [] }
            defer { app.close() }
            let file = try png(mode)
            let m = attachment(in: app, id: mode)
            let gate = Gate()
            app.model.performer.fetchAttachment = { _, _, _ in await gate.wait(); return file }
            app.model.performer.perform([.notify(m, label: "Notes"), .attachment(m, copyAfterSec: nil)])
            let started = await qaEventually { gate.release != nil }
            XCTAssertTrue(started)
            if mode == "quit" {
                app.engine.endPendingDownloads()
                app.model.performer.flushFileNotices()
                app.model.performer.flushFileNotices()
            } else {
                try app.engine.update {
                    if mode == "pause" { $0.pausedUntil = .distantFuture }
                    else { $0.topics[0].mutedUntil = .distantFuture }
                }
            }
            gate.release?()
            _ = app.engine.beginTermination()
            await app.engine.finishTermination()
            XCTAssertEqual(app.posted.map(\.body), mode == "quit" ? ["Body quit"] : [])
        }
    }

    @MainActor
    func testPictureRejectsMissingInvalidAndOversizedFiles() throws {
        let invalid = sandbox.appendingPathComponent("other.png")
        XCTAssertNil(PopupPicture.load(invalid))
        try Data("Example".utf8).write(to: invalid)
        XCTAssertNil(PopupPicture.load(invalid))
        let bytes = try png("bytes")
        let handle = try FileHandle(forWritingTo: bytes)
        try handle.truncate(atOffset: 8 * 1024 * 1024 + 1)
        try handle.close()
        XCTAssertNil(PopupPicture.load(bytes))
        XCTAssertNil(PopupPicture.load(try png("pixels", width: 5000, height: 5000)))
    }

    @MainActor
    private func attachment(in app: QAApp, id: String) -> Message {
        var m = app.add(id, store: false)
        m.ntfy.attachment = NtfyAttachment(name: "photo.png", url: "https://example.com/photo.png", type: "image/png")
        m.raw = String(decoding: try! JSONEncoder().encode(m.ntfy), as: UTF8.self)
        app.engine.history.insert(m)
        return m
    }

    private func png(_ name: String, width: Int = 1000, height: Int = 2) throws -> URL {
        let file = sandbox.appendingPathComponent(name + ".png")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                    bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false, isPlanar: false,
                                                    colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0))
        memset(try XCTUnwrap(bitmap.bitmapData), 128, bitmap.bytesPerRow * height)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
        return file
    }

    @MainActor
    private final class Gate {
        var release: (() -> Void)?
        func wait() async { await withCheckedContinuation { continuation in release = { continuation.resume() } } }
    }
}
