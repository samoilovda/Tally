import Foundation
import Observation

@MainActor
@Observable
final class SheetStore {
    private(set) var sheets: [SheetMetadata] = []
    var selectedSheetID: UUID? {
        didSet {
            guard selectedSheetID != oldValue else { return }
            loadSelectedSheetContent()
            saveIndexIfSafe()
        }
    }
    private(set) var currentContent: String = ""
    private(set) var isCurrentSheetUnreadable: Bool = false
    private(set) var currentSheetError: String? = nil
    private(set) var storageError: String? = nil

    let baseDirectory: URL
    private let sheetsDirectory: URL
    private let indexFileURL: URL
    private var indexWasUnreadable: Bool = false
    private var saveWorkItem: DispatchWorkItem?

    static let defaultStarterContent = """
    # Добро пожаловать в Tally
    Аренда: 500 USD
    Продукты: 12 500 руб в USD
    сумма

    // Проценты, единицы и даты
    20% от 3 500
    10 кг + 500 г
    сегодня + 2 недели
    """

    init(baseDirectory: URL? = nil) {
        let dir: URL
        if let baseDirectory {
            dir = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            dir = appSupport.appendingPathComponent("Tally", isDirectory: true)
        }
        self.baseDirectory = dir
        self.sheetsDirectory = dir.appendingPathComponent("Sheets", isDirectory: true)
        self.indexFileURL = dir.appendingPathComponent("sheets.json", isDirectory: false)

        ensureDirectories()
        loadIndex()
    }

    var sheetsFolderDisplayPath: String {
        sheetsDirectory.path
    }

    var selectedSheet: SheetMetadata? {
        guard let id = selectedSheetID else { return nil }
        return sheets.first { $0.id == id }
    }

    private func ensureDirectories() {
        do {
            try FileManager.default.createDirectory(at: sheetsDirectory, withIntermediateDirectories: true)
        } catch {
            storageError = "Не удалось создать папку для листов: \(error.localizedDescription)"
        }
    }

    private func fileURL(for id: UUID) -> URL {
        sheetsDirectory.appendingPathComponent("\(id.uuidString).txt", isDirectory: false)
    }

    private func loadIndex() {
        let fm = FileManager.default
        if fm.fileExists(atPath: indexFileURL.path) {
            do {
                let data = try Data(contentsOf: indexFileURL)
                let decoded = try JSONDecoder().decode(SheetsIndex.self, from: data)
                self.sheets = decoded.sheets
                if self.sheets.isEmpty {
                    createInitialSheet()
                } else {
                    if let lastID = decoded.lastOpenedSheetID,
                       self.sheets.contains(where: { $0.id == lastID }) {
                        self.selectedSheetID = lastID
                    } else {
                        self.selectedSheetID = self.sheets.first?.id
                    }
                    loadSelectedSheetContent()
                }
            } catch {
                // Never overwrite an unreadable sheets.json: move it aside, then rebuild the index,
                // so renames and the sheet order are saved again from now on.
                let backup = baseDirectory.appendingPathComponent(
                    "sheets.json.corrupt-\(Int(Date().timeIntervalSince1970))", isDirectory: false)
                if (try? fm.moveItem(at: indexFileURL, to: backup)) != nil {
                    self.storageError = "Файл списка листов повреждён, сохранён как \(backup.lastPathComponent). Восстановлены найденные листы."
                    recoverSheetsFromDisk()
                    saveIndexIfSafe()
                } else {
                    self.indexWasUnreadable = true
                    self.storageError = "Файл списка листов повреждён и не был перезаписан. Восстановлены найденные файлы."
                    recoverSheetsFromDisk()
                }
            }
        } else {
            createInitialSheet()
        }
    }

