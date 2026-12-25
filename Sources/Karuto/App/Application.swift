import AppKit
import Carbon
import os

@main
struct KarutoApplication {
    @MainActor static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.dropFirst().first == "--cli" {
            app.setActivationPolicy(.prohibited)
            Task { @MainActor in
                let status = await KarutoCLI.run(Array(CommandLine.arguments.dropFirst(2)))
                exit(status)
            }
            app.run()
            return
        }
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let shortcutLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "local.karuto.app", category: "KeyboardShortcuts")
    private var statusItem: NSStatusItem?
    private var coordinator: CaptureCoordinator?
    private var keymap: KeymapController?
    private var keyMonitor: Any?
    private var actionItems: [ShortcutAction: [NSMenuItem]] = [:]
    private var stopItem: NSMenuItem?
    private var isTerminating = false
    private var appIconController: AppIconController?
    private var firstLaunchSetup: FirstLaunchSetup?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            #if KARUTO_DEV_BUILD
            let settings = AppSettings(defaults: UserDefaults(suiteName: "local.karuto.development") ?? .standard)
            let skipsSetup = CommandLine.arguments.contains("--dev-skip-setup")
            #else
            let settings = AppSettings()
            let skipsSetup = false
            #endif
            NSApp.appearance = settings.appearance.appearance
            let appIconController = AppIconController(settings: settings)
            self.appIconController = appIconController
            let store = try CaptureStore(); store.cleanExpired()
            let setupSupport = SystemSetupSupport()
            let coordinator = CaptureCoordinator(settings: settings, store: store, setupSupport: setupSupport)
            self.coordinator = coordinator
            coordinator.settingsUI.onAppIconChange = { [weak appIconController] in appIconController?.refresh() }
            appIconController.onChange = { [weak coordinator] in
                coordinator?.settingsUI.refreshAppIcon()
            }
            let keymap = KeymapController(settings: settings)
            self.keymap = keymap
            coordinator.configureKeymap(keymap)
            let firstLaunchSetup = FirstLaunchSetup(settings: settings, support: setupSupport, skipsSetup: skipsSetup, captureShortcut: { [weak keymap] in
                keymap?.activeCaptureShortcut
            }, openCapture: { [weak coordinator] in
                coordinator?.openToolbar()
            })
            self.firstLaunchSetup = firstLaunchSetup
            coordinator.settingsUI.onResumeSetup = { [weak firstLaunchSetup] in firstLaunchSetup?.show() }
            let mainMenu = NSMenu()
            let appMenuItem = NSMenuItem()
            let appMenu = NSMenu()
            add("Open Capture Toolbar", action: #selector(openCapture), command: .openCapture, to: appMenu)
            add("Settings…", action: #selector(settingsAction), command: .preferences, to: appMenu)
            add("Keyboard Shortcuts…", action: #selector(keymapAction), command: .keymap, to: appMenu)
            add("Close Preferences", action: #selector(closePreferencesAction), command: .closePreferences, to: appMenu)
            appMenu.addItem(.separator())
            add("Quit Karuto", action: #selector(quit), command: .quit, to: appMenu)
            appMenuItem.submenu = appMenu; mainMenu.addItem(appMenuItem)
            NSApp.mainMenu = mainMenu
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let menu = NSMenu()
            add("Open Capture Toolbar", action: #selector(openCapture), command: .openCapture, to: menu)
            add("Capture Previous Area", action: #selector(previousCapture), command: .previousArea, to: menu)
            add("Restore Last Capture", action: #selector(restore), command: .restoreCapture, to: menu)
            menu.addItem(.separator())
            let stop = add("Stop Capture", action: #selector(stopCapture), command: .stopCapture, to: menu); stop.isHidden = true; stopItem = stop
            add("Settings…", action: #selector(settingsAction), command: .preferences, to: menu)
            add("Keyboard Shortcuts…", action: #selector(keymapAction), command: .keymap, to: menu)
            add("About Karuto", action: #selector(about), to: menu)
            menu.addItem(.separator())
            add("Quit Karuto", action: #selector(quit), command: .quit, to: menu)
            item.menu = menu; statusItem = item
            refreshStatusIcon()
            coordinator.onStateChange = { [weak self, weak coordinator, weak keymap] in
                guard let self, let coordinator else { return }
                let shortcuts = Self.captureShortcutAvailability(phase: coordinator.phase,
                    ownsKeyboard: coordinator.ownsCaptureKeyboard, recordingBusy: coordinator.isRecordingBusy)
                self.stopItem?.isHidden = !shortcuts.showStop
                self.refreshStatusIcon()
                keymap?.setGlobalContexts(background: shortcuts.background, inProgress: shortcuts.inProgress)
            }
            keymap.onAction = { [weak self] action in self?.dispatch(action) }
            keymap.onChange = { [weak self] in self?.refreshKeymap() }
            keymap.onGlobalRegistrationChange = { [weak self] in self?.refreshMenuShortcuts() }
            keymap.onError = { error in
                // The menu shows the warning. Never take focus from capture to report a registration failure.
                Self.shortcutLog.error("\(error.localizedDescription, privacy: .public)")
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated {
                    guard let self, let keymap = self.keymap,
                          !keymap.isRecordingShortcut, NSApp.modalWindow == nil,
                          self.coordinator?.isCaptureMenuTracking != true else { return false }
                    if self.coordinator?.handleFocusedCaptureKeyEvent(event) == true { return true }
                    if event.isARepeat {
                        // Don't let a repeated application shortcut fall through to its native menu equivalent.
                        let binding = ShortcutBinding(keyCode: event.keyCode, modifiers: event.modifierFlags)
                        return keymap.configuration.action(for: binding, in: .application) != nil
                    }
                    guard let action = keymap.action(for: event, in: .application) else { return false }
                    self.dispatch(action)
                    return true
                }
                return handled ? nil : event
            }
            refreshKeymap()
            // Startup failures are indicated in the menu by refreshMenuShortcuts().
            do { try keymap.start() }
            catch { keymap.onError?(error) }
            let event = NSAppleEventManager.shared().currentAppleEvent
            let loginLaunch = event?.eventID == kAEOpenApplication
                && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
            if !loginLaunch { firstLaunchSetup.showIfAutomatic() }
        } catch {
            let alert = NSAlert(error: error); alert.runModal(); NSApp.terminate(nil)
        }
    }

    @discardableResult private func add(_ title: String, action: Selector, command: ShortcutAction? = nil, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item)
        if let command { actionItems[command, default: []].append(item) }
        return item
    }

    static func captureShortcutAvailability(phase: CaptureCoordinator.Phase, ownsKeyboard: Bool, recordingBusy: Bool)
        -> (background: Bool, inProgress: Bool, showStop: Bool) {
        let canStop = recordingBusy || phase == .scrolling || phase == .preparing || (phase == .selecting && !ownsKeyboard)
        return (!ownsKeyboard && phase == .idle, !ownsKeyboard && canStop, canStop)
    }

    private func refreshKeymap() {
        refreshMenuShortcuts()
        coordinator?.refreshKeymap()
    }

    private func refreshMenuShortcuts() {
        guard let keymap else { return }
        for (action, items) in actionItems {
            if action.scope == .global {
                // Carbon owns global chords. A native equivalent would still fire when Carbon is suspended.
                let shortcut = keymap.registeredGlobalBinding(for: action)?.displayString
                for item in items { item.subtitle = shortcut }
            } else {
                let binding = keymap.configuration.binding(for: action)
                for item in items {
                    if action == .keymap {
                        item.subtitle = keymap.hasUnavailableGlobalShortcut
                            ? "Keyboard shortcut unavailable. Choose another in Settings." : nil
                    }
                    item.keyEquivalent = binding?.menuKeyEquivalent ?? ""
                    item.keyEquivalentModifierMask = binding?.modifierFlags ?? []
                }
            }
        }
        let shortcut = keymap.activeCaptureShortcut?.displayString
        // A native status item tooltip can linger over other apps after hover ends.
        statusItem?.button?.setAccessibilityHelp(shortcut.map { "Open capture with \($0)" } ?? "Open capture from this menu")
    }

    private func refreshStatusIcon() {
        guard let button = statusItem?.button else { return }
        if coordinator?.isRecording == true {
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Karuto recording")
        } else {
            button.image = Self.menuBarImage()
        }
    }

    private static func menuBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let corners = NSBezierPath()
            corners.lineWidth = 1.35
            corners.lineCapStyle = .round
            for (x, y, dx, dy) in [(2.0, 2.0, 1.0, 1.0), (16, 2, -1, 1), (2, 16, 1, -1), (16, 16, -1, -1)] {
                corners.move(to: NSPoint(x: x + 3 * dx, y: y))
                corners.line(to: NSPoint(x: x, y: y))
                corners.line(to: NSPoint(x: x, y: y + 3 * dy))
            }
            corners.stroke()
            NSColor.black.setFill()
            let mark = NSBezierPath()
            mark.move(to: NSPoint(x: 6, y: 5))
            mark.line(to: NSPoint(x: 7.7, y: 5))
            mark.line(to: NSPoint(x: 7.7, y: 8))
            mark.line(to: NSPoint(x: 10.8, y: 5))
            mark.line(to: NSPoint(x: 13, y: 5))
            mark.line(to: NSPoint(x: 9.2, y: 9))
            mark.line(to: NSPoint(x: 12.8, y: 13))
            mark.line(to: NSPoint(x: 10.7, y: 13))
            mark.line(to: NSPoint(x: 7.7, y: 9.7))
            mark.line(to: NSPoint(x: 7.7, y: 13))
            mark.line(to: NSPoint(x: 6, y: 13))
            mark.close()
            mark.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Karuto"
        return image
    }

    private func dispatch(_ action: ShortcutAction) {
        if let launch = action.overlayLaunch {
            requestCaptureToolbar(mode: launch.mode, region: launch.region, preselectLastArea: action == .openLastArea)
            return
        }
        switch action {
        case .previousArea: previousCapture()
        case .restoreCapture: coordinator?.restoreRecent()
        case .stopCapture: coordinator?.stop()
        case .preferences: coordinator?.showSettings()
        case .closePreferences: coordinator?.settingsUI.close()
        case .keymap: coordinator?.showKeymap()
        case .quit: NSApp.terminate(nil)
        default: break // Overlay commands are owned by the selection controller.
        }
    }
    private func requestCaptureToolbar(mode: CaptureMode, region: CaptureRegion?, preselectLastArea: Bool = false) {
        guard let coordinator, coordinator.phase == .idle, firstLaunchSetup?.interceptCapture() != true else { return }
        coordinator.openToolbar(initialMode: mode, initialRegion: region, preselectLastArea: preselectLastArea)
    }
    @objc private func openCapture() { requestCaptureToolbar(mode: .snapshot, region: nil) }
    @objc private func previousCapture() {
        guard let coordinator else { return }
        if coordinator.phase == .idle, firstLaunchSetup?.interceptCapture() == true { return }
        coordinator.capturePrevious()
    }
    @objc private func restore() { coordinator?.restoreRecent() }
    @objc private func settingsAction() { coordinator?.showSettings() }
    @objc private func closePreferencesAction() { coordinator?.settingsUI.close() }
    @objc private func keymapAction() { coordinator?.showKeymap() }
    @objc private func stopCapture() { coordinator?.stop() }
    @objc private func about() {
        let alert = NSAlert()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        alert.messageText = version.map { "Karuto \($0) Alpha" } ?? "Karuto Alpha"
        alert.informativeText = "Native screenshots, screen recording, and scrolling appshots. Files stay on your Mac.\n\nConfigure every app shortcut in Settings → Keyboard Shortcuts."
        alert.runModal()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        firstLaunchSetup?.showIfAutomatic()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        guard let coordinator else { return .terminateNow }
        if coordinator.phase == .finalizing { return .terminateCancel }
        if coordinator.phase != .idle || coordinator.isRecordingBusy {
            isTerminating = true
            coordinator.finishForTermination { [weak self] finished in
                if !finished { self?.isTerminating = false }
                NSApp.reply(toApplicationShouldTerminate: finished)
            }
            return .terminateLater
        }
        keymap?.shutdown()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        keymap?.shutdown()
    }
}
