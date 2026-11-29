import XCTest
@testable import KaruiSorting

/// `DeadlineExtraction.mentionsADay` is the only thing that sends an Important
/// notification to Private Cloud Compute for its deadline, so what it misses never
/// gets a reminder.
final class DayMentionTests: XCTestCase {
    private func namesADay(_ text: String) -> Bool { DeadlineExtraction.mentionsADay(text) }

    func testACountdownNamesADay() {
        XCTAssertTrue(namesADay("There are only 3 days left to complete your submission"))
        XCTAssertTrue(namesADay("One day left to renew"))
        XCTAssertTrue(namesADay("Please confirm within 48 hours"))
        XCTAssertTrue(namesADay("Reply within the next 2 business days"))
        XCTAssertTrue(namesADay("あと3日で終了します"))
        XCTAssertTrue(namesADay("3日以内にご返信ください"))
        XCTAssertTrue(namesADay("3일 남았습니다"))
        XCTAssertTrue(namesADay("Noch 3 Tage"))
    }

    func testTheEndOfAPeriodNamesADay() {
        XCTAssertTrue(namesADay("Send it by end of month"))
        XCTAssertTrue(namesADay("Today is the last day to register"))
        XCTAssertTrue(namesADay("来月末をスコープに、アプリに載せる"))
        XCTAssertTrue(namesADay("今週中にお願いします"))
        XCTAssertTrue(namesADay("年内に更新してください"))
        XCTAssertTrue(namesADay("월말에 보내 주세요"))
        XCTAssertTrue(namesADay("Ende des Monats"))
    }

    func testTodayInFormalJapanese() {
        XCTAssertTrue(namesADay("本日は重要なデモがあるため、動かさないようにお願いします"))
    }

    func testGermanDays() {
        XCTAssertTrue(namesADay("Bitte antworte bis Freitag"))
        XCTAssertTrue(namesADay("Rechnung fällig am 9. Oktober"))
        XCTAssertTrue(namesADay("Die Frist läuft ab"))
        XCTAssertTrue(namesADay("Bitte bis zum 9.10. zurücksenden"))
        XCTAssertFalse(namesADay("Bis bald!"))
        XCTAssertFalse(namesADay("Guten Morgen"))
        // German month names inside English ones.
        XCTAssertFalse(namesADay("Sent by Julia"))
        XCTAssertFalse(namesADay("Reviewed by Junior"))
    }

    /// A period with no end named, and numbers that count something else.
    func testWhatIsNotADay() {
        XCTAssertFalse(namesADay("Let's catch up this week"))
        XCTAssertFalse(namesADay("来週どうですか"))
        XCTAssertFalse(namesADay("今月のおすすめ"))
        XCTAssertFalse(namesADay("2 new messages await your response"))
        XCTAssertFalse(namesADay("She left 3 comments"))
        XCTAssertFalse(namesADay("You have 5 days of streak"))
        XCTAssertFalse(namesADay("Final call for submissions"))
        XCTAssertFalse(namesADay("Thanks, that was fun!"))
    }
}
