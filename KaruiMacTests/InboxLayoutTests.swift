import XCTest
@testable import KaruiMac

/// The inbox's layout on a first launch, and for someone who had Karui before.
@MainActor
final class InboxLayoutTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    override func setUp() async throws {
        suite = "InboxLayoutTests-" + UUID().uuidString
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testANewInstallStartsCompactWithThePreview() {
        let inbox = Inbox(defaults: defaults, isNewInstall: true)
        XCTAssertTrue(inbox.isCompact)
        XCTAssertTrue(inbox.showsPreview)
        // The next launch finds a store, and the same layout.
        let next = Inbox(defaults: defaults, isNewInstall: false)
        XCTAssertTrue(next.isCompact)
        XCTAssertTrue(next.showsPreview)
    }

    /// Never having touched either button saves nothing, and mustn't look new.
    func testAnExistingInstallKeepsItsLayout() {
        let inbox = Inbox(defaults: defaults, isNewInstall: false)
        XCTAssertFalse(inbox.isCompact)
        XCTAssertFalse(inbox.showsPreview)
    }

    func testAChangeOutlastsTheFirstLaunch() {
        Inbox(defaults: defaults, isNewInstall: true).showsPreview = false
        let next = Inbox(defaults: defaults, isNewInstall: false)
        XCTAssertTrue(next.isCompact)
        XCTAssertFalse(next.showsPreview)
    }

    /// Karui removed by hand and installed again, its settings left behind.
    func testSavedChoicesWinOverTheStart() {
        defaults.set(false, forKey: "inbox.isCompact")
        XCTAssertFalse(Inbox(defaults: defaults, isNewInstall: true).isCompact)
    }
}
