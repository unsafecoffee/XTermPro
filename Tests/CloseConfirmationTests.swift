import AppKit
import Testing

@testable import XTermPro

@Test @MainActor func closeTabOnlyRemembersAnExplicitlyConfirmedChoice() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let desk = Desk(Studio(store: store))
    let tab = desk.open(start: false)
    tab.state = .online
    let revision = store.data.revision
    for response in [NSApplication.ModalResponse.alertFirstButtonReturn, .abort, .alertSecondButtonReturn] {
        let accepted = desk.approveClose([tab], closingTab: true) { alert in
            #expect(alert.showsSuppressionButton)
            #expect(alert.suppressionButton?.state == .off)
            #expect(alert.buttons.first?.keyEquivalent == "\r")
            #expect(alert.buttons.last?.hasDestructiveAction == true)
            if response != .alertSecondButtonReturn { alert.suppressionButton?.state = .on }
            return response
        }
        #expect(accepted == (response == .alertSecondButtonReturn))
        #expect(store.data.revision == revision)
        #expect(store.prefs.enabled("device.confirmCloseTab"))
    }
    let accepted = desk.approveClose([tab], closingTab: true) { alert in
        alert.suppressionButton?.state = .on
        return .alertSecondButtonReturn
    }
    #expect(accepted)
    let reopened = Catalog(root: root)
    #expect(!reopened.prefs.enabled("device.confirmCloseTab"))
    #expect(reopened.prefs.enabled("confirmClose"))
    #expect(reopened.prefs.portable["device.confirmCloseTab"] == nil)
    let next = Desk(Studio(store: reopened))
    let other = next.open(start: false)
    other.state = .online
    let skipped = next.approveClose([other], closingTab: true) { _ in
        Issue.record("A remembered tab close prompted again")
        return .abort
    }
    #expect(skipped)
}

@Test @MainActor func closeTabPreferenceDoesNotSuppressOtherActions() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    let desk = Desk(Studio(store: store))
    let tab = desk.open(start: false)
    let idle = desk.open(start: false)
    let noPrompt: (NSAlert) -> NSApplication.ModalResponse = { _ in
        Issue.record("Unexpected close confirmation")
        return .abort
    }
    #expect(desk.approveClose([idle], closingTab: true, present: noPrompt))
    tab.state = .online
    store.set("device.confirmCloseTab", "0")
    for list in [[tab], [tab, idle]] {
        let allowed = desk.approveClose(list) { alert in
            #expect(!alert.showsSuppressionButton)
            return .alertFirstButtonReturn
        }
        #expect(!allowed)
    }
    store.set("device.confirmCloseTab", "1")
    store.set("confirmClose", "0")
    #expect(desk.approveClose([tab], closingTab: true, present: noPrompt))
    #expect(desk.approveClose([tab, idle], present: noPrompt))
}

@Test @MainActor func closeTabConfirmationCanBeRestoredFromGeneralSettings() throws {
    let root = try temporary()
    defer { try? Files.fm.removeItem(at: root) }
    let store = Catalog(root: root)
    store.set("device.confirmCloseTab", "0")
    let discarded = SettingsDraft(store: store, automatic: false, openAtLogin: false)
    discarded.flag("device.confirmCloseTab").wrappedValue = true
    discarded.close()
    #expect(!store.prefs.enabled("device.confirmCloseTab"))
    let draft = SettingsDraft(store: store, automatic: false, openAtLogin: false)
    draft.reset(SettingsID.general.keys)
    try draft.commit(setLogin: { _ in }, setAutomatic: { _ in })
    let reopened = Catalog(root: root)
    #expect(reopened.prefs.enabled("device.confirmCloseTab"))
    let desk = Desk(Studio(store: reopened))
    let tab = desk.open(start: false)
    tab.state = .online
    let allowed = desk.approveClose([tab], closingTab: true) { alert in
        #expect(alert.showsSuppressionButton)
        #expect(alert.suppressionButton?.state == .off)
        return .alertFirstButtonReturn
    }
    #expect(!allowed)
}
