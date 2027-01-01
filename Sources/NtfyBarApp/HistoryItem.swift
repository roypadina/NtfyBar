import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

// The shared timeline's model lives in Core in this app.
public typealias NoticeStep = NtfyBarCore.NoticeStep
public typealias NoticeEntry = NtfyBarCore.NoticeEntry
typealias NoticeWords = NtfyBarCore.NoticeWords

enum HistoryItem: Identifiable, Equatable {
    case message(Message)
    case notice(NoticeEntry)

    var id: String {
        switch self {
        case .message(let message): message.id
        case .notice(let notice): notice.id.uuidString
        }
    }

    var date: Date {
        switch self {
        case .message(let message): message.date
        case .notice(let notice): notice.lastShown ?? notice.steps.first?.at ?? .distantPast
        }
    }

    var message: Message? {
        if case .message(let message) = self { return message }
        return nil
    }

    static func merge(_ messages: [Message], notices: [NoticeEntry], beforeNextPage boundary: Date?,
                      filter: HistoryFilter, config: Config, inPanel: Bool) -> [Self] {
        guard !filter.unreadOnly else { return messages.map(Self.message) }
        let shown = notices.filter { notice in
            guard let shown = notice.lastShown, boundary.map({ shown > $0 }) ?? true else { return false }
            let topicID = notice.topicID
            if let chosen = filter.topicId, topicID != chosen { return false }
            let topic = topicID.flatMap(config.topic)
            // A removed topic's notice has no place; one left out of the panel still has History.
            if notice.refs["topic"] != nil, topic.map({ inPanel && !$0.inPanel }) ?? true { return false }
            guard !filter.text.isEmpty else { return true }
            return ([notice.historyTitle, notice.text, notice.status?.text, topic?.localizedLabel].compactMap { $0 }
                + notice.steps.map { StepWords.sentence($0, ownNoticeKind: notice.kind) })
                .contains { $0.localizedCaseInsensitiveContains(filter.text) }
        }
        // The stable sort preserves SQLite's order for messages with the same timestamp.
        return (messages.map(Self.message) + shown.map(Self.notice)).sorted { $0.date > $1.date }
    }
}

extension NoticeEntry {
    var topicID: UUID? { refs["topic"].flatMap(UUID.init(uuidString:)) }

    var updateVersion: String? {
        guard kind == "update", title.hasPrefix("NtfyBar "), title.hasSuffix(" is ready") else { return nil }
        return String(title.dropFirst("NtfyBar ".count).dropLast(" is ready".count))
    }

    var historyTitle: String {
        switch kind {
        case "away":
            let count = refs["count"].flatMap(Int.init) ?? 1
            return count == 1 ? localized("1 message while away") : localized("\(count) messages while away")
        case "flood": return localized("Many messages at once")
        case "files":
            let count = 2 + steps.count(where: { $0.what == .joined })
            return count >= 49 ? localized("Many files saved") : localized("\(count) files saved")
        case "server": return localized("NtfyBar can't receive")
        case "history":
            return title == "NtfyBar 1.4 moved rules into topic plans"
                ? localized("NtfyBar 1.4 moved rules into topic plans") : localized("NtfyBar started a new message history")
        case "update":
            if let version = updateVersion { return localized("NtfyBar \(version) is ready") }
            return localized("An update is ready")
        default: return title
        }
    }

    var symbol: String {
        switch kind {
        case "away": "moon.zzz"
        case "flood": "rectangle.stack.fill"
        case "files": "folder.fill"
        case "server": "exclamationmark.triangle.fill"
        case "history": "clock.arrow.circlepath"
        case "update": "arrow.down.circle.fill"
        default: "bell.fill"
        }
    }

    var status: HistoryStatusLine? {
        guard let step = outcomeStep else { return nil }
        return HistoryStatusLine(text: StepWords.sentence(step, ownNoticeKind: kind),
                                 symbol: step.what == .snoozed ? "moon.zzz" : step.historySymbol,
                                 failed: step.what == .runFailed)
    }
}

struct HistoryStatusLine: View, Equatable {
    let text: String
    let symbol: String
    let failed: Bool

    static func message(steps: [NoticeStep], read: Bool, backAt: Date?, showing: Bool) -> Self? {
        guard let result = MessageStatus.decision(steps: steps, read: read, backAt: read ? nil : backAt, showing: showing) else { return nil }
        return Self(text: result.status.text, symbol: result.step?.historySymbol ?? "moon.zzz", failed: result.status.kind == .failed)
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
            Text(verbatim: text).font(PDType.meta).lineLimit(1)
        }
        .foregroundStyle(failed ? Theme.look.tone(.fix).ink : Theme.look.secondaryInk)
    }
}

