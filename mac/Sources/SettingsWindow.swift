import Cocoa

/// The app's one real window: status, phone link, options, updates, about, quit.
/// It opens from the menu (Settings… ⌘,), on first run, and whenever the app is
/// launched again while it runs (Finder, Spotlight, Launchpad). That last way is
/// how you reach everything when the menu-bar icon is hidden.
///
/// The content is rebuilt from the current state on every `refresh()`. It is
/// small, so this is simpler than keeping dozens of controls in sync.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private static let contentWidth: CGFloat = 440

    private unowned let app: AppDelegate
    private let stack = NSStackView()
    private var targets: [ActionTarget] = []   // controls hold their targets weakly
    // The previous build's controls and targets. A button's action may still be running
    // (e.g. inside a modal alert, during which refreshes do happen) when the next
    // rebuild replaces it, so keep them alive for one more build.
    private var retired: [AnyObject] = []
    private var refreshPending = false
    private var positioned = false

    init(app: AppDelegate) {
        self.app = app
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "My Screen"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: SettingsWindowController.contentWidth + 40),
        ])
        window.contentView = container
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        rebuild()
        if !positioned { window?.center(); positioned = true }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Coalesced and deferred: a control's action may trigger it, and the control
    /// (and its target) must not be torn down while that action is still running.
    func refresh() {
        guard window?.isVisible == true, !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshPending = false
            self?.rebuild()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refresh()   // e.g. permissions granted in System Settings meanwhile
    }

    // MARK: Content

    private func rebuild() {
        retired = (targets as [AnyObject]) + (stack.arrangedSubviews as [AnyObject])
        targets.removeAll()
        for view in stack.arrangedSubviews { view.removeFromSuperview() }

        addHeader()
        addStatus()
        addPhone()
        addOptions()
        addUpdates()
        addFooter()
        resizeKeepingTop()
    }

    private func addHeader() {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
        ])
        let title = NSTextField(labelWithString: "My Screen")
        title.font = .boldSystemFont(ofSize: 15)
        let subtitle = secondary("See this Mac’s screen from your phone · version \(Updater.currentVersion)",
                                 wraps: false)
        let text = NSStackView(views: [title, subtitle])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        add(row([icon, text]))
    }

    private func addStatus() {
        section("Status")
        if let error = app.serverError {
            let label = wrapping("Server error: \(error)")
            label.textColor = .systemRed
            add(label)
        } else if app.connected.isEmpty {
            add(wrapping("Not being viewed right now."))
        } else {
            for client in app.connected {
                let label = NSTextField(labelWithString: "📱 \(ClientTracker.label(for: client.address))"
                                                       + "  · since \(AppDelegate.shortTime(client.since))")
                add(row([label, button("Rename…") { [unowned self] _ in
                    self.app.renameDevice(address: client.address)
                }]))
            }
        }
        if !CGPreflightScreenCaptureAccess() {
            let label = NSTextField(labelWithString: "⚠︎ No Screen Recording permission yet.")
            label.textColor = .systemOrange
            add(row([label, button("Open System Settings…") { [unowned self] _ in
                self.app.openScreenRecordingSettings()
            }]))
        }
    }

    private func addPhone() {
        section("Phone")
        let urls = app.phoneURLs()
        guard let first = urls.first else {
            add(wrapping("No network connection."))
            return
        }
        add(wrapping("Open this on your phone (same Wi-Fi), or scan the QR code:"))
        let link = NSTextField(labelWithString: first)
        link.isSelectable = true
        link.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        link.lineBreakMode = .byTruncatingMiddle
        link.widthAnchor.constraint(lessThanOrEqualToConstant: SettingsWindowController.contentWidth).isActive = true
        add(link)
        add(row([
            button("Show QR Code…") { [unowned self] _ in self.app.showQR() },
            button("Copy Link") { [unowned self] _ in self.app.copyLink(first) },
            button("Reset Link…") { [unowned self] _ in self.app.resetLink() },
        ]))
    }

    private func addOptions() {
        section("Options")
        let modes = AppDelegate.MenuBarIconMode.allCases
        let popup = NSPopUpButton()
        popup.addItems(withTitles: modes.map { $0.title })
        popup.selectItem(at: modes.firstIndex(of: app.menuBarIconMode) ?? 0)
        bind(popup) { [unowned self] sender in
            guard let popup = sender as? NSPopUpButton, modes.indices.contains(popup.indexOfSelectedItem) else { return }
            self.app.menuBarIconMode = modes[popup.indexOfSelectedItem]
        }
        add(row([NSTextField(labelWithString: "Menu bar icon:"), popup]))
        add(secondary("When the icon is hidden, open My Screen again (Finder, Spotlight or Launchpad) to get this window. "
                      + "“Only while being viewed” still shows the red eye whenever someone watches your screen."))

        add(checkbox("Keep display awake while viewed", app.keepDisplayAwake) { [unowned self] on in
            self.app.keepDisplayAwake = on
        })
        add(checkbox("Allow switching Spaces from the phone (sends Ctrl+←/→)", SpaceSwitcher.enabled) { [unowned self] on in
            self.app.setSpaceSwitching(on)
        })
        if SpaceSwitcher.enabled && !SpaceSwitcher.trusted {
            add(row([secondary("Needs the Accessibility permission.", wraps: false),
                     button("Grant…") { [unowned self] _ in self.app.openAccessibilitySettings() }]))
        }
    }

    private func addUpdates() {
        section("Updates")
        let updater = Updater.shared
        var status = "Version \(Updater.currentVersion)"
        if updater.busy {
            status += " · checking…"
        } else if let error = updater.lastError {
            status += " · last check failed: \(error)"
        } else if let last = updater.lastCheck {
            status += " · checked " + RelativeDateTimeFormatter().localizedString(for: last, relativeTo: Date())
        }
        add(wrapping(status))

        if let staged = updater.staged {
            add(button("Restart to Update to \(staged.update.version)") { [unowned self] _ in
                self.app.installStagedUpdate()
            })
        } else if let update = updater.available {
            add(button("Update to \(update.version)…") { [unowned self] _ in self.app.offerAvailableUpdate() })
        }

        let check = button(updater.busy ? "Checking…" : "Check Now") { [unowned self] _ in self.app.checkForUpdates() }
        check.isEnabled = !updater.busy
        let source = secondary("from " + (URL(string: updater.feedURL)?.host ?? updater.feedURL), wraps: false)
        add(row([check, button("Source…") { [unowned self] _ in self.app.chooseUpdateSource() }, source]))

        add(checkbox("Check once a day", updater.checkDaily) { [unowned self] on in
            Updater.shared.checkDaily = on
            self.refresh()
        })
        let auto = checkbox("Download and install automatically (only while nobody is viewing)",
                            updater.autoInstall && Updater.publicKey != nil) { on in
            Updater.shared.autoInstall = on
            Updater.shared.installIfReady()
        }
        auto.isEnabled = updater.checkDaily && Updater.publicKey != nil
        add(auto)
        if Updater.publicKey == nil {
            add(secondary("This build has no update key, so updates can only be downloaded by hand."))
        }
    }

    private func addFooter() {
        let line = NSBox()
        line.boxType = .separator
        line.widthAnchor.constraint(equalToConstant: SettingsWindowController.contentWidth).isActive = true
        add(line)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = row([
            button("About My Screen") { [unowned self] _ in self.app.showAbout() },
            spacer,
            button("Quit My Screen") { [unowned self] _ in self.app.quit() },
        ])
        footer.widthAnchor.constraint(equalToConstant: SettingsWindowController.contentWidth).isActive = true
        add(footer)
    }

    // MARK: Building blocks

    private func add(_ view: NSView) {
        stack.addArrangedSubview(view)
    }

    private func section(_ title: String) {
        let label = NSTextField(labelWithString: title.uppercased())
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        if !stack.arrangedSubviews.isEmpty { stack.setCustomSpacing(16, after: stack.arrangedSubviews.last!) }
        add(label)
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func wrapping(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.preferredMaxLayoutWidth = SettingsWindowController.contentWidth
        return label
    }

    private func secondary(_ text: String, wraps: Bool = true) -> NSTextField {
        let label = wraps ? wrapping(text) : NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func button(_ title: String, _ handler: @escaping (Any?) -> Void) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.bezelStyle = .rounded
        bind(button, handler)
        return button
    }

    private func checkbox(_ title: String, _ on: Bool, _ handler: @escaping (Bool) -> Void) -> NSButton {
        let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        box.state = on ? .on : .off
        bind(box) { sender in handler((sender as? NSButton)?.state == .on) }
        return box
    }

    private func bind(_ control: NSControl, _ handler: @escaping (Any?) -> Void) {
        let target = ActionTarget(handler)
        targets.append(target)
        control.target = target
        control.action = #selector(ActionTarget.fire(_:))
    }

    private func resizeKeepingTop() {
        guard let window = window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }
}

/// Closure target for AppKit controls (which keep their target weakly).
private final class ActionTarget: NSObject {
    private let handler: (Any?) -> Void
    init(_ handler: @escaping (Any?) -> Void) { self.handler = handler }
    @objc func fire(_ sender: Any?) {
        withExtendedLifetime(self) { handler(sender) }
    }
}
