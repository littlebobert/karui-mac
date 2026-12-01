import XCTest
@testable import KaruiMac

final class SlackLinkTests: XCTestCase {
    func testIdentifierSplitsIntoTeamAndTimestamp() {
        XCTAssertEqual(
            SlackLink.parseIdentifier("T0123ABCDEF_1791879249.798639"),
            SlackLink.MessageIdentifier(teamID: "T0123ABCDEF", timestamp: "1791879249.798639")
        )
        XCTAssertNil(SlackLink.parseIdentifier("9d6392ed-68e1-4d35-bbf8-e7142cdf37b8"))
    }

    /// Slack 4.53.292's identifiers name the channel, and a reply's thread.
    func testNewerIdentifierCarriesTheChannelAndThread() {
        XCTAssertEqual(
            SlackLink.parseIdentifier("T0123ABCDEF|msg|C0ABCDEFGHI|1791879249.798639"),
            SlackLink.MessageIdentifier(teamID: "T0123ABCDEF", timestamp: "1791879249.798639", channelID: "C0ABCDEFGHI")
        )
        XCTAssertEqual(
            SlackLink.parseIdentifier("T0123ABCDEF|msg|D0ABCDEFGHI|1791879300.000200|1791879249.798639"),
            SlackLink.MessageIdentifier(
                teamID: "T0123ABCDEF", timestamp: "1791879300.000200", channelID: "D0ABCDEFGHI", thread: "1791879249.798639"
            )
        )
        XCTAssertNil(SlackLink.parseIdentifier("T0123ABCDEF|rxn|C0ABCDEFGHI|1791879249.798639"))
    }

