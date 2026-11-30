import Foundation
import FoundationModels

/// An experiment beside Karui's on-device sort: two short questions in place of the
/// one long one. First the category alone, from short instructions and a short
/// policy, worded to miss few Importants. Then, only for what it called Important,
/// what kind of notification it is; three kinds stay Important. Karui's
/// addressed-to-someone-else check follows, as it follows the shipping sort.
///
/// On Justin's graded notifications (karui-eval, the Mac's model, 2026-11-29) it
/// matched the shipping sort within noise, caught more Importants (75% against 65%),
/// raised more false alarms (26% against 20%), and answered in 0.7 s against 4.1 s.
/// It gives no reason, interest, tags or deadline. Karui sorts with it only behind
/// the iPhone's developer setting (`FoundationModelClassifier.sort`);
/// the developer eval screen and karui-eval run it too.
@available(iOS 26.0, macOS 26.0, *)
public enum TwoQuestionSort {
    public enum Kind: String, CaseIterable, Sendable {
        case personNeedsReply
        case personNothingNeeded
        case toSomeoneElse
        case accountSecurity
        case ownPlans
        case automated
        case promotion

        public func category(silencesPromotions: Bool) -> TriageCategory {
            switch self {
            case .personNeedsReply, .accountSecurity, .ownPlans: .notifyNow
            case .personNothingNeeded, .toSomeoneElse, .automated: .summary
            case .promotion: silencesPromotions ? .silence : .summary
            }
        }
    }

    public struct Decision: Equatable, Sendable {
        /// After the second question and the addressed-to-someone-else check.
        public let category: TriageCategory
        /// The first question's answer.
        public let firstCategory: TriageCategory
        /// The second question's answer, asked only of a first-answer Important.
        public let kind: Kind?
    }

    /// What History shows as the reason: the model writes none, so the kind says it,
    /// or the first answer when there was no second question.
    public static func reason(for decision: Decision) -> String {
        switch decision.kind {
        case .personNeedsReply: KaruiLocalization.string("A person wrote to you, and it needs your reply or action.")
        case .personNothingNeeded: KaruiLocalization.string("A person wrote to you, but nothing is needed.")
        case .toSomeoneElse: KaruiLocalization.string("Written to someone else, or to a group.")
        case .accountSecurity: KaruiLocalization.string("A security alert about your account.")
        case .ownPlans: KaruiLocalization.string("A reminder of, or a change to, your own plans.")
        case .automated: KaruiLocalization.string("An automated message from a service.")
        case .promotion: KaruiLocalization.string("A promotion.")
        case nil:
            switch decision.firstCategory {
            case .notifyNow: KaruiLocalization.string("It looked like something that needs you.")
            case .summary: KaruiLocalization.string("Nothing in it looked like it needs you now.")
            case .silence: KaruiLocalization.string("It looked like a promotion or spam.")
            }
        }
    }

    /// Which sort decided, and both answers: "Two-question sort: first answer
    /// Important, kind automated." A first-answer Important that the kind talked down
    /// is the nearest thing this sort has to a doubt.
    public static func detail(for decision: Decision) -> String {
        let first = switch decision.firstCategory {
        case .notifyNow: "Important"
        case .summary: "Neutral"
        case .silence: "Spam"
        }
        return "\(detailPrefix): first answer \(first)\(decision.kind.map { ", kind \($0.rawValue)" } ?? "")."
    }

    /// How a result's detail begins when this sort decided it.
    public static let detailPrefix = "Two-question sort"

    /// The first question's instructions.
    public static let sortInstructions = """
    Sort one notification for the user as Important, Neutral, or Spam.

    Important: a person wrote to the user directly, in a direct chat, an email, or a reply to them, whether or not it asks anything; so is an app's notice that a person messaged them. Someone assigned or asked something of the user. A security or account alert about the user's own accounts, such as a new sign-in, a password change, an app given access, or fraud. A reminder of something the user booked or planned for the day it was received or the next day, including an event about to start. A change to the user's travel, or to plans happening soon. Something arriving or waiting now, such as a ride or a courier. The app marked it time sensitive. Anything matching the urgent terms.
    Neutral: automated messages such as receipts, digests, newsletters, delivery and status updates. Posts in a channel or group that are not written to the user, reactions, and someone confirming plans. Anything matching the summary terms. Everything else that is not clearly Important or Spam.
    Spam: the app or carrier labels it spam or a scam. Anything matching the silence terms. Promotions, sales and offers, when the policy says promotions are Spam; otherwise they are Neutral. An offer with a deadline is a promotion, not a reminder, even when it uses the user's name, says it is urgent, or is marked time sensitive.
    When unsure between Important and Neutral: a person writing to the user is Important, an automated or mass message is Neutral.
    """

