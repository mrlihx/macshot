import Cocoa
import XCTest

@MainActor
final class SelectionMoveModeTests: XCTestCase {
    private let selection = NSRect(x: 80, y: 60, width: 200, height: 150)
    private let settings: [String: Any?] = [
        "boundarySnapEnabled": false,
        "doubleClickToCopy": false,
        "openEditorAfterSelection": false,
        "beautifyEnabled": false,
        "rememberLastTool": nil,
    ]

    private func makeOverlay() -> OverlayView {
        let view = OverlayView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        view.screenshotImage = ImageProbe.quadrantImage(width: 500, height: 400)
        view.applySelection(selection)
        return view
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func drag(_ view: OverlayView, from start: NSPoint, to end: NSPoint) {
        view.mouseDown(with: mouse(.leftMouseDown, at: start))
        view.mouseDragged(with: mouse(.leftMouseDragged, at: end))
        view.mouseUp(with: mouse(.leftMouseUp, at: end))
    }

    func testFreshCaptureMovesWithoutDrawingAndKeepsItsSize() {
        withDefaults(settings) {
            let view = makeOverlay()
            XCTAssertFalse(view.toolHasOptionsRow)
            drag(view, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(view.selectionRect, selection.offsetBy(dx: 35, dy: 25))
            XCTAssertTrue(view.annotations.isEmpty)

            // Releasing the button ends the move; the next drag gets a fresh offset.
            drag(view, from: NSPoint(x: 170, y: 135), to: NSPoint(x: 150, y: 110))
            XCTAssertEqual(view.selectionRect, selection.offsetBy(dx: 15, dy: 0))
        }
    }

    func testChoosingAToolArmsDrawingForTheRestOfTheCapture() {
        withDefaults(settings) {
            let view = makeOverlay()
            view.handleToolbarAction(.tool(.arrow))
            drag(view, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(view.selectionRect, selection)
            XCTAssertEqual(view.annotations.count, 1)
            XCTAssertEqual(view.annotations.first?.tool, .arrow)
            XCTAssertTrue(view.toolHasOptionsRow)
        }
    }

    func testToolShortcutArmsDrawing() {
        withDefaults(settings.merging(["overlayToolShortcuts": nil]) { _, new in new }) {
            ToolShortcutManager.setKey("a", for: .arrow)
            defer { ToolShortcutManager.setKey("a", for: .arrow) }
            let view = makeOverlay()
            view.keyDown(with: TestKeyEvent.keyDown(characters: "a", keyCode: TestKeyEvent.Code.a))
            drag(view, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(view.selectionRect, selection)
            XCTAssertEqual(view.annotations.first?.tool, .arrow)
        }
    }

    func testResetAndNewCapturesReturnToMoveMode() {
        withDefaults(settings) {
            let view = makeOverlay()
            view.handleToolbarAction(.tool(.pencil))
            view.reset()
            view.applySelection(selection)
            drag(view, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(view.selectionRect, selection.offsetBy(dx: 35, dy: 25))
            XCTAssertTrue(view.annotations.isEmpty)

            let next = makeOverlay()
            drag(next, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(next.selectionRect, selection.offsetBy(dx: 35, dy: 25))
        }
    }

    func testRememberedToolIsIgnoredWhenPreferenceIsOff() {
        withDefaults(settings.merging([
            "startCapturesInMoveMode": false,
            "rememberLastTool": false,
            "lastUsedTool": AnnotationTool.pencil.rawValue,
        ]) { _, new in new }) {
            let view = makeOverlay()
            XCTAssertFalse(view.toolHasOptionsRow)
            drag(view, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(view.selectionRect, selection.offsetBy(dx: 35, dy: 25))
            XCTAssertTrue(view.annotations.isEmpty)

            view.handleToolbarAction(.tool(.marker))
            XCTAssertEqual(UserDefaults.standard.integer(forKey: "lastUsedTool"), AnnotationTool.pencil.rawValue)
        }
    }

    func testRememberedToolIsRestoredAfterResetAndInNewCapture() {
        withDefaults(settings.merging(["rememberLastTool": true, "lastUsedTool": nil]) { _, new in new }) {
            let view = makeOverlay()
            XCTAssertFalse(view.toolHasOptionsRow)
            view.handleToolbarAction(.tool(.pencil), togglesSelectedTool: true)
            view.reset()
            view.applySelection(selection)
            XCTAssertEqual(view.currentTool, .pencil)
            XCTAssertTrue(view.toolHasOptionsRow)

            let next = makeOverlay()
            drag(next, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(next.selectionRect, selection)
            XCTAssertEqual(next.annotations.first?.tool, .pencil)
        }
    }

    func testRememberingAnExplicitlyClearedToolRestoresMoveMode() {
        withDefaults(settings.merging(["rememberLastTool": true, "lastUsedTool": nil]) { _, new in new }) {
            let view = makeOverlay()
            view.handleToolbarAction(.tool(.pencil), togglesSelectedTool: true)
            view.handleToolbarAction(.tool(.pencil), togglesSelectedTool: true)

            view.reset()
            view.applySelection(selection)
            XCTAssertFalse(view.toolHasOptionsRow)
            let next = makeOverlay()
            drag(next, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(next.selectionRect, selection.offsetBy(dx: 35, dy: 25))
            XCTAssertTrue(next.annotations.isEmpty)
        }
    }

    func testClickingSelectedToolAgainLetsYouMoveTheSelection() {
        withDefaults(settings) {
            let view = makeOverlay()
            view.handleToolbarAction(.tool(.arrow), togglesSelectedTool: true)
            view.handleToolbarAction(.tool(.arrow), togglesSelectedTool: true)
            XCTAssertFalse(view.toolHasOptionsRow)
            drag(view, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(view.selectionRect, selection.offsetBy(dx: 35, dy: 25))
            XCTAssertTrue(view.annotations.isEmpty)

            view.handleToolbarAction(.tool(.arrow), togglesSelectedTool: true)
            drag(view, from: NSPoint(x: 175, y: 145), to: NSPoint(x: 190, y: 160))
            XCTAssertEqual(view.annotations.first?.tool, .arrow)
        }
    }

    func testMovingTheSelectionCarriesTheDrawnStroke() throws {
        try withDefaults(settings) {
            let view = makeOverlay()
            let start = NSPoint(x: 140, y: 120)
            let end = NSPoint(x: 175, y: 145)
            view.handleToolbarAction(.tool(.pencil), togglesSelectedTool: true)
            drag(view, from: start, to: end)
            let stroke = try XCTUnwrap(view.annotations.first)
            let originalPoints = try XCTUnwrap(stroke.points)
            let originalStart = stroke.startPoint

            view.handleToolbarAction(.tool(.pencil), togglesSelectedTool: true)
            drag(view, from: start, to: end)

            XCTAssertEqual(view.selectionRect, selection.offsetBy(dx: 35, dy: 25))
            XCTAssertEqual(stroke.startPoint, NSPoint(x: originalStart.x + 35, y: originalStart.y + 25))
            XCTAssertEqual(stroke.points, originalPoints.map { NSPoint(x: $0.x + 35, y: $0.y + 25) })
        }
    }

    func testRedoRestoresTheStrokeInTheMovedSelection() throws {
        try withDefaults(settings) {
            let view = makeOverlay()
            let start = NSPoint(x: 140, y: 120)
            let end = NSPoint(x: 175, y: 145)
            view.handleToolbarAction(.tool(.arrow), togglesSelectedTool: true)
            drag(view, from: start, to: end)
            let original = try XCTUnwrap(view.annotations.first)
            let originalStart = original.startPoint
            let originalEnd = original.endPoint
            view.undo()
            view.handleToolbarAction(.tool(.arrow), togglesSelectedTool: true)
            drag(view, from: start, to: end)
            view.redo()

            let arrow = try XCTUnwrap(view.annotations.first)
            XCTAssertEqual(arrow.startPoint, NSPoint(x: originalStart.x + 35, y: originalStart.y + 25))
            XCTAssertEqual(arrow.endPoint, NSPoint(x: originalEnd.x + 35, y: originalEnd.y + 25))
        }
    }

    func testEditorStillDrawsImmediately() {
        withDefaults(settings) {
            let editor = EditorView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
            editor.screenshotImage = ImageProbe.quadrantImage(width: 500, height: 400)
            editor.applySelection(selection)
            drag(editor, from: NSPoint(x: 140, y: 120), to: NSPoint(x: 175, y: 145))
            XCTAssertEqual(editor.selectionRect, selection)
            XCTAssertEqual(editor.annotations.first?.tool, .arrow)
        }
    }

    func testResizeHandlesStillResizeInMoveMode() {
        withDefaults(settings) {
            let view = makeOverlay()
            drag(view, from: NSPoint(x: selection.maxX, y: selection.maxY),
                 to: NSPoint(x: selection.maxX + 30, y: selection.maxY + 20))
            XCTAssertEqual(view.selectionRect.origin, selection.origin)
            XCTAssertEqual(view.selectionRect.size, NSSize(width: 230, height: 170))
            XCTAssertTrue(view.annotations.isEmpty)
        }
    }

    func testWindowSnapIsReleasedOnlyWhenTheSelectionMoves() {
        withDefaults(settings) {
            let view = makeOverlay()
            view.selectionIsWindowSnap = true
            view.snappedWindowID = 42
            let point = NSPoint(x: 140, y: 120)
            view.mouseDown(with: mouse(.leftMouseDown, at: point))
            view.mouseUp(with: mouse(.leftMouseUp, at: point))
            XCTAssertTrue(view.selectionIsWindowSnap)
            drag(view, from: point, to: NSPoint(x: 175, y: 145))
            XCTAssertFalse(view.selectionIsWindowSnap)
            XCTAssertNil(view.snappedWindowID)
        }
    }
}
