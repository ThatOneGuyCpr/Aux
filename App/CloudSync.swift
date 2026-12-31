import CloudKit
import Observation
import SwiftData
import SwiftUI
import UIKit

/// This phone, iPad or whatever it is.
enum SyncDevice {
    static let id: String = {
        let key = "auxSyncDeviceID"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: key)
        return new
    }()

    struct State: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var kind: String
        var lastSeen: Date
        var icon: String { kind.contains("iPad") ? "ipad" : kind.contains("Watch") ? "applewatch" : "iphone" }
    }
}

/// Moves items between the library and the person's private iCloud database. Everything sent is encrypted fields in their
/// own account; Aux has no server. Off until it's switched on.
@MainActor
@Observable
final class CloudSync: NSObject {
    static let shared = CloudSync()

    static let onKey = "auxSyncOn"
    nonisolated static let containerID = "iCloud.com.auxpod.app"
    nonisolated static let zone = CKRecordZone.ID(zoneName: "Library")

    enum Status: Equatable {
        case off, working, idle(Date?), problem(String)
    }

    private(set) var status = Status.off
    private(set) var devices: [SyncDevice.State] = []
    var isOn: Bool { UserDefaults.standard.bool(forKey: Self.onKey) }

    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private var saved = Saved()
    @ObservationIgnored private var items: [String: SyncItem] = [:]
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var applying = false

    /// Kept on disk between launches.
    private struct Saved: Codable {
        var engine: CKSyncEngine.State.Serialization?
        var ledger = SyncLedger()
        /// CloudKit's own bookkeeping for each record, so updates don't look like conflicts.
        var fields: [String: Data] = [:]
        var devices: [String: SyncDevice.State] = [:]
    }

