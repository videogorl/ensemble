import CloudKit
import EnsembleDomain
import EnsembleRules
import EnsembleSupport
import Foundation

/// Syncs the `EnsembleSettings` zone of the private database with `CKSyncEngine`
/// and keeps a local snapshot of every record, so reads are synchronous and
/// survive a launch without network. Shared by the phone, Mac and watch.
///
/// This actor owns the private database's one engine, its serialized state, account-change
/// handling and scheduling. Other zones plug in as a `CloudZoneHandler` (see `register`);
/// their events are routed by zone ID, and zones nobody hosts are ignored.
public actor SettingsCloudStore: CKSyncEngineDelegate {
    public static let zoneID = CKRecordZone.ID(
        zoneName: SettingsCloudRecord.zoneName,
        ownerName: CKCurrentUserDefaultName
    )

    public let isEnabled: Bool
    let container: CKContainer?
    private let snapshotURL: URL
    private let profileImageURL: URL
    private var state = SettingsCloudState()
    private var engine: CKSyncEngine?
    private var changeHandler: (@Sendable (Set<String>) async -> Void)?
    private var syncFilter: (@Sendable (String) async -> Bool)?
    private var zoneHandlers: [CKRecordZone.ID: any CloudZoneHandler] = [:]
    private var accountEpoch = 0
    private var confirmedOwner: String?
    private var sourceInventoryInFlight: (epoch: Int, edits: [String: EnsembleSourceInventory.Account])?
    private var playlistAccount: (@Sendable () -> String?)?
    private var accountObserver: NSObjectProtocol?

    /// - Parameter directory: where the snapshot and profile image are kept.
    /// - Parameter isEnabled: false when the build lacks the container entitlement.
    public init(
        containerIdentifier: String = "iCloud.com.videogorl.ensemble",
        directory: URL = SettingsCloudStore.defaultDirectory,
        isEnabled: Bool = true
    ) {
        self.isEnabled = isEnabled
        container = isEnabled ? CKContainer(identifier: containerIdentifier) : nil
        snapshotURL = directory.appendingPathComponent("settings-cloud.json")
        profileImageURL = directory.appendingPathComponent("settings-cloud-profile.jpg")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: snapshotURL),
            var saved = try? JSONDecoder().decode(SettingsCloudState.self, from: data)
        {
            saved.discardUnownedSourceInventory()
            state = saved
        }
    }

    /// One folder per iCloud environment, for every store in this package.
    public static var defaultDirectory: URL {
        EnsembleDirectories.applicationSupport
            .appendingPathComponent("EnsembleCloud", isDirectory: true)
            .appendingPathComponent(CloudEnvironment.current.rawValue, isDirectory: true)
    }

    /// Called with the names whose local value changed from a fetch or a merge.
    public func setChangeHandler(_ handler: @escaping @Sendable (Set<String>) async -> Void) {
        changeHandler = handler
    }

    public func setSyncFilter(_ filter: @escaping @Sendable (String) async -> Bool) {
        syncFilter = filter
    }

    public func setPlaylistAccount(_ account: @escaping @Sendable () -> String?) {
        playlistAccount = account
    }

    public var isAccountConfirmed: Bool { confirmedOwner != nil }

    private func isPersonalAccount(_ account: String?) -> Bool {
        guard let account, account == confirmedOwner else { return false }
        return account == playlistAccount?()
    }

    // MARK: - Reads

    public func value(for name: String) -> SettingsCloudValue? {
        state.value(for: name)
    }

    /// The `SyncedSetting` payload, or nil when the zone has no such record yet.
    public func settingPayload(for name: String) -> String? {
        guard case let .setting(payload, _) = state.value(for: name) else { return nil }
        return payload
    }

    /// False means "not migrated yet": seed it. True when the server has it or this device queued it.
    public func hasRecord(_ name: String) -> Bool {
        state.hasRecord(name)
    }

    /// True only when the server has confirmed the record; a queued edit does not count.
    public func hasServerRecord(_ name: String) -> Bool {
        state.entries[name]?.systemFields != nil || state.entries[name]?.isNewerSchema == true
            || state.entries[name]?.isServerUnreadable == true
    }

    public func profileImageData() -> Data? {
        try? Data(contentsOf: profileImageURL)
    }

    // MARK: - Writes

    /// Library flags merge per entry with the zone's value, so a device that knows
    /// only some libraries never drops another device's entries.
    public func saveSetting(_ payload: String, for name: String) {
        var value = SettingsCloudValue.setting(payload: payload, modifiedAt: Date())
        if let current = state.value(for: name), state.hasRecord(name) {
            if case let .setting(currentPayload, _) = current, currentPayload == payload { return }
            if name == EnsembleKVSKey.libraryFlags || name == EnsembleSourceInventory.recordName {
                value = SettingsCloudMerge.resolve(name: name, local: value, server: current)
                if value == current { return }
            }
        }
        save(value, for: name)
    }

    public func queueSourceInventoryEdit(_ edit: EnsembleSourceInventory.Account) {
        guard isEnabled else { return }
        state.queueSourceInventoryEdit(edit)
        persist()
        if confirmedOwner == nil {
            Task { await verifyAccount() }
        } else {
            resendPending()
        }
    }

    public func observeSourceInventory(
        _ accounts: [EnsembleSourceInventory.Account],
        previouslyObserved: [EnsembleSourceInventory.Account]
    ) async {
        let name = EnsembleSourceInventory.recordName
        let epoch = accountEpoch
        guard isEnabled, await syncFilter?(name) == true, accountEpoch == epoch else { return }
        if state.personalOwner == nil { await verifyAccount() }
        guard let confirmedOwner, state.sourceInventoryOwner == confirmedOwner, accountEpoch == epoch else { return }
        let current = settingPayload(for: name).flatMap(EnsembleSourceInventory.decoded) ?? EnsembleSourceInventory()
        let updated = current.observing(accounts, previous: previouslyObserved, at: Date().timeIntervalSince1970)
        if (updated != current || !state.hasRecord(name)), !updated.accounts.isEmpty, let payload = updated.payload() {
            saveSetting(payload, for: name)
        } else {
            resendPending()
        }
    }

    /// Saves a seed copied from elsewhere unless the zone already has the record,
    /// and returns the value the zone now holds, which is what the caller applies.
    public func seed(_ value: SettingsCloudValue, for name: String) -> SettingsCloudValue? {
        if !state.hasRecord(name) {
            save(value, for: name)
        }
        return state.value(for: name)
    }

    /// - Parameter imageData: a new image, or nil to keep or clear the current one.
    @discardableResult
    public func saveProfile(displayName: String?, lastModified: Date, imageData: Data?, clearsImage: Bool) -> Bool {
        do {
            if let imageData {
                try imageData.write(to: profileImageURL, options: .atomic)
            } else if clearsImage {
                do {
                    try FileManager.default.removeItem(at: profileImageURL)
                } catch let error as NSError
                    where error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileNoSuchFile.rawValue
                {
                }
            }
        } catch {
            EnsembleCloudLogger.error(
                "Settings cloud: could not stage profile image (\(CloudKitSupport.describe(error)))")
            return false
        }
        let hasImage = FileManager.default.fileExists(atPath: profileImageURL.path)
        guard clearsImage || hasImage else {
            EnsembleCloudLogger.error("Settings cloud: could not retain a missing profile image")
            return false
        }
        save(
            .profile(displayName: displayName, lastModified: lastModified, hasImage: hasImage),
            for: SettingsCloudRecord.profileName
        )
        return true
    }

    public func saveHiddenMedia(_ mutations: [HiddenMediaMutation]) {
        save(.hiddenMedia(mutations), for: SettingsCloudRecord.hiddenMediaName)
    }

    public func sharedPlaylistPersonal(for account: String) -> [String: SharedPlaylistPersonalEntry]? {
        guard isPersonalAccount(account) else { return nil }
        switch state.value(for: SettingsCloudRecord.sharedPlaylistPersonalName) {
        case nil: return [:]
        case let .setting(payload, _)?: return SharedPlaylistPersonalEntry.decoded(from: payload)
        default: return nil
        }
    }

    public func mergeSharedPlaylistPersonal(
        _ entries: [String: SharedPlaylistPersonalEntry], for account: String
    ) -> Bool {
        guard isPersonalAccount(account) else {
            EnsembleCloudLogger.info(
                "Settings cloud: dropped a Shared Playlist personal change for an unconfirmed account")
            return false
        }
        guard let current = sharedPlaylistPersonal(for: account) else {
            EnsembleCloudLogger.error("Settings cloud: kept the unreadable Shared Playlist personal record unchanged")
            return false
        }
        let merged = SharedPlaylistPersonalEntry.merged(current, entries)
        guard merged != current else { return true }
        guard let payload = SharedPlaylistPersonalEntry.payload(merged) else { return false }
        return save(.setting(payload: payload, modifiedAt: Date()), for: SettingsCloudRecord.sharedPlaylistPersonalName)
    }

    @discardableResult
    private func save(_ value: SettingsCloudValue, for name: String) -> Bool {
        guard state.saveLocal(value, for: name) else {
            EnsembleCloudLogger.error("Settings cloud: kept \(name) unchanged because iCloud holds a newer schema")
            return false
        }
        persist()
        guard let engine else { return true }
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(Self.recordID(name))])
        Task { [engine] in
            // A partial failure also arrives as `sentRecordZoneChanges`; it is handled there.
            // Only this zone: settings never wait for another zone's payloads.
            do { try await engine.sendChanges(CKSyncEngine.SendChangesOptions(scope: .zoneIDs([Self.zoneID]))) } catch {
                EnsembleCloudLogger.debug("Settings cloud: sendChanges returned \(CloudKitSupport.describe(error))")
            }
        }
        return true
    }

    // MARK: - Engine

    /// Hosts another zone on this engine. Register before `start()` so no fetched record of that
    /// zone is missed; a handler registered later is told the engine already exists.
    func register(_ handler: any CloudZoneHandler) async {
        zoneHandlers[handler.zoneID] = handler
        if let engine {
            await handler.engineStarted(engine)
            dropForeignDatabaseChanges(on: engine)
        }
    }

    /// The zones this engine owns: settings and every registered handler's.
    private var hostedZoneIDs: [CKRecordZone.ID] { [Self.zoneID] + zoneHandlers.keys }

    /// A zone this engine does not own is never fetched, and no queued save or delete of one is
    /// sent: the engine is shared with code that reads other zones with its own tokens.
    private func dropForeignDatabaseChanges(on engine: CKSyncEngine) {
        let hosted = Set(hostedZoneIDs)
        let foreign = engine.state.pendingDatabaseChanges.filter {
            switch $0 {
            case .saveZone(let zone): return !hosted.contains(zone.zoneID)
            case .deleteZone(let id): return !hosted.contains(id)
            @unknown default: return false
            }
        }
        if !foreign.isEmpty {
            engine.state.remove(pendingDatabaseChanges: foreign)
            EnsembleCloudLogger.info("Settings cloud: dropped \(foreign.count) queued changes for zones it does not own")
        }
    }

    public func nextFetchChangesOptions(
        _ context: CKSyncEngine.FetchChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.FetchChangesOptions {
        var options = context.options
        let hosted = hostedZoneIDs
        switch options.scope {
        case .zoneIDs(let requested): options.scope = .zoneIDs(requested.filter(hosted.contains))
        case .all, .allExcluding: options.scope = .zoneIDs(hosted)
        @unknown default: options.scope = .zoneIDs(hosted)
        }
        return options
    }

    /// Creates the engine on first use. Safe to call repeatedly.
    public func start() async {
        guard engine == nil, let container else { return }
        let serialization = state.engineState.flatMap {
            try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
        }
        let configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: serialization,
            delegate: self
        )
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) {
            [weak self] _ in Task { await self?.accountMayHaveChanged() }
        }
        Task { await verifyAccount() }
        if serialization == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
        requeuePending(on: engine)
        for handler in zoneHandlers.values { await handler.engineStarted(engine) }
        dropForeignDatabaseChanges(on: engine)
        EnsembleCloudLogger.info(
            "Settings cloud: engine started savedState=\(serialization != nil) records=\(state.entries.count) pending=\(state.pending.count)"
        )
    }

    /// Fetches zone changes. Throws when the result is unknown; callers must not
    /// treat a throw as "no records".
    ///
    /// A manual `CKSyncEngine` fetch only reaches the server when the engine already
    /// knows of unfetched changes (from a push it received), so a missed push would
    /// leave this device stale. The zone holds a fixed set of records, so read them
    /// by ID as well; a record that is absent is never treated as a deletion.
    public func fetchChanges() async throws {
        await start()
        guard let engine, let container else { throw CKError(.notAuthenticated) }
        if confirmedOwner == nil { await verifyAccount() }
        let epoch = accountEpoch
        // Only this zone, and a failure of the engine's fetch never skips the by-ID read below: the
        // read decides whether the settings are known. Another zone's fetch cannot hold this up.
        do {
            try await engine.fetchChanges(CKSyncEngine.FetchChangesOptions(scope: .zoneIDs([Self.zoneID])))
        } catch {
            EnsembleCloudLogger.debug("Settings cloud: engine fetch returned \(CloudKitSupport.describe(error))")
        }
        let names = SettingsCloudRecord.settingNames.union([
            SettingsCloudRecord.profileName, SettingsCloudRecord.hiddenMediaName,
            SettingsCloudRecord.sharedPlaylistPersonalName,
        ])
        let ids = names.map(Self.recordID)
        let results: [CKRecord.ID: Result<CKRecord, any Error>]
        do {
            results = try await container.privateCloudDatabase.records(for: ids)
        } catch  where CloudKitSupport.code(for: error) == .zoneNotFound {
            return
        }
        let allowedAccountSettings = await allowedAccountSettings()
        guard epoch == accountEpoch else {
            EnsembleCloudLogger.info("Settings cloud: discarded a zone read that finished after an account change")
            return
        }
        var changed = Set<String>()
        var readError: (any Error)?
        for id in ids {
            switch results[id] {
            case .success(let record):
                if receive(record, allowedAccountSettings: allowedAccountSettings) { changed.insert(id.recordName) }
            case .failure(let error) where [.unknownItem, .zoneNotFound].contains(CloudKitSupport.code(for: error)):
                break
            case .failure(let error):
                readError = readError ?? error
            case nil:
                readError = readError ?? CKError(.partialFailure)
            }
        }
        persist()
        if !changed.isEmpty {
            EnsembleCloudLogger.info("Settings cloud: read the zone directly, applied \(changed.sorted())")
        }
        notify(changed)
        if let readError { throw readError }
    }

    public func accountStatus() async -> CKAccountStatus {
        guard let container else { return .couldNotDetermine }
        return (try? await container.accountStatus()) ?? .couldNotDetermine
    }

    /// Reads a record from the private database's default zone, where builds
    /// before the zone kept `UserProfile` and `HiddenMediaState`. Nil when it
    /// does not exist; throws when the answer is unknown or unreadable.
    public func legacyDefaultZoneValue(for name: String) async throws -> SettingsCloudValue? {
        guard let container else { throw CKError(.notAuthenticated) }
        do {
            let record = try await container.privateCloudDatabase.record(for: CKRecord.ID(recordName: name))
            // An unreadable record is unknown, not empty.
            guard let value = decode(record).value else { throw CocoaError(.coderReadCorrupt) }
            return value
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    /// Copies the default-zone profile of earlier builds into the zone, unless the
    /// zone gained a profile meanwhile. Returns the zone's profile afterwards, or
    /// nil when neither exists; throws when the record or its image is unreadable.
    public func seedProfileFromDefaultZone() async throws -> SettingsCloudValue? {
        guard let container else { throw CKError(.notAuthenticated) }
        let name = SettingsCloudRecord.profileName
        let record: CKRecord
        do {
            record = try await container.privateCloudDatabase.record(for: CKRecord.ID(recordName: name))
        } catch let error as CKError where error.code == .unknownItem {
            return state.value(for: name)
        }
        guard case let .profile(displayName, lastModified, hasImage)? = decode(record).value
        else { throw CocoaError(.coderReadCorrupt) }
        var imageData: Data?
        if hasImage {
            guard let url = (record[ProfileField.image] as? CKAsset)?.fileURL,
                  let data = try? Data(contentsOf: url) else { throw CocoaError(.fileReadUnknown) }
            imageData = data
        }
        guard !state.hasRecord(name) else { return state.value(for: name) }
        guard
            saveProfile(
                displayName: displayName, lastModified: lastModified, imageData: imageData, clearsImage: !hasImage)
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        EnsembleCloudLogger.info("Settings cloud: copied the default-zone profile into the zone")
        return state.value(for: name)
    }

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            state.engineState = try? JSONEncoder().encode(update.stateSerialization)
            persist()
        case .accountChange(let change):
            accountEpoch += 1
            switch change.changeType {
            case .signIn(let currentUser):
                // The engine resets its queue on account changes; resend what is still unsent.
                EnsembleCloudLogger.info("Settings cloud: iCloud account signed in")
                adoptAccount(currentUser.recordName)
            case .signOut:
                forgetPreviousAccount()
                adoptAccount(nil)
            case .switchAccounts(_, let currentUser):
                forgetPreviousAccount()
                adoptAccount(currentUser.recordName)
            @unknown default:
                break
            }
            for handler in zoneHandlers.values { await handler.accountChanged(change.changeType, engine: syncEngine) }
        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == Self.zoneID }) {
                EnsembleCloudLogger.info("Settings cloud: zone deleted on the server; keeping local values")
                state.forgetServerState(dropPending: false)
                persist()
            }
            for deletion in changes.deletions {
                await zoneHandlers[deletion.zoneID]?.zoneDeleted(engine: syncEngine)
            }
        case .fetchedRecordZoneChanges(let changes):
            await receiveFetched(
                modifications: changes.modifications.map(\.record), deletions: changes.deletions.map(\.recordID))
        case .sentRecordZoneChanges(let sent):
            let epoch = accountEpoch
            var changed = Set<String>()
            for (zoneID, handler) in zoneHandlers {
                await handler.sent(
                    saved: sent.savedRecords.filter { $0.recordID.zoneID == zoneID },
                    deleted: sent.deletedRecordIDs.filter { $0.zoneID == zoneID },
                    failedSaves: sent.failedRecordSaves.filter { $0.record.recordID.zoneID == zoneID },
                    failedDeletes: sent.failedRecordDeletes.filter { $0.key.zoneID == zoneID },
                    engine: syncEngine
                )
            }
            let allowedAccountSettings = await allowedAccountSettings()
            guard epoch == accountEpoch else { return discardDelivery("a send result") }
            for record in sent.savedRecords where record.recordID.zoneID == Self.zoneID {
                let name = record.recordID.recordName
                if name == EnsembleSourceInventory.recordName {
                    guard let flight = sourceInventoryInFlight, flight.epoch == epoch else { continue }
                    if receive(record, allowedAccountSettings: allowedAccountSettings) {
                        changed.insert(name)
                    }
                    state.confirmSourceInventoryEdits(flight.edits)
                    sourceInventoryInFlight = nil
                    continue
                }
                state.confirmSaved(decode(record).value, systemFields: CloudKitSupport.systemFields(of: record), for: name)
            }
            for failure in sent.failedRecordSaves where failure.record.recordID.zoneID == Self.zoneID {
                if failure.record.recordID.recordName == EnsembleSourceInventory.recordName {
                    guard sourceInventoryInFlight?.epoch == epoch else { continue }
                    sourceInventoryInFlight = nil
                }
                if handleFailedSave(
                    failure.record, error: failure.error, allowedAccountSettings: allowedAccountSettings,
                    engine: syncEngine)
                {
                    changed.insert(failure.record.recordID.recordName)
                }
            }
            // An edit made while an older save was in flight is still unsent.
            requeuePending(on: syncEngine)
            persist()
            EnsembleCloudLogger.info(
                "Settings cloud: sent \(sent.savedRecords.map(\.recordID.recordName).sorted()), \(sent.failedRecordSaves.count) failed"
            )
            notify(changed)
        case .sentDatabaseChanges(let sent):
            for failure in sent.failedZoneSaves {
                EnsembleCloudLogger.error("Settings cloud: zone save failed: \(CloudKitSupport.describe(failure.error))")
            }
            for zone in sent.savedZones {
                await zoneHandlers[zone.zoneID]?.zoneSaved()
            }
        case .didFetchRecordZoneChanges(let fetch):
            if let error = fetch.error {
                EnsembleCloudLogger.error("Settings cloud: zone fetch failed: \(CloudKitSupport.describe(error))")
            }
        case .willFetchChanges, .didFetchChanges, .willFetchRecordZoneChanges, .willSendChanges, .didSendChanges:
            break
        @unknown default:
            break
        }
    }

    func receiveFetched(modifications: [CKRecord], deletions: [CKRecord.ID]) async {
        let epoch = accountEpoch
        for (zoneID, handler) in zoneHandlers {
            await handler.fetched(
                modifications: modifications.filter { $0.recordID.zoneID == zoneID },
                deletions: deletions.filter { $0.zoneID == zoneID }
            )
        }
        let allowedAccountSettings = await allowedAccountSettings()
        guard epoch == accountEpoch else { return discardDelivery("fetched changes") }
        var changed = Set<String>()
        for record in modifications where record.recordID.zoneID == Self.zoneID {
            if receive(record, allowedAccountSettings: allowedAccountSettings) {
                changed.insert(record.recordID.recordName)
            }
        }
        for deletion in deletions where deletion.zoneID == Self.zoneID {
            // Never clear local data from a remote deletion.
            state.forgetServerRecord(deletion.recordName)
        }
        persist()
        EnsembleCloudLogger.info(
            "Settings cloud: fetched \(modifications.count) changes, \(deletions.count) deletions, applied \(changed.sorted())"
        )
        notify(changed)
    }

    private func discardDelivery(_ kind: String) {
        EnsembleCloudLogger.info(
            "Settings cloud: discarded \(kind) that finished after an account change; reading again")
        Task {
            do { try await fetchChanges() } catch {
                EnsembleCloudLogger.debug("Settings cloud: reread returned \(CloudKitSupport.describe(error))")
            }
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let epoch = accountEpoch
        let scoped = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        // Changes in a zone nobody hosts are left alone.
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        var records: [CKRecord.ID: CKRecord] = [:]
        var inventoryEdits: [String: EnsembleSourceInventory.Account]?
        for change in scoped where change.recordID.zoneID == Self.zoneID {
            guard case .saveRecord(let id) = change else {
                changes.append(change)
                continue
            }
            let name = id.recordName
            let allowed = await syncFilter?(name)
            guard epoch == accountEpoch else { return nil }
            if name == EnsembleSourceInventory.recordName {
                guard allowed == true, let confirmedOwner, state.sourceInventoryOwner == confirmedOwner else {
                    syncEngine.state.remove(pendingRecordZoneChanges: [change])
                    continue
                }
            } else if allowed == false {
                EnsembleCloudLogger.info("Settings cloud: dropped the unsent \(name) edit because its sync switch is off")
                state.pending.remove(name)
                persist()
            }
            // Only a current app-side edit goes out, never one a newer schema or a merge replaced.
            if let record = makeRecord(name) {
                if name == EnsembleSourceInventory.recordName { inventoryEdits = state.sourceInventoryEdits ?? [:] }
                records[id] = record
                changes.append(change)
            } else {
                syncEngine.state.remove(pendingRecordZoneChanges: [change])
            }
        }
        // Settings go out first and alone: another zone's payloads are built in a later batch, so
        // they never delay a settings send. When nothing of settings' is left to send (all pruned),
        // the other zones take this pass.
        if changes.isEmpty {
            for (zoneID, handler) in zoneHandlers {
                let part = await handler.nextBatch(pending: scoped.filter { $0.recordID.zoneID == zoneID }, engine: syncEngine)
                guard epoch == accountEpoch else { return nil }
                changes += part.changes
                records.merge(part.records) { current, _ in current }
            }
        }
        let built = records
        guard !changes.isEmpty else { return nil }
        let batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { built[$0] }
        guard epoch == accountEpoch else { return nil }
        if let inventoryEdits { sourceInventoryInFlight = (epoch, inventoryEdits) }
        return batch
    }

    // MARK: - Records

    private enum Field {
        static let payload = "payload"
        static let schemaVersion = "schemaVersion"
        static let modifiedAt = "modifiedAt"
        static let mutations = "mutations"
    }

    private enum ProfileField {
        static let displayName = "displayName"
        static let image = "profileImage"
        static let lastModified = "lastModified"
    }

    private static func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    private func allowedAccountSettings() async -> Set<String> {
        guard confirmedOwner != nil else { return [] }
        var allowed: Set<String> = []
        for name in SettingsCloudRecord.accountSettingNames {
            if await syncFilter?(name) ?? (name != EnsembleSourceInventory.recordName) { allowed.insert(name) }
        }
        return allowed
    }

    private func receive(_ record: CKRecord, allowedAccountSettings: Set<String>) -> Bool {
        let name = record.recordID.recordName
        guard !SettingsCloudRecord.accountSettingNames.contains(name) || allowedAccountSettings.contains(name) else {
            return false
        }
        let decoded = decode(record)
        let wasUnreadable = state.entries[name]?.isServerUnreadable == true
        let changed = state.receive(
            decoded.value,
            isNewerSchema: decoded.isNewerSchema,
            systemFields: CloudKitSupport.systemFields(of: record),
            for: name
        )
        if wasUnreadable, state.valueToSend(name) != nil || name == EnsembleSourceInventory.recordName {
            resendPending()
        }
        if name == SettingsCloudRecord.profileName, let server = decoded.value, state.value(for: name) == server {
            adoptProfileImage(from: record)
        }
        return changed
    }

    private func decode(_ record: CKRecord) -> (value: SettingsCloudValue?, isNewerSchema: Bool) {
        switch record.recordType {
        case SettingsCloudRecord.settingRecordType:
            let version = record[Field.schemaVersion] as? Int64 ?? SettingsCloudRecord.schemaVersion
            guard version <= SettingsCloudRecord.schemaVersion else { return (nil, true) }
            guard let payload = record[Field.payload] as? String else { return (nil, false) }
            let modifiedAt = record[Field.modifiedAt] as? Date ?? record.modificationDate ?? .distantPast
            return (.setting(payload: payload, modifiedAt: modifiedAt), false)
        case SettingsCloudRecord.profileRecordType:
            let lastModified = record[ProfileField.lastModified] as? Date ?? record.modificationDate ?? .distantPast
            return (.profile(
                displayName: record[ProfileField.displayName] as? String,
                lastModified: lastModified,
                hasImage: record[ProfileField.image] is CKAsset
            ), false)
        case SettingsCloudRecord.hiddenMediaRecordType:
            // A record without its field is unreadable, not empty.
            guard let data = record[Field.mutations] as? Data else { return (nil, false) }
            guard let mutations = try? JSONDecoder().decode([HiddenMediaMutation].self, from: data) else {
                return (nil, false)
            }
            return (.hiddenMedia(mutations), false)
        default:
            return (nil, false)
        }
    }

    private func adoptProfileImage(from record: CKRecord) {
        if let url = (record[ProfileField.image] as? CKAsset)?.fileURL, let data = try? Data(contentsOf: url) {
            try? data.write(to: profileImageURL, options: .atomic)
        } else if record[ProfileField.image] == nil {
            try? FileManager.default.removeItem(at: profileImageURL)
        }
    }

    private func makeRecord(_ name: String) -> CKRecord? {
        let value = name == EnsembleSourceInventory.recordName ? state.sourceInventoryToSend() : state.valueToSend(name)
        guard name != SettingsCloudRecord.sharedPlaylistPersonalName || isPersonalAccount(state.personalOwner),
            let value,
              let recordType = SettingsCloudRecord.recordType(for: name) else { return nil }
        let record =
            state.entries[name]?.systemFields.flatMap(CloudKitSupport.record(fromSystemFields:))
            ?? CKRecord(recordType: recordType, recordID: Self.recordID(name))
        switch value {
        case let .setting(payload, modifiedAt):
            record[Field.payload] = payload
            record[Field.schemaVersion] = SettingsCloudRecord.schemaVersion
            record[Field.modifiedAt] = modifiedAt
        case let .profile(displayName, lastModified, hasImage):
            record[ProfileField.displayName] = displayName
            record[ProfileField.lastModified] = lastModified
            if hasImage {
                guard FileManager.default.isReadableFile(atPath: profileImageURL.path) else { return nil }
                record[ProfileField.image] = CKAsset(fileURL: profileImageURL)
            } else {
                record[ProfileField.image] = nil
            }
        case let .hiddenMedia(mutations):
            guard let data = try? JSONEncoder().encode(mutations) else { return nil }
            record[Field.mutations] = data
        }
        return record
    }

    /// Returns true when a conflict merge changed the local value.
    private func handleFailedSave(
        _ record: CKRecord, error: CKError, allowedAccountSettings: Set<String>, engine: CKSyncEngine
    ) -> Bool {
        let name = record.recordID.recordName
        switch error.code {
        case .serverRecordChanged:
            guard let serverRecord = error.serverRecord else { return false }
            let changed = receive(serverRecord, allowedAccountSettings: allowedAccountSettings)
            EnsembleCloudLogger.info("Settings cloud: merged conflict on \(name), resend=\(state.pending.contains(name))")
            requeuePending(on: engine)
            return changed
        case .zoneNotFound:
            EnsembleCloudLogger.info("Settings cloud: zone missing; recreating it before resending \(name)")
            state.forgetServerState(dropPending: false)
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            requeuePending(on: engine)
        case .unknownItem:
            state.forgetServerRecord(name)
            requeuePending(on: engine)
        case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited,
             .zoneBusy, .notAuthenticated, .accountTemporarilyUnavailable, .operationCancelled:
            // The engine retries these itself; the edit stays in `pending`.
            EnsembleCloudLogger.info("Settings cloud: will retry \(name) after \(CloudKitSupport.describe(error))")
        default:
            EnsembleCloudLogger.error("Settings cloud: could not save \(name): \(CloudKitSupport.describe(error))")
        }
        return false
    }

    func accountMayHaveChanged() async {
        accountEpoch += 1
        confirmedOwner = nil
        await verifyAccount()
    }

    private func verifyAccount() async {
        guard let container else { return }
        let epoch = accountEpoch
        guard let user = try? await container.userRecordID().recordName, epoch == accountEpoch else { return }
        adoptAccount(user)
    }

    private func forgetPreviousAccount() {
        // Unsent edits belonged to the previous account. Local values stay.
        EnsembleCloudLogger.info("Settings cloud: iCloud account signed out or switched; keeping local settings")
        state.forgetServerState(dropPending: true)
        _ = state.forgetAccountValues()
    }

    func adoptAccount(_ user: String?) {
        if state.personalOwner != user {
            accountEpoch += 1
            sourceInventoryInFlight = nil
        }
        if state.adoptPersonalOwner(user) {
            EnsembleCloudLogger.info("Settings cloud: forgot account-scoped settings for the previous owner")
        }
        confirmedOwner = user
        persist()
        resendPending()
        notify([SettingsCloudRecord.sharedPlaylistPersonalName])
    }

    public func resendPending() {
        if let engine { requeuePending(on: engine) }
    }

    private func requeuePending(on engine: CKSyncEngine) {
        let queued = Set(engine.state.pendingRecordZoneChanges)
        var pending = state.pending
        if let confirmedOwner, confirmedOwner == state.sourceInventoryOwner,
            state.sourceInventoryEdits?.isEmpty == false
        {
            pending.insert(EnsembleSourceInventory.recordName)
        }
        let missing =
            pending
            .map { CKSyncEngine.PendingRecordZoneChange.saveRecord(Self.recordID($0)) }
            .filter { !queued.contains($0) }
        if !missing.isEmpty {
            engine.state.add(pendingRecordZoneChanges: missing)
        }
    }

    private func notify(_ names: Set<String>) {
        guard !names.isEmpty, let changeHandler else { return }
        Task { await changeHandler(names) }
    }

    private func persist() {
        do {
            try JSONEncoder().encode(state).write(to: snapshotURL, options: .atomic)
        } catch {
            EnsembleCloudLogger.error("Settings cloud: could not save the local snapshot: \(error.localizedDescription)")
        }
    }
}
