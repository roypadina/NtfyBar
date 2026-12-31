import AppKit
import PadinaDesignSystem
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

@MainActor
final class DraggedPopupLayoutTests: XCTestCase {
    func testUpdatePanelForwardsDragEvents() throws {
        guard let visible = NSScreen.main?.visibleFrame else { throw XCTSkip("No display geometry available") }
        let content = makeUpdateCard(name: GuideApp.name, icon: nil, version: "2.0", count: 2, automaticInstall: false,
                                     showWhatsNew: { XCTFail("A drag cannot open Sparkle") }, openReleaseNotes: {}, snooze: { _ in })
        let panel = UpdateNoticePanel(content: content, theme: GuideApp.theme, visibleFrame: visible, dismiss: {})
        defer { panel.hide(); panel.close() }
        let start = panel.frame
        for (type, x) in [(NSEvent.EventType.leftMouseDown, 150.0), (.leftMouseDragged, 110.0), (.leftMouseUp, 150.0)] {
            panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: start.height - 50),
                modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        XCTAssertEqual(panel.popupMove?.hasPlacement, true)
        XCTAssertEqual(panel.frame.minX, start.minX - 40, accuracy: 0.01)
        XCTAssertFalse(panel.isKeyWindow)
    }

    func testRelayoutKeepsTheVisibleTopOfADraggedCard() throws {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let move = PopupMove(displays: { [.init(id: 1, frame: visible, visibleFrame: visible)] })
        let original = CGRect(x: 85, y: 620, width: AlertStyle.width + 56, height: 135)
        let first = PopupPanel.card(.island)
        let panel = PopupMovePanel(contentRect: original, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSView(frame: CGRect(origin: .zero, size: original.size))
        panel.popupMove = move
        move.attach(to: panel, card: { _ in first })
        defer { move.detach(); panel.close() }
        func send(_ type: NSEvent.EventType, at point: CGPoint) throws {
            panel.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        try send(.leftMouseDown, at: CGPoint(x: 100, y: 90))
        try send(.leftMouseDragged, at: CGPoint(x: 55, y: 65))
        try send(.leftMouseUp, at: CGPoint(x: 100, y: 90))
        XCTAssertTrue(move.hasPlacement)
        XCTAssertNotEqual(panel.frame.origin, original.origin)
        let collapsed = PopupPanel.layout(column: .topCenter, style: .island, cardHeight: 135,
                                          top: 755, visible: visible, move: move, open: false)
        XCTAssertEqual(collapsed.minX + PopupPanel.card(.island, open: false).leftInset,
                       panel.frame.minX + first.leftInset, accuracy: 0.01)
        let next = PopupPanel.layout(column: .topCenter, style: .thread, cardHeight: 385, top: 755, visible: visible, move: move)
        XCTAssertEqual(next.height, 385, accuracy: 0.01)
        XCTAssertEqual(next.minX, panel.frame.minX + AlertStyle.island.inset, accuracy: 0.01)
        XCTAssertEqual(next.maxY, panel.frame.maxY, accuracy: 0.01)
    }
}
