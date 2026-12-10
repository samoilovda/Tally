import AppKit
import Carbon
import SwiftUI

struct SettingsView: View {
    @Bindable var hotKeyManager: HotKeyManager
    @Bindable var ratesService: RatesService
    let sheetsPath: String
    let onClose: () -> Void

    @State private var isRecordingHotKey = false
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Настройки")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Готово") {
                    stopRecording()
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Закрыть настройки")
            }

            Divider()

            // Global Hotkey Section
            VStack(alignment: .leading, spacing: 8) {
                Text("Глобальное сочетание клавиш")
                    .font(.headline)

                HStack(spacing: 10) {
                    Button {
                        if isRecordingHotKey {
                            stopRecording()
                        } else {
                            startRecording()
                        }
                    } label: {
                        Text(isRecordingHotKey ? "Нажмите сочетание…" : hotKeyManager.config.displayString)
                            .frame(minWidth: 150)
                    }
                    .controlSize(.regular)
                    .accessibilityLabel("Изменить глобальное сочетание клавиш, текущее: \(hotKeyManager.config.displayString)")

                    Button("Сбросить") {
                        stopRecording()
                        hotKeyManager.resetToDefault()
                    }
                    .disabled(hotKeyManager.config == .default)
                    .accessibilityLabel("Сбросить сочетание клавиш на значение по умолчанию")
                }

                Text("Открывает и скрывает окно Tally без доступа к «Универсальному доступу».")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let error = hotKeyManager.registrationError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Divider()

            // Currency Rates Section
            VStack(alignment: .leading, spacing: 10) {
                Text("Курсы валют")
                    .font(.headline)

                Toggle("Обновлять курсы", isOn: $ratesService.autoUpdateEnabled)
                    .accessibilityLabel("Обновлять курсы валют по сети")

                Text("При выключении приложение полностью не использует сеть и работает только на сохранённом кэше.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Дата курсов: \(ratesService.formattedRateDate)")
                            .font(.callout)
                        Link("Источник: open.er-api.com", destination: RatesService.sourceDisplayURL)
                            .font(.caption)
                            .accessibilityLabel("Открыть сайт источника курсов валют")
                    }

                    Spacer()

                    Button {
                        Task {
                            await ratesService.fetchRatesNow()
                        }
                    } label: {
                        if ratesService.isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 80)
                        } else {
                            Text("Обновить")
                        }
                    }
                    .disabled(!ratesService.autoUpdateEnabled || ratesService.isLoading)
                    .accessibilityLabel("Обновить курсы валют сейчас")
                }

                if let status = ratesService.statusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Local Storage Info
            VStack(alignment: .leading, spacing: 4) {
                Text("Хранение данных")
                    .font(.headline)
                Text("Листы хранятся локально на этом Mac. Без аккаунтов и телеметрии.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(sheetsPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .lineLimit(2)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecordingHotKey = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            // Require at least one modifier so single letters aren't hijacked globally
            guard !flags.isEmpty else {
                NSSound.beep()
                return nil
            }
            var carbonMods: UInt32 = 0
            if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
            if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
            if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
            if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }

            let newConfig = HotKeyConfig(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            stopRecording()
            _ = hotKeyManager.update(config: newConfig)
            return nil
        }
    }

    private func stopRecording() {
        isRecordingHotKey = false
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
