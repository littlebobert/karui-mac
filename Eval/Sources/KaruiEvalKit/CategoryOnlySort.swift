import Foundation
import FoundationModels
import KaruiSorting

/// Karui's on-device sort asked for the category alone, to see what the rest of its
/// answer (reason, confidence, interest) and the length of its text cost or buy. Not
/// how Karui sorts: an experiment beside `OnDevicePath`'s shipping sort.
@available(macOS 27.0, *)
enum CategoryOnlySort {
    enum Style: String, CaseIterable, Sendable {
        /// The shipping instructions and prompt, less what only the dropped fields need.
        case categoryOnly = "category-only"
        /// Short instructions and a short policy, too.
        case short = "short-category-only"
        /// The short text, with what the notification is written before the category.
        case shortReason = "short-reason"
        /// The short text reworded to miss fewer Importants: the first short text
        /// caught a third of them (32%, against the shipping sort's 56%).
        case shortRecall = "short-recall"
        /// Both: the reworded short text, and the reason first.
        case shortRecallReason = "short-recall-reason"
        /// Between the two short texts: a person writing counts only when something is
        /// needed, and what a service sends is Neutral whoever's name is on it.
        case shortTight = "short-tight"
        /// `shortRecall`, then for what it calls Important a second question: what
        /// kind of notification is it (`kindInstructions`)?
        case recallCheck = "short-recall-check"
        /// Only the kind is asked; Karui's code turns it into the category.
        case kind = "kind"
        /// One yes or no: should this interrupt the user now? No Spam answer.
        case interrupt = "interrupt"
        /// `shortRecall` with the same ten of the person's graded notifications in
        /// the instructions as worked examples (`fixedExamples`).
        case examples = "examples"
        /// `shortRecall` with up to six of the person's graded notifications from the
        /// same app as the one being sorted (`examplePool`), never the item itself.
        case examplesSameApp = "examples-same-app"

        var description: String {
            switch self {
            case .categoryOnly: "The shipping instructions and policy, asked for the category alone: no reason, confidence or interest."
            case .short: "Short instructions and a short policy, asked for the category alone. No VIP list, examples, calendar or interest scale."
            case .shortReason: "The short text, asked for what the notification is and then the category."
            case .shortRecall: "The short text reworded so a person writing to the user and account alerts are Important; category alone."
            case .shortRecallReason: "The reworded short text, asked for what the notification is and then the category."
            case .shortTight: "The short text again: a person writing is Important only when something is needed, and a service's mail is Neutral under any name."
            case .recallCheck: "short-recall, then a second question about what it called Important: what kind of notification is it? Only three kinds stay Important."
            case .kind: "One question, what kind of notification it is, with the category worked out from the kind by code."
            case .interrupt: "One yes or no question: should this notification interrupt the user right now? Yes is Important, no is Neutral; it never answers Spam."
            case .examples: "short-recall with ten of the person's graded notifications in the instructions as worked examples, the same ten for every item."
            case .examplesSameApp: "short-recall with up to six of the person's graded notifications from the same app as worked examples, topped up from the fixed ten; never the item itself."
            }
        }

        /// The versions scored after Karui's addressed-to-someone-else check, as the
        /// shipping sort is. The earlier ones were scored on the model's raw answer.
        var appliesChecks: Bool {
            switch self {
            case .shortTight, .recallCheck, .kind, .interrupt, .examples, .examplesSameApp: true
            default: false
            }
        }

        /// What else decides the answer, so a change to it isn't answered from the cache.
        var cacheSuffix: String {
            guard appliesChecks else { return "" }
            return "\n\n[after the addressed-elsewhere check]" + (self == .recallCheck ? "\n[then, for an Important]\n" + CategoryOnlySort.kindInstructions : "")
        }

        var asksReason: Bool { self == .shortReason || self == .shortRecallReason }
    }

    // Neutral first, as in Karui's own schema: an unsure model tends to take the first.
    @Generable
    enum Category {
        case neutral
        case important
        case spam

        var name: String {
            switch self {
            case .neutral: "Neutral"
            case .important: "Important"
            case .spam: "Spam"
            }
        }
    }

    @Generable
    struct Decision {
        @Guide(description: "The notification handling decision")
        let category: Category
    }

    @Generable
    enum Kind {
        case personNeedsReply
        case personNothingNeeded
        case toSomeoneElse
        case accountSecurity
        case ownPlans
        case automated
        case promotion

