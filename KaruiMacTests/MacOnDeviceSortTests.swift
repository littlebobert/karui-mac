import XCTest
import KaruiSorting
@testable import KaruiMac

/// The hidden `OnDeviceSort` setting: which question this Mac's on-device model is asked.
@available(macOS 26.0, *)
final class MacOnDeviceSortTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "MacOnDeviceSortTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testTheLongPromptUnlessTold() {
        XCTAssertEqual(MacOnDeviceSort.current(in: defaults), .long)
        defaults.set("yesNo", forKey: MacOnDeviceSort.key)
        XCTAssertEqual(MacOnDeviceSort.current(in: defaults), .yesNo)
        defaults.set("twoQuestion", forKey: MacOnDeviceSort.key)
        XCTAssertEqual(MacOnDeviceSort.current(in: defaults), .twoQuestion)
    }

    func testAMistypedValueIsTheLongPrompt() {
        defaults.set("yes-no", forKey: MacOnDeviceSort.key)
        XCTAssertEqual(MacOnDeviceSort.current(in: defaults), .long)
    }
}