    /// The second question's.
    public static let kindInstructions = """
    Say what kind of notification this is. Choose exactly one:
    - personNeedsReply: a person wrote to the user, and it asks them something or needs their reply, decision or action.
    - personNothingNeeded: a person wrote to the user, but nothing is needed: thanks, an acknowledgement, a pleasantry, an accepted invitation or connection.
    - toSomeoneElse: written to someone else, to a whole group or channel, or a thread the user is only copied on.
    - accountSecurity: a security alert about the user's own account, such as a new sign-in, a password change, an app given access, or fraud.
    - ownPlans: a reminder of something the user booked or planned for the day it was received or the next day, a change to their travel or plans happening soon, or something arriving or waiting now.
    - automated: sent by a service, not written by a person, even under a person's name or the user's own: receipts, digests, build and status results, review requests, routine account notices, news and posts.
    - promotion: marketing, sales, offers, fundraising, mass mailings, and cold outreach from strangers selling something.
    A service's mail that uses the user's name is still automated or a promotion.
    """

    /// The policy and the notification, short: no VIP list, calendar or examples.
    public static func prompt(for notification: NotificationInput, policy: TriagePolicy, now: Date) -> String {
        func terms(_ text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "none" : trimmed
        }
        var lines = [
            "User's names: \(terms(policy.userNames))",
            "Urgent terms: \(terms(policy.urgentKeywords))",
            "Summary terms: \(terms(policy.summaryKeywords))",
            "Silence terms: \(terms(policy.silenceKeywords))",
            "Promotions: \(policy.silencePromotions ? "Spam" : "Neutral")",
        ]
        let offHours = policy.offHoursWorkApps(at: now)
        if !offHours.isEmpty {
            lines.append("Outside work hours now: \(offHours.joined(separator: ", ")) are not important apps.")
        }
        let isImportantApp = ImportantAppMatcher.matchingApp(for: notification.source, in: policy.importantApps(activeAt: now)) != nil
        let received = (notification.receivedAt ?? now).formatted(.dateTime.weekday(.wide).hour().minute())
        lines += ["", "Notification:", "Received: \(received)", "App: \(notification.source)\(isImportantApp ? " (an important app)" : "")"]
        if let sender = notification.sender, !sender.isEmpty { lines.append("From: \(sender)") }
        if notification.isTimeSensitive == true { lines.append("The app marked it time sensitive.") }
        lines.append("Title: \(notification.title)")
        if notification.isDirectMessage ?? ConversationCooldown.looksLikeDirectMessage(notification) {
            lines.append("A direct message to the user alone.")
        }
        if let subtitle = notification.subtitle, !subtitle.isEmpty {
            lines.append("\(NotificationPromptFormatter.isMailApp(notification.source) ? "Subject" : "Subtitle"): \(subtitle)")
        }
        lines.append("Text: \(notification.body)")
        return lines.joined(separator: "\n")
    }

    public static func decide(
        _ notification: NotificationInput, policy: TriagePolicy, now: Date = .now,
        makeSession: @Sendable (String) -> LanguageModelSession = {
            LanguageModelSession(model: SystemLanguageModel(useCase: .general), instructions: $0)
        }
    ) async throws -> Decision {
        let prompt = prompt(for: notification, policy: policy, now: now)
        let first = try await makeSession(sortInstructions).respond(to: prompt, generating: GeneratedQuickCategory.self).content.category.triageCategory
        var category = first
        var kind: Kind?
        if first == .notifyNow {
            let answer = try await makeSession(kindInstructions).respond(to: prompt, generating: GeneratedKindDecision.self).content.kind
            kind = Kind(rawValue: "\(answer)")
            category = kind?.category(silencesPromotions: policy.silencePromotions) ?? first
        }
        let checked = AddressedElsewhereCheck.applying(
            to: TriageResult(category: category, confidence: 0.8, reason: "", engine: .onDeviceModel),
            for: notification, policy: policy
        )
        return Decision(category: checked.category, firstCategory: first, kind: kind)
    }
}

