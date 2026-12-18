import Foundation
import Testing
@testable import Tally

@Suite("Sheet store recovery")
@MainActor
struct SheetStoreTests {
    @Test("A damaged sheets.json is kept aside and renames are saved again")
    func corruptIndexRecovery() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let sheetsDir = dir.appendingPathComponent("Sheets")
        try fm.createDirectory(at: sheetsDir, withIntermediateDirectories: true)

        let older = UUID(), newer = UUID()
        for (id, text, age) in [(older, "1 + 1", 7200.0), (newer, "2 + 2", 60.0)] {
            let url = sheetsDir.appendingPathComponent("\(id.uuidString).txt")
            try text.write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try Data("{not json".utf8).write(to: dir.appendingPathComponent("sheets.json"))

        let store = SheetStore(baseDirectory: dir)
        #expect(store.sheets.count == 2)
        #expect(store.sheets.first { $0.id == older }?.title == "Лист 1")
        #expect(store.sheets.first { $0.id == newer }?.title == "Лист 2")

        let backups = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("sheets.json.corrupt-") }
        #expect(backups.count == 1)
        let backupName = try #require(backups.first)
        let backupData = try Data(contentsOf: dir.appendingPathComponent(backupName))
        #expect(String(decoding: backupData, as: UTF8.self) == "{not json")

        store.renameSheet(id: older, newTitle: "Бюджет")
        let reopened = SheetStore(baseDirectory: dir)
        #expect(reopened.sheets.first { $0.id == older }?.title == "Бюджет")
        #expect(reopened.storageError == nil)
    }
}
