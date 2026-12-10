import XCTest
@testable import KaruiMac

/// One banner per notification: the stand-in for the iPhone's verdict and the Focus
/// repost of this Mac's own copy never both post (two Spark emails, 2026-12-11).
final class BannerLedgerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// The iPhone's verdict came first and its stand-in went; this Mac's copy came a
    /// minute later, merged under its own ID, and the Focus repost asked again.
    func testThisMacsCopyAfterTheStandInPostsNothing() {
        var ledger = BannerLedger()
        XCTAssertTrue(ledger.claim(id: "print", fingerprint: "print", now: now))
        XCTAssertFalse(ledger.claim(id: "notification-40", fingerprint: "print", now: now.addingTimeInterval(70)))
    }

    func testTheOtherOrderToo() {
        var ledger = BannerLedger()
        XCTAssertTrue(ledger.claim(id: "notification-40", fingerprint: "print", now: now))
        XCTAssertFalse(ledger.claim(id: "print", fingerprint: "print", now: now.addingTimeInterval(20)))
    }

    func testOtherNotificationsPost() {
        var ledger = BannerLedger()
        XCTAssertTrue(ledger.claim(id: "a", fingerprint: "print-a", now: now))
        XCTAssertTrue(ledger.claim(id: "b", fingerprint: "print-b", now: now))
    }

    /// The same text much later is a new notification, as the inbox counts it.
    func testTheSameTextLaterPostsAgain() {
        var ledger = BannerLedger()
        XCTAssertTrue(ledger.claim(id: "notification-40", fingerprint: "print", now: now))
        XCTAssertTrue(ledger.claim(id: "notification-90", fingerprint: "print", now: now.addingTimeInterval(BannerLedger.sameNotification + 1)))
    }

    /// Read under the merged item's ID: the stand-in's banner goes too.
    func testReadAfterTheMergeTakesTheStandInAway() {
        var ledger = BannerLedger()
        _ = ledger.claim(id: "print", fingerprint: "print", now: now)
        let removed = ledger.takeAway(ids: ["notification-40"], items: [("print", now.addingTimeInterval(61))])
        XCTAssertEqual(Set(removed), ["print", "notification-40"])
        XCTAssertNil(ledger.entries["print"])
    }

    /// An older notification with the same text, read now, leaves the newer one's banner.
    func testAnOlderOneReadLeavesTheNewerBanner() {
        var ledger = BannerLedger()
        _ = ledger.claim(id: "notification-90", fingerprint: "print", now: now)
        let removed = ledger.takeAway(ids: ["notification-40"], items: [("print", now.addingTimeInterval(-3600))])
        XCTAssertEqual(removed, ["notification-40"])
        XCTAssertNotNil(ledger.entries["print"])
    }

    /// Once its banner is taken away, a fresh Important verdict may post again.
    func testAfterTakingAwayItMayPostAgain() {
        var ledger = BannerLedger()
        _ = ledger.claim(id: "notification-40", fingerprint: "print", now: now)
        _ = ledger.takeAway(ids: [], items: [("print", now)])
        XCTAssertTrue(ledger.claim(id: "notification-40", fingerprint: "print", now: now.addingTimeInterval(30)))
    }
}
