//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation

/// Public façade over the notification-profiles store + resolution engine + manual override.
/// Phase 2 sync will read/write the same `NotificationProfileStore`.
public final class NotificationProfileManager {
    private let store: NotificationProfileStore
    private let recipientDatabaseTable: RecipientDatabaseTable
    private let dateProvider: DateProvider
    private let resolver = NotificationProfileResolver()
    private let overrideStore = KeyValueStore(collection: "NotificationProfileManualOverride")
    private static let overrideKey = "override"

    public init(
        store: NotificationProfileStore,
        recipientDatabaseTable: RecipientDatabaseTable,
        dateProvider: @escaping DateProvider,
    ) {
        self.store = store
        self.recipientDatabaseTable = recipientDatabaseTable
        self.dateProvider = dateProvider
    }

    // MARK: Profiles CRUD

    public func allProfiles(tx: DBReadTransaction) -> [NotificationProfileRecord] {
        store.fetchAll(tx: tx)
    }

    public func fetchProfile(rowId: Int64, tx: DBReadTransaction) -> NotificationProfileRecord? {
        store.fetch(rowId: rowId, tx: tx)
    }

    public func createProfile(
        name: String,
        emoji: String?,
        color: UInt32,
        allowAllCalls: Bool = true,
        allowAllMentions: Bool = false,
        tx: DBWriteTransaction,
    ) -> NotificationProfileRecord {
        store.insert(
            profileId: Self.generateProfileId(),
            name: name, emoji: emoji, color: color,
            createdAtMs: dateProvider().ows_millisecondsSince1970,
            allowAllCalls: allowAllCalls, allowAllMentions: allowAllMentions,
            tx: tx,
        )
    }

    public func updateProfile(_ record: NotificationProfileRecord, tx: DBWriteTransaction) {
        store.update(record, tx: tx)
    }

    public func deleteProfile(_ record: NotificationProfileRecord, tx: DBWriteTransaction) {
        store.delete(record, tx: tx)
    }

    public func setSchedule(
        profileRowId: Int64,
        enabled: Bool,
        startTime: Int,
        endTime: Int,
        days: NotificationProfileDays,
        tx: DBWriteTransaction,
    ) {
        guard var record = store.fetch(rowId: profileRowId, tx: tx) else { return }
        record.scheduleEnabled = enabled
        record.scheduleStartTime = startTime
        record.scheduleEndTime = endTime
        record.scheduleDays = days
        store.update(record, tx: tx)
    }

    public func fetchAllowedMembers(profileRowId: Int64, tx: DBReadTransaction) -> [NotificationProfileAllowedMember] {
        store.fetchAllowedMembers(profileRowId: profileRowId, tx: tx)
    }

    public func setAllowedMembers(profileRowId: Int64, recipientRowIds: [Int64], groupIds: [Data], tx: DBWriteTransaction) {
        store.setAllowedMembers(profileRowId: profileRowId, recipientRowIds: recipientRowIds, groupIds: groupIds, tx: tx)
    }

    // MARK: Manual override

    public func manualOverride(tx: DBReadTransaction) -> NotificationProfileManualOverride {
        let override: NotificationProfileManualOverride? = try? overrideStore.getCodableValue(forKey: Self.overrideKey, transaction: tx)
        return override ?? .none
    }

    public func setManualOverride(_ override: NotificationProfileManualOverride, tx: DBWriteTransaction) {
        do {
            try overrideStore.setCodable(override, key: Self.overrideKey, transaction: tx)
        } catch {
            owsFailDebug("Failed to persist notification-profile manual override: \(error)")
        }
    }

    // MARK: Active profile + notifier decision

    public func activeProfile(tx: DBReadTransaction) -> NotificationProfileRecord? {
        resolver.activeProfile(
            profiles: store.fetchAll(tx: tx),
            manualOverride: manualOverride(tx: tx),
            now: dateProvider(),
        )
    }

    /// Whether an incoming message should be allowed to notify under the active profile.
    /// `isSelfMentionedOrQuoted` is supplied by the caller (the notifier already computes it).
    public func shouldAllowMessageNotification(
        incomingMessage: TSIncomingMessage,
        thread: TSThread,
        isSelfMentionedOrQuoted: Bool,
        tx: DBReadTransaction,
    ) -> Bool {
        guard let active = activeProfile(tx: tx) else { return true }
        if isThreadAllowed(active, thread: thread, incomingMessage: incomingMessage, tx: tx) { return true }
        if active.allowAllMentions, isSelfMentionedOrQuoted { return true }
        return false
    }

    /// Whether a missed-call notification should be allowed under the active profile.
    public func shouldAllowCallNotification(thread: TSThread, tx: DBReadTransaction) -> Bool {
        guard let active = activeProfile(tx: tx) else { return true }
        if active.allowAllCalls { return true }
        return isThreadAllowed(active, thread: thread, incomingMessage: nil, tx: tx)
    }

    private func isThreadAllowed(
        _ active: NotificationProfileRecord,
        thread: TSThread,
        incomingMessage: TSIncomingMessage?,
        tx: DBReadTransaction,
    ) -> Bool {
        if let groupThread = thread as? TSGroupThread {
            return store.isGroupAllowed(profileRowId: active.id, groupId: groupThread.groupId, tx: tx)
        }
        let recipient: SignalRecipient?
        if let incomingMessage {
            recipient = recipientDatabaseTable.fetchAuthorRecipient(incomingMessage: incomingMessage, tx: tx)
        } else if let contactThread = thread as? TSContactThread {
            recipient = recipientDatabaseTable.fetchRecipient(contactThread: contactThread, tx: tx)
        } else {
            recipient = nil
        }
        guard let recipientRowId = recipient?.id else { return false }
        return store.isRecipientAllowed(profileRowId: active.id, recipientRowId: recipientRowId, tx: tx)
    }

    private static func generateProfileId() -> Data {
        Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    }
}