    private func recoverSheetsFromDisk() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: sheetsDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var found: [(id: UUID, modified: Date)] = []
        for url in files where url.pathExtension == "txt" {
            let stem = url.deletingPathExtension().lastPathComponent
            if let uuid = UUID(uuidString: stem) {
                let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                found.append((uuid, mod))
            }
        }
        // Number the sheets oldest first, so names don't depend on the directory listing order.
        found.sort { ($0.modified, $0.id.uuidString) < ($1.modified, $1.id.uuidString) }
        let recovered = found.enumerated().map { offset, item in
            SheetMetadata(id: item.id, title: "Лист \(offset + 1)", createdAt: item.modified, updatedAt: item.modified)
        }
        if recovered.isEmpty {
            let id = UUID()
            let now = Date()
            self.sheets = [SheetMetadata(id: id, title: "Заметки", createdAt: now, updatedAt: now)]
            self.selectedSheetID = id
            self.currentContent = ""
            self.isCurrentSheetUnreadable = false
        } else {
            self.sheets = recovered.sorted { $0.updatedAt > $1.updatedAt }
            self.selectedSheetID = self.sheets.first?.id
            loadSelectedSheetContent()
        }
    }

    private func createInitialSheet() {
        let now = Date()
        let first = SheetMetadata(id: UUID(), title: "Заметки", createdAt: now, updatedAt: now)
        self.sheets = [first]
        self.selectedSheetID = first.id
        self.currentContent = Self.defaultStarterContent
        self.isCurrentSheetUnreadable = false
        self.currentSheetError = nil
        writeContentAtomically(Self.defaultStarterContent, for: first.id)
        saveIndexIfSafe()
    }

    private func loadSelectedSheetContent() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard let id = selectedSheetID else {
            currentContent = ""
            isCurrentSheetUnreadable = false
            currentSheetError = nil
            return
        }

        let url = fileURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            currentContent = ""
            isCurrentSheetUnreadable = false
            currentSheetError = nil
            return
        }

        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                // Unreadable UTF-8 file: MUST NOT overwrite!
                currentContent = ""
                isCurrentSheetUnreadable = true
                currentSheetError = "Файл листа не является корректным текстом UTF-8 и не будет перезаписан: \(url.lastPathComponent)"
                return
            }
            currentContent = text
            isCurrentSheetUnreadable = false
            currentSheetError = nil
        } catch {
            // Unreadable file: MUST NOT overwrite!
            currentContent = ""
            isCurrentSheetUnreadable = true
            currentSheetError = "Не удалось прочитать файл листа (файл не перезаписан): \(error.localizedDescription)"
        }
    }

    func updateCurrentContent(_ newText: String) {
        guard !isCurrentSheetUnreadable, let id = selectedSheetID else { return }
        guard newText != currentContent else { return }
        currentContent = newText

        if let idx = sheets.firstIndex(where: { $0.id == id }) {
            sheets[idx].updatedAt = Date()
        }

        // Coalesce disk writes slightly during fast typing, still flushing immediately on switch/quit.
        saveWorkItem?.cancel()
        let textToSave = newText
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.writeContentAtomically(textToSave, for: id)
                self?.saveIndexIfSafe()
            }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    func flushPendingSave() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard !isCurrentSheetUnreadable, let id = selectedSheetID else { return }
        writeContentAtomically(currentContent, for: id)
        saveIndexIfSafe()
    }

    @discardableResult
    func createSheet(title: String? = nil) -> SheetMetadata {
        flushPendingSave()
        let now = Date()
        let baseTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = (baseTitle?.isEmpty == false) ? baseTitle! : nextUntitledName()
        let sheet = SheetMetadata(id: UUID(), title: finalTitle, createdAt: now, updatedAt: now)
        sheets.insert(sheet, at: 0)
        writeContentAtomically("", for: sheet.id)
        selectedSheetID = sheet.id
        saveIndexIfSafe()
        return sheet
    }

    func renameSheet(id: UUID, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = sheets.firstIndex(where: { $0.id == id }) else { return }
        sheets[idx].title = trimmed
        sheets[idx].updatedAt = Date()
        saveIndexIfSafe()
    }

    func deleteSheet(id: UUID) {
        flushPendingSave()
        guard let idx = sheets.firstIndex(where: { $0.id == id }) else { return }
        sheets.remove(at: idx)

        let url = fileURL(for: id)
        try? FileManager.default.removeItem(at: url)

        if sheets.isEmpty {
            let now = Date()
            let replacement = SheetMetadata(id: UUID(), title: "Заметки", createdAt: now, updatedAt: now)
            sheets = [replacement]
            writeContentAtomically("", for: replacement.id)
            selectedSheetID = replacement.id
        } else if selectedSheetID == id {
            let nextIdx = min(idx, sheets.count - 1)
            selectedSheetID = sheets[nextIdx].id
        }
        saveIndexIfSafe()
    }

    private func nextUntitledName() -> String {
        let existing = Set(sheets.map(\.title))
        if !existing.contains("Новый лист") {
            return "Новый лист"
        }
        var n = 2
        while existing.contains("Новый лист \(n)") {
            n += 1
        }
        return "Новый лист \(n)"
    }

    private func writeContentAtomically(_ text: String, for id: UUID) {
        ensureDirectories()
        let url = fileURL(for: id)
        guard let data = text.data(using: .utf8) else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            storageError = "Ошибка сохранения листа: \(error.localizedDescription)"
        }
    }

    private func saveIndexIfSafe() {
        guard !indexWasUnreadable else { return }
        ensureDirectories()
        let index = SheetsIndex(sheets: sheets, lastOpenedSheetID: selectedSheetID)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(index)
            try data.write(to: indexFileURL, options: .atomic)
        } catch {
            storageError = "Ошибка сохранения списка листов: \(error.localizedDescription)"
        }
    }
}
