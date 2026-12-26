import XCTest
@testable import KaruiMac

/// The folders Karui asks for, and which comes next in the inbox.
@MainActor
final class ProtectedFolderTests: XCTestCase {
    /// The panel opens inside these; a wrong one would ask for the wrong folder.
    func testEachFolderIsTheOneKaruiReads() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(ProtectedFolder.allCases.map { $0.url.standardizedFileURL.path }, [
            home + "/Library/Group Containers/group.com.apple.usernoted/db2",
            home + "/Library/Messages",
            home + "/Library/DoNotDisturb/DB",
            home + "/Library/Safari",
        ])
    }

    func testMessagesIsAskedForBeforeFocus() {
        XCTAssertEqual(SetupNudge.folderStep(refused: [.focus, .messages], dismissed: []), .messagesFolder)
        XCTAssertEqual(SetupNudge.folderStep(refused: [.focus], dismissed: []), .focusFolder)
    }

    func testNotNowMovesOnToTheNext() {
        XCTAssertEqual(SetupNudge.folderStep(refused: [.focus, .messages], dismissed: ["messagesFolder"]), .focusFolder)
        XCTAssertNil(SetupNudge.folderStep(refused: [.focus, .messages], dismissed: ["messagesFolder", "focusFolder"]))
    }

    /// Someone with Full Disk Access is never asked; the other two have places of their own.
    func testNothingToAskFor() {
        XCTAssertNil(SetupNudge.folderStep(refused: [], dismissed: []))
        XCTAssertNil(SetupNudge.folderStep(refused: [.notificationCenter, .safari], dismissed: []))
    }

    /// The card about Daily Picks waits for the other steps, and Not Now hides it.
    func testDailyPicksComesLast() {
        XCTAssertEqual(SetupNudge.next(of: [.sendToIPhone, .openedPicks], dismissed: []), .sendToIPhone)
        XCTAssertEqual(SetupNudge.next(of: [.sendToIPhone, .openedPicks], dismissed: ["sendToIPhone"]), .openedPicks)
        XCTAssertNil(SetupNudge.next(of: [.openedPicks], dismissed: ["openedPicks"]))
    }
}
