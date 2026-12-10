import Carbon
import Foundation
import Observation

@MainActor
@Observable
final class HotKeyManager {
    private static let defaultsKey = "Tally.hotKeyConfig"
    private static let signature: OSType = 0x544C4C59 // 'TLLY'
    private static let hotKeyIDNumber: UInt32 = 1

    private(set) var config: HotKeyConfig
    private(set) var registrationError: String? = nil

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (@MainActor () -> Void)?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(HotKeyConfig.self, from: data) {
            self.config = saved
        } else {
            self.config = .default
        }
    }

    func start(onTrigger: @escaping @MainActor () -> Void) {
        self.onTrigger = onTrigger
        installHandlerIfNeeded()
        _ = register(config)
    }

    @discardableResult
    func update(config newConfig: HotKeyConfig) -> Bool {
        let previous = self.config
        if register(newConfig) {
            self.config = newConfig
            if let data = try? JSONEncoder().encode(newConfig) {
                UserDefaults.standard.set(data, forKey: Self.defaultsKey)
            }
            return true
        } else {
            // Keep previous hotkey active if possible, while displaying the conflict error.
            let conflictMessage = registrationError
            _ = register(previous)
            registrationError = conflictMessage
            return false
        }
    }

    func resetToDefault() {
        _ = update(config: .default)
    }

    func stop() {
        unregisterCurrent()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr,
                      hotKeyID.signature == HotKeyManager.signature,
                      hotKeyID.id == HotKeyManager.hotKeyIDNumber else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.handlePressed()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
    }

    private func handlePressed() {
        onTrigger?()
    }

    private func unregisterCurrent() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    private func register(_ target: HotKeyConfig) -> Bool {
        unregisterCurrent()
        let hkID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIDNumber)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            target.keyCode,
            target.carbonModifiers,
            hkID,
            GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive),
            &ref
        )
        if status == noErr, let ref {
            self.hotKeyRef = ref
            self.registrationError = nil
            return true
        } else {
            self.hotKeyRef = nil
            if status == OSStatus(eventHotKeyExistsErr) {
                self.registrationError = "Сочетание \(target.displayString) уже занято другой программой или системой. Выберите другое."
            } else {
                self.registrationError = "Не удалось назначить сочетание \(target.displayString) (код \(status)). Возможно, оно занято системой."
            }
            return false
        }
    }
}
