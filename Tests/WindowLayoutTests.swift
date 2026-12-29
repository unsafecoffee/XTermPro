import AppKit
import Testing

@testable import XTermPro

@Test @MainActor func windowButtonsStayAlignedAndClickableAfterResizing() throws {
    let window = DeskWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1120, height: 665),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    guard window.windowTitlebarLayoutDirection == .leftToRight else { return }
    let frameView = try #require(window.contentView?.superview)
    for size in [NSSize(width: 864, height: 520), NSSize(width: 1120, height: 665)] {
        window.setContentSize(size)
        window.layoutIfNeeded()
        window.layoutIfNeeded()
        var lastRight: CGFloat = 0
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            let button = try #require(window.standardWindowButton(type))
            let rect = button.convert(button.bounds, to: nil)
            if type == .closeButton { #expect(rect.minX == 16) }
            #expect(rect.minX > lastRight && rect.maxX < 90)
            let parent = try #require(button.superview)
            let bottom = parent.convert(parent.bounds, to: nil).minY
            #expect(rect.midY == max(bottom + rect.height / 2, window.frame.height - TopBar.height / 2))
            #expect(frameView.hitTest(NSPoint(x: rect.midX, y: rect.midY)) === button)
            lastRight = rect.maxX
        }
    }
}
