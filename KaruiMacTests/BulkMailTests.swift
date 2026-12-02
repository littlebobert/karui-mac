import CloudKit
import KaruiLinkKit
import KaruiSorting
import XCTest
@testable import KaruiMac

/// Bulk mail from a new sender, as Spark marks it: held down to Neutral here, and the
/// iPhone told (`BulkMailCap`, `MacBulkMail`).
@MainActor
final class BulkMailTests: XCTestCase {
    private func verdict(_ fingerprint: String, category: String = "notifyNow", engine: String? = "On-device model") -> VerdictRecord {
        var verdict = VerdictRecord(
            fingerprint: fingerprint, app: "Spark", category: category, interest: 4,
            reason: "It looked like something that needs you now.", triagedAt: Date(), isUnread: category == "notifyNow",
            title: "Riverside Athletics - Sam Coach", body: "Alex, we are always interested in learning more."
        )
        verdict.subtitle = "Riverside Athletics"
        verdict.engine = engine
        return verdict
    }

    private func inbox() -> (Inbox, String) {
        let suite = "BulkMailTests.\(UUID().uuidString)"
        return (Inbox(defaults: UserDefaults(suiteName: suite)!, store: nil), suite)
    }

    /// Held down, the iPhone's Important shows as Neutral with the cap's reason and
    /// doesn't wait for the person. Once the iPhone has lowered its own, or says
    /// anything else, the iPhone's verdict shows.
    func testAHeldDownItemShowsNeutralUntilTheIPhoneCatchesUp() throws {
        let (inbox, suite) = inbox()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        inbox.apply([verdict("a")])
        XCTAssertEqual(inbox.markBulkFromNewSender(fingerprint: "a"), ["a"])
        XCTAssertEqual(inbox.markBulkFromNewSender(fingerprint: "a"), [], "marked once")
        XCTAssertEqual(inbox.item(id: "a")?.category, "notifyNow", "the mark alone changes nothing")

        inbox.setCappedCategory("summary", id: "a")
        var item = try XCTUnwrap(inbox.item(id: "a"))
        XCTAssertEqual(item.category, "summary")
        XCTAssertEqual(item.reason, BulkMailCap.reason())
        XCTAssertFalse(item.isUnread)
        XCTAssertFalse(item.needsAttention)

        var lowered = verdict("a", category: "summary")
        lowered.reason = "Lowered on the iPhone."
        inbox.apply([lowered])
        item = try XCTUnwrap(inbox.item(id: "a"))
        XCTAssertEqual(item.category, "summary")
        XCTAssertEqual(item.reason, "Lowered on the iPhone.")

        inbox.apply([verdict("a", category: "silence")])
        XCTAssertEqual(inbox.item(id: "a")?.category, "silence")
    }

    /// The iPhone's Important can stand for a reason only it knows, such as something
    /// the person is expecting. It says so, and the Macs show its verdict again.
    func testTheIPhonesRefusalShowsItsVerdictAgain() {
        let (inbox, suite) = inbox()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        inbox.apply([verdict("a")])
        inbox.setCappedCategory("summary", id: "a")
        XCTAssertEqual(inbox.item(id: "a")?.category, "summary")
        var declined = verdict("a")
        declined.macCap = VerdictRecordSchema.macCapDeclined
        inbox.apply([declined])
        XCTAssertEqual(inbox.item(id: "a")?.category, "notifyNow")
        XCTAssertEqual(inbox.item(id: "a")?.isUnread, true)
    }

    /// Another Mac asked: this one shows the same while the iPhone catches up.
    func testAnotherMacsRequestShowsHereToo() {
        let (inbox, suite) = inbox()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        var asked = verdict("a")
        asked.macCap = VerdictRecordSchema.macCapBulkMail
        inbox.apply([asked])
        XCTAssertEqual(inbox.item(id: "a")?.category, "summary")
    }

    /// What the person chose here wins over the cap.
    func testThePersonsChoiceWinsOverTheCap() {
        let (inbox, suite) = inbox()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        inbox.apply([verdict("a")])
        inbox.setCappedCategory("summary", id: "a")
        inbox.setCategory("notifyNow", ids: ["a"])
        XCTAssertEqual(inbox.item(id: "a")?.category, "notifyNow")
    }

    /// Only a model's Important is held down: what the iPhone's rules decided, what the
    /// person corrected, and an older iPhone's verdict that doesn't say are left alone.
    func testOnlyAModelsImportantIsHeldDown() {
        let item = Inbox.Item(
            id: "a", app: "Spark", fingerprint: "a", title: "Riverside Athletics - Sam Coach",
            subtitle: "Riverside Athletics", body: "Alex, we are always interested in learning more.", deliveredAt: Date()
        )
        let policy = TriagePolicy.standard
        for engine in ["On-device model", "Private Cloud Compute", "Karui Cloud"] {
            XCTAssertTrue(MacBulkMail.holdsDown(verdict("a", engine: engine), of: item, policy: policy), engine)
        }
        for engine in ["Transparent rules", "Your correction", nil] {
            XCTAssertFalse(MacBulkMail.holdsDown(verdict("a", engine: engine), of: item, policy: policy), engine ?? "none")
        }
        XCTAssertFalse(MacBulkMail.holdsDown(verdict("a", category: "summary"), of: item, policy: policy))
        var urgent = policy
        urgent.urgentKeywords = "interested"
        XCTAssertFalse(MacBulkMail.holdsDown(verdict("a"), of: item, policy: urgent), "an urgent term still alerts")
    }

    /// The mark can arrive after this Mac sorted: its own Important comes down then.
    func testThisMacsOwnImportantComesDownWhenTheMarkArrivesLate() throws {
        let item = Inbox.Item(
            id: "a", app: "Spark", fingerprint: "a", title: "Riverside Athletics - Sam Coach",
            subtitle: "Riverside Athletics", body: "Alex, we are always interested in learning more.", deliveredAt: Date()
        )
        let own = MacVerdict(TriageResult(category: .notifyNow, confidence: 0.8, reason: "Needs you.", engine: .onDeviceModel, interest: 4))
        let lowered = try XCTUnwrap(MacBulkMail.lowered(own, of: item, policy: .standard))
        XCTAssertEqual(lowered.category, "summary")
        XCTAssertEqual(lowered.reason, BulkMailCap.reason())
        XCTAssertEqual(lowered.engine, "On-device model")
        XCTAssertEqual(lowered.interest, 4)

        let byRules = MacVerdict(TriageResult(category: .notifyNow, confidence: 0.8, reason: "An urgent term.", engine: .deterministicRules))
        XCTAssertNil(MacBulkMail.lowered(byRules, of: item, policy: .standard))
        XCTAssertNil(MacBulkMail.lowered(lowered, of: item, policy: .standard), "already Neutral")
    }

    /// The iPhone is told on the verdict's own record, in a field of its own: not as
    /// the person's choice of category, which the iPhone learns from.
    func testTheIPhoneIsToldInItsOwnField() {
        let record = CKRecord(recordType: VerdictRecordSchema.recordType, recordID: CKRecord.ID(recordName: "verdict-a"))
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        VerdictStore.write(.capBulkMail, to: record, at: now)
        XCTAssertEqual(record[VerdictRecordSchema.macCap] as? String, "bulkNewSender")
        XCTAssertEqual(record[VerdictRecordSchema.actionAt] as? Date, now)
        XCTAssertNil(record[VerdictRecordSchema.requestedCategory])
    }
}
