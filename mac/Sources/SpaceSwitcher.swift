import Cocoa

/// Switches Spaces (virtual desktops) by posting the Mission Control shortcuts
/// Ctrl+← / Ctrl+→ / Ctrl+1…9. This is the only input ScreenPeek ever sends to
/// the Mac, and only after the user turns it on in the menu. Posting key events
/// needs the Accessibility permission.
enum SpaceSwitcher {
    private static let enabledKey = "allowSpaceSwitching"

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows the system "allow Accessibility" prompt (once per app identity).
    static func requestTrust() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    enum Failure: Error {
        case disabled, untrusted, badTarget
    }

    /// `target`: "left", "right", or "1"…"9" (needs System Settings → Keyboard →
    /// Keyboard Shortcuts → Mission Control → "Switch to Desktop N" turned on).
    static func go(_ target: String) -> Failure? {
        guard enabled else { return .disabled }
        guard trusted else { return .untrusted }

        let digitKeys: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25]   // kVK_ANSI_1 … 9
        let keyCode: CGKeyCode
        var flags: CGEventFlags = .maskControl
        switch target {
        case "left", "right":
            keyCode = target == "left" ? 123 : 124   // kVK_LeftArrow / kVK_RightArrow
            // A real arrow key always carries these; Mission Control's hotkey matches on them.
            flags.formUnion([.maskSecondaryFn, .maskNumericPad])
        default:
            guard let n = Int(target), (1...9).contains(n) else { return .badTarget }
            keyCode = digitKeys[n - 1]
        }

        let source = CGEventSource(stateID: .hidSystemState)
        let control: CGKeyCode = 59   // kVK_Control
        let events: [(CGKeyCode, Bool, CGEventFlags)] = [
            (control, true, .maskControl),
            (keyCode, true, flags),
            (keyCode, false, flags),
            (control, false, []),
        ]
        for (key, down, eventFlags) in events {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = eventFlags
            event?.post(tap: .cghidEventTap)
        }
        return nil
    }
}
