import AppKit
import Carbon
import Testing
@testable import Tally

@Suite("Hotkey recorder")
struct HotKeyConfigTests {
    @Test("Shift alone or no modifier is rejected")
    func rejectsShiftOnly() {
        #expect(HotKeyConfig.carbonModifiers(for: []) == nil)
        #expect(HotKeyConfig.carbonModifiers(for: [.shift]) == nil)
        #expect(HotKeyConfig.carbonModifiers(for: [.shift, .capsLock]) == nil)
    }

    @Test("Control, Option or Command make a valid shortcut, Shift may be added")
    func acceptsRealModifiers() {
        #expect(HotKeyConfig.carbonModifiers(for: [.control, .option]) == UInt32(controlKey | optionKey))
        #expect(HotKeyConfig.carbonModifiers(for: [.command, .shift]) == UInt32(cmdKey | shiftKey))
        #expect(HotKeyConfig.carbonModifiers(for: [.option]) == UInt32(optionKey))
    }
}
