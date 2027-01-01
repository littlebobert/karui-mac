import XCTest
@testable import KaruiLinkKit

final class LooseMatchTests: XCTestCase {
    /// Spark for Mac says "No subject" where the iPhone's says nothing, and the
    /// iPhone sends subject and body as one text.
    func testTheSameSenderAndTextMatchEitherWayRound() {
        let mac = LooseMatch.Fields(title: "Mika", subtitle: "No subject", body: "See you at 7")
        let phone = LooseMatch.Fields(title: "Mika", subtitle: nil, body: "See you at 7")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Spark", mac, phone))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Spark", phone, mac))
        let withSubject = LooseMatch.Fields(title: "Mika", subtitle: "Dinner", body: "Dinner See you at 7")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Spark", withSubject, mac))
        XCTAssertFalse(LooseMatch.sameNotification(app: "Spark", mac, LooseMatch.Fields(title: "Ken", subtitle: nil, body: "See you at 7")))
        XCTAssertFalse(LooseMatch.sameNotification(app: "Spark", mac, LooseMatch.Fields(title: "Mika", subtitle: nil, body: nil)))
    }

    /// A Spark email: the iPhone sends the subject, then the first line, then the
    /// invisible padding some senders add; the Mac keeps the subject as its subtitle and
    /// a longer preview of the text.
    func testASparkEmailMatchesWhenEachDeviceCutsTheTextAtItsOwnLength() {
        let subject = "📅 Just scheduled: Morning walk in the park"
        let phone = LooseMatch.Fields(
            title: "Hiking Club Osaka", subtitle: nil,
            body: subject + "\nHiking Club Osaka invites you to a new event \u{200C} \u{200C} \u{200C} \u{200C}"
        )
        let mac = LooseMatch.Fields(
            title: "Hiking Club Osaka", subtitle: subject,
            body: "Hiking Club Osaka invites you to a new event Hiking Club Osaka scheduled a new event Morning walk in the park Saturday, November 28…"
        )
        XCTAssertTrue(LooseMatch.sameNotification(app: "Spark", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Spark", mac, phone))

        let otherSubject = LooseMatch.Fields(title: mac.title, subtitle: "📅 Just scheduled: Evening run", body: mac.body)
        XCTAssertFalse(LooseMatch.sameNotification(app: "Spark", phone, otherSubject))
        let otherText = LooseMatch.Fields(title: mac.title, subtitle: subject, body: "Hiking Club Osaka cancelled an event")
        XCTAssertFalse(LooseMatch.sameNotification(app: "Spark", phone, otherText))
        let otherSender = LooseMatch.Fields(title: "Running Club Kobe", subtitle: subject, body: mac.body)
        XCTAssertFalse(LooseMatch.sameNotification(app: "Spark", phone, otherSender))
    }

    /// The same email with a space before a full stop on one device and not the
    /// other (a Vercel email, 2026-11-09).
    func testASparkEmailMatchesWhateverItsSpacing() {
        let subject = "Blocked deployment to web.dotsu"
        let phone = LooseMatch.Fields(
            title: "Vercel", subtitle: subject,
            body: subject + "\nDeployment blocked Hello, justingarcia-4063 . Your commit to web.dotsu on the Kotoba Technologies team was blocked."
        )
        let mac = LooseMatch.Fields(
            title: "Vercel", subtitle: subject,
            body: "Deployment blocked Hello, justingarcia-4063. Your commit to web.dotsu on the Kotoba Technologies team was blocked. You need contributing access to deploy."
        )
        XCTAssertTrue(LooseMatch.sameNotification(app: "Spark", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Spark", mac, phone))
    }

    /// A long group message in Messages: each device names who it went to its own
    /// way, and cuts the text at its own length.
    func testALongMessagesGroupMessageMatchesThoughEachDeviceNamesTheGroupItsOwnWay() {
        let text = "I can visit the office in spring. They won’t pay for me to work from there, so it would be a short trip."
        let phone = LooseMatch.Fields(
            title: "Kim", subtitle: "To you & Sam Reyes", body: "To you & Sam Reyes\n" + text.prefix(70)
        )
        let mac = LooseMatch.Fields(title: "Kim", subtitle: "To you, Kim & Sam Reyes", body: String(text.prefix(95)))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Messages", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Messages", mac, phone))
        // A short one, as before: the iPhone's text ends with the Mac's.
        let shortPhone = LooseMatch.Fields(title: "Kim", subtitle: "To you & Sam Reyes", body: "To you & Sam Reyes\nOh so soon")
        let shortMac = LooseMatch.Fields(title: "Kim", subtitle: "To you, Kim & Sam Reyes", body: "Oh so soon")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Messages", shortPhone, shortMac))
        // Another long message from the same person isn't it.
        let otherMac = LooseMatch.Fields(
            title: "Kim", subtitle: "To you, Kim & Sam Reyes", body: "I can’t make it on Friday after all, something came up at work. Next week?"
        )
        XCTAssertFalse(LooseMatch.sameNotification(app: "Messages", phone, otherMac))
        // Elsewhere a different subtitle is a different subject, and so another email.
        XCTAssertFalse(LooseMatch.sameNotification(app: "Spark", phone, mac))
    }

    /// Two short texts from one sender that only start alike are two notifications.
    func testShortTextsThatOnlyStartAlikeDontMatch() {
        let hi = LooseMatch.Fields(title: "Mika", subtitle: nil, body: "Hi")
        let hiThere = LooseMatch.Fields(title: "Mika", subtitle: nil, body: "Hi there, are you free?")
        XCTAssertFalse(LooseMatch.sameNotification(app: "Messages", hi, hiThere))
        XCTAssertFalse(LooseMatch.sameNotification(app: "Messages", hiThere, hi))
    }

    /// A Slack thread reply, as each device words it.
    func testASlackThreadReplyMatchesEitherWayRound() {
        let phone = LooseMatch.Fields(title: "darai", subtitle: "In #app-tech", body: "In #app-tech\nShould we update the root CA list too?")
        let mac = LooseMatch.Fields(title: "Kotoba", subtitle: "app-tech", body: "darai: Should we update the root CA list too?")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", mac, phone))
        XCTAssertFalse(LooseMatch.sameNotification(app: "Messages", phone, mac))
    }

    /// A bot's post in a channel: the iPhone says "To channel"; the Mac's text has no
    /// sender before it, and its own "Tag: " isn't one.
    func testASlackBotPostMatchesEitherWayRound() {
        let phone = LooseMatch.Fields(
            title: "Build Bot (bot)", subtitle: "To app-tech",
            body: "To app-tech\n📦 iOS build uploaded to TestFlight by mika Tag: release/ios/2.0.0-207"
        )
        let mac = LooseMatch.Fields(title: "Kotoba", subtitle: "app-tech", body: "📦 iOS build uploaded to TestFlight by mika\nTag: release/ios/2.0.0-207 • Env: .env.production")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", mac, phone))
        let otherChannel = LooseMatch.Fields(title: "Kotoba", subtitle: "design", body: mac.body)
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherChannel))
        let otherBuild = LooseMatch.Fields(title: "Kotoba", subtitle: "app-tech", body: "📦 iOS build uploaded to TestFlight by mika\nTag: release/ios/2.0.0-206")
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherBuild))
    }

    /// A person's post in a channel, with "sender: " before the Mac's text.
    func testASlackChannelPostFromAPersonMatches() {
        let phone = LooseMatch.Fields(title: "Mika", subtitle: "To #design", body: "To #design\nNew mockups are up")
        let mac = LooseMatch.Fields(title: "Kotoba", subtitle: "design", body: "Mika: New mockups are up")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", phone, mac))
    }

    /// The iPhone's text can start "#channel @handle: ", with the channel's "#".
    func testASlackPostWhoseTextStartsWithTheHashedChannelMatches() {
        let phone = LooseMatch.Fields(
            title: "Mika", subtitle: "In #tokyo",
            body: "In #tokyo\n#tokyo @mika: :fire: [Junior Engineer - Example KK] :fire:   A perfect opportunity for a recent grad"
        )
        let mac = LooseMatch.Fields(
            title: "Alumni", subtitle: "#tokyo",
            body: "Mika: :fire: [Junior Engineer - Example KK] :fire:   A perfect opportunity for a recent grad who wants to grow"
        )
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", mac, phone))
        let otherChannel = LooseMatch.Fields(title: "Alumni", subtitle: "#osaka", body: mac.body)
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherChannel))
    }

    /// A Slack group message: the iPhone's "To you, …" lists the others; the Mac's
    /// subtitle lists everyone, the sender too, and its text starts "sender: ".
    func testASlackGroupMessageMatchesEitherWayRound() {
        let phone = LooseMatch.Fields(
            title: "Nao", subtitle: "To you, Ken Ito, Mika, and one other",
            body: "To you, Ken Ito, Mika, and one other\n@Ken Ito cc @Mika Here's the plan for the interpreting work"
        )
        let mac = LooseMatch.Fields(
            title: "Kotoba", subtitle: "Ken Ito, Mika, Nao, Sam Reyes",
            body: "Nao: @Ken Ito cc @Mika\nHere's the plan for the interpreting work, as we discussed"
        )
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", mac, phone))
        XCTAssertFalse(LooseMatch.slackPost(phone, mac), "not a channel")
        let notAMember = LooseMatch.Fields(title: "Kotoba", subtitle: "Ken Ito, Mika, Sam Reyes", body: mac.body)
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, notAMember))
        let otherSender = LooseMatch.Fields(title: "Kotoba", subtitle: mac.subtitle, body: "Mika: @Ken Ito cc @Mika\nHere's the plan for the interpreting work")
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherSender))
        let otherText = LooseMatch.Fields(title: "Kotoba", subtitle: mac.subtitle, body: "Nao: Lunch?")
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherText))
        let withOne = LooseMatch.Fields(title: "Nao", subtitle: "To you and Mika", body: "To you and Mika\nLunch?")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", withOne, LooseMatch.Fields(title: "Kotoba", subtitle: "Mika, Nao", body: "Nao: Lunch?")))
    }

    /// A Slack direct message: the iPhone's titled by the sender, the Mac's by the
    /// workspace with the sender as its subtitle.
    func testASlackDirectMessageMatchesEitherWayRound() {
        let phone = LooseMatch.Fields(title: "Sam Reyes", subtitle: nil, body: "Sorry I gotta head out for lunch")
        let mac = LooseMatch.Fields(title: "Kotoba", subtitle: "Sam Reyes", body: "Sorry I gotta head out for lunch")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", mac, phone))
        XCTAssertFalse(LooseMatch.sameNotification(app: "Messages", phone, mac), "Slack's shape only")
        let otherSender = LooseMatch.Fields(title: "Kotoba", subtitle: "Mika", body: mac.body)
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherSender))
        let otherText = LooseMatch.Fields(title: "Kotoba", subtitle: "Sam Reyes", body: "Back in an hour")
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherText))
        // A channel post from the same person isn't a direct message.
        let post = LooseMatch.Fields(title: "Sam Reyes", subtitle: "To #design", body: "To #design\nSorry I gotta head out for lunch")
        XCTAssertFalse(LooseMatch.slackDirectMessage(post, mac))
    }

    /// A reply in a direct message's thread: "Reply from sender" on the iPhone, and
    /// the workspace with the sender as its subtitle on the Mac, like any other.
    func testAReplyInASlackDirectMessageThreadMatches() {
        let phone = LooseMatch.Fields(title: "Reply from Sam Reyes", subtitle: nil, body: "thank you!")
        let mac = LooseMatch.Fields(title: "Kotoba", subtitle: "Sam Reyes", body: "thank you!")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", phone, mac))
        XCTAssertTrue(LooseMatch.sameNotification(app: "Slack", mac, phone))
        let otherSender = LooseMatch.Fields(title: "Kotoba", subtitle: "Mika", body: "thank you!")
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherSender))
        let otherText = LooseMatch.Fields(title: "Kotoba", subtitle: "Sam Reyes", body: "see you then")
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, otherText))
    }

    /// Discord names the server after the channel on the iPhone, and the channel's
    /// category on the Mac.
    func testADiscordMessageInAServerMatches() {
        let phone = LooseMatch.Fields(title: "Mika (#random, Hiking Club)", subtitle: nil, body: "See you at 7")
        let category = LooseMatch.Fields(title: "Mika (#random, Text Channels)", subtitle: nil, body: "See you at 7")
        let noCategory = LooseMatch.Fields(title: "Mika (#random)", subtitle: nil, body: "See you at 7")
        let asSubtitle = LooseMatch.Fields(title: "Mika", subtitle: "#random", body: "See you at 7")
        for mac in [category, noCategory, asSubtitle] {
            XCTAssertTrue(LooseMatch.sameNotification(app: "Discord", phone, mac))
            XCTAssertTrue(LooseMatch.sameNotification(app: "Discord", mac, phone))
        }
        XCTAssertFalse(LooseMatch.sameNotification(app: "Slack", phone, category), "only Discord")
        for other in [
            LooseMatch.Fields(title: "Ken (#random, Text Channels)", subtitle: nil, body: "See you at 7"),
            LooseMatch.Fields(title: "Mika (#general, Text Channels)", subtitle: nil, body: "See you at 7"),
            LooseMatch.Fields(title: "Mika (#random, Text Channels)", subtitle: nil, body: "See you at 8"),
            LooseMatch.Fields(title: "Mika", subtitle: nil, body: "See you at 7"),
        ] {
            XCTAssertFalse(LooseMatch.sameNotification(app: "Discord", phone, other), other.title ?? "")
        }
    }

    func testALongDiscordMessageMatchesAsFarAsBothGo() {
        let phone = LooseMatch.Fields(title: "Mika (#random, Hiking Club)", subtitle: nil, body: "The train leaves at nine, so let's meet by the south gate")
        let mac = LooseMatch.Fields(title: "Mika (#random, Text)", subtitle: nil, body: "The train leaves at nine, so let's…")
        XCTAssertTrue(LooseMatch.sameNotification(app: "Discord", phone, mac))
    }

    func testDiscordTitles() {
        let title = DiscordTitle("Mika (she/her) (#random, Hiking (Osaka))")
        XCTAssertEqual(title.sender, "mika (she/her)")
        XCTAssertEqual(title.channel, "random")
        XCTAssertEqual(title.place, "random, hiking (osaka)")
        XCTAssertNil(DiscordTitle("Mika").channel)
        XCTAssertNil(DiscordTitle("Mika (#random)").place)
    }
}
