import AppKit
import ServiceManagement
import Testing
@testable import Karuto

@MainActor
struct SetupSettingsTests {
    @Test func skippingSetupLeavesOnboardingProgressIntact() throws {
        _ = NSApplication.shared
        let suite = "KarutoTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let support = SetupSupportProbe()
        support.screen = .notEnabled
        let setup = FirstLaunchSetup(settings: settings, support: support, skipsSetup: true,
                                     captureShortcut: { nil }, openCapture: {})
        let windows = Set(NSApp.windows.map(ObjectIdentifier.init))

        setup.showIfAutomatic()
        #expect(!setup.interceptCapture())
        #expect(Set(NSApp.windows.map(ObjectIdentifier.init)) == windows)
        #expect(settings.firstLaunchStep == .screenRecording)
        #expect(!settings.firstLaunchSetupDeferred)
        #expect(support.screenRequests == 0)
    }

    @Test func onboardingRequestsOnlyTheCurrentPermissionAndResumesAfterReopen() async throws {
        _ = NSApplication.shared
        let suite = "KarutoTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let support = SetupSupportProbe()
        support.screen = .notEnabled
        support.accessibility = .notEnabled
        let first = FirstLaunchSetup(settings: settings, support: support, captureShortcut: { nil }, openCapture: {})
        first.showIfAutomatic()
        let firstWindow = try #require(NSApp.windows.first { $0.title == "Set up Karuto" })
        firstWindow.title = "First setup fixture"
        defer { if firstWindow.isVisible { firstWindow.close() } }
        let firstRoot = try #require(firstWindow.contentView)
        #expect(support.screenRequests == 0)
        try click("Enable Screen Access…", in: firstRoot)
        #expect(support.screenRequests == 1)
        #expect(settings.firstLaunchStep == .screenRecording)
        try click("Set Up Later", in: firstRoot)
        #expect(settings.firstLaunchSetupDeferred)
        first.showIfAutomatic()
        #expect(!NSApp.windows.contains { $0.title == "Set up Karuto" })

        first.show()
        let reopenedWindow = try #require(NSApp.windows.first { $0.title == "Set up Karuto" })
        reopenedWindow.title = "Resumed setup fixture"
        defer { if reopenedWindow.isVisible { reopenedWindow.close() } }
        try click("Open System Settings…", in: try #require(reopenedWindow.contentView))
        await Task.yield()
        #expect(support.openedURLs == [SetupPermission.screenRecording.settingsURL])
        support.screen = .allowed
        first.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: reopenedWindow))
        #expect(settings.firstLaunchStep == .accessibility)
        let root = try #require(reopenedWindow.contentView)
        try click("Skip", in: root)
        #expect(settings.firstLaunchStep == .microphone)
        try click("Skip", in: root)
        #expect(settings.firstLaunchStep == .screenshotShortcuts)
        #expect(texts(root).contains("Decide later in Karuto Settings → Keyboard Shortcuts."))
        root.layoutSubtreeIfNeeded()
        let stepLabel = try #require(descendants(root).compactMap { $0 as? NSTextField }.first {
            $0.stringValue == "Screenshot Shortcuts"
        })
        #expect(stepLabel.frame.width >= stepLabel.intrinsicContentSize.width - 1)
        try click("Decide Later", in: root)
        #expect(settings.firstLaunchStep == .ready)
        try click("Done", in: root)
        #expect(AppSettings(defaults: defaults).firstLaunchStep == .finished)
        #expect(!reopenedWindow.isVisible)
    }

    @Test func setupShowsCurrentAccessAndOpensTheCorrectSystemPages() async throws {
        let support = SetupSupportProbe()
        support.screen = .notEnabled
        support.accessibility = .notEnabled
        let (controller, window, root) = try fixture(support: support)
        defer { controller.close() }
        root.layoutSubtreeIfNeeded()
        let views = descendants(root)
        #expect(texts(root).contains("Not requested"))
        for permission in SetupPermission.allCases {
            let button = try #require(views.compactMap { $0 as? NSButton }.first {
                $0.accessibilityLabel() == "Open \(permission.title) settings"
            })
            #expect(root.bounds.contains(button.convert(button.bounds, to: root)))
            #expect(button.frame.width >= 120)
            _ = button.sendAction(button.action, to: button.target)
        }
        await Task.yield()
        #expect(support.screenRequests == 1)
        #expect(support.accessibilityRequests == 1)
        #expect(support.microphoneRequests == 1)
        #expect(support.openedURLs.map(\.absoluteString) == [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        ])
        let login = try #require(views.compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == "Open Login Items settings"
        })
        #expect(root.bounds.contains(login.convert(login.bounds, to: root)))
        _ = login.sendAction(login.action, to: login.target)
        #expect(support.loginPagesOpened == 1)

        support.loginStatus = .notFound
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        #expect(texts(root).contains("Not enabled. Turn on Launch at login to add Karuto."))
        support.microphone = .allowed
        support.loginStatus = .enabled
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
        #expect(!texts(root).contains("Not requested"))
        #expect(texts(root).contains("Enabled. Karuto will stay in the menu bar at login."))
    }

    @Test func loginToggleReflectsApprovalAndRollsBackOnFailure() async throws {
        let support = SetupSupportProbe()
        let (controller, _, root) = try fixture(support: support)
        defer { controller.close() }
        let toggle = try #require(descendants(root).compactMap { $0 as? NSSwitch }.first {
            $0.accessibilityLabel() == "Launch Karuto at login"
        })
        #expect(toggle.state == .off)
        support.nextLoginStatus = .requiresApproval
        toggle.state = .on
        _ = toggle.sendAction(toggle.action, to: toggle.target)
        #expect(!toggle.isEnabled)
        try await waitUntilEnabled(toggle)
        #expect(toggle.state == .on)
        #expect(support.updates == [true])
        #expect(texts(root).contains("Approval needed. Allow Karuto in Login Items."))

        support.loginError = NSError(domain: "SetupTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Test registration failure"])
        toggle.state = .off
        _ = toggle.sendAction(toggle.action, to: toggle.target)
        try await waitUntilEnabled(toggle)
        #expect(toggle.state == .on)
        #expect(support.loginStatus == .requiresApproval)
        #expect(texts(root).contains { $0.contains("Test registration failure") })

        support.loginError = nil
        support.nextLoginStatus = .notRegistered
        toggle.state = .off
        _ = toggle.sendAction(toggle.action, to: toggle.target)
        try await waitUntilEnabled(toggle)
        #expect(toggle.state == .off)
        #expect(support.updates == [true, false, false])
    }

    private func waitUntilEnabled(_ button: NSControl) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !button.isEnabled && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(button.isEnabled)
    }

    private func fixture(support: SetupSupportProbe) throws -> (SettingsController, NSWindow, NSView) {
        _ = NSApplication.shared
        let suite = "KarutoTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = SettingsController(settings: AppSettings(defaults: defaults), setupSupport: support)
        controller.show()
        let window = try #require(NSApp.windows.first { $0.title == "Karuto Settings" })
        // Async tests must not look like another suite's live Preferences window.
        window.title = "Setup fixture " + UUID().uuidString
        window.orderOut(nil)
        let root = try #require(window.contentView)
        let setup = try #require(descendants(root).compactMap { $0 as? SettingsNavigationButton }.first { $0.title == "Setup" })
        _ = setup.sendAction(setup.action, to: setup.target)
        return (controller, window, root)
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private func texts(_ view: NSView) -> [String] { descendants(view).compactMap { ($0 as? NSTextField)?.stringValue } }

    private func click(_ title: String, in root: NSView) throws {
        root.layoutSubtreeIfNeeded()
        let button = try #require(descendants(root).compactMap { $0 as? NSButton }.first { $0.title == title })
        #expect(root.bounds.contains(button.convert(button.bounds, to: root)))
        _ = button.sendAction(button.action, to: button.target)
    }
}