@available(iOS 26.0, macOS 26.0, *)
@Generable
private struct GeneratedQuickCategory {
    @Guide(description: "The notification handling decision")
    let category: Category

    // Neutral first, as in Karui's own schema: an unsure model tends to take the first.
    @Generable
    enum Category {
        case neutral
        case important
        case spam

        var triageCategory: TriageCategory {
            switch self {
            case .neutral: .summary
            case .important: .notifyNow
            case .spam: .silence
            }
        }
    }
}

@available(iOS 26.0, macOS 26.0, *)
@Generable
private struct GeneratedKindDecision {
    @Guide(description: "Which one kind the notification is")
    let kind: Kind

    @Generable
    enum Kind {
        case personNeedsReply
        case personNothingNeeded
        case toSomeoneElse
        case accountSecurity
        case ownPlans
        case automated
        case promotion
    }
}

/// A second experiment beside Karui's on-device sort: one yes or no, should this
/// notification interrupt the user right now? `TwoQuestionSort`'s first question with
/// its Important as the yes and its Neutral and Spam together as the no.
///
/// On Justin's 830 graded notifications (karui-eval, the Mac's model, 2026-11-30) it
/// was level with the two-question sort in one request: 71% of Importants caught
/// against 68%, 25% false alarms for both, in about 0.5 s. It can't answer Spam, and
/// like the two-question sort it gives no reason, interest or tags.
@available(iOS 26.0, macOS 26.0, *)
public enum YesNoSort {
    public static let instructions = """
    Decide whether one notification should interrupt the user right now. Answer yes or no.

    Yes: a person wrote to the user directly, in a direct chat, an email, or a reply to them, whether or not it asks anything; so is an app's notice that a person messaged them. Someone assigned or asked something of the user. A security or account alert about the user's own accounts, such as a new sign-in, a password change, an app given access, or fraud. A reminder of something the user booked or planned for the day it was received or the next day, including an event about to start. A change to the user's travel, or to plans happening soon. Something arriving or waiting now, such as a ride or a courier. The app marked it time sensitive. Anything matching the urgent terms.
    No: automated messages such as receipts, digests, newsletters, delivery and status updates. Posts in a channel or group that are not written to the user, reactions, and someone confirming plans. Anything matching the summary or silence terms. Promotions, sales and offers, even with a deadline, the user's name, or a claim to be urgent. Anything the app or carrier labels spam or a scam. Everything else that is not clearly a yes.
    When unsure: a person writing to the user is a yes, an automated or mass message is a no.
    """

    /// The model's yes or no. Karui's addressed-to-someone-else check comes after, as
    /// it does for every on-device answer.
    public static func interrupts(
        _ notification: NotificationInput, policy: TriagePolicy, now: Date = .now,
        makeSession: @Sendable (String) -> LanguageModelSession = {
            LanguageModelSession(model: SystemLanguageModel(useCase: .general), instructions: $0)
        }
    ) async throws -> Bool {
        try await makeSession(instructions)
            .respond(to: TwoQuestionSort.prompt(for: notification, policy: policy, now: now), generating: GeneratedInterrupt.self)
            .content.interrupt
    }

    /// What History shows as the reason: the model writes none.
    public static func reason(interrupts: Bool) -> String {
        interrupts
            ? KaruiLocalization.string("It looked like something that needs you now.")
            : KaruiLocalization.string("Nothing in it looked like it needs you now.")
    }

    /// Which sort decided, and its answer: "Yes/no sort: yes."
    public static func detail(interrupts: Bool) -> String {
        "\(detailPrefix): \(interrupts ? "yes" : "no")."
    }

    /// How a result's detail begins when this sort decided it.
    public static let detailPrefix = "Yes/no sort"
}

@available(iOS 26.0, macOS 26.0, *)
@Generable
private struct GeneratedInterrupt {
    @Guide(description: "True when the notification should interrupt the user right now")
    let interrupt: Bool
}
