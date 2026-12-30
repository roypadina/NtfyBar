import Foundation
import NtfyBarCore
import os
import ServiceManagement

@MainActor
final class CommandLineHost {
    private unowned let model: AppModel
    private let readSystem: () -> [String: JSONValue]
    private let writeSystem: (String, Bool) -> Void
    private let showPublish: (AppModel) -> Void
    private let answered: () -> Void

    init(model: AppModel, readSystem: @escaping () -> [String: JSONValue] = { [:] },
         writeSystem: @escaping (String, Bool) -> Void = { _, _ in },
         showPublish: @escaping (AppModel) -> Void = { _ in },
         answered: @escaping () -> Void = {}) {
        self.model = model
        self.readSystem = readSystem
        self.writeSystem = writeSystem
        self.showPublish = showPublish
        self.answered = answered
    }

    static func live(_ model: AppModel, environment: [String: String] = ProcessInfo.processInfo.environment) -> CommandLineHost {
        let show: (AppModel) -> Void = { PublishWindow.show(model: $0) }
        if environment["NTFYBAR_CONFIG_DIR"] != nil {
            return CommandLineHost(model: model, showPublish: show)
        }
        return CommandLineHost(model: model, readSystem: {
            var settings: [String: JSONValue] = ["launchAtLogin": .bool(SMAppService.mainApp.status == .enabled)]
            if !UsageData.endpoint().isEmpty { settings["usageData"] = .bool(UsageData.enabled) }
            return settings
        }, writeSystem: { key, on in
            switch key {
            case "launchAtLogin": try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            case "usageData": UsageData.enabled = on
            default: break
            }
        }, showPublish: show, answered: { UsageData.count("commands") })
    }

    nonisolated static func context(directory: URL) -> CLIContext {
        CLIContext(now: Date(), timeZone: .current, newID: { UUID() }, randomTopicName: { TopicConfig.randomName() },
                   folderExists: { _ in false }, computerName: PublishSettings.computerName,
                   resolveDownloadDirectory: { downloadDirectory($0, home: NSHomeDirectory(), data: directory.path) })
    }

