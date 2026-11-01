import AppKit
import XCTest
@testable import SiloWellApp

final class SiloWellWindowInteractionTests: XCTestCase {
    func testExplicitMainWindowActionOpensThenSchedulesFocus() {
        var calls: [String] = []
        var scheduledFocus: (() -> Void)?

        SiloWellMainWindowOpening.openAndFocus(
            openWindow: { calls.append("open") },
            scheduleFocus: { focus in
                calls.append("schedule")
                scheduledFocus = focus
            },
            focusWindow: { calls.append("focus") }
        )

        XCTAssertEqual(calls, ["open", "schedule"])
        scheduledFocus?()
        XCTAssertEqual(calls, ["open", "schedule", "focus"])
    }

    @MainActor
    func testMainWindowLookupFindsTheNamedMainScene() throws {
        let unrelatedWindow = makeWindow(title: "Настройки")
        let mainWindow = makeWindow(title: "SiloWell")

        XCTAssertTrue(SiloWellMainWindowOpening.mainWindow(in: [unrelatedWindow, mainWindow]) === mainWindow)
        XCTAssertNil(SiloWellMainWindowOpening.mainWindow(in: [unrelatedWindow]))
    }

    @MainActor
    func testPopoverClickPolicyKeepsClicksInsidePopoverAndAttachedWindowsOpen() {
        let popoverWindow = makeWindow(title: "Popover")
        let childWindow = makeWindow(title: "Popover menu")
        popoverWindow.addChildWindow(childWindow, ordered: .above)

        XCTAssertFalse(SiloWellPopoverEventPolicy.shouldClose(
            for: popoverWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: nil
        ))
        XCTAssertFalse(SiloWellPopoverEventPolicy.shouldClose(
            for: childWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: nil
        ))
    }

    @MainActor
    func testPopoverClickPolicyKeepsStatusItemToggleAndClosesOutsideClicks() {
        let popoverWindow = makeWindow(title: "Popover")
        let statusItemWindow = makeWindow(title: "Status item")
        let otherWindow = makeWindow(title: "Other app")

        XCTAssertFalse(SiloWellPopoverEventPolicy.shouldClose(
            for: statusItemWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: statusItemWindow
        ))
        XCTAssertTrue(SiloWellPopoverEventPolicy.shouldClose(
            for: otherWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: statusItemWindow
        ))
        XCTAssertTrue(SiloWellPopoverEventPolicy.shouldClose(
            for: nil,
            popoverWindow: popoverWindow,
            statusItemWindow: statusItemWindow
        ))
    }

    @MainActor
    func testEscapeClosesOnlyWhenPopoverOwnsTheKeyEvent() {
        let popoverWindow = makeWindow(title: "Popover")
        let otherWindow = makeWindow(title: "Other")

        XCTAssertTrue(SiloWellPopoverEventPolicy.shouldCloseForEscape(
            keyCode: SiloWellPopoverEventPolicy.escapeKeyCode,
            eventWindow: popoverWindow,
            popoverWindow: popoverWindow
        ))
        XCTAssertFalse(SiloWellPopoverEventPolicy.shouldCloseForEscape(
            keyCode: SiloWellPopoverEventPolicy.escapeKeyCode,
            eventWindow: otherWindow,
            popoverWindow: popoverWindow
        ))
        XCTAssertFalse(SiloWellPopoverEventPolicy.shouldCloseForEscape(
            keyCode: 0,
            eventWindow: popoverWindow,
            popoverWindow: popoverWindow
        ))
    }

    @MainActor
    private func makeWindow(title: String) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: .titled,
            backing: .buffered,
            defer: true
        )
        window.title = title
        return window
    }
}
