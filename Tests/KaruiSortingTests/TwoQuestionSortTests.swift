import XCTest
@testable import KaruiSorting

@available(iOS 26.0, macOS 26.0, *)
final class TwoQuestionSortTests: XCTestCase {
    private func result(first: TriageCategory, kind: TwoQuestionSort.Kind?, category: TriageCategory) -> TriageResult {
        FoundationModelClassifier.twoQuestionResult(
            TwoQuestionSort.Decision(category: category, firstCategory: first, kind: kind)
        )
    }

    func testOnlyThreeKindsStayImportant() {
        let important = TwoQuestionSort.Kind.allCases.filter { $0.category(silencesPromotions: true) == .notifyNow }
        XCTAssertEqual(important, [.personNeedsReply, .accountSecurity, .ownPlans])
        XCTAssertEqual(TwoQuestionSort.Kind.promotion.category(silencesPromotions: true), .silence)
        XCTAssertEqual(TwoQuestionSort.Kind.promotion.category(silencesPromotions: false), .summary)
    }

    func testTheResultSaysWhichSortDecidedAndBothAnswers() {
        let talkedDown = result(first: .notifyNow, kind: .automated, category: .summary)
        XCTAssertEqual(talkedDown.category, .summary)
        XCTAssertEqual(talkedDown.engine, .onDeviceModel)
        XCTAssertEqual(talkedDown.engineDetail, "Two-question sort: first answer Important, kind automated.")
        XCTAssertNil(talkedDown.interest)
        XCTAssertNil(talkedDown.tags)
        XCTAssertNil(talkedDown.deadline)

        let quiet = result(first: .summary, kind: nil, category: .summary)
        XCTAssertEqual(quiet.engineDetail, "Two-question sort: first answer Neutral.")
    }

    /// The rate-limit nudge tells a notification the model never saw by the rules'
    /// own confidence.
    func testItsConfidenceIsNotTheRulesDefault() {
        XCTAssertNotEqual(result(first: .summary, kind: nil, category: .summary).confidence, RuleBasedClassifier.defaultNeutralConfidence)
    }

    func testTheYesNoSortHasNoSpam() {
        let yes = FoundationModelClassifier.yesNoResult(interrupts: true)
        XCTAssertEqual(yes.category, .notifyNow)
        XCTAssertEqual(yes.engineDetail, "Yes/no sort: yes.")
        let no = FoundationModelClassifier.yesNoResult(interrupts: false)
        XCTAssertEqual(no.category, .summary)
        XCTAssertEqual(no.engine, .onDeviceModel)
        XCTAssertEqual(no.engineDetail, "Yes/no sort: no.")
        XCTAssertFalse(no.reason.isEmpty)
        XCTAssertNotEqual(no.confidence, RuleBasedClassifier.defaultNeutralConfidence)
    }

    func testTheLongPromptIsTheDefault() {
        XCTAssertEqual(FoundationModelClassifier(environment: .init(
            calendarContext: { _ in "" }, correspondentMatch: { _ in nil }, applyingCorrections: { result, _, _ in result },
            conditions: { ("", "") }
        )).sort, .long)
    }

    func testEveryAnswerHasAReason() {
        for kind in TwoQuestionSort.Kind.allCases {
            XCTAssertFalse(result(first: .notifyNow, kind: kind, category: kind.category(silencesPromotions: true)).reason.isEmpty)
        }
        for first in [TriageCategory.notifyNow, .summary, .silence] {
            XCTAssertFalse(result(first: first, kind: nil, category: first).reason.isEmpty)
        }
    }
}
