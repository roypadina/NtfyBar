import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

@MainActor enum PublishWindow {
    private static var window: NSWindow?

    static func show(model: AppModel, files: [URL] = [], skippedFolders: Bool = false) {
        _ = model.publishDraft.addFiles(files, skippedFolders: skippedFolders)
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: PublishView(model: model, engine: model.engine, draft: model.publishDraft)))
            w.title = localized("Publish")
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 500, height: 560))
            w.center()
            window = w
        }
        if let window { AccessoryWindows.shared.show(window) }
    }
}

@MainActor @Observable
final class PublishDraft {
    static var folderNotice: String { localized("Couldn't send: folders can't be sent. Zip it first.") }

    struct Attachment: Identifiable {
        let id = UUID()
        let url: URL
    }

    struct Batch {
        let text: String
        let files: [Attachment]
        let title: String
        let tags: String
        let priority: Int
        var items: [Outgoing] { (text.isEmpty ? [] : [.text(text)]) + files.map { .file($0.url) } }
    }

    var topicId: UUID?
    private(set) var commandTopic = false
    private var lastSent: Batch?
    var title: String
    var tags = ""
    var priority = 3
    var message: String
    var files: [Attachment]
    var status = ""
    var failed = false
    var sending = false

    init(title: String, message: String = "", files: [URL] = []) {
        self.title = title
        self.message = message
        self.files = files.map { Attachment(url: $0) }
    }

    var text: String { message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : message }
    var batch: Batch { Batch(text: text, files: files, title: title, tags: tags, priority: priority) }

    func isEmpty(defaultTitle: String) -> Bool {
        message.isEmpty && files.isEmpty && (title == defaultTitle || title == lastSent?.title)
            && (tags.isEmpty || tags == lastSent?.tags) && (priority == 3 || priority == lastSent?.priority)
    }

    func prepareCommandTopic(_ id: UUID?) {
        topicId = id
        commandTopic = true
    }

    /// A message that has its topic never moves to another one by itself: the user picks a new one.
    func selectDefaultTopic(_ preferred: UUID?, enabled: [UUID]) {
        guard !commandTopic, !enabled.contains(where: { $0 == topicId }), topicId == nil || (message.isEmpty && files.isEmpty) else { return }
        topicId = preferred ?? enabled.first
    }

    var stored: Drafts.Publish? {
        guard !message.isEmpty || !files.isEmpty else { return nil }
        return .init(message: message, files: files.map { $0.url.path }, title: title, tags: tags, priority: priority, topicId: topicId, commandTopic: commandTopic ? true : nil)
    }

    func restore(_ saved: Drafts.Publish) {
        (topicId, title, tags, priority, message) = (saved.topicId, saved.title, saved.tags, saved.priority, saved.message)
        commandTopic = saved.commandTopic == true
        files = saved.files.map { Attachment(url: URL(fileURLWithPath: $0)) }
    }

    func addFiles(_ urls: [URL], skippedFolders: Bool = false) -> Bool {
        let count = files.count
        for url in urls where url.isFileURL && !files.contains(where: { $0.url == url }) {
            files.append(Attachment(url: url))
        }
        if skippedFolders {
            status = Self.folderNotice
            failed = true
        }
        return files.count > count
    }

    func send(using model: AppModel) {
        let batch = batch
        guard !sending, let topicId, model.engine.config.topic(topicId)?.enabled == true, !batch.items.isEmpty else { return }
        let tags = batch.tags.split(separator: ",").map(String.init)
        sending = true
        failed = false
        status = localized("Sending…")
        model.engine.performPending {
            let result = await model.send(batch.items, topicId: topicId, title: batch.title, tags: tags, priority: batch.priority, excludingDataFiles: true) { self.remove(batch, sent: $0) }
            self.finish(batch, result: result)
        }
    }

    func finish(_ batch: Batch, result: (ok: Bool, text: String, sent: Int)) {
        sending = false
        failed = !result.ok
        status = result.text
        remove(batch, sent: result.sent)
        if result.ok {
            lastSent = Batch(text: "", files: [], title: batch.title, tags: batch.tags, priority: batch.priority)
            if message.isEmpty && files.isEmpty { commandTopic = false }
        }
        removed = 0
    }

