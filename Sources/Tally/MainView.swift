import SwiftUI
import TallyCore

struct MainView: View {
    @Bindable var store: SheetStore
    @Bindable var ratesService: RatesService
    @Bindable var hotKeyManager: HotKeyManager

    @State private var showSidebar: Bool = true
    @State private var showSettings: Bool = false
    @State private var renamingSheet: SheetMetadata? = nil
    @State private var renameDraft: String = ""
    @State private var sheetToDelete: SheetMetadata? = nil
    @State private var copiedBannerText: String? = nil
    @State private var today: CalendarDate = .todayLocal()

    var body: some View {
        HStack(spacing: 0) {
            if showSidebar {
                sidebarView
                    .frame(width: 190)
                Divider()
            }

            VStack(spacing: 0) {
                topBarView
                Divider()

                if let storageError = store.storageError {
                    errorBanner(storageError)
                }

                if store.isCurrentSheetUnreadable, let err = store.currentSheetError {
                    errorBanner(err)
                }

                CalculatorEditorView(
                    sheetID: store.selectedSheetID,
                    text: store.currentContent,
                    isReadOnly: store.isCurrentSheetUnreadable,
                    rates: ratesService.rates,
                    today: today,
                    onTextChange: { newText in
                        store.updateCurrentContent(newText)
                    },
                    onCopied: { copied in
                        showCopiedConfirmation(copied)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()
                footerBarView
            }
        }
        .frame(minWidth: 560, minHeight: 380)
        .sheet(isPresented: $showSettings) {
            SettingsView(
                hotKeyManager: hotKeyManager,
                ratesService: ratesService,
                sheetsPath: store.sheetsFolderDisplayPath,
                onClose: { showSettings = false }
            )
        }
        .alert("Переименовать лист", isPresented: Binding(
            get: { renamingSheet != nil },
            set: { if !$0 { renamingSheet = nil } }
        )) {
            TextField("Название листа", text: $renameDraft)
            Button("Сохранить") {
                if let sheet = renamingSheet {
                    store.renameSheet(id: sheet.id, newTitle: renameDraft)
                }
                renamingSheet = nil
            }
            Button("Отмена", role: .cancel) {
                renamingSheet = nil
            }
        }
        .confirmationDialog(
            "Удалить лист «\(sheetToDelete?.title ?? "")»?",
            isPresented: Binding(
                get: { sheetToDelete != nil },
                set: { if !$0 { sheetToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) {
                if let sheet = sheetToDelete {
                    store.deleteSheet(id: sheet.id)
                }
                sheetToDelete = nil
            }
            Button("Отмена", role: .cancel) {
                sheetToDelete = nil
            }
        } message: {
            Text("Файл листа будет удалён с диска. Это действие нельзя отменить.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            today = .todayLocal()
            ratesService.refreshIfStale()
        }
        .onReceive(NotificationCenter.default.publisher(for: .tallyOpenSettings)) { _ in
            showSettings = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .tallyNewSheet)) { _ in
            store.createSheet()
        }
    }

    private var sidebarView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Листы")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.createSheet()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Новый лист (⌘N)")
                .accessibilityLabel("Создать новый лист")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            List(selection: Binding(
                get: { store.selectedSheetID },
                set: { newID in
                    if let newID {
                        store.flushPendingSave()
                        store.selectedSheetID = newID
                    }
                }
            )) {
                ForEach(store.sheets) { sheet in
                    HStack(spacing: 6) {
                        Text(sheet.title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                    }
                    .tag(sheet.id)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("Переименовать…") {
                            renameDraft = sheet.title
                            renamingSheet = sheet
                        }
                        Button("Удалить…", role: .destructive) {
                            sheetToDelete = sheet
                        }
                    }
                    .accessibilityLabel("Лист \(sheet.title)")
                }
            }
            .listStyle(.sidebar)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var topBarView: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showSidebar.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.borderless)
            .help(showSidebar ? "Скрыть список листов" : "Показать список листов")
            .accessibilityLabel(showSidebar ? "Скрыть список листов" : "Показать список листов")

            Text(store.selectedSheet?.title ?? "Tally")
                .font(.headline)
                .lineLimit(1)

            if let sheet = store.selectedSheet {
                Button {
                    renameDraft = sheet.title
                    renamingSheet = sheet
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Переименовать лист")
                .accessibilityLabel("Переименовать текущий лист")

                Button {
                    sheetToDelete = sheet
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Удалить лист")
                .accessibilityLabel("Удалить текущий лист")
            }

            Spacer()

            if let copiedBannerText {
                Text("Скопировано: \(copiedBannerText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .transition(.opacity)
            }

            Button {
                store.createSheet()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help("Новый лист (⌘N)")
            .accessibilityLabel("Новый лист")

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Настройки (⌘,)")
            .accessibilityLabel("Открыть настройки")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var footerBarView: some View {
        HStack(spacing: 10) {
            if ratesService.autoUpdateEnabled {
                Text("Курсы от \(ratesService.formattedRateDate)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Сеть выключена · курсы от \(ratesService.formattedRateDate)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Link("open.er-api.com", destination: RatesService.sourceDisplayURL)
                .font(.caption)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel("Источник курсов валют open.er-api.com")

            if ratesService.autoUpdateEnabled {
                Button {
                    Task {
                        await ratesService.fetchRatesNow()
                    }
                } label: {
                    if ratesService.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(ratesService.isLoading)
                .help("Обновить курсы валют")
                .accessibilityLabel("Обновить курсы валют")
            }

            if let status = ratesService.statusMessage {
                Text("· \(status)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer()

            if let hkError = hotKeyManager.registrationError {
                Button {
                    showSettings = true
                } label: {
                    Label("Сочетание занято", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.borderless)
                .help(hkError)
                .accessibilityLabel("Ошибка глобального сочетания клавиш. Открыть настройки")
            } else {
                Text(hotKeyManager.config.displayString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .help("Глобальное сочетание для показа и скрытия окна")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.14))
    }

    private func showCopiedConfirmation(_ text: String) {
        withAnimation(.easeInOut(duration: 0.15)) {
            copiedBannerText = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            if copiedBannerText == text {
                withAnimation(.easeInOut(duration: 0.2)) {
                    copiedBannerText = nil
                }
            }
        }
    }
}

extension Notification.Name {
    static let tallyOpenSettings = Notification.Name("Tally.openSettings")
    static let tallyNewSheet = Notification.Name("Tally.newSheet")
}
