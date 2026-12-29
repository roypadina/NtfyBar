import Foundation

public struct SendCommand: Codable, Equatable, Sendable {
    public let topic: String?
    public let files: [String]

    public init(topic: String?, files: [String]) {
        self.topic = topic
        self.files = files
    }

    public enum OptionError: Error {
        case missingTopic, topicWithoutSend, unknownOption
    }

    public static func parse(_ args: [String], relativeTo directory: URL) throws -> SendCommand {
        var rest = args[...]
        var topic: String?
        while let option = rest.popFirst() {
            switch option {
            case "--topic":
                guard let name = rest.popFirst()?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                    throw OptionError.missingTopic
                }
                topic = name
            case "--send":
                var seen: Set<String> = []
                let files = rest.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .map { path($0, in: directory) }
                    .filter { seen.insert($0).inserted }
                return SendCommand(topic: topic, files: files)
            default:
                throw OptionError.unknownOption
            }
        }
        throw OptionError.topicWithoutSend
    }

    /// `link/../photo.jpg` is what the file system says it is, not the text with `link/..` cut out.
    private static func path(_ file: String, in directory: URL) -> String {
        if file.split(separator: "/").contains(".."), let real = realpath(file.hasPrefix("/") ? file : directory.path + "/" + file, nil) {
            defer { free(real) }
            return String(cString: real)
        }
        return URL(fileURLWithPath: file, isDirectory: false, relativeTo: directory).standardizedFileURL.path
    }
}