    /// How many of the running batch's items are out of the draft.
    @ObservationIgnored private var removed = 0

    /// Called after each message, so that a quit in the middle keeps only the rest.
    func remove(_ batch: Batch, sent: Int) {
        let hasText = !batch.text.isEmpty
        // Continued on a new line: only the sent beginning goes. "hi" changed to "history" is a new text and stays.
        if hasText, removed == 0, sent > 0, message.hasPrefix(batch.text) {
            let rest = message.dropFirst(batch.text.count)
            if rest.first?.isWhitespace != false { message = String(rest.drop(while: \.isNewline)) }
        }
        let sentFiles = Set(batch.files.prefix(max(0, sent - (hasText ? 1 : 0))).map(\.id))
        files.removeAll { sentFiles.contains($0.id) }
        removed = max(removed, sent)
    }
}

/// Compose one send to one topic: the message goes first, then each file as its own message.
struct PublishView: View {
    let model: AppModel
    let engine: Engine
    @State private var draft: PublishDraft

    init(model: AppModel, engine: Engine, message: String = "", files: [URL] = []) {
        self.init(model: model, engine: engine, draft: PublishDraft(title: engine.config.publish.title, message: message, files: files))
    }

    init(model: AppModel, engine: Engine, draft: PublishDraft) {
        self.model = model
        self.engine = engine
        _draft = State(initialValue: draft)
    }

    private var topics: [TopicConfig] { engine.config.topics.filter(\.enabled) }

    var body: some View {
        @Bindable var draft = draft
        Form {
            Section {
                Picker("Topic", selection: $draft.topicId) {
                    if topics.isEmpty {
                        Text("No topics — add one in Settings").tag(draft.topicId)
                    } else if !topics.contains(where: { $0.id == draft.topicId }) {
                        Text("Select a topic").tag(draft.topicId)
                    }
                    ForEach(topics) { t in Text(t.localizedLabel).tag(Optional(t.id)) }
                }
                TextField("Title", text: $draft.title)
                TextField("Tags", text: $draft.tags, prompt: example(localized("extra, comma-separated"))).multilineTextAlignment(.trailing)
                Picker("Priority", selection: $draft.priority) {
                    ForEach(1...5, id: \.self) { p in Text("\(p) · \(PopupContent.priorityInfo(p).word)").tag(p) }
                }
            }
            Section("Message") {
                TextEditor(text: $draft.message)
                    .font(.body).scrollContentBackground(.hidden)
                    .frame(minHeight: 110)
                    .accessibilityLabel("Message")
            }
            Section {
                if draft.files.isEmpty {
                    Text("Drop files here, or Add…").foregroundStyle(Theme.look.secondaryInk)
                }
                ForEach(draft.files) { file in
                    let url = file.url
                    HStack {
                        Image(systemName: "doc")
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button { draft.files.removeAll { $0.id == file.id } } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(url.lastPathComponent)")
                    }
                }
            } header: {
                HStack {
                    Text("Files")
                    Spacer()
                    Button("Add…", action: addFiles)
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text(draft.status).foregroundStyle(draft.failed ? Theme.look.tone(.fix).ink : Theme.look.secondaryInk).lineLimit(2)
                Spacer()
                Button("Send") { draft.send(using: model) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .pdButton(.filled, tip: localized("Send to the topic (⌘↩)"))
                    .disabled(draft.sending || !topics.contains(where: { $0.id == draft.topicId }) || (draft.text.isEmpty && draft.files.isEmpty))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
        .windowLook()
        .frame(minWidth: 440, minHeight: 500)
        // shortcut: a file dropped onto the Message box lands in its NSTextView as a path; drop on the rest of the window. Upgrade with an AppKit text view if that bites.
        .dropDestination(for: URL.self) { urls, _ in
            draft.addFiles(urls)
        }
        .onAppear {
            draft.selectDefaultTopic(model.lastPublishTopic?.id, enabled: topics.map(\.id))
        }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            _ = draft.addFiles(panel.urls)
        }
    }
}
