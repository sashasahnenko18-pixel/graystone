import XCTest

final class PlivkaUITests: XCTestCase {
    private func shot(_ name: String) throws { try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/plivka-shots/\(name).png")) }

    func testRecordAndScreens() throws {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let record = app.buttons["record"]
        XCTAssertTrue(record.waitForExistence(timeout: 20))
        sleep(3); try shot("1-portrait")
        app.buttons["Кіно"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ISO'")).firstMatch.tap()
        sleep(1); try shot("2-iso")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ISO'")).firstMatch.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2); try shot("3-landscape")
        record.tap(); sleep(3); try shot("4-recording")
        XCTAssertNotEqual(app.staticTexts["timecode"].label, "00:00:00:00")
        record.tap()
        XCTAssertTrue(app.staticTexts["Збережено (демо)"].waitForExistence(timeout: 15))
        try shot("5-saved")
    }
}