    nonisolated static func downloadDirectory(_ path: String, home: String, data: String) -> String? {
        guard let real = CommandLineClient.realPath(path), let home = CommandLineClient.realPath(home),
              real != home, !real.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
              (real.hasPrefix(home + "/") || real.hasPrefix("/Volumes/")),
              (try? URL(fileURLWithPath: real).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        let library = home + "/Library"
        let excluded = [CommandLineClient.realPath(library) ?? library, CommandLineClient.realPath(data) ?? data]
        guard !excluded.contains(where: { real == $0 || real.hasPrefix($0 + "/") }) else { return nil }
        return real
    }

    func run(_ command: Command, input: String?, expires: Date? = nil) async -> CLIAnswer {
        let answer = await perform(command, input: input, expires: expires)
        Log.command.info("\(command.verb, privacy: .public) \(command.subcommand ?? "", privacy: .public) \(answer.exit, privacy: .public)")
        answered()
        return answer
    }

    private func perform(_ command: Command, input: String?, expires: Date?) async -> CLIAnswer {
        let engine = model.engine
        let context = Self.context(directory: engine.store.directory)
        let oldTitle = engine.config.publish.title
        var state: CLIState?
        do {
            let outcome = try engine.commandChange { config, rules, bytes in
                let usesSystemCatalog = command.verb == "settings" && !["path", "export", "import"].contains(command.subcommand ?? "")
                let system = usesSystemCatalog ? readSystem() : [:]
                var snapshot = CLIState(config: config, rules: rules, live: facts(config, system: system),
                                        version: CommandLineClient.version, directory: engine.store.directory)
                if let bytes { try snapshot.inspectSignIns(configData: bytes) }
                state = snapshot
                return CLI.run(command, input: input, state: snapshot, context: context)
            }
            guard let state else { return SendPort.failure("failed", "The command failed.", json: command.json) }
            switch outcome {
            case let .saveConfig(config, answer):
                if oldTitle != config.publish.title, model.publishDraft.title == oldTitle { model.publishDraft.title = config.publish.title }
                return answer
            case let .answer(answer), let .saveRules(_, answer): return answer
            case let .system(key, value, reply):
                if case .bool(let on) = value { writeSystem(key, on) }
                model.settingsEdits.commandSystemChanges += 1
                return CLI.finishSystem(key: key, requested: value, reported: readSystem()[key] ?? .null,
                                        answer: reply, command: command, state: state)
            case .work(let work):
                let result = await perform(work, state: state, expires: expires)
                return CLI.finish(work, result, state: state, context: context, json: command.json)
            }
        } catch let problem as CLIProblem {
            return CLI.failure(problem, json: command.json)
        } catch {
            return SendPort.failure("failed", "The command failed.", json: command.json)
        }
    }

    private func facts(_ config: Config, system: [String: JSONValue]) -> CLIState.Live {
        let engine = model.engine
        let edits = model.settingsEdits
        let registry = engine.dispatcher.rules.registry
        let available = registry.catalog(.condition) + registry.catalog(.action)
        let missing = engine.pluginPackages.flatMap { package -> [ProviderDescriptor] in
            guard let manifest = package.manifest else { return [] }
            return manifest.providers.compactMap { provider in
                guard registry.descriptors[provider.id] == nil else { return nil }
                return ProviderDescriptor(id: provider.id, kind: provider.kind == "condition" ? .condition : .action,
                                          name: provider.name, description: provider.description,
                                          params: provider.params ?? [], packageId: manifest.id)
            }
        }
        let topics = Dictionary(config.topics.map { topic in
            let history = engine.history
            return (topic.id, CLIState.TopicFacts(unread: history.unreadCount(topicId: topic.id),
                                                total: history.count(topicId: topic.id),
                                                lastAt: history.recent(topicId: topic.id, limit: 1).first?.date))
        }, uniquingKeysWith: { first, _ in first })
        return CLIState.Live(streams: engine.streamStates, topics: topics, plugins: engine.pluginPackages,
                             steps: available.map { .init($0) } + missing.map { .init($0, available: false) },
                             system: system, sounds: TopicEditor.sounds,
                             dirtyTopics: Set([edits.topic.dirtyEdit?.base.id].compactMap { $0 }),
                             dirtyServers: Set([edits.server.dirtyEdit?.base.id].compactMap { $0 }),
                             dirtyRules: Set([edits.rule.dirtyEdit?.base.id].compactMap { $0 }))
    }

    private func perform(_ work: Work, state: CLIState, expires: Date?) async -> WorkResult {
        let engine = model.engine
        switch work {
        case .test(let server):
            let topics = state.config.topics.filter { $0.enabled && $0.serverId == server.id }.map(\.topic)
            return .test(await engine.testConnection(server, topics: topics))
        case .messages(let query):
            let messages = engine.history.commandMessages(query)
            return .messages(messages, more: messages.count > query.limit)
        case .send(let batch): return await engine.sendCommand(batch, expires: expires)
        case .compose(let batch): return compose(batch, config: state.config)
        }
    }

    private func compose(_ batch: CLISend, config: Config) -> WorkResult {
        let draft = model.publishDraft
        guard !draft.sending, draft.isEmpty(defaultTitle: config.publish.title) else { return .refused(.publishBusy) }
        let current = model.engine.config
        let selected: TopicConfig?
        if let id = batch.topicID {
            guard let topic = config.topic(id) else { return .refused(.busy) }
            selected = topic
        } else {
            let last = config.publish.lastTopicId.flatMap(config.topic)
            selected = last?.enabled == true ? last : config.topics.first(where: \.enabled)
        }
        if let selected {
            guard let running = current.topic(selected.id), running.enabled,
                  let identity = config.commandIdentity(for: selected),
                  current.commandIdentity(for: running) == identity else { return .refused(.busy) }
        }
        let files = batch.files.map { URL(fileURLWithPath: $0) }
        guard files.allSatisfy({ Outgoing.isCommandFile($0, excluding: model.engine.store.directory) }) else {
            return .refused(.invalidFiles)
        }
        draft.prepareCommandTopic(selected?.id)
        draft.message = batch.text ?? ""
        draft.title = batch.title ?? config.publish.title
        draft.tags = batch.tags.joined(separator: ",")
        draft.priority = batch.priority
        draft.status = ""
        draft.failed = false
        _ = draft.addFiles(files)
        showPublish(model)
        return .compose(opened: true)
    }
}