        func category(silencesPromotions: Bool) -> TriageCategory {
            switch self {
            case .personNeedsReply, .accountSecurity, .ownPlans: .notifyNow
            case .personNothingNeeded, .toSomeoneElse, .automated: .summary
            case .promotion: silencesPromotions ? .silence : .summary
            }
        }
    }

    @Generable
    struct KindDecision {
        @Guide(description: "Which one kind the notification is")
        let kind: Kind
    }

    static let kindInstructions = TwoQuestionSort.kindInstructions

    @Generable
    struct InterruptDecision {
        @Guide(description: "True when the notification should interrupt the user right now")
        let interrupt: Bool
    }

    /// `recallInstructions` as one yes or no: its Important is the yes, and its
    /// Neutral and Spam together are the no. The app's own text, behind its developer setting.
    static let interruptInstructions = YesNoSort.instructions

    /// The same graded notifications shown to every item, set by `--examples`.
    nonisolated(unsafe) static var fixedExamples: [GoldenItem] = []
    /// The graded notifications an item's same-app examples come from, set by `--example-pool`.
    nonisolated(unsafe) static var examplePool: [GoldenItem] = []
    static let sameAppExampleCount = 6

    /// A graded notification as one line: who and what, cut short, and the grade.
    static func exampleLine(_ item: GoldenItem) -> String? {
        guard let label = item.labelCategory else { return nil }
        func clean(_ text: String, _ limit: Int) -> String {
            let visible = text.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint && $0 != "\u{FFFC}" }
            let words = String(String.UnicodeScalarView(visible)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return words.count > limit ? words.prefix(limit) + "…" : words
        }
        let grade = switch label {
        case .notifyNow: "Important"
        case .summary: "Neutral"
        case .silence: "Spam"
        }
        return "- App: \(item.source). Title: \(clean(item.title, 70)). Text: \(clean(item.body, 150)) → \(grade)"
    }

    static func examplesBlock(_ items: [GoldenItem]) -> String {
        let lines = items.compactMap(exampleLine)
        guard !lines.isEmpty else { return "" }
        return "\n\nHow this user sorted earlier notifications. Sort the new one the same way when it is the same kind of thing:\n" + lines.joined(separator: "\n")
    }

    static func isSame(_ item: GoldenItem, as notification: NotificationInput) -> Bool {
        item.source == notification.source && item.title == notification.title && item.body == notification.body
            && item.triagedAt == notification.receivedAt
    }

    /// Up to six graded notifications from the notification's app, the same sender's
    /// first and then the newest, at most three of a grade so one grade can't fill
    /// them; topped up from the fixed examples. Never the notification itself.
    static func sameAppExamples(for notification: NotificationInput) -> [GoldenItem] {
        let candidates = examplePool
            .filter { $0.labelCategory != nil && $0.source.caseInsensitiveCompare(notification.source) == .orderedSame && !isSame($0, as: notification) }
            .sorted { lhs, rhs in
                let lhsSender = lhs.title == notification.title, rhsSender = rhs.title == notification.title
                if lhsSender != rhsSender { return lhsSender }
                return lhs.triagedAt > rhs.triagedAt
            }
        var picked: [GoldenItem] = []
        var perGrade: [String: Int] = [:]
        for item in candidates where picked.count < sameAppExampleCount && perGrade[item.label, default: 0] < 3 {
            picked.append(item)
            perGrade[item.label, default: 0] += 1
        }
        for item in fixedExamples where picked.count < sameAppExampleCount && !isSame(item, as: notification) && !picked.contains(item) {
            picked.append(item)
        }
        return picked
    }

    static let tightInstructions = """
    Sort one notification for the user as Important, Neutral, or Spam.

    Important: a person wrote to the user directly and it asks them something, needs their reply or decision, or tells them something they need to act on. A security alert about the user's own accounts, such as a new sign-in, a password change, an app given access, or fraud. A reminder of something the user booked or planned for the day it was received or the next day, including an event about to start. A change to the user's travel, or to plans happening soon. Something arriving or waiting now, such as a ride or a courier. The app marked it time sensitive. Anything matching the urgent terms.
    Neutral: a person wrote to the user but nothing is needed, such as thanks, an acknowledgement, a pleasantry, or an accepted invitation. A message written to someone else, to a whole channel or group, or a thread the user is only copied on. Anything a service sent rather than a person wrote, even under a person's name or the user's own: receipts, digests, build and status results, review requests, connection requests, routine account notices, news and posts. Anything matching the summary terms. Everything else that is not clearly Important or Spam.
    Spam: the app or carrier labels it spam or a scam. Anything matching the silence terms. Promotions, sales, offers, fundraising and cold outreach, when the policy says promotions are Spam; otherwise they are Neutral. An offer with a deadline is a promotion, not a reminder, even when it uses the user's name, says it is urgent, or is marked time sensitive.
    """