@MainActor
private final class SetupSupportProbe: SetupSupporting {
    var screen: SetupAuthorization = .allowed
    var accessibility: SetupAuthorization = .allowed
    var microphone: SetupAuthorization = .notRequested
    var loginStatus: SMAppService.Status = .notRegistered
    var nextLoginStatus: SMAppService.Status = .enabled
    var loginError: Error?
    var updates: [Bool] = []
    var openedURLs: [URL] = []
    var loginPagesOpened = 0
    var screenRequests = 0
    var accessibilityRequests = 0
    var microphoneRequests = 0
    func requestScreenRecording() { screenRequests += 1 }
    func requestAccessibility() { accessibilityRequests += 1 }
    func requestMicrophone() async { microphoneRequests += 1 }
    func authorization(for permission: SetupPermission) -> SetupAuthorization {
        switch permission {
        case .screenRecording: screen
        case .accessibility: accessibility
        case .microphone: microphone
        }
    }
    func setLaunchAtLogin(_ enabled: Bool) async throws {
        updates.append(enabled)
        if let loginError { throw loginError }
        loginStatus = nextLoginStatus
    }
    func openSettings(for permission: SetupPermission) throws { openedURLs.append(permission.settingsURL) }
    func openLoginItems() { loginPagesOpened += 1 }
}