    nonisolated private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("sync.json")
    }

    // MARK: On and off

    func startIfOn() {
        guard isOn, engine == nil else { return }
        if let data = try? Data(contentsOf: Self.file), let read = try? JSONDecoder().decode(Saved.self, from: data) { saved = read }
        devices = saved.devices.values.sorted { $0.lastSeen > $1.lastSeen }
        let database = CKContainer(identifier: Self.containerID).privateCloudDatabase
        engine = CKSyncEngine(CKSyncEngine.Configuration(database: database, stateSerialization: saved.engine, delegate: self))
        status = .working
        if saved.engine == nil { engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zone))]) }
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CloudSync.shared.changed() }
        }
        Task {
            // Hear what the others did first, so this device's older copy doesn't go over it.
            await syncNow()
        }
    }

    func turnOn() async {
        do {
            switch try await CKContainer(identifier: Self.containerID).accountStatus() {
            case .available: break
            case .noAccount: return status = .problem("Sign in to iCloud in the Settings app first.")
            case .restricted: return status = .problem("iCloud is restricted on this device.")
            default: return status = .problem("iCloud isn't available right now. Try again in a bit.")
            }
        } catch {
            return status = .problem(error.localizedDescription)
        }
        UserDefaults.standard.set(true, forKey: Self.onKey)
        startIfOn()
    }

    /// Stops syncing here. What's in iCloud and on other devices stays.
    func turnOff() {
        UserDefaults.standard.set(false, forKey: Self.onKey)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        pending?.cancel()
        engine = nil
        saved = Saved()
        devices = []
        try? FileManager.default.removeItem(at: Self.file)
        status = .off
    }

    func syncNow() async {
        guard let engine else { return }
        status = .working
        do {
            try await engine.fetchChanges()
            await collect()
            try await engine.sendChanges()
            status = .idle(.now)
        } catch {
            status = .problem(Self.explain(error))
            AuxLog.warning("iCloud sync: \(error.localizedDescription)")
        }
    }

    // MARK: Out

    /// Something was saved. Wait for things to settle, then see what's different.
    func changed(soon: Bool = false) {
        guard engine != nil, !applying else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(soon ? 1 : 8))
            guard !Task.isCancelled else { return }
            await self?.collect()
        }
    }

    private func collect() async {
        guard let engine, !applying else { return }
        let current = await read()
        // The place in what's playing changes constantly. Pausing or moving on sends it.
        var holding: Set<String> = []
        if let player = AuxCore.engine, player.isPlaying, let playing = player.current { holding.insert(SyncItem.id(.episode, playing.key)) }
        // Today's stats too, for the same reason.
        if AuxCore.engine?.isPlaying == true { holding.insert(SyncItem.id(.stats, SyncDevice.id)) }
        let changes = saved.ledger.update(with: current, groups: .current, holding: holding)
        items = current
        noteDevice()
        guard !changes.isEmpty else { return persist() }
        engine.state.add(pendingRecordZoneChanges: changes.save.map { .saveRecord(CKRecord.ID(recordName: $0, zoneID: Self.zone)) }
            + changes.delete.map { .deleteRecord(CKRecord.ID(recordName: $0, zoneID: Self.zone)) })
        persist()
    }

    private func read() async -> [String: SyncItem] {
        let container = AuxCore.container!, known = Set(saved.ledger.entries.keys), device = SyncDevice.id
        let stats = ListeningStats.shared.data, settings = SettingsBackup.exportStable()
        return await Task.detached(priority: .utility) {
            await SyncReader(modelContainer: container).read(known: known, device: device, stats: stats, settings: settings)
        }.value
    }

    private func noteDevice() {
        let me = SyncDevice.State(id: SyncDevice.id, name: UIDevice.current.name, kind: UIDevice.current.model, lastSeen: .now)
        // Once a day is enough to know a device is still around.
        if let old = saved.devices[me.id], old.name == me.name, me.lastSeen.timeIntervalSince(old.lastSeen) < 86_400 { return }
        saved.devices[me.id] = me
        devices = saved.devices.values.sorted { $0.lastSeen > $1.lastSeen }
        engine?.state.add(pendingRecordZoneChanges: [.saveRecord(CKRecord.ID(recordName: SyncItem.id(.device, me.id), zoneID: Self.zone))])
    }

    private func record(_ id: CKRecord.ID) -> CKRecord? {
        let name = id.recordName
        let record = saved.fields[name].flatMap(Self.unpack) ?? CKRecord(recordType: "Item", recordID: id)
        if name == SyncItem.id(.device, SyncDevice.id), let me = saved.devices[SyncDevice.id], let payload = try? JSONEncoder().encode(me) {
            record["kind"] = SyncItem.Kind.device.rawValue
            record.encryptedValues["payload"] = payload
            record["modified"] = me.lastSeen
            return record
        }
        guard let item = items[name] else { return nil }
        record["kind"] = item.kind.rawValue
        record.encryptedValues["payload"] = item.payload
        record["modified"] = saved.ledger.entries[name]?.modified ?? item.modified
        if let file = item.file { record["file"] = CKAsset(fileURL: ArtworkFiles.directory.appendingPathComponent(file)) }
        return record
    }

    // MARK: In

    private func take(_ records: [CKRecord], deleted: [String]) async {
        var incoming: [SyncItem] = []
        for record in records {
            let name = record.recordID.recordName
            saved.fields[name] = Self.pack(record)
            guard let kind = (record["kind"] as? String).flatMap(SyncItem.Kind.init), let payload = record.encryptedValues["payload"] as? Data else { continue }
            let modified = record["modified"] as? Date ?? record.modificationDate ?? .distantPast
            if kind == .device {
                if let device = try? JSONDecoder().decode(SyncDevice.State.self, from: payload) { saved.devices[device.id] = device }
                continue
            }
            // Changed here since, and not sent yet: the newer one wins.
            let mineIsWaiting = engine?.state.pendingRecordZoneChanges.contains(.saveRecord(record.recordID)) == true
            if mineIsWaiting, let mine = saved.ledger.entries[name], mine.modified > modified { continue }
            var item = SyncItem(id: name, kind: kind, payload: payload, modified: modified)
            if let asset = record["file"] as? CKAsset, let url = asset.fileURL, let data = try? Data(contentsOf: url) { item.file = BackupPicture.save(data) }
            incoming.append(item)
        }
        for name in deleted {
            saved.fields[name] = nil
            saved.ledger.entries[name] = nil
        }
        devices = saved.devices.values.sorted { $0.lastSeen > $1.lastSeen }
        guard !incoming.isEmpty || !deleted.isEmpty else { return persist() }

        applying = true
        let unread = SyncApplier.apply(incoming, deleted: deleted, context: AuxCore.context, engine: AuxCore.engine, groups: .current)
        // What's here now, for just those items, is what both sides agree on.
        let current = await read()
        for item in incoming {
            if let here = current[item.id] { saved.ledger.entries[item.id] = .init(fingerprint: here.fingerprint, modified: item.modified) }
        }
        applying = false
        persist()
        if !unread.isEmpty { _ = await FeedService.importFeeds(unread, subscribe: false, context: AuxCore.context) { _, _ in } }
        // Anything that changed here while that was going on.
        changed()
    }

    // MARK: Bookkeeping

    private func persist() {
        let copy = saved
        Task.detached(priority: .utility) { try? JSONEncoder().encode(copy).write(to: Self.file, options: .atomic) }
    }

    nonisolated private static func pack(_ record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        return coder.encodedData
    }

    nonisolated private static func unpack(_ data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        return CKRecord(coder: coder)
    }

    nonisolated static func explain(_ error: Error) -> String {
        guard let code = (error as? CKError)?.code else { return error.localizedDescription }
        switch code {
        case .networkUnavailable, .networkFailure: return "No connection. Aux will catch up when there is one."
        case .notAuthenticated: return "Sign in to iCloud in the Settings app."
        case .quotaExceeded: return "Your iCloud storage is full."
        case .requestRateLimited, .serviceUnavailable, .zoneBusy: return "iCloud is busy. Aux will try again shortly."
        default: return error.localizedDescription
        }
    }
}