    @Generable
    struct ReasonedDecision {
        @Guide(description: "What the notification is and what, if anything, it asks of the user. Plain language, at most 15 words")
        let what: String

        @Guide(description: "The notification handling decision that follows from that")
        let category: Category
    }

    /// What the model is given for an item: the session's instructions and the prompt.
    static func input(
        _ style: Style, for notification: NotificationInput, policy: TriagePolicy, now: Date, locale: Locale,
        classifier: FoundationModelClassifier
    ) -> (instructions: String, prompt: String) {
        switch style {
        case .categoryOnly:
            // Tags and deadlines are answer fields of their own; without them the
            // shipping instructions carry nothing about either.
            var plain = policy
            plain.tagsWhenSorting = false
            plain.deadlineRemindersEnabled = false
            let shipping = classifier.modelInput(for: notification, policy: plain, now: now, locale: locale)
            return (categoryOnlyInstructions(from: shipping.instructions), shipping.prompt)
        case .short:
            return (shortInstructions, shortPrompt(for: notification, policy: policy, now: now))
        case .shortReason:
            return (shortInstructions + "\n" + reasonFirst, shortPrompt(for: notification, policy: policy, now: now))
        case .shortRecall:
            return (recallInstructions, shortPrompt(for: notification, policy: policy, now: now))
        case .shortRecallReason:
            return (recallInstructions + "\n" + reasonFirst, shortPrompt(for: notification, policy: policy, now: now))
        case .shortTight:
            return (tightInstructions, shortPrompt(for: notification, policy: policy, now: now))
        case .recallCheck:
            return (recallInstructions, shortPrompt(for: notification, policy: policy, now: now))
        case .kind:
            return (kindInstructions, shortPrompt(for: notification, policy: policy, now: now))
        case .interrupt:
            return (interruptInstructions, shortPrompt(for: notification, policy: policy, now: now))
        case .examples:
            let examples = fixedExamples.filter { !isSame($0, as: notification) }
            return (recallInstructions + examplesBlock(examples), shortPrompt(for: notification, policy: policy, now: now))
        case .examplesSameApp:
            return (recallInstructions + examplesBlock(sameAppExamples(for: notification)), shortPrompt(for: notification, policy: policy, now: now))
        }
    }

    static let reasonFirst = "First say what the notification is, then choose the category that follows from it."

    /// The short instructions, reworded after reading what they missed that the
    /// shipping sort caught: people writing to the user on LinkedIn, Instagram and
    /// LINE without asking anything, an app's email that someone messaged them,
    /// account notices from GitHub, events about to start, and assigned work. "It
    /// needs the user now" and "when unsure, Neutral" are gone. Tuned on the graded
    /// set itself, so its score there flatters it.
    static let recallInstructions = TwoQuestionSort.sortInstructions

