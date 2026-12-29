import Foundation
import Testing
import NtfyBarCore
@testable import NtfyBarApp

@MainActor
struct SendingSettingsTests {
    @Test func senderNameSavesAndAnUntouchedDraftFollows() async throws {
        try await withSendingModel { model, _ in
            #expect(model.publishDraft.title == "Home Mac")
            model.saveSenderName("Notes")
            #expect(model.engine.store.loadConfig().publish.title == "Notes")
            #expect(model.publishDraft.title == "Notes")
            model.publishDraft.title = "Draft title"
            model.saveSenderName("")
            #expect(model.engine.store.loadConfig().publish.title.isEmpty)
            #expect(model.publishDraft.title == "Draft title")
        }
    }

    @Test func deviceTagSavesTrimmedAndRejectsEmptyCommasAndWhitespace() async throws {
        try await withSendingModel { model, _ in
            model.saveDeviceTag(" \tnotes-device \n")
            #expect(model.engine.store.loadConfig().publish.deviceTag == "notes-device")
            for invalid in ["", "  ", "notes,device", "notes device", "notes\tdevice", "notes\ndevice"] {
                #expect(SendingSettings.validDeviceTag(invalid) == nil)
                model.saveDeviceTag(invalid)
                #expect(model.engine.config.publish.deviceTag == "notes-device")
            }
            #expect(model.engine.store.loadConfig().publish.deviceTag == "notes-device")
        }
    }
}

@MainActor
func withSendingModel(session: URLSession = .shared, configure: (inout Config) -> Void = { _ in },
                      _ test: (AppModel, URL) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ConfigStore(directory: directory)
    var config = Config()
    config.publish.title = "Home Mac"
    configure(&config)
    try store.saveConfig(config)
    try await test(AppModel(engine: Engine(store: store, session: session)), directory)
}
