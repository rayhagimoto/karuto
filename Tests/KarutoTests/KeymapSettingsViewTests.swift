import AppKit
import Testing
@testable import Karuto

@MainActor
struct KeymapSettingsViewTests {
    @Test func contextsHaveOneHeaderAndFollowSearchVisibility() throws {
        _ = NSApplication.shared
        let suite = "KeymapSettingsViewTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keymap = KeymapController(settings: AppSettings(defaults: defaults), global: GlobalShortcut(backend: InactiveBackend()))
        let view = KeymapSettingsView(keymap: keymap)
        view.frame = CGRect(x: 0, y: 0, width: 620, height: 500)
        let search = try #require(view.subviews.compactMap { $0 as? NSSearchField }.first)
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let rows = try #require(scroll.documentView?.subviews.first as? NSStackView)
        let actionsByGroup = Dictionary(grouping: ShortcutAction.allCases, by: \.group)
        let recordPrefix = "Record shortcut for "

        func visibleSections() -> [(header: String, records: [String])] {
            var sections: [(String, [String])] = []
            for case let row as NSStackView in rows.arrangedSubviews where !row.isHidden {
                if let record = row.subviews.compactMap({ ($0 as? NSButton)?.accessibilityLabel() })
                    .first(where: { $0.hasPrefix(recordPrefix) }) {
                    if sections.isEmpty { sections.append(("", [])) }
                    sections[sections.count - 1].1.append(record)
                } else if let title = row.subviews.compactMap({ ($0 as? NSTextField)?.stringValue })
                    .first(where: { actionsByGroup[$0] != nil }) {
                    sections.append((title, []))
                }
            }
            return sections
        }

        func filter(_ query: String) throws {
            search.stringValue = query
            let action = try #require(search.action)
            #expect(NSApp.sendAction(action, to: search.target, from: search))
            view.layoutSubtreeIfNeeded()
        }

        view.layoutSubtreeIfNeeded()
        let fullSections = visibleSections()
        #expect(fullSections.count == actionsByGroup.count)
        #expect(Set(fullSections.map(\.header)) == Set(actionsByGroup.keys))
        for (header, records) in fullSections {
            #expect(records == actionsByGroup[header]?.map { recordPrefix + $0.title })
        }

        // These actions share a routing scope but have different contexts.
        let recording = ShortcutAction.snapshotMode
        let selection = ShortcutAction.copyScreenshot
        #expect(recording.scope == selection.scope)
        #expect(recording.group != selection.group)
        try filter(recording.group)
        let recordingSections = visibleSections()
        let recordingRecords = try #require(recordingSections.first(where: { $0.header == recording.group })?.records)
        #expect(recordingRecords.contains(recordPrefix + recording.title))
        #expect(!recordingSections.contains { $0.header == ShortcutAction.preferences.group })
        try filter(selection.title)
        let selectionSections = visibleSections()
        #expect(selectionSections.map(\.header) == [selection.group])
        #expect(selectionSections.first?.records == [recordPrefix + selection.title])
        try filter("zzzqqq")
        #expect(visibleSections().isEmpty)
        try filter("")
        #expect(visibleSections().map(\.header) == fullSections.map(\.header))
    }
}

@MainActor
private final class InactiveBackend: GlobalHotKeyBackend {
    var onPress: ((UInt32) -> Void)?
    func register(_ binding: ShortcutBinding, id: UInt32) -> Bool { false }
    func unregister(id: UInt32) {}
    func shutdown() {}
}