    /// The shipping instructions without the reason-first step, the interest scale and
    /// the reason's language: what's left is every rule and example about the category.
    static func categoryOnlyInstructions(from shipping: String) -> String {
        var lines = shipping.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let reasonFirst = lines.firstIndex(where: { $0.hasPrefix("First write the reason") }) {
            lines[reasonFirst] = "When nothing is needed from the user, choose Neutral, unless the Sender is an important contact, it is a security alert, or it matches the user's urgent terms."
        }
        if let interest = lines.firstIndex(where: { $0.hasPrefix("Also rate interest") }) {
            lines.removeSubrange(interest...)
        }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: ", and don't mention the user's events in the reason", with: "")
    }

    /// The rules once each, and none the code decides before the model is asked (VIP
    /// senders, @mentions, codes, event reminders) or after it (addressed to someone else).
    static let shortInstructions = """
    Sort one notification for the user as Important, Neutral, or Spam.

    Important: it needs the user now. A person wrote to the user directly with a question or request, or addressed them by name. A security alert about the user's own account. A reminder of something the user booked for the day it was received or the next day. A change to the user's travel, or to plans happening soon. Something arriving or waiting now, such as a ride or a courier. The app marked it time sensitive. Anything matching the urgent terms. A direct message from a person in an important app, unless it is only a reaction.
    Neutral: everything that is not clearly Important or Spam. Automated messages such as receipts, digests, delivery and status updates. Reactions, and group chat or questions to a whole group that ask nothing of the user in particular. Someone confirming plans. Anything matching the summary terms.
    Spam: the app or carrier labels it spam or a scam. Anything matching the silence terms. Promotions, sales and offers, when the policy says promotions are Spam; otherwise they are Neutral. An offer with a deadline is a promotion, not a reminder, even when it uses the user's name or is marked time sensitive.
    When unsure between Important and Neutral, choose Neutral, unless the source is an important app. Never call something urgent unless its text says so.
    """

    static func shortPrompt(for notification: NotificationInput, policy: TriagePolicy, now: Date) -> String {
        TwoQuestionSort.prompt(for: notification, policy: policy, now: now)
    }

    /// The answer of a version scored after the checks: the model's category (or the
    /// one its kind gives), a second question for `recallCheck`'s Importants, then
    /// Karui's addressed-to-someone-else check.
    static func askChecked(
        _ style: Style, instructions: String, prompt: String, notification: NotificationInput, policy: TriagePolicy,
        makeSession: @Sendable (String) -> LanguageModelSession
    ) async -> (answer: String, seconds: Double)? {
        let start = Date()
        do {
            var category: TriageCategory
            var note = ""
            if style == .kind {
                let kind = try await makeSession(instructions).respond(to: prompt, generating: KindDecision.self).content.kind
                category = kind.category(silencesPromotions: policy.silencePromotions)
                note = "\(kind)"
            } else if style == .interrupt {
                let interrupt = try await makeSession(instructions).respond(to: prompt, generating: InterruptDecision.self).content.interrupt
                category = interrupt ? .notifyNow : .summary
            } else {
                let first = try await makeSession(instructions).respond(to: prompt, generating: Decision.self).content.category
                category = switch first {
                case .neutral: .summary
                case .important: .notifyNow
                case .spam: .silence
                }
                if style == .recallCheck, category == .notifyNow {
                    let kind = try await makeSession(kindInstructions).respond(to: prompt, generating: KindDecision.self).content.kind
                    category = kind.category(silencesPromotions: policy.silencePromotions)
                    note = "\(kind)"
                }
            }
            let checked = AddressedElsewhereCheck.applying(
                to: TriageResult(category: category, confidence: 0.8, reason: note, engine: .onDeviceModel),
                for: notification, policy: policy
            )
            let name = switch checked.category {
            case .notifyNow: "Important"
            case .summary: "Neutral"
            case .silence: "Spam"
            }
            return ("Category: \(name)\nReason: \(checked.category == category ? note : checked.reason)", Date().timeIntervalSince(start))
        } catch {
            if FoundationModelClassifier.rateLimitResetDate(of: error) != nil || String(describing: error).contains("rateLimited") { return nil }
            return ("[no decision: \(error)]", Date().timeIntervalSince(start))
        }
    }

    /// The model's category as the answer line the report reads. Nil for a rate limit,
    /// which passes; any other failure is kept, as it would leave the item to the rules.
    static func ask(
        instructions: String, prompt: String, asksReason: Bool = false, makeSession: @Sendable (String) -> LanguageModelSession
    ) async -> (answer: String, seconds: Double)? {
        let start = Date()
        do {
            if asksReason {
                let decision = try await makeSession(instructions).respond(to: prompt, generating: ReasonedDecision.self).content
                return ("Category: \(decision.category.name)\nReason: \(decision.what)", Date().timeIntervalSince(start))
            }
            let decision = try await makeSession(instructions).respond(to: prompt, generating: Decision.self).content
            return ("Category: \(decision.category.name)", Date().timeIntervalSince(start))
        } catch {
            if FoundationModelClassifier.rateLimitResetDate(of: error) != nil || String(describing: error).contains("rateLimited") { return nil }
            return ("[no decision: \(error)]", Date().timeIntervalSince(start))
        }
    }
}
