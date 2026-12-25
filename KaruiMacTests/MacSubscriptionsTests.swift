import CloudKit
import XCTest
@testable import KaruiMac

@MainActor
final class MacSubscriptionsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "MacSubscriptionsTests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    @MainActor
    private final class FakeCloud {
        var ids: Set<String>
        var refused: Set<String> = []
        var isOffline = false
        var calls: [String] = []

        init(_ ids: Set<String>) { self.ids = ids }

        var store: MacSubscriptions.Store {
            MacSubscriptions.Store(
                existing: {
                    if self.isOffline { throw CKError(.networkUnavailable) }
                    return self.ids
                },
                delete: { ids in
                    self.calls.append("delete " + ids.joined(separator: ","))
                    self.ids.subtract(ids)
                    return [:]
                },
                save: { subscriptions in
                    let ids = subscriptions.map(\.subscriptionID)
                    self.calls.append("save " + ids.joined(separator: ","))
                    self.ids.formUnion(Set(ids).subtracting(self.refused))
                    return Dictionary(uniqueKeysWithValues: ids.filter(self.refused.contains).map { ($0, CKError(.serverRejectedRequest)) })
                }
            )
        }
    }

    private func ensure(_ cloud: FakeCloud) async -> (done: Bool, lines: [String]) {
        var lines: [String] = []
        cloud.calls = []
        let done = await MacSubscriptions.ensure(MacSubscriptions.subscriptions(), in: cloud.store, defaults: defaults) { lines.append($0) }
        return (done, lines)
    }

    func testRenewsOnceThenOnlyChecksAndLeavesTheIPhonesAlone() async {
        let cloud = FakeCloud(["mac-verdicts", "held-cancel"])
        var result = await ensure(cloud)
        XCTAssertTrue(result.done)
        XCTAssertEqual(result.lines, ["pushes: iCloud had 1 of 2; saved 2 of 2"])
        XCTAssertEqual(cloud.calls, ["delete mac-verdicts", "save mac-verdicts,mac-sorting-settings"])
        XCTAssertEqual(cloud.ids, ["mac-verdicts", "mac-sorting-settings", "held-cancel"])

        result = await ensure(cloud)
        XCTAssertTrue(result.done)
        XCTAssertEqual(cloud.calls, [])

        cloud.ids.remove("mac-sorting-settings")
        result = await ensure(cloud)
        XCTAssertEqual(cloud.calls, ["save mac-sorting-settings"])
    }

    func testRefusedOrOfflineIsTriedAgain() async {
        let cloud = FakeCloud([])
        cloud.refused = ["mac-verdicts"]
        var result = await ensure(cloud)
        XCTAssertFalse(result.done)
        XCTAssertEqual(result.lines.first, "pushes: iCloud had 0 of 2; saved 1 of 2")
        XCTAssertEqual(defaults.stringArray(forKey: MacSubscriptions.renewedKey), ["mac-sorting-settings"])

        cloud.isOffline = true
        result = await ensure(cloud)
        XCTAssertFalse(result.done)
        XCTAssertEqual(cloud.calls, [])

        cloud.isOffline = false
        cloud.refused = []
        result = await ensure(cloud)
        XCTAssertTrue(result.done)
        XCTAssertEqual(cloud.calls, ["save mac-verdicts"])
    }
}
