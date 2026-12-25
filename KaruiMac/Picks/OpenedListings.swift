import CloudKit
import Foundation
import KaruiLinkKit
import KaruiPicks

/// Helps Daily Picks on the iPhone leave out what the person has already opened. An
/// iPhone can't see Safari's history; this Mac can, so it reads the same public listings
/// the iPhone does, compares them here, and sends back the IDs of those that were
/// opened (`DailyPicksRecordSchema`). Nothing else of the history leaves the Mac. Off
/// until the person turns it on, and idle while Daily Picks is off on the iPhone.
@MainActor
final class OpenedListings {
    /// Often enough that a list made overnight knows about the evening.
    static let interval: Duration = .seconds(60 * 60)

    private let settings: AppSettings
    private let database: CKDatabase?
    private var task: Task<Void, Never>?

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
            let record = try await database.record(for: CKRecord.ID(recordName: DailyPicksRecordSchema.sourcesRecordName))
            guard let text = record.encryptedValues[DailyPicksRecordSchema.sources] as? String else { return nil }
            return try? JSONDecoder().decode(PickAddresses.self, from: Data(text.utf8)).sources
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        } catch {
            SafeDiagnosticLog.shared.record("picks: reading the iPhone’s listings failed: \(error.localizedDescription)")
            return nil
        }
    }
}