extension CloudSync: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async { await handle(event) }

    private func handle(_ event: CKSyncEngine.Event) async {
        switch event {
        case .stateUpdate(let update):
            saved.engine = update.stateSerialization
            persist()
        case .accountChange(let change):
            switch change.changeType {
            case .signIn: changed(soon: true)
            // Someone else's iCloud: never mix two libraries.
            case .signOut, .switchAccounts: turnOff()
            @unknown default: break
            }
        case .fetchedRecordZoneChanges(let changes):
            await take(changes.modifications.map(\.record), deleted: changes.deletions.map(\.recordID.recordName))
        case .fetchedDatabaseChanges(let changes):
            // Erased from iCloud on another device: start clean, and send this library back up.
            if changes.deletions.contains(where: { $0.zoneID == Self.zone }) {
                saved.ledger = SyncLedger()
                saved.fields = [:]
                engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zone))])
                changed(soon: true)
            }
        case .sentRecordZoneChanges(let sent):
            for record in sent.savedRecords { saved.fields[record.recordID.recordName] = Self.pack(record) }
            for id in sent.deletedRecordIDs { saved.fields[id.recordName] = nil }
            for failure in sent.failedRecordSaves { await recover(failure) }
            persist()
        case .didSendChanges, .didFetchChanges:
            if case .working = status { status = .idle(.now) } else if case .idle = status { status = .idle(.now) }
        default:
            break
        }
    }

    private func recover(_ failure: CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave) async {
        let id = failure.record.recordID
        switch failure.error.code {
        case .serverRecordChanged:
            guard let theirs = failure.error.serverRecord else { return }
            let theirDate = theirs["modified"] as? Date ?? .distantPast
            saved.fields[id.recordName] = Self.pack(theirs)
            if let mine = saved.ledger.entries[id.recordName], mine.modified > theirDate {
                engine?.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            } else {
                await take([theirs], deleted: [])
            }
        case .zoneNotFound:
            engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zone))])
            engine?.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
        case .unknownItem:
            saved.fields[id.recordName] = nil
            engine?.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
        default:
            // Connection trouble is retried by the engine itself.
            AuxLog.warning("iCloud wouldn't take \(id.recordName): \(failure.error.localizedDescription)")
        }
    }

    nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !changes.isEmpty else { return nil }
        await fillIfNeeded()
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
            let record = await self.record(id)
            // Gone since it was queued.
            if record == nil { syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)]) }
            return record
        }
    }

    /// Changes queued in an earlier launch need the library read again before they can go.
    private func fillIfNeeded() async { if items.isEmpty { items = await read() } }
}

extension SettingsBackup {
    /// The same settings always come out as the same bytes, so syncing can tell when nothing changed.
    static func exportStable() -> Data? {
        guard let data = export(), let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        // Counted by each device on its own.
        let shared = values.filter { !$0.key.hasPrefix("auxSync") && $0.key != PlaybackSettings.timeSavedKey }
        return try? PropertyListSerialization.data(fromPropertyList: shared, format: .xml, options: 0)
    }
}

// MARK: Settings

struct SyncSettingsView: View {
    @AppStorage(SyncGroups.keys.library) private var library = true
    @AppStorage(SyncGroups.keys.position) private var position = true
    @AppStorage(SyncGroups.keys.upNext) private var upNext = true
    @AppStorage(SyncGroups.keys.bookmarks) private var bookmarks = true
    @AppStorage(SyncGroups.keys.extras) private var extras = true
    @State private var on = CloudSync.shared.isOn
    private var sync: CloudSync { .shared }

    var body: some View {
        Form {
            Section {
                Toggle("Sync with iCloud", isOn: $on)
                    .onChange(of: on) { _, on in
                        Task {
                            if on { await sync.turnOn() } else { sync.turnOff() }
                            self.on = sync.isOn
                        }
                    }
                switch sync.status {
                case .off: EmptyView()
                case .working: HStack { Text("Syncing"); Spacer(); ProgressView() }.foregroundStyle(.secondary)
                case .idle(let date): LabeledContent("Last synced", value: date?.formatted(.relative(presentation: .named)) ?? "Not yet")
                case .problem(let text): Label(text, systemImage: "exclamationmark.icloud").font(.footnote).foregroundStyle(.orange)
                }
                if on { Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { Task { await sync.syncNow() } }.disabled(sync.status == .working) }
            } footer: {
                Text("Keeps Aux the same on every device signed in to your iCloud account. It's stored in your own private iCloud, encrypted. Downloads and audiobook files stay on each device.")
            }

            if on {
                if !sync.devices.isEmpty {
                    Section("Devices") {
                        ForEach(sync.devices) { device in
                            HStack(spacing: 12) {
                                Image(systemName: device.icon).font(.title3).foregroundStyle(Color.auxRed).frame(width: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(device.name)
                                    Text(device.id == SyncDevice.id ? "This device" : "Seen \(device.lastSeen.formatted(.relative(presentation: .named)))")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("What Syncs") {
                    Toggle("Shows and Playlists", isOn: $library)
                    Toggle("Where You Left Off", isOn: $position)
                    Toggle("Up Next", isOn: $upNext)
                    Toggle("Bookmarks and Quotes", isOn: $bookmarks)
                    Toggle("Stats and Settings", isOn: $extras)
                }
            }
        }
        .navigationTitle("iCloud Sync")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: [library, position, upNext, bookmarks, extras]) { sync.changed(soon: true) }
    }
}
