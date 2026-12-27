import Testing
import XCUIAutomation

/// UI tests for the menu bar app.
///
/// Note: Since RaumTap runs as an LSUIElement without a Dock icon
/// or main window, classic UI tests are only partially applicable.
/// Menu bar interaction is tested manually on hardware
/// (see AGENTS.md section 12, hardware tests).
@MainActor
struct RaumTapUITests {

    @Test func appLaunches() {
        let app = XCUIApplication()
        app.launch()
        // If launch does not crash, the test passes.
        // LSUIElement apps appear as menu bar extras without a
        // traditional foreground window state.
    }
}