struct HistoryTimelineBox: View {
    let entry: NoticeEntry

    var body: some View {
        if !entry.steps.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Text("What happened to it").font(PDType.font(13, .semibold)).foregroundStyle(Theme.look.ink)
                    .accessibilityAddTraits(.isHeader)
                NoticeTimeline(entry: entry) { StepWords.sentence($0, ownNoticeKind: entry.kind) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.look.soft, in: RoundedRectangle(cornerRadius: PDRadius.card))
        }
    }
}

struct OpenMessageContent<Actions: View>: View {
    let popup: PopupView
    let steps: [NoticeStep]
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            popup.bare
            actions()
            HistoryTimelineBox(entry: NoticeEntry(kind: "", title: "", steps: steps))
        }
    }
}

struct OwnNoticeRow: View {
    let notice: NoticeEntry
    let list: RecentList
    let toggle: () -> Void

    private var open: Bool { list.open == notice.id.uuidString }
    private var source: String {
        if let topic = notice.topicID {
            return localized("From NtfyBar · \(list.model.label(for: topic))")
        }
        return localized("From NtfyBar")
    }
    private var time: String { (notice.lastShown ?? .distantPast).formatted(date: list.inPanel ? .omitted : .abbreviated, time: .shortened) }
    private var menu: () -> NSMenu { { list.noticeMenu(notice) } }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: notice.symbol).font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.onSignal).frame(width: 28, height: 28)
                .background(Circle().fill(Theme.look.secondaryInk)).contentShape(Circle())
                .onTapGesture(perform: toggle).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                summary.overlay(alignment: .topTrailing) {
                    PDMenuButton(menu: menu) {
                        Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.look.ink)
                            .frame(width: 26, height: 17).contentShape(Rectangle())
                    }
                    .accessibilityLabel("More")
                }
                action
                if open { HistoryTimelineBox(entry: notice) }
            }
        }
        .padding(.vertical, 5)
        .overlay { RightClickMenu(menu: menu) }
    }

    private var summary: some View {
        let status = notice.status
        let spoken = [source, notice.historyTitle, notice.text, time, open ? nil : status?.text].compactMap { $0 }.joined(separator: localized(", "))
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: source).lineLimit(1)
                Spacer()
                Text(verbatim: time).fixedSize()
            }
            .font(PDType.meta).foregroundStyle(Theme.look.secondaryInk).padding(.trailing, 29)
            Text(verbatim: notice.historyTitle).font(PDType.font(14)).foregroundStyle(Theme.look.ink)
                .lineLimit(open ? nil : 2)
            if let text = notice.text, !text.isEmpty {
                Text(verbatim: text).font(PDType.font(13)).foregroundStyle(Theme.look.secondaryInk)
                    .lineLimit(open ? nil : 2)
            }
            if !open { status }
        }
        .contentShape(Rectangle()).onTapGesture(perform: toggle)
        .accessibilityElement(children: .ignore).accessibilityLabel(spoken)
        .accessibilityAddTraits(.isButton).accessibilityValue(open ? "Expanded" : "Collapsed").accessibilityAction { toggle() }
    }

    @ViewBuilder private var action: some View {
        switch notice.kind {
        case "away", "flood":
            if let topic = notice.topicID {
                Button("Show Messages") {
                    record("opened")
                    list.filter = HistoryFilter(topicId: topic)
                }.pdButton(small: true, tip: localized("Show messages from this topic"))
            }
        case "files":
            Button("Open Folder") {
                let saved = notice.topicID.flatMap { topic in
                    notice.refs["message"].flatMap { list.model.performer.savedFile(id: "\(topic.uuidString)/\($0)") }
                }
                let folder = saved?.deletingLastPathComponent() ?? list.engine.config.downloadFolder
                if list.model.performer.openFolder(folder) { record("folder") }
            }.pdButton(small: true, tip: localized("Open the download folder"))
        case "server":
            Button("Open Settings") {
                record("opened")
                SettingsWindow.show(.servers)
            }.pdButton(small: true, tip: localized("Settings › Servers"))
        case "update":
            if let version = notice.updateVersion { OfferedUpdateButton(version: version, update: Updates.notice) }
        default:
            EmptyView()
        }
    }

    private func record(_ code: String) {
        list.engine.ownNotices.step(notice.id, NoticeStep(what: .acted, who: .you, code: code))
    }

    private struct OfferedUpdateButton: View {
        let version: String
        @ObservedObject var update: UpdateNotice

        var body: some View {
            if update.offeredVersion == version {
                Button("What's New") { update.showWhatsNew() }.pdButton(small: true, tip: localized("Read the changes and install the update")).disabled(!update.canCheck)
            }
        }
    }
}
