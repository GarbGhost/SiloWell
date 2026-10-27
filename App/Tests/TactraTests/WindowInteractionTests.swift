import AppKit
import XCTest
@testable import TactraApp

final class TactraWindowInteractionTests: XCTestCase {
    func testSidebarStartsVisibleAndToggleCanRestoreItAfterCollapse() {
        var state = TactraSidebarState()
        XCTAssertTrue(state.isVisible)

        state.toggle()
        XCTAssertFalse(state.isVisible)
        state.toggle()
        XCTAssertTrue(state.isVisible)
    }

    func testExplicitMainWindowActionOpensThenSchedulesFocus() {
        var calls: [String] = []
        var scheduledFocus: (() -> Void)?

        TactraMainWindowOpening.openAndFocus(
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

        XCTAssertTrue(TactraMainWindowOpening.mainWindow(in: [unrelatedWindow, mainWindow]) === mainWindow)
        XCTAssertNil(TactraMainWindowOpening.mainWindow(in: [unrelatedWindow]))
    }

    @MainActor
    func testPopoverClickPolicyKeepsClicksInsidePopoverAndAttachedWindowsOpen() {
        let popoverWindow = makeWindow(title: "Popover")
        let childWindow = makeWindow(title: "Popover menu")
        popoverWindow.addChildWindow(childWindow, ordered: .above)

        XCTAssertFalse(TactraPopoverEventPolicy.shouldClose(
            for: popoverWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: nil
        ))
        XCTAssertFalse(TactraPopoverEventPolicy.shouldClose(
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

        XCTAssertFalse(TactraPopoverEventPolicy.shouldClose(
            for: statusItemWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: statusItemWindow
        ))
        XCTAssertTrue(TactraPopoverEventPolicy.shouldClose(
            for: otherWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: statusItemWindow
        ))
        XCTAssertTrue(TactraPopoverEventPolicy.shouldClose(
            for: nil,
            popoverWindow: popoverWindow,
            statusItemWindow: statusItemWindow
        ))
    }

    @MainActor
    func testEscapeClosesOnlyWhenPopoverOwnsTheKeyEvent() {
        let popoverWindow = makeWindow(title: "Popover")
        let otherWindow = makeWindow(title: "Other")

        XCTAssertTrue(TactraPopoverEventPolicy.shouldCloseForEscape(
            keyCode: TactraPopoverEventPolicy.escapeKeyCode,
            eventWindow: popoverWindow,
            popoverWindow: popoverWindow
        ))
        XCTAssertFalse(TactraPopoverEventPolicy.shouldCloseForEscape(
            keyCode: TactraPopoverEventPolicy.escapeKeyCode,
            eventWindow: otherWindow,
            popoverWindow: popoverWindow
        ))
        XCTAssertFalse(TactraPopoverEventPolicy.shouldCloseForEscape(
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
