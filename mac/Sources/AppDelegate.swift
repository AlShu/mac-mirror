import Cocoa
import IOKit.pwr_mgt
import SystemConfiguration

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// When the menu-bar icon is shown. Hidden icons keep the menu bar tidy; the
    /// settings window is then reached by launching the app again.
    enum MenuBarIconMode: String, CaseIterable {
        case always, whileViewed, never

        var title: String {
            switch self {
            case .always:      return "Always"
            case .whileViewed: return "Only while being viewed"
            case .never:       return "Never"
            }
        }
    }

    private var statusItem: NSStatusItem!
    private let hub = StreamHub()
    private let clients = ClientTracker()
    private lazy var server = PeekServer(hub: hub, clients: clients)
    private(set) var serverError: String?
    private var watching = false
    private(set) var connected: [ClientTracker.Client] = []
    private var blinkTimer: Timer?
    private var blinkFrame = 0
    private var displayAssertion: IOPMAssertionID = 0
    private var qrWindow: QRWindowController?
    private var settingsWindow: SettingsWindowController?
    private var launchedAsLoginItem = false

    /// `defaults write com.local.myscreen port 9000` to change.
    private var port: UInt16 {
        let port = UserDefaults.standard.integer(forKey: "port")
        return (1024...65535).contains(port) ? UInt16(port) : 8765
    }

    var keepDisplayAwake: Bool {
        get { UserDefaults.standard.object(forKey: "keepDisplayAwake") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "keepDisplayAwake")
            updateDisplayAssertion()
        }
    }

    var menuBarIconMode: MenuBarIconMode {
        get { UserDefaults.standard.string(forKey: "menuBarIcon").flatMap(MenuBarIconMode.init) ?? .always }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "menuBarIcon")
            updateIcon()
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Started by the login item, or by the user? Only the latter should open a window.
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
                == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        _ = AccessToken.current

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.toolTip = "My Screen"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false   // items are enabled/disabled explicitly
        statusItem.menu = menu
        updateIcon()

        hub.onWatchingChanged = { [weak self] watching in self?.setWatching(watching) }
        clients.onChange = { [weak self] connected in
            // A device that wasn't here before just connected: the QR code did its job.
            let known = Set((self?.connected ?? []).map { $0.address })
            let joined = connected.contains { !known.contains($0.address) }
            self?.connected = connected
            self?.updateIcon()
            if joined { self?.qrWindow?.close() }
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

        // First run, or opened by hand with the icon hidden: show the window, so
        // launching the app always visibly does something.
        let firstRun = !UserDefaults.standard.bool(forKey: "launchedBefore")
        UserDefaults.standard.set(true, forKey: "launchedBefore")
        if firstRun || (menuBarIconMode != .always && !launchedAsLoginItem) {
            showSettings()
        }
    }

    /// The app was launched again while running (Finder, Spotlight, Launchpad, `open`).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    // MARK: Status

    /// Plain eye when nobody is connected; red laser eye with a blinking pupil while
    /// any device is; crossed-out eye when the server could not start. Whether it is
    /// in the menu bar at all depends on `menuBarIconMode`.
    private func updateIcon() {
        let blinking = serverError == nil && !connected.isEmpty
        switch menuBarIconMode {
        case .always:      statusItem.isVisible = true
        case .whileViewed: statusItem.isVisible = blinking || serverError != nil
        case .never:       statusItem.isVisible = false
        }

        let animate = blinking && statusItem.isVisible
        if animate, blinkTimer == nil {
            blinkFrame = 0
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self = self else { return }
                self.blinkFrame = 1 - self.blinkFrame
                self.statusItem.button?.image = EyeIcon.watched[self.blinkFrame]
            }
            RunLoop.main.add(timer, forMode: .common)   // keep blinking while the menu is open
            blinkTimer = timer
        } else if !animate {
            blinkTimer?.invalidate()
            blinkTimer = nil
        }

        if let error = serverError {
            let image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "My Screen")
            image?.isTemplate = true
            statusItem.button?.image = image
            statusItem.button?.toolTip = "My Screen — \(error)"
        } else if blinking {
            statusItem.button?.image = EyeIcon.watched[blinkFrame]
            statusItem.button?.toolTip = "My Screen — viewed by "
                + connected.map { ClientTracker.label(for: $0.address) }.joined(separator: ", ")
        } else {
            statusItem.button?.image = EyeIcon.idle
            statusItem.button?.toolTip = "My Screen"
        }
        settingsWindow?.refresh()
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
                                        "My Screen: someone is viewing the screen" as CFString,
                                        &displayAssertion)
        } else if !want, displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion)
            displayAssertion = 0
        }
    }

    // MARK: Menu (short: everything else lives in the settings window)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let error = serverError {
            addInfo("Server error: \(error)", to: menu)
        } else if connected.isEmpty {
            addInfo("No devices connected", to: menu)
        } else {
            addInfo("Connected devices:", to: menu)
            for client in connected {
                let item = NSMenuItem(title: "    📱 \(ClientTracker.label(for: client.address))"
                                          + "  · since \(AppDelegate.shortTime(client.since))",
                                      action: nil, keyEquivalent: "")
                let sub = NSMenu()
                let rename = add("Rename…", #selector(renameDeviceItem(_:)), to: sub)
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
        let spaces = add("Allow Switching Spaces from Phone", #selector(toggleSpaceSwitching), to: menu)
        spaces.state = SpaceSwitcher.enabled ? .on : .off
        if SpaceSwitcher.enabled && !SpaceSwitcher.trusted {
            add("    Grant Accessibility Permission…", #selector(grantAccessibility), to: menu)
        }

        menu.addItem(.separator())
        add("Show QR Code…", #selector(showQR), to: menu)
        add("Settings…", #selector(showSettings), key: ",", to: menu)

        menu.addItem(.separator())
        if let staged = Updater.shared.staged {
            add("Restart to Update to \(staged.update.version)", #selector(installStagedUpdate), to: menu)
        } else if let update = Updater.shared.available {
            add("Update to \(update.version) Available…", #selector(offerAvailableUpdate), to: menu)
        }
        add("About My Screen", #selector(showAbout), to: menu)
        add("Quit My Screen", #selector(quit), key: "q", to: menu)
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

    static func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    // MARK: Actions (used by the menu and the settings window)

    @objc func showSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindowController(app: self) }
        settingsWindow?.show()
    }

    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "See your Mac’s screen from your phone, on your own network."),
        ])
    }

    func phoneURLs() -> [String] {
        let token = AccessToken.current
        var hosts = LocalAddresses.ipv4()
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String? {
            hosts.append("\(name).local")
        }
        return hosts.map { "http://\($0):\(port)/?t=\(token)" }
    }

    func renameDevice(address: String) {
        let alert = NSAlert()
        alert.messageText = "Name for \(address)"
        alert.informativeText = "Shown instead of the bare IP address. The name sticks to this IP."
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
        updateIcon()   // refresh the tooltip and the window
    }

    @objc private func renameDeviceItem(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        renameDevice(address: address)
    }

    @objc private func forgetDeviceName(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        ClientTracker.setName(nil, for: address)
        updateIcon()
    }

    func copyLink(_ url: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    @objc func showQR() {
        if qrWindow == nil { qrWindow = QRWindowController() }
        qrWindow?.show(urls: phoneURLs())
    }

    /// Off by default: it is the one thing that lets the phone send input (Ctrl+←/→) to the Mac.
    func setSpaceSwitching(_ enabled: Bool) {
        SpaceSwitcher.enabled = enabled
        if enabled && !SpaceSwitcher.trusted { SpaceSwitcher.requestTrust() }
        settingsWindow?.refresh()
    }

    @objc private func toggleSpaceSwitching() {
        setSpaceSwitching(!SpaceSwitcher.enabled)
    }

    @objc private func grantAccessibility() {
        openAccessibilitySettings()
    }

    func openAccessibilitySettings() {
        SpaceSwitcher.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openScreenRecordingSettings() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func resetLink() {
        let alert = NSAlert()
        alert.messageText = "Reset the phone link?"
        alert.informativeText = "Every phone that uses the current link is signed out and has to scan the new QR code."
        alert.addButton(withTitle: "Reset Link")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        AccessToken.regenerate()
        settingsWindow?.refresh()
        showQR()
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }

    // MARK: Updates

    func checkForUpdates() {
        Updater.shared.check { [weak self] result in
            self?.settingsWindow?.refresh()
            switch result {
            case .failure(let error):
                self?.alert("Couldn’t check for updates",
                            error.localizedDescription + "\n\nSource: \(Updater.shared.feedURL)")
            case .success(nil):
                self?.alert("My Screen is up to date", "Version \(Updater.currentVersion) is the newest one.")
            case .success(.some):
                self?.offerAvailableUpdate()
            }
        }
        settingsWindow?.refresh()   // shows "Checking…"
    }

    @objc func offerAvailableUpdate() {
        guard let update = Updater.shared.available else { return }
        let alert = NSAlert()
        alert.messageText = "My Screen \(update.version) is available"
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

    @objc func installStagedUpdate() {
        do { try Updater.shared.installStaged() }
        catch { alert("Update failed", error.localizedDescription) }
    }

    func chooseUpdateSource() {
        let picker = UpdateSourcePicker(current: Updater.shared.feedURL)
        let alert = NSAlert()
        alert.messageText = "Update source"
        alert.informativeText = "Where My Screen looks for latest-mac.json: the project website, GitHub, "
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
}