    /// With the channel and thread in the identifier, Slack's log isn't needed.
    func testHarvestingANewerIdentifierLinksTheThreadWithoutTheLog() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "SlackLinkTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support.appending(path: "storage"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try Data(#"""
        {"workspaces":{"T0123ABCDEF":{"domain":"example","id":"T0123ABCDEF","name":"Example","url":"https://example.slack.com/"}}}
        """#.utf8).write(to: support.appending(path: "storage/root-state.json"))
        let record = NotificationRecord(
            id: 1, bundleIdentifier: "com.tinyspeck.slackmacgap", deliveredAt: Date(timeIntervalSince1970: 1_791_879_300),
            title: "Sam", subtitle: nil, body: "Sounds good",
            identifier: "T0123ABCDEF|msg|C0ABCDEFGHI|1791879300.000200|1791879249.798639", userInfo: [:]
        )
        let harvested = await SlackHarvester(supportDirectory: support).harvest(record)
        XCTAssertEqual(
            harvested?.link.url.absoluteString,
            "https://example.slack.com/archives/C0ABCDEFGHI/p1791879300000200?thread_ts=1791879249.798639"
        )
        XCTAssertEqual(harvested?.link.opensExactContent, true)
    }

    func testPermalinkDropsTheDotFromTheTimestamp() {
        let url = SlackLink.permalink(
            workspace: URL(string: "https://example.slack.com/")!,
            channelID: "D0ABCDEFGHI",
            timestamp: "1791879249.798639"
        )
        XCTAssertEqual(url?.absoluteString, "https://example.slack.com/archives/D0ABCDEFGHI/p1791879249798639")
    }

    func testChannelURLOpensTheChannel() {
        XCTAssertEqual(
            SlackLink.channelURL(teamID: "T0123ABCDEF", channelID: "C0ABCDEFGHI")?.absoluteString,
            "slack://channel?team=T0123ABCDEF&id=C0ABCDEFGHI"
        )
    }

    /// Slack for Mac opens only its own links, so the permalink is opened as one.
    func testPermalinkOpensAsSlacksOwnLinkOnTheMac() {
        let state = Data(#"""
        {"workspaces":{"T0123ABCDEF":{"domain":"example","id":"T0123ABCDEF","name":"Example","url":"https://example.slack.com/"}}}
        """#.utf8)
        XCTAssertEqual(
            SlackLink.appURL(forPermalink: URL(string: "https://example.slack.com/archives/C0ABCDEFGHI/p1791879249798639")!, rootState: state)?.absoluteString,
            "slack://channel?team=T0123ABCDEF&id=C0ABCDEFGHI&message=1791879249.798639"
        )
        // A workspace not signed in on this Mac, or not a permalink, opens as it is.
        XCTAssertNil(SlackLink.appURL(forPermalink: URL(string: "https://other.slack.com/archives/C0ABCDEFGHI/p1791879249798639")!, rootState: state))
        XCTAssertNil(SlackLink.appURL(forPermalink: URL(string: "slack://channel?team=T0123ABCDEF&id=C0ABCDEFGHI")!, rootState: state))
        XCTAssertNil(SlackLink.appURL(forPermalink: URL(string: "https://example.slack.com/archives/C0ABCDEFGHI")!, rootState: state))
    }

    /// A reply opens in its thread, on the iPhone and here.
    func testAReplysLinksNameItsThread() {
        let state = Data(#"""
        {"workspaces":{"T0123ABCDEF":{"domain":"example","id":"T0123ABCDEF","name":"Example","url":"https://example.slack.com/"}}}
        """#.utf8)
        let url = SlackLink.permalink(
            workspace: URL(string: "https://example.slack.com/")!,
            channelID: "C0ABCDEFGHI",
            timestamp: "1791879249.798639",
            thread: "1791000000.000100"
        )
        XCTAssertEqual(url?.absoluteString, "https://example.slack.com/archives/C0ABCDEFGHI/p1791879249798639?thread_ts=1791000000.000100")
        XCTAssertEqual(
            url.flatMap { SlackLink.appURL(forPermalink: $0, rootState: state) }?.absoluteString,
            "slack://channel?team=T0123ABCDEF&id=C0ABCDEFGHI&message=1791879249.798639&thread_ts=1791000000.000100"
        )
        XCTAssertEqual(
            SlackLink.permalink(workspace: URL(string: "https://example.slack.com/")!, channelID: "C0ABCDEFGHI", timestamp: "1791879249.798639", thread: "1791879249.798639")?.absoluteString,
            "https://example.slack.com/archives/C0ABCDEFGHI/p1791879249798639",
            "a thread's first message is an ordinary post"
        )
    }

    func testThreadComesFromTheMessagesOwnLogObject() {
        let log = """
        {
          "msg": "1791000000.000200",
          "channel": "C0ABCDEFGHI",
          "thread_ts": "1791000000.000100",
          "id": "T0123ABCDEF_1791000000.000200"
        }
        {
          "msg": "1791000000.000300",
          "channel": "C0ABCDEFGHI",
          "id": "T0123ABCDEF_1791000000.000300"
        }
        {
          "msg": "activity",
          "thread_ts": "slack://open?team=T0123ABCDEF"
        }
        """
        XCTAssertEqual(SlackLog.thread(forMessageTimestamp: "1791000000.000200", in: log), "1791000000.000100")
        XCTAssertEqual(SlackLog.channel(forMessageTimestamp: "1791000000.000200", in: log), "C0ABCDEFGHI")
        XCTAssertNil(SlackLog.thread(forMessageTimestamp: "1791000000.000300", in: log))
        XCTAssertNil(SlackLog.thread(forMessageTimestamp: "1791000000.000999", in: log))
    }

    func testWorkspaceURLComesFromRootState() {
        let state = Data(#"""
        {"workspaces":{"T0123ABCDEF":{"domain":"example","id":"T0123ABCDEF","name":"Example","url":"https://example.slack.com/"}}}
        """#.utf8)
        XCTAssertEqual(SlackLink.workspaceURL(teamID: "T0123ABCDEF", rootState: state)?.absoluteString, "https://example.slack.com/")
        XCTAssertNil(SlackLink.workspaceURL(teamID: "T0000000000", rootState: state))
    }

    func testLastReadMarkerIsTheFurthestLoggedForTheChannel() {
        let log = """
        [17:14:20.100] info: [x] (T0123ABCDEF) Counting unreads in D0ABCDEFGHI because last_read changed to 1791879249.798639
        [17:20:00.100] info: [x] (T0123ABCDEF) Counting unreads in C0ZZZZZZZZZ because last_read changed to 1791879600.000100
        [17:21:00.100] info: [x] (T0123ABCDEF) Counting unreads in D0ABCDEFGHI because last_read changed to 1791879300.000001
        """
        XCTAssertEqual(SlackLog.lastRead(channelID: "D0ABCDEFGHI", in: log), "1791879300.000001")
        XCTAssertEqual(SlackLog.lastRead(channelID: "C0ZZZZZZZZZ", in: log), "1791879600.000100")
        XCTAssertNil(SlackLog.lastRead(channelID: "C0NOTTHERE0", in: log))
    }

    func testAThreadReplyIsReadOnceTheThreadsAreAllReadAfterItArrived() {
        let arrival = """
        [15:05:41.506] info: Store: NEW_NOTIFICATION {
          "id": "T0123ABCDEF|msg|C0ABCDEFGHI|1791879300.000200|1791879249.798639",
          "msg": "1791879300.000200",
        }
        [15:05:41.901] info: [RTM-THREADS] (T0123ABCDEF) update_global_thread_state has_unreads:true mention_count:1 ts:1791879300.700000
        """
        func isRead(_ log: String, team: String = "T0123ABCDEF") -> Bool {
            SlackLog.threadsWereRead(afterReply: "1791879300.000200", teamID: team, in: log)
        }
        XCTAssertFalse(isRead(arrival), "arrived, and unread since")

        // Another thread was marked last, so the line carries that thread's older time.
        let allRead = arrival + "\n[15:05:43.748] info: [RTM-THREADS] (T0123ABCDEF) update_global_thread_state has_unreads:false mention_count:0 ts:1791870000.000100"
        XCTAssertTrue(isRead(allRead))
        XCTAssertFalse(isRead(allRead, team: "T0000000000"), "another workspace's threads")

        let readBefore = "[15:05:40.100] info: [RTM-THREADS] (T0123ABCDEF) update_global_thread_state has_unreads:false mention_count:0 ts:1791879299.000100\n" + arrival
        XCTAssertFalse(isRead(readBefore), "all read before the reply came isn't a read of it")

        let anotherStillUnread = arrival + "\n[15:05:43.748] info: [RTM-THREADS] (T0123ABCDEF) update_global_thread_state has_unreads:true mention_count:0 ts:1791879300.000200"
        XCTAssertFalse(isRead(anotherStillUnread), "Slack doesn't say which thread is still unread")
    }

    func testAThreadReplyIsReadByTheLinesOwnTimeWhenTheLogHasTurnedOver() {
        func isRead(_ time: String) -> Bool {
            SlackLog.threadsWereRead(
                afterReply: "1791879300.000200", teamID: "T0123ABCDEF",
                in: "[15:05:43.748] info: [RTM-THREADS] (T0123ABCDEF) update_global_thread_state has_unreads:false mention_count:0 ts:\(time)"
            )
        }
        XCTAssertTrue(isRead("1791879300.000200"), "the mark reached the reply")
        XCTAssertTrue(isRead("1791879302.500000"), "all read at a later moment")
        XCTAssertFalse(isRead("1791879299.000100"), "can't tell it was after the reply")
    }

    func testReadingAReplyInItsThreadCountsThoughTheChannelsMarkerStaysBehind() async throws {
        let support = FileManager.default.temporaryDirectory.appending(path: "SlackLinkTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support.appending(path: "logs/default"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        try Data("""
        [15:04:48.210] info: [UNREAD-COUNTS] (T0123ABCDEF) Counting unreads in C0ABCDEFGHI because last_read changed to 1791879200.000100
        [15:05:41.506] info: Store: NEW_NOTIFICATION {
          "msg": "1791879300.000200",
        }
        [15:05:43.748] info: [RTM-THREADS] (T0123ABCDEF) update_global_thread_state has_unreads:false mention_count:0 ts:1791879300.000200
        """.utf8).write(to: support.appending(path: "logs/default/webapp-console.log"))
        let harvester = SlackHarvester(supportDirectory: support)
        func probe(thread: String?, channel: String = "C0ABCDEFGHI") -> ReadProbe {
            .slack(teamID: "T0123ABCDEF", channelID: channel, timestamp: "1791879300.000200", thread: thread)
        }
        let reply = await harvester.isRead(probe(thread: "1791879249.798639"))
        XCTAssertEqual(reply, true)
        let post = await harvester.isRead(probe(thread: nil))
        XCTAssertEqual(post, false, "a post in the channel goes by the channel's marker alone")
        let firstMessage = await harvester.isRead(probe(thread: "1791879300.000200"))
        XCTAssertEqual(firstMessage, false, "a thread's first message is a post in the channel")
        let unknownChannel = await harvester.isRead(probe(thread: nil, channel: "C0NOTTHERE0"))
        XCTAssertNil(unknownChannel, "no marker logged: the log can't say")
    }

    func testChannelIsReadFromTheLoggedNotification() {
        let log = """
        [17:14:09.001] info: showing notification
        {
          "title": "[REDACTED]",
          "teamId": "T0123ABCDEF",
          "userId": "U0ABCDEFGHI",
          "msg": "1791879249.798639",
          "channel": "D0ABCDEFGHI",
          "channelName": "[REDACTED]",
          "silent": false
        }
        [17:14:20.002] info: something else
        {
          "msg": "1791879300.000001",
          "channel": "C0ZZZZZZZZZ"
        }
        """
        XCTAssertEqual(SlackLog.channel(forMessageTimestamp: "1791879249.798639", in: log), "D0ABCDEFGHI")
        XCTAssertEqual(SlackLog.channel(forMessageTimestamp: "1791879300.000001", in: log), "C0ZZZZZZZZZ")
        XCTAssertNil(SlackLog.channel(forMessageTimestamp: "1791879999.000000", in: log))
    }
}
