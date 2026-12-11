import Cocoa
import XCTest

@MainActor
final class CaptureToolbarTests: XCTestCase {
    func testRightBarAlignsToSelectionBottomAndEndsWithCancelThenConfirm() {
        withDefaults(["rightToolbarOrder": nil, "beautifyEnabled": false, "hideBottomToolbar": false,
                      ToolbarActionPreferences.enabledDefaultsKey: nil,
                      ToolbarActionPreferences.knownDefaultsKey: nil]) {
            let view = OverlayView(frame: NSRect(x: 0, y: 0, width: 1400, height: 1000))
            let selection = NSRect(x: 300, y: 200, width: 520, height: 350)
            view.applySelection(selection)
            XCTAssertEqual(view.rightBarRect.minY, selection.minY, accuracy: 0.5)
            XCTAssertEqual(Array(view.rightButtons.suffix(2)).map(\.action), [.cancel, .confirm])
            XCTAssertEqual(view.rightButtons.last?.sfSymbol, "checkmark")
        }
    }

    func testConfirmRunsTheExistingQuickCaptureAction() {
        let view = OverlayView(frame: NSRect(x: 0, y: 0, width: 1400, height: 1000))
        let delegate = RecordingOverlayDelegate()
        view.overlayDelegate = delegate
        view.handleToolbarAction(.confirm)
        XCTAssertEqual(delegate.quickSaveRequests, 0)
        view.applySelection(NSRect(x: 300, y: 200, width: 520, height: 350))
        view.handleToolbarAction(.confirm)
        view.handleToolbarAction(.cancel)
        XCTAssertEqual(delegate.quickSaveRequests, 1)
        XCTAssertEqual(delegate.cancels, 1)
    }

    func testSavedBottomOrderKeepsHiddenToolsHiddenAndSupportsReset() {
        let toolKey = "enabledTools"
        let knownKey = "knownToolRawValues"
        withDefaults([ToolbarOrder.bottom.rawValue: nil, toolKey: [AnnotationTool.arrow.rawValue],
                      knownKey: AnnotationTool.allCases.filter { $0 != .translateOverlay }.map(\.rawValue),
                      ToolbarActionPreferences.enabledDefaultsKey: nil,
                      ToolbarActionPreferences.knownDefaultsKey: nil]) {
            var buttons = ToolbarOrder.bottom.settingsButtons
            XCTAssertTrue(buttons.contains { $0.action == .tool(.pencil) })
            let undoIndex = buttons.firstIndex { $0.action == .undo }!
            buttons.insert(buttons.remove(at: undoIndex), at: 0)
            ToolbarOrder.bottom.save(buttons)

            let ordered = ToolbarLayout.bottomButtons(selectedTool: nil, selectedColor: .systemRed).map(\.action)
            XCTAssertEqual(ordered.first, .undo)
            XCTAssertFalse(ordered.contains(.tool(.pencil)))

            ToolbarOrder.bottom.reset()
            XCTAssertEqual(ToolbarLayout.bottomButtons(selectedTool: nil, selectedColor: .systemRed).first?.action,
                           .tool(.arrow))
        }
    }

    func testSavedRightOrderKeepsCaptureControlsLastAndIgnoresDisabledActions() {
        withDefaults([ToolbarOrder.right.rawValue: ["translate", "save", "save", "retired"],
                      ToolbarActionPreferences.enabledDefaultsKey: [Int](),
                      ToolbarActionPreferences.knownDefaultsKey: ToolbarActionPreferences.allKnownRawValues]) {
            let hidden = ToolbarLayout.rightButtons().map(\.action)
            XCTAssertEqual(hidden.first, .save)
            XCTAssertFalse(hidden.contains(.translate))
            XCTAssertEqual(Array(hidden.suffix(2)), [.cancel, .confirm])

            UserDefaults.standard.set([ToolbarCustomAction.translate.rawValue],
                                      forKey: ToolbarActionPreferences.enabledDefaultsKey)
            let enabled = ToolbarLayout.rightButtons().map(\.action)
            XCTAssertEqual(Array(enabled.prefix(2)), [.translate, .save])
            XCTAssertEqual(Array(enabled.suffix(2)), [.cancel, .confirm])
        }
    }
}
