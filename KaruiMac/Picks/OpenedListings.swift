import CloudKit
import Foundation
import KaruiLinkKit
import KaruiPicks
import Observation

/// Helps Daily Picks on the iPhone leave out what the person has already opened. An
/// iPhone can't see Safari's history; this Mac can, so it reads the same public listings
/// the iPhone does, compares them here, and sends back the IDs of those that were
/// opened (`DailyPicksRecordSchema`). Nothing else of the history leaves the Mac. Off
/// until the person turns it on, and idle while Daily Picks is off on the iPhone.
@MainActor
@Observable
final class OpenedListings {
    /// Often enough that a list made overnight knows about the evening.
    static let interval: Duration = .seconds(60 * 60)
    /// How often coming back to Karui looks again for Daily Picks on the iPhone.
    static let checkInterval: TimeInterval = 10 * 60

    /// Whether Daily Picks is on on the iPhone, for the inbox's card about the switch.
    /// False until it's known, and not looked for once the switch is on.
    private(set) var isOnOnIPhone = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let database: CKDatabase?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var checkedAt: Date?

    init(
        settings: AppSettings,
        container: CKContainer? = CloudKitEntitlement.hasKaruiContainer
            ? CKContainer(identifier: DeepLinkSync.containerIdentifier) : nil
    ) {
        self.settings = settings
        database = container?.privateCloudDatabase
    }

    private var recordID: CKRecord.ID {
        CKRecord.ID(recordName: DailyPicksRecordSchema.openedRecordName(companionID: CompanionPresence.identifier()))
    }

    /// At launch and whenever the switch changes. Off, what was sent goes.
    func settingChanged(atLaunch: Bool = false) {
        task?.cancel()
        task = nil
        guard settings.sharesOpenedPicks else {
            guard !atLaunch, let database else { return }
            let recordID = recordID
            Task {
                do {
                    let (_, deleted) = try await database.modifyRecords(saving: [], deleting: [recordID])
                    if case .failure(let error)? = deleted[recordID], (error as? CKError)?.code != .unknownItem { throw error }
                } catch {
                    SafeDiagnosticLog.shared.record("picks: removing what was opened failed: \(error.localizedDescription)")
                }
            }
            return
        }
        task = Task { [weak self] in
            // Launch has enough to do.
            if atLaunch { try? await Task.sleep(for: .seconds(60)) }
            while !Task.isCancelled {
                await self?.send()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    /// Looks for the listings the iPhone sends while Daily Picks is on there. Without an
    /// answer, as offline, what was known stands.
    func checkIPhone(now: Date = .now) async {
        guard let database, !settings.sharesOpenedPicks,
              checkedAt.map({ now.timeIntervalSince($0) >= Self.checkInterval }) ?? true else { return }
        checkedAt = now
        do {
            let isOn = try await fetchSources(from: database) != nil
            if isOn != isOnOnIPhone { isOnOnIPhone = isOn }
        } catch {
            checkedAt = nil
            SafeDiagnosticLog.shared.record("picks: looking for Daily Picks on the iPhone failed: \(error.localizedDescription)")
        }
    }

    private func send(now: Date = .now) async {
        guard let database, let sources = await sources(from: database) else { return }
        let candidates = await PickFinder.listings(sources, now: now).candidates
        guard !candidates.isEmpty,
              let seen = await Task.detached(operation: { SafariHistory.seen(among: candidates, now: now) }).value,
              // Turned off meanwhile.
              settings.sharesOpenedPicks, !Task.isCancelled,
              let data = try? JSONEncoder().encode(seen.sorted()) else { return }
        let record = CKRecord(recordType: DailyPicksRecordSchema.recordType, recordID: recordID)
        record.encryptedValues[DailyPicksRecordSchema.opened] = String(decoding: data, as: UTF8.self)
        record[DailyPicksRecordSchema.updatedAt] = now
        do {
            // A record that couldn't be saved is in the results; the call itself doesn't throw.
            let (saved, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
            if case .failure(let error)? = saved[recordID] { throw error }
            SafeDiagnosticLog.shared.record("picks: told the iPhone \(seen.count) of \(candidates.count) listings were opened before")
        } catch {
            SafeDiagnosticLog.shared.record("picks: sending what was opened failed: \(error.localizedDescription)")
        }
    }

    /// The listings the iPhone reads; nil while Daily Picks is off there.
    private func sources(from database: CKDatabase) async -> PickSources? {
        do {
            return try await fetchSources(from: database)
        } catch {
            SafeDiagnosticLog.shared.record("picks: reading the iPhone’s listings failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func fetchSources(from database: CKDatabase) async throws -> PickSources? {
        do {
            let record = try await database.record(for: CKRecord.ID(recordName: DailyPicksRecordSchema.sourcesRecordName))
            guard let text = record.encryptedValues[DailyPicksRecordSchema.sources] as? String else { return nil }
            return try? JSONDecoder().decode(PickAddresses.self, from: Data(text.utf8)).sources
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }
}
