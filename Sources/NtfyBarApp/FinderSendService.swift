import AppKit
import NtfyBarCore

@MainActor
final class FinderSendService: NSObject {
    private let openFiles: ([URL]) -> Void

    init(openFiles: @escaping ([URL]) -> Void) {
        self.openFiles = openFiles
    }

    @objc(sendFiles:userData:error:)
    func sendFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        guard let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !files.isEmpty else {
            error?.pointee = localized("No files to send.") as NSString
            return
        }
        openFiles(files)
    }
}
