import Foundation

public struct Drafts: Codable {
    public struct Publish: Codable {
        public var message: String
        public var files: [String]
        public var title: String
        public var tags: String
        public var priority: Int
        public var topicId: UUID?
        public var commandTopic: Bool?

        public init(message: String, files: [String], title: String, tags: String, priority: Int, topicId: UUID?, commandTopic: Bool? = nil) {
            (self.message, self.files, self.title, self.tags, self.priority, self.topicId) = (message, files, title, tags, priority, topicId)
            self.commandTopic = commandTopic
        }
    }

    /// Only read, once: 1.16.3 left an unsent report here. Now the form keeps it (`FeedbackDraft`).
    public struct Report: Codable {
        public var title: String
        public var details: String

        public init(title: String, details: String) { (self.title, self.details) = (title, details) }
    }

    public struct RuleEdit: Codable {
        public var base: Rule
        public var draft: Rule

        public init(base: Rule, draft: Rule) { (self.base, self.draft) = (base, draft) }
    }

    public struct TopicEdit: Codable {
        public var base: TopicConfig
        public var draft: TopicConfig
        public var custom: Bool
        public var importantPriority: Int?
        public var commandOn: Bool

        public init(base: TopicConfig, draft: TopicConfig, custom: Bool, importantPriority: Int?, commandOn: Bool) {
            (self.base, self.draft, self.custom, self.importantPriority, self.commandOn) = (base, draft, custom, importantPriority, commandOn)
        }
    }

    public struct ServerEdit: Codable {
        public var id: UUID
        public var url: String?
        public var authType: String?
        public var user: String?

        public init(id: UUID, url: String?, authType: String?, user: String?) {
            (self.id, self.url, self.authType, self.user) = (id, url, authType, user)
        }
    }

    public struct Selection<Edit: Codable>: Codable {
        public var existing: Edit?
        public var new: Edit?
        public var selected: UUID?
        public var beforeNew: UUID?

        public init(existing: Edit?, new: Edit?, selected: UUID?, beforeNew: UUID?) {
            (self.existing, self.new, self.selected, self.beforeNew) = (existing, new, selected, beforeNew)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(existing: c.value(.existing, nil), new: c.value(.new, nil),
                      selected: c.value(.selected, nil), beforeNew: c.value(.beforeNew, nil))
        }
    }

    public var publish: Publish?
    public var topics: Selection<TopicEdit>?
    public var rules: Selection<RuleEdit>?
    public var servers: Selection<ServerEdit>?
    public var report: Report?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        publish = c.value(.publish, nil)
        topics = c.value(.topics, nil)
        rules = c.value(.rules, nil)
        servers = c.value(.servers, nil)
        report = c.value(.report, nil)
    }

    fileprivate var isEmpty: Bool {
        publish == nil && topics == nil && rules == nil && servers == nil && report == nil
    }
}

extension ConfigStore {
    private var draftsURL: URL { directory.appendingPathComponent("drafts.json") }

    public func takeDrafts() -> Drafts? {
        defer { try? FileManager.default.removeItem(at: draftsURL) }
        guard let data = try? Data(contentsOf: draftsURL) else { return nil }
        return try? Self.decoder.decode(Drafts.self, from: data)
    }

    public func saveDrafts(_ drafts: Drafts) throws {
        if drafts.isEmpty {
            do { try FileManager.default.removeItem(at: draftsURL) }
            catch CocoaError.fileNoSuchFile {}
        } else {
            try save(drafts, to: draftsURL)
        }
    }
}
