import Cocoa
import IOKit.pwr_mgt
import SystemConfiguration

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let hub = StreamHub()
    private let clients = ClientTracker()
    private lazy var server = PeekServer(hub: hub, clients: clients)
    private var serverError: String?
    private var watching = false
    private var connected: [ClientTracker.Client] = []
    private var blinkTimer: Timer?
    private var blinkFrame = 0
    private var displayAssertion: IOPMAssertionID = 0
    private var qrWindow: QRWindowController?

    /// `defaults write com.local.screenpeek port 9000` to change.
    private var port: UInt16 {
        let port = UserDefaults.standard.integer(forKey: "port")
        return (1024...65535).contains(port) ? UInt16(port) : 8765
    }

    private var keepDisplayAwake: Bool {
        get { UserDefaults.standard.object(forKey: "keepDisplayAwake") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "keepDisplayAwake") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        _ = AccessToken.current

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.toolTip = "ScreenPeek"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false   // items are enabled/disabled explicitly
        statusItem.menu = menu
        updateIcon()

        hub.onWatchingChanged = { [weak self] watching in self?.setWatching(watching) }
        clients.onChange = { [weak self] connected in
            self?.connected = connected
            self?.updateIcon()
            if connected.isEmpty { Updater.shared.installIfReady() }   // last viewer left
        }
        Updater.shared.isIdle = { [weak self] in self?.connected.isEmpty ?? true }
        Updater.shared.start()
        server.start(port: port) { [weak self] error in
            DispatchQueue.main.async {
                self?.serverError = error
                self?.updateIcon()
            }
        }
    }

    // MARK: Status

    /// Plain eye when nobody is connected; red laser eye with a blinking pupil while
    /// any device is; crossed-out eye when the server could not start.
    private func updateIcon() {
        let blinking = serverError == nil && !connected.isEmpty
        if blinking, blinkTimer == nil {
            blinkFrame = 0
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.blinkFrame = 1 - self.blinkFrame
                self.statusItem.button?.image = EyeIcon.watched[self.blinkFrame]
            }
            RunLoop.main.add(timer, forMode: .common)   // keep blinking while the menu is open
            blinkTimer = timer
        } else if !blinking {
            blinkTimer?.invalidate()
            blinkTimer = nil
        }

        if let error = serverError {
            let image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "ScreenPeek")
            image?.isTemplate = true
            statusItem.button?.image = image
            statusItem.button?.toolTip = "ScreenPeek — \(error)"
        } else if blinking {
            statusItem.button?.image = EyeIcon.watched[blinkFrame]
            statusItem.button?.toolTip = "ScreenPeek — viewed by "
                + connected.map { ClientTracker.label(for: $0.address) }.joined(separator: ", ")
        } else {
            statusItem.button?.image = EyeIcon.idle
            statusItem.button?.toolTip = "ScreenPeek"
        }
    }

    private func setWatching(_ watching: Bool) {
        self.watching = watching
        updateIcon()
        updateDisplayAssertion()
    }

    /// While the phone is looking, stop the display from idling to sleep (a sleeping
    /// display produces no frames). It does not wake one that is already asleep.
    private func updateDisplayAssertion() {
        let want = watching && keepDisplayAwake
        if want, displayAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "ScreenPeek: someone is viewing the screen" as CFString,
                                        &displayAssertion)
        } else if !want, displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion)
            displayAssertion = 0
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let error = serverError {
            addInfo("Server error: \(error)", to: menu)
        } else if connected.isEmpty {
            addInfo("No devices connected", to: menu)
        } else {
            addInfo("Connected devices:", to: menu)
            let time = DateFormatter()
            time.timeStyle = .short
            for client in connected {
                let item = NSMenuItem(title: "    📱 \(ClientTracker.label(for: client.address))"
                                          + "  · since \(time.string(from: client.since))",
                                      action: nil, keyEquivalent: "")
                let sub = NSMenu()
                let rename = add("Rename…", #selector(renameDevice(_:)), to: sub)
                rename.representedObject = client.address
                if ClientTracker.name(for: client.address) != nil {
                    let forget = add("Forget Name", #selector(forgetDeviceName(_:)), to: sub)
                    forget.representedObject = client.address
                }
                item.submenu = sub
                menu.addItem(item)
            }
        }

        if !CGPreflightScreenCaptureAccess() {
            add("Grant Screen Recording Permission…", #selector(openScreenRecordingSettings), to: menu)
        }

        menu.addItem(.separator())
        let urls = phoneURLs()
        if urls.isEmpty {
            addInfo("No network connection", to: menu)
        } else {
            addInfo("Copy link for your phone:", to: menu)
            for url in urls {
                let item = add("    " + (URL(string: url).map { "\($0.host ?? ""):\($0.port ?? 0)" } ?? url),
                               #selector(copyURL(_:)), to: menu)
                item.representedObject = url
            }
        }
        add("Show QR Code…", #selector(showQR), to: menu)

        menu.addItem(.separator())
        let awake = add("Keep Display Awake While Viewed", #selector(toggleKeepAwake), to: menu)
        awake.state = keepDisplayAwake ? .on : .off
        let spaces = add("Allow Switching Spaces from Phone", #selector(toggleSpaceSwitching), to: menu)
        spaces.state = SpaceSwitcher.enabled ? .on : .off
        if SpaceSwitcher.enabled && !SpaceSwitcher.trusted {
            add("    Grant Accessibility Permission…", #selector(openAccessibilitySettings), to: menu)
        }
        add("Reset Link (signs out all phones)", #selector(resetLink), to: menu)

        menu.addItem(.separator())
        addUpdateItems(to: menu)

        menu.addItem(.separator())
        add("Quit ScreenPeek", #selector(quit), key: "q", to: menu)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, key: String = "", to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func addInfo(_ title: String, to menu: NSMenu) {
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
    }

    private func phoneURLs() -> [String] {
        let token = AccessToken.current
        var hosts = LocalAddresses.ipv4()
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String? {
            hosts.append("\(name).local")
        }
        return hosts.map { "http://\($0):\(port)/?t=\(token)" }
    }

    @objc private func renameDevice(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        let alert = NSAlert()
        alert.messageText = "Name for \(address)"
        alert.informativeText = "Shown in the menu instead of the bare IP address. The name sticks to this IP."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = ClientTracker.name(for: address) ?? ""
        field.placeholderString = "e.g. Kitchen phone"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ClientTracker.setName(field.stringValue, for: address)
        updateIcon()   // refresh the tooltip
    }

    @objc private func forgetDeviceName(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        ClientTracker.setName(nil, for: address)
        updateIcon()
    }

    @objc private func copyURL(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    @objc private func showQR() {
        if qrWindow == nil { qrWindow = QRWindowController() }
        qrWindow?.show(urls: phoneURLs())
    }

    @objc private func toggleKeepAwake() {
        keepDisplayAwake.toggle()
        updateDisplayAssertion()
    }

    /// Off by default: it is the one thing that lets the phone send input (Ctrl+←/→) to the Mac.
    @objc private func toggleSpaceSwitching() {
        SpaceSwitcher.enabled.toggle()
        if SpaceSwitcher.enabled && !SpaceSwitcher.trusted { SpaceSwitcher.requestTrust() }
    }

    @objc private func openAccessibilitySettings() {
        SpaceSwitcher.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Updates

    private func addUpdateItems(to menu: NSMenu) {
        let updater = Updater.shared
        if let staged = updater.staged {
            add("Restart to Update to \(staged.update.version)", #selector(installStagedUpdate), to: menu)
        } else if let update = updater.available {
            add("Update to \(update.version) Available…", #selector(offerAvailableUpdate), to: menu)
        }
        let check = add(updater.busy ? "Checking for Updates…" : "Check for Updates…",
                        #selector(checkForUpdates), to: menu)
        check.isEnabled = !updater.busy

        let updates = NSMenuItem(title: "Update Settings", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        add("Check Once a Day", #selector(toggleDailyCheck), to: sub).state = updater.checkDaily ? .on : .off
        let auto = add("Download and Install Automatically", #selector(toggleAutoInstall), to: sub)
        auto.state = updater.autoInstall && Updater.publicKey != nil ? .on : .off
        auto.isEnabled = updater.checkDaily && Updater.publicKey != nil
        if Updater.publicKey == nil {
            addInfo("    (this build has no update key — manual only)", to: sub)
        }
        sub.addItem(.separator())
        add("Update Source…", #selector(chooseUpdateSource), to: sub)
        addInfo("    " + (URL(string: updater.feedURL)?.host ?? updater.feedURL), to: sub)
        updates.submenu = sub
        menu.addItem(updates)

        var info = "Version \(Updater.currentVersion)"
        if let error = updater.lastError {
            info += " · last check failed"
            updates.toolTip = error
        } else if let last = updater.lastCheck {
            info += " · checked " + RelativeDateTimeFormatter().localizedString(for: last, relativeTo: Date())
        }
        addInfo(info, to: menu)
    }

    @objc private func checkForUpdates() {
        Updater.shared.check { [weak self] result in
            switch result {
            case .failure(let error):
                self?.alert("Couldn’t check for updates",
                            error.localizedDescription + "\n\nSource: \(Updater.shared.feedURL)")
            case .success(nil):
                self?.alert("ScreenPeek is up to date", "Version \(Updater.currentVersion) is the newest one.")
            case .success(.some):
                self?.offerAvailableUpdate()
            }
        }
    }

    @objc private func offerAvailableUpdate() {
        guard let update = Updater.shared.available else { return }
        let alert = NSAlert()
        alert.messageText = "ScreenPeek \(update.version) is available"
        var text = "You have \(Updater.currentVersion)."
        if let notes = update.manifest.notes, !notes.isEmpty { text += "\n\n" + notes }
        if !connected.isEmpty { text += "\n\nViewers will be disconnected for a few seconds." }
        alert.informativeText = text
        let canInstall = Updater.publicKey != nil
        alert.addButton(withTitle: canInstall ? "Install and Relaunch" : "Open Download")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        guard canInstall else {
            NSWorkspace.shared.open(update.downloadURL)
            return
        }
        Updater.shared.download(update) { [weak self] result in
            switch result {
            case .success: self?.installStagedUpdate()
            case .failure(let error): self?.alert("Update failed", error.localizedDescription)
            }
        }
    }

    @objc private func installStagedUpdate() {
        do { try Updater.shared.installStaged() }
        catch { alert("Update failed", error.localizedDescription) }
    }

    @objc private func toggleDailyCheck() {
        Updater.shared.checkDaily.toggle()
    }

    @objc private func toggleAutoInstall() {
        Updater.shared.autoInstall.toggle()
        Updater.shared.installIfReady()
    }

    @objc private func chooseUpdateSource() {
        let picker = UpdateSourcePicker(current: Updater.shared.feedURL)
        let alert = NSAlert()
        alert.messageText = "Update source"
        alert.informativeText = "Where ScreenPeek looks for latest-mac.json: the project website, GitHub, "
            + "a folder served on this Mac, or any URL. Only updates signed with this build’s key are installed."
        alert.accessoryView = picker.view
        alert.addButton(withTitle: "Save and Check")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = picker.field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let url = picker.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: url), ["https", "http"].contains(parsed.scheme?.lowercased() ?? "") else {
            self.alert("Not a valid URL", "Enter an http:// or https:// address of a latest-mac.json file.")
            return
        }
        Updater.shared.feedURL = url
        checkForUpdates()
    }

    private func alert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func resetLink() {
        AccessToken.regenerate()
        showQR()
    }

    @objc private func openScreenRecordingSettings() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
