import Foundation
import Testing
import NtfyBarCore
@testable import NtfyBarApp

@MainActor
struct SendFilesTests {
    @Test func publishAddsFilesOnceAndReportsSkippedFoldersInTheDraft() async throws {
        try await withSendingModel { model, directory in
            let photo = directory.appendingPathComponent("photo.jpg")
            let old = directory.appendingPathComponent("old.jpg")
            let draft = model.publishDraft
            draft.message = "Keep this"
            _ = draft.addFiles([old])
            model.notifier.sink = { _ in Issue.record("A mixed selection uses the draft status line") }
            model.receiveFinderFiles([photo, directory, old]) { model, files, skippedFolders in
                _ = model.publishDraft.addFiles(files, skippedFolders: skippedFolders)
            }
            #expect(draft.files.map(\.url) == [old, photo])
            #expect(draft.message == "Keep this")
            #expect(draft.status == "Couldn't send: folders can't be sent. Zip it first.")
        }
    }

    @Test func folderOnlyOrNoFilesDoesNotOpenPublish() async throws {
        try await withSendingModel { model, directory in
            var notices: [String] = []
            model.notifier.sink = { notices.append($0.title) }
            for files in [[directory], []] {
                model.receiveFinderFiles(files) { _, _, _ in Issue.record("Nothing should open Publish") }
            }
            #expect(notices == ["Couldn't send: folders can't be sent. Zip it first."])
        }
    }
}
