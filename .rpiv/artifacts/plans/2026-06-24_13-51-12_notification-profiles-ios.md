---
date: 2026-06-24T13:51:12-0700
author: Tim Vergenz
commit: 4a369b6639
branch: main
repository: Signal-iOS
topic: "Notification Profiles on iOS — Phase 1 (local feature, sync deferred)"
tags: [plan, notifications, notification-profiles, grdb, ui]
status: in-progress
parent: .rpiv/artifacts/solutions/2026-06-24_13-07-33_notification-profiles-ios.md
phase_count: 8
phases:
  - { n: 1, title: GRDB schema + migration }
  - { n: 2, title: Record + Store }
  - { n: 3, title: Resolution engine + manual override }
  - { n: 4, title: Manager + DI wiring }
  - { n: 5, title: Notifier suppression gate }
  - { n: 6, title: UI — profiles list + settings entry }
  - { n: 7, title: UI — create/edit form }
  - { n: 8, title: UI — member picker + active-profile surface }
unresolved_phase_count: 4
last_updated: 2026-06-24T13:51:12-0700
last_updated_by: Tim Vergenz
last_updated_note: "Implemented directly in the codebase (all 8 phases) rather than completing the blueprint ceremony; phases 6-8 UI not written back into this artifact. See source files under SignalServiceKit/Notifications/NotificationProfiles/ and Signal/.../NotificationProfiles/."
---

# Notification Profiles on iOS — Phase 1 Implementation Plan

## Overview

Bring Notification Profiles to iOS as a properly-modeled **local** feature: user-defined profiles (name, emoji, color, allow-all-calls, allow-all-mentions, allowed members, weekly schedule) that suppress notifications from non-allowed senders when active. We persist via GRDB tables modeled on `CallLinkRecord`, resolve the active profile with a pure scheduling engine, gate the notifier in `canNotify`, and ship full UIKit settings UI. Storage Service cross-device sync and the `AccountRecord` manual-override are **deferred to a clean Phase 2** that reads from the same store.

## Requirements

- Create/edit/delete profiles: name, emoji, color (`0xAARRGGBB`), allow-all-calls (default ON), allow-all-mentions (default OFF), allowed members (contacts + groups).
- Weekly schedule: enabled flag, start/end time (HHMM int), days-of-week (1=MON…7=SUN).
- Manual on/off override: "on", "on until <time>", and "manually disabled this schedule window" — account-scoped (single override, not per-profile).
- At notification-display time, suppress notifications from senders not in the active profile's allow-list, with rescue paths for calls (`allowAllCalls`) and self-mentions/quotes (`allowAllMentions`).
- Persist the stable 16-byte profile `id` and reserve `storageServiceId`/`storageServiceProto` columns now, so Phase 2 sync is an additive migration.
- Members referenced by recipient rowId (FK `model_SignalRecipient.id`) for contacts + a `groupId` blob for groups — matches the project's member-reference convention.

## Current State Analysis

Greenfield — no `NotificationProfile` code exists in iOS. The closest behavioral precedent is per-conversation **mute** (`NotificationPresenterImpl.canNotify`). Every persisted piece has a near-1:1 iOS template (`CallLinkRecord`).

### Key Discoveries

- **Record + store template**: `SignalServiceKit/Calls/CallLinkRecord.swift:10` (`Codable, PersistableRecord, FetchableRecord` struct with manual `encode`/`init(from:)` at `:68-105`); `SignalServiceKit/Calls/CallLinkRecordStore.swift` (fetch / insert / update / fetchAll / deleteIfPossible / enumerateAll).
- **Migration pattern**: `GRDBSchemaMigrator.swift` — `MigrationId` enum (`:73`, last case `migrateAutoDownloadStore` at `:341`), `registerMigration(.addCallLinkTable)` (`:4077`), `createCallLinkTable` helper (`:6789`), insertion point comment `// MARK: - Schema Migration Insertion Point` (`:5293`). Additive tables don't bump `grdbSchemaVersionLatest`.
- **Join-table FK idiom**: `NicknameRecord` (`:3350-3351`) and `AvatarDefaultColor` (`createDefaultAvatarColorTable` `:7202-7218`) both `.references("model_SignalRecipient", column: "id", onDelete: .cascade)`; `AvatarDefaultColor` also shows the `groupId` `.blob` dual-reference idiom.
- **DI registration**: `DependenciesBridge.swift` — property (`:89`), init param (`:234`), assignment (`:378`); construction in `AppSetup.swift:799` (`let callLinkStore = CallLinkRecordStore()`), passed to the bridge at `AppSetup.swift:1743`.
- **Notifier hot path**: `NotificationPresenterImpl.canNotify(for:thread:transaction:)` (`:545`). Sender → recipient rowId via `recipientDatabaseTable.fetchAuthorRecipient(incomingMessage:tx:)?.id` (`RecipientDatabaseTable.swift`; `SignalRecipient.id` is the rowId, `SignalRecipient.swift:43-44`). Group thread → `(thread as? TSGroupThread)?.groupId` (`TSGroupThread+OWS.swift:11`); 1:1 → `recipientDatabaseTable.fetchRecipient(contactThread:tx:)?.id`. Dependency access via private computed property mirroring `tsAccountManager` (`NotificationPresenterImpl.swift:270-272`).
- **Wire field list (for forward-compat schema)**: `SignalServiceKit/Protos/Backups/Backup.proto:1420-1443` pins `NotificationProfile`: `name=1, emoji=2, color=3 (fixed32), createdAtMs=4, allowAllCalls=5, allowAllMentions=6, allowedMembers=7 (repeated recipient id), scheduleEnabled=8, scheduleStartTime=9, scheduleEndTime=10, scheduleDaysEnabled=11, id=12 (16 bytes)`.
- **UI**: all settings screens are UIKit `OWSTableViewController2`. List with add/edit/delete = `ChatColorViewController.swift` + `BlockListViewController.swift`; text-field/toggle form = `ProfileNameViewController.swift` + `.switch(...)` rows (`NotificationSettingsViewController.swift:43`); emoji = `EmojiPickerSheet` (`ProfileBioViewController.swift:326`); member picker = `AddToBlockListViewController.swift` (`RecipientPickerContainerViewController`).

## Desired End State

```swift
// A user creates a "Work" profile, schedule 09:00–17:00 Mon–Fri, allowing one contact.
databaseStorage.write { tx in
    let profile = manager.createProfile(
        name: "Work", emoji: "💼", color: 0xFFEE5C4C,
        allowAllCalls: true, allowAllMentions: false, tx: tx
    )
    manager.setSchedule(profileRowId: profile.id, enabled: true,
        startTime: 900, endTime: 1700, days: .weekdays, tx: tx)
    manager.setAllowedMembers(profileRowId: profile.id,
        recipientRowIds: [aliceRowId], groupIds: [], tx: tx)
}

// At 10:00 Tuesday, the notifier silences a message from a non-allowed sender:
let allowed = manager.shouldAllowMessageNotification(
    incomingMessage: incomingMessage, thread: thread,
    isSelfMentionedOrQuoted: false, tx: tx,
)
// allowed == false for non-allowed sender; true for Alice, a self-mention (allowAllMentions),
// or — via shouldAllowCallNotification — any missed call (allowAllCalls).
```

## What We're NOT Doing

- **No Storage Service sync** in v1 — no `StorageService.proto` change, no `NOTIFICATION_PROFILE` record type, no `AccountRecord` 44/45 fields, no proto regen, no `StorageServiceManager`/updater wiring. (Phase 2, separate plan.)
- **No `AccountRecord` manual-override field** — manual override is stored locally in a `KeyValueStore` blob for now.
- **No live incoming-call ring suppression** — Android does this in the WebRTC/CallKit layer; only the missed-call + message notification path is in scope here. Flagged as a follow-up.
- **No ACI-string member storage** — members are recipient rowIds + groupId blobs (not the Option 2 blob approach).

## Decisions

### Data layer follows CallLinkRecord
`NotificationProfileRecord` is a `Codable, PersistableRecord, FetchableRecord` struct with manual `encode`/`init(from:)`; `NotificationProfileStore` is a companion struct with fetch/insert/update/fetchAll. Registered on `DependenciesBridge`. Confirmed directional (follow) — modeled on `CallLinkRecord.swift:10` / `CallLinkRecordStore.swift`.

### Schedule inlined on the profile row
Schedule is strictly 1:1, so `scheduleEnabled`, `scheduleStartTime`, `scheduleEndTime`, and a single `scheduleDaysMask` integer (bit per weekday) are columns on `notification_profile` — not a separate table. Only allowed members (1:N) get a join table. Mirrors `AvatarDefaultColor`/`CallLink` inlining 1:1 data. 2 tables total.

### Color persisted as raw UInt32; UI uses a fixed swatch palette
Store the raw `0xAARRGGBB` value (`UInt32`) for round-trip fidelity with Android/Desktop (`Backup.proto:1438` `fixed32 color`). The create/edit picker offers a curated palette of preset swatches; free-form color editing is deferred.

### Manual override is an account-scoped KeyValueStore blob
A single `Codable` `NotificationProfileManualOverride` (`enabled { profileId, endsAtMs }` | `disabled { profileId, atMs }` | `none`) is stored in a dedicated `KeyValueStore`, not on a profile row and not (yet) on `AccountRecord`. Active-profile resolution reads it alongside the profiles.

### Notifier check keys on the thread
For a group thread, allow iff the group is in the active profile's allowed set (`groupId` match); for a 1:1 thread / message, allow iff the sender's recipient rowId is in the allowed set. `allowAllCalls` rescues missed-call notifications; `allowAllMentions` rescues self-mentions/quotes — mirroring the mute group-mention exception (`canNotify` `:550-567`).

### Active-profile resolution is a pure engine
`NotificationProfileResolver` computes the active profile from (profiles, manual override, now): manual-on beats schedule; `disabled` suppresses only the current schedule window; "on forever" is a sentinel `endsAtMs`; schedule math handles midnight-wrap (`21:00–05:00`) and all-day (`00:00–00:00`). Pure and exhaustively unit-tested before wiring the gate.

### UI is UIKit OWSTableViewController2
All three screens subclass `OWSTableViewController2`, matching every existing settings screen. Confirmed directional (follow).

## Phase 1: GRDB schema + migration

### Overview
Add the `notification_profile` and `notification_profile_allowed_members` tables via an additive GRDB migration. Foundation — no dependencies.

### Changes Required:

#### 1. SignalServiceKit/Storage/Database/GRDBSchemaMigrator.swift
**File**: SignalServiceKit/Storage/Database/GRDBSchemaMigrator.swift
**Changes**: MODIFY — add `addNotificationProfileTables` `MigrationId` case, register the migration at the insertion point, and add a `createNotificationProfileTables` helper.

```swift
// 1) In the `MigrationId` enum, immediately after `case migrateAutoDownloadStore`:
        case addNotificationProfileTables

// 2) Register the migration, immediately before `// MARK: - Schema Migration Insertion Point`:
        migrator.registerMigration(.addNotificationProfileTables) { tx in
            try createNotificationProfileTables(tx: tx)
            return .success(())
        }

// 3) Add this static helper (e.g. immediately before `createDefaultAvatarColorTable`):
    static func createNotificationProfileTables(tx: DBWriteTransaction) throws {
        try tx.database.create(table: "notification_profile") { table in
            table.column("id", .integer).primaryKey()
            table.column("profileId", .blob).notNull().unique()
            table.column("name", .text).notNull()
            table.column("emoji", .text)
            table.column("color", .integer).notNull()
            table.column("createdAtMs", .integer).notNull()
            table.column("allowAllCalls", .boolean).notNull().defaults(to: true)
            table.column("allowAllMentions", .boolean).notNull().defaults(to: false)
            table.column("scheduleEnabled", .boolean).notNull().defaults(to: false)
            table.column("scheduleStartTime", .integer).notNull().defaults(to: 0)
            table.column("scheduleEndTime", .integer).notNull().defaults(to: 0)
            table.column("scheduleDaysMask", .integer).notNull().defaults(to: 0)
            table.column("storageServiceId", .blob)
            table.column("storageServiceProto", .blob)
            table.check(sql: #"LENGTH("profileId") IS 16"#)
        }

        try tx.database.create(table: "notification_profile_allowed_members") { table in
            table.column("id", .integer).primaryKey()
            table.column("profileRowId", .integer).notNull()
                .references("notification_profile", column: "id", onDelete: .cascade)
            table.column("recipientRowId", .integer)
                .references("model_SignalRecipient", column: "id", onDelete: .cascade)
            table.column("groupId", .blob)
            // Exactly one of recipientRowId / groupId is set (contact vs group member).
            table.check(sql: #"("recipientRowId" IS NOT NULL) <> ("groupId" IS NOT NULL)"#)
        }

        try tx.database.create(
            index: "notification_profile_allowed_members_profileRowId",
            on: "notification_profile_allowed_members",
            columns: ["profileRowId"]
        )
    }
```

#### 2. SignalServiceKit/tests/Storage/Database/GRDBSchemaMigratorTest.swift
**File**: SignalServiceKit/tests/Storage/Database/GRDBSchemaMigratorTest.swift
**Changes**: MODIFY — add a `testCreateNotificationProfileTables` method to the existing `GRDBSchemaMigratorTest` type asserting tables, default values, and the XOR check.

```swift
    @Test
    func testCreateNotificationProfileTables() throws {
        let databaseQueue = DatabaseQueue()
        try databaseQueue.write { db in
            try db.execute(sql: """
            CREATE TABLE model_SignalRecipient(
                "id" INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL
                ,"recipientPhoneNumber" TEXT
                ,"recipientUUID" TEXT
                ,"pni" TEXT
            );
            INSERT INTO model_SignalRecipient VALUES
                (1, NULL, 'A025BF78-653E-44E0-BEB9-DEB14BA32487', NULL);
            """)

            do {
                let tx = DBWriteTransaction(database: db)
                defer { tx.finalizeTransaction() }
                try GRDBSchemaMigrator.createNotificationProfileTables(tx: tx)
            }

            try db.execute(sql: """
            INSERT INTO notification_profile
                ("profileId", "name", "color", "createdAtMs")
                VALUES (X'000102030405060708090A0B0C0D0E0F', 'Work', 0, 0);
            INSERT INTO notification_profile_allowed_members
                ("profileRowId", "recipientRowId", "groupId")
                VALUES (1, 1, NULL);
            """)

            let profileRows = try Row.fetchAll(db, sql: "SELECT * FROM notification_profile")
            #expect(profileRows.count == 1)
            // allowAllCalls defaults ON, allowAllMentions defaults OFF.
            #expect(profileRows[0]["allowAllCalls"] == true)
            #expect(profileRows[0]["allowAllMentions"] == false)

            let memberRows = try Row.fetchAll(db, sql: "SELECT * FROM notification_profile_allowed_members")
            #expect(memberRows.count == 1)

            // The XOR check rejects a member that is both a recipient and a group.
            #expect(throws: (any Error).self) {
                try db.execute(sql: """
                INSERT INTO notification_profile_allowed_members
                    ("profileRowId", "recipientRowId", "groupId")
                    VALUES (1, 1, X'00');
                """)
            }
        }
    }
```

### Success Criteria:

#### Automated Verification:
- [ ] MigrationId case present: `grep -n "case addNotificationProfileTables" SignalServiceKit/Storage/Database/GRDBSchemaMigrator.swift`
- [ ] Migration registered: `grep -n "registerMigration(.addNotificationProfileTables)" SignalServiceKit/Storage/Database/GRDBSchemaMigrator.swift`
- [ ] Tables + recipient FK present: `grep -n "notification_profile_allowed_members" SignalServiceKit/Storage/Database/GRDBSchemaMigrator.swift && grep -n "model_SignalRecipient" SignalServiceKit/Storage/Database/GRDBSchemaMigrator.swift`
- [ ] `GRDBSchemaMigratorTest.testCreateNotificationProfileTables` passes in the SignalServiceKit test target.

#### Manual Verification:
- [ ] On a fresh launch the migration runs without error and `testSchemaMigrations` (runs all migrations) still passes.
- [ ] The two tables exist with the reserved `storageServiceId` / `storageServiceProto` columns (inspect the debug DB).

## Phase 2: Record + Store

### Overview
Add `NotificationProfileRecord` (+ allowed-member record) and `NotificationProfileStore` CRUD. Depends on Phase 1.

### Changes Required:

#### 1. SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileRecord.swift
**File**: SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileRecord.swift
**Changes**: NEW — the profile record struct + allowed-member record + day-mask type.

```swift
//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation
public import GRDB

/// Days-of-week bitmask for a profile's weekly schedule.
/// Bit index matches the wire `DayOfWeek` enum (MONDAY = 1 … SUNDAY = 7).
public struct NotificationProfileDays: OptionSet, Codable, Equatable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let monday = NotificationProfileDays(rawValue: 1 << 1)
    public static let tuesday = NotificationProfileDays(rawValue: 1 << 2)
    public static let wednesday = NotificationProfileDays(rawValue: 1 << 3)
    public static let thursday = NotificationProfileDays(rawValue: 1 << 4)
    public static let friday = NotificationProfileDays(rawValue: 1 << 5)
    public static let saturday = NotificationProfileDays(rawValue: 1 << 6)
    public static let sunday = NotificationProfileDays(rawValue: 1 << 7)

    public static let weekdays: NotificationProfileDays = [.monday, .tuesday, .wednesday, .thursday, .friday]
    public static let everyday: NotificationProfileDays = [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]

    /// `true` if the given weekday (1 = Monday … 7 = Sunday) is enabled.
    public func contains(dayOfWeek: Int) -> Bool {
        guard (1...7).contains(dayOfWeek) else { return false }
        return self.contains(NotificationProfileDays(rawValue: 1 << dayOfWeek))
    }
}

public struct NotificationProfileRecord: Codable, PersistableRecord, FetchableRecord {
    public static let databaseTableName: String = "notification_profile"

    public let id: Int64
    public let profileId: Data
    public var name: String
    public var emoji: String?
    public var color: UInt32
    public let createdAtMs: UInt64
    public var allowAllCalls: Bool
    public var allowAllMentions: Bool
    public var scheduleEnabled: Bool
    public var scheduleStartTime: Int
    public var scheduleEndTime: Int
    public var scheduleDaysMask: Int
    public var storageServiceId: Data?
    public var storageServiceProto: Data?

    public var scheduleDays: NotificationProfileDays {
        get { NotificationProfileDays(rawValue: scheduleDaysMask) }
        set { scheduleDaysMask = newValue.rawValue }
    }

    enum CodingKeys: String, CodingKey {
        case id, profileId, name, emoji, color, createdAtMs
        case allowAllCalls, allowAllMentions
        case scheduleEnabled, scheduleStartTime, scheduleEndTime, scheduleDaysMask
        case storageServiceId, storageServiceProto
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(profileId, forKey: .profileId)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(emoji, forKey: .emoji)
        try container.encode(Int64(color), forKey: .color)
        try container.encode(Int64(bitPattern: createdAtMs), forKey: .createdAtMs)
        try container.encode(allowAllCalls, forKey: .allowAllCalls)
        try container.encode(allowAllMentions, forKey: .allowAllMentions)
        try container.encode(scheduleEnabled, forKey: .scheduleEnabled)
        try container.encode(scheduleStartTime, forKey: .scheduleStartTime)
        try container.encode(scheduleEndTime, forKey: .scheduleEndTime)
        try container.encode(scheduleDaysMask, forKey: .scheduleDaysMask)
        try container.encodeIfPresent(storageServiceId, forKey: .storageServiceId)
        try container.encodeIfPresent(storageServiceProto, forKey: .storageServiceProto)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int64.self, forKey: .id)
        self.profileId = try container.decode(Data.self, forKey: .profileId)
        self.name = try container.decode(String.self, forKey: .name)
        self.emoji = try container.decodeIfPresent(String.self, forKey: .emoji)
        self.color = UInt32(truncatingIfNeeded: try container.decode(Int64.self, forKey: .color))
        self.createdAtMs = UInt64(bitPattern: try container.decode(Int64.self, forKey: .createdAtMs))
        self.allowAllCalls = try container.decode(Bool.self, forKey: .allowAllCalls)
        self.allowAllMentions = try container.decode(Bool.self, forKey: .allowAllMentions)
        self.scheduleEnabled = try container.decode(Bool.self, forKey: .scheduleEnabled)
        self.scheduleStartTime = try container.decode(Int.self, forKey: .scheduleStartTime)
        self.scheduleEndTime = try container.decode(Int.self, forKey: .scheduleEndTime)
        self.scheduleDaysMask = try container.decode(Int.self, forKey: .scheduleDaysMask)
        self.storageServiceId = try container.decodeIfPresent(Data.self, forKey: .storageServiceId)
        self.storageServiceProto = try container.decodeIfPresent(Data.self, forKey: .storageServiceProto)
    }

    /// Insert a new profile and return the stored record (with its assigned rowId).
    static func insert(
        profileId: Data,
        name: String,
        emoji: String?,
        color: UInt32,
        createdAtMs: UInt64,
        allowAllCalls: Bool,
        allowAllMentions: Bool,
        tx: DBWriteTransaction,
    ) throws -> NotificationProfileRecord {
        do {
            return try NotificationProfileRecord.fetchOne(
                tx.database,
                sql: """
                INSERT INTO "notification_profile" (
                    "profileId", "name", "emoji", "color", "createdAtMs", "allowAllCalls", "allowAllMentions"
                ) VALUES (?, ?, ?, ?, ?, ?, ?) RETURNING *
                """,
                arguments: [
                    profileId, name, emoji, Int64(color),
                    Int64(bitPattern: createdAtMs), allowAllCalls, allowAllMentions,
                ],
            )!
        } catch {
            throw error.grdbErrorForLogging
        }
    }
}

public struct NotificationProfileAllowedMember: Codable, PersistableRecord, FetchableRecord {
    public static let databaseTableName: String = "notification_profile_allowed_members"

    public var id: Int64?
    public let profileRowId: Int64
    public let recipientRowId: Int64?
    public let groupId: Data?

    public init(profileRowId: Int64, recipientRowId: Int64?, groupId: Data?) {
        self.id = nil
        self.profileRowId = profileRowId
        self.recipientRowId = recipientRowId
        self.groupId = groupId
    }
}
```

#### 2. SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileStore.swift
**File**: SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileStore.swift
**Changes**: NEW — fetch/insert/update/delete/fetchAll + allowed-member queries.

```swift
//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation
import GRDB

public struct NotificationProfileStore {
    public init() {}

    // MARK: Profiles

    public func fetchAll(tx: DBReadTransaction) -> [NotificationProfileRecord] {
        failIfThrows { try NotificationProfileRecord.fetchAll(tx.database) }
    }

    public func fetch(rowId: Int64, tx: DBReadTransaction) -> NotificationProfileRecord? {
        failIfThrows { try NotificationProfileRecord.fetchOne(tx.database, key: rowId) }
    }

    public func fetch(profileId: Data, tx: DBReadTransaction) -> NotificationProfileRecord? {
        failIfThrows {
            try NotificationProfileRecord
                .filter(Column(NotificationProfileRecord.CodingKeys.profileId) == profileId)
                .fetchOne(tx.database)
        }
    }

    public func insert(
        profileId: Data,
        name: String,
        emoji: String?,
        color: UInt32,
        createdAtMs: UInt64,
        allowAllCalls: Bool,
        allowAllMentions: Bool,
        tx: DBWriteTransaction,
    ) -> NotificationProfileRecord {
        failIfThrows {
            try NotificationProfileRecord.insert(
                profileId: profileId, name: name, emoji: emoji, color: color,
                createdAtMs: createdAtMs, allowAllCalls: allowAllCalls,
                allowAllMentions: allowAllMentions, tx: tx,
            )
        }
    }

    public func update(_ record: NotificationProfileRecord, tx: DBWriteTransaction) {
        failIfThrows { try record.update(tx.database) }
    }

    public func delete(_ record: NotificationProfileRecord, tx: DBWriteTransaction) {
        failIfThrows { try record.delete(tx.database) }
    }

    // MARK: Allowed members

    public func fetchAllowedMembers(profileRowId: Int64, tx: DBReadTransaction) -> [NotificationProfileAllowedMember] {
        failIfThrows {
            try NotificationProfileAllowedMember
                .filter(Column("profileRowId") == profileRowId)
                .fetchAll(tx.database)
        }
    }

    public func isRecipientAllowed(profileRowId: Int64, recipientRowId: Int64, tx: DBReadTransaction) -> Bool {
        failIfThrows {
            try NotificationProfileAllowedMember
                .filter(Column("profileRowId") == profileRowId)
                .filter(Column("recipientRowId") == recipientRowId)
                .fetchOne(tx.database) != nil
        }
    }

    public func isGroupAllowed(profileRowId: Int64, groupId: Data, tx: DBReadTransaction) -> Bool {
        failIfThrows {
            try NotificationProfileAllowedMember
                .filter(Column("profileRowId") == profileRowId)
                .filter(Column("groupId") == groupId)
                .fetchOne(tx.database) != nil
        }
    }

    public func addAllowedRecipient(profileRowId: Int64, recipientRowId: Int64, tx: DBWriteTransaction) {
        guard !isRecipientAllowed(profileRowId: profileRowId, recipientRowId: recipientRowId, tx: tx) else { return }
        failIfThrows {
            try NotificationProfileAllowedMember(profileRowId: profileRowId, recipientRowId: recipientRowId, groupId: nil)
                .insert(tx.database)
        }
    }

    public func addAllowedGroup(profileRowId: Int64, groupId: Data, tx: DBWriteTransaction) {
        guard !isGroupAllowed(profileRowId: profileRowId, groupId: groupId, tx: tx) else { return }
        failIfThrows {
            try NotificationProfileAllowedMember(profileRowId: profileRowId, recipientRowId: nil, groupId: groupId)
                .insert(tx.database)
        }
    }

    public func removeAllowedRecipient(profileRowId: Int64, recipientRowId: Int64, tx: DBWriteTransaction) {
        failIfThrows {
            _ = try NotificationProfileAllowedMember
                .filter(Column("profileRowId") == profileRowId)
                .filter(Column("recipientRowId") == recipientRowId)
                .deleteAll(tx.database)
        }
    }

    public func removeAllowedGroup(profileRowId: Int64, groupId: Data, tx: DBWriteTransaction) {
        failIfThrows {
            _ = try NotificationProfileAllowedMember
                .filter(Column("profileRowId") == profileRowId)
                .filter(Column("groupId") == groupId)
                .deleteAll(tx.database)
        }
    }

    public func setAllowedMembers(
        profileRowId: Int64,
        recipientRowIds: [Int64],
        groupIds: [Data],
        tx: DBWriteTransaction,
    ) {
        failIfThrows {
            _ = try NotificationProfileAllowedMember
                .filter(Column("profileRowId") == profileRowId)
                .deleteAll(tx.database)
            for recipientRowId in recipientRowIds {
                try NotificationProfileAllowedMember(profileRowId: profileRowId, recipientRowId: recipientRowId, groupId: nil)
                    .insert(tx.database)
            }
            for groupId in groupIds {
                try NotificationProfileAllowedMember(profileRowId: profileRowId, recipientRowId: nil, groupId: groupId)
                    .insert(tx.database)
            }
        }
    }
}
```

#### 3. SignalServiceKit/tests/Notifications/NotificationProfileStoreTest.swift
**File**: SignalServiceKit/tests/Notifications/NotificationProfileStoreTest.swift
**Changes**: NEW — CRUD round-trip + allowed-member add/dedup/cascade against `InMemoryDB()`.

```swift
//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import LibSignalClient
import XCTest
@testable import SignalServiceKit

final class NotificationProfileStoreTest: XCTestCase {
    private var inMemoryDB: InMemoryDB!
    private var store: NotificationProfileStore!

    override func setUp() {
        inMemoryDB = InMemoryDB()
        store = NotificationProfileStore()
    }

    private func makeProfileId() -> Data { Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }) }

    func testInsertFetchUpdateDelete() {
        let profileId = makeProfileId()
        let inserted = inMemoryDB.write { tx in
            store.insert(profileId: profileId, name: "Work", emoji: "\u{1F4BC}", color: 0xFFEE5C4C,
                         createdAtMs: 1000, allowAllCalls: true, allowAllMentions: false, tx: tx)
        }
        XCTAssertEqual(inserted.name, "Work")
        XCTAssertEqual(inserted.color, 0xFFEE5C4C)
        XCTAssertTrue(inserted.allowAllCalls)
        XCTAssertFalse(inserted.allowAllMentions)

        inMemoryDB.read { tx in
            XCTAssertEqual(store.fetch(rowId: inserted.id, tx: tx)?.name, "Work")
            XCTAssertEqual(store.fetch(profileId: profileId, tx: tx)?.id, inserted.id)
            XCTAssertEqual(store.fetchAll(tx: tx).count, 1)
        }

        inMemoryDB.write { tx in
            var record = inserted
            record.name = "Focus"
            record.scheduleEnabled = true
            record.scheduleStartTime = 900
            record.scheduleEndTime = 1700
            record.scheduleDays = .weekdays
            store.update(record, tx: tx)
        }
        inMemoryDB.read { tx in
            let fetched = store.fetch(rowId: inserted.id, tx: tx)
            XCTAssertEqual(fetched?.name, "Focus")
            XCTAssertEqual(fetched?.scheduleStartTime, 900)
            XCTAssertEqual(fetched?.scheduleDays, .weekdays)
            XCTAssertTrue(fetched?.scheduleDays.contains(dayOfWeek: 1) ?? false)
            XCTAssertFalse(fetched?.scheduleDays.contains(dayOfWeek: 6) ?? true)
        }

        inMemoryDB.write { tx in store.delete(inserted, tx: tx) }
        inMemoryDB.read { tx in XCTAssertEqual(store.fetchAll(tx: tx).count, 0) }
    }

    func testAllowedMembers() {
        let recipientRowId: Int64 = inMemoryDB.write { tx in
            try! SignalRecipient.insertRecord(aci: Aci.randomForTesting(), tx: tx).id
        }
        let groupId = Data(repeating: 7, count: 32)
        let profile = inMemoryDB.write { tx in
            store.insert(profileId: makeProfileId(), name: "Work", emoji: nil, color: 0,
                         createdAtMs: 0, allowAllCalls: true, allowAllMentions: false, tx: tx)
        }

        inMemoryDB.write { tx in
            store.setAllowedMembers(profileRowId: profile.id, recipientRowIds: [recipientRowId], groupIds: [groupId], tx: tx)
            store.addAllowedRecipient(profileRowId: profile.id, recipientRowId: recipientRowId, tx: tx) // no-op dup
        }
        inMemoryDB.read { tx in
            XCTAssertEqual(store.fetchAllowedMembers(profileRowId: profile.id, tx: tx).count, 2)
            XCTAssertTrue(store.isRecipientAllowed(profileRowId: profile.id, recipientRowId: recipientRowId, tx: tx))
            XCTAssertTrue(store.isGroupAllowed(profileRowId: profile.id, groupId: groupId, tx: tx))
        }

        inMemoryDB.write { tx in store.delete(profile, tx: tx) }
        inMemoryDB.read { tx in
            XCTAssertEqual(store.fetchAllowedMembers(profileRowId: profile.id, tx: tx).count, 0)
        }
    }
}
```

### Success Criteria:

#### Automated Verification:
- [ ] SignalServiceKit compiles with the new files: `ls SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileRecord.swift SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileStore.swift`
- [ ] Record/store symbols present: `grep -n "struct NotificationProfileRecord\|struct NotificationProfileStore\|struct NotificationProfileAllowedMember\|struct NotificationProfileDays" SignalServiceKit/Notifications/NotificationProfiles/*.swift`
- [ ] `NotificationProfileStoreTest` passes (insert/fetch/update/delete + allowed-member add/dedup/cascade) in the SignalServiceKit test target.

#### Manual Verification:
- [ ] A profile round-trips name/emoji/color (raw `0xAARRGGBB`)/schedule through GRDB unchanged.
- [ ] Deleting a profile cascade-removes its allowed-member rows.

## Phase 3: Resolution engine + manual override

### Overview
Add the pure `NotificationProfileResolver` (active-profile + schedule math) and the `NotificationProfileManualOverride` type, with exhaustive unit tests. Depends on Phase 2 (uses the record type).

### Changes Required:

#### 1. SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileManualOverride.swift
**File**: SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileManualOverride.swift
**Changes**: NEW — Codable account-scoped override type.

```swift
//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation

/// Account-scoped manual override of the schedule-driven active profile.
/// Mirrors the Android/Desktop `AccountRecord.NotificationProfileManualOverride`
/// (stored locally in Phase 1; synced via Storage Service in Phase 2).
public enum NotificationProfileManualOverride: Codable, Equatable {
    case none
    /// Manually turned ON. `enabledUntilMs == nil` means "on forever" (until manually turned off).
    case enabled(profileId: Data, enabledUntilMs: UInt64?)
    /// Manually turned OFF; suppresses only the schedule window active at `disabledAtMs`.
    case disabled(profileId: Data, disabledAtMs: UInt64)
}
```

#### 2. SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileResolver.swift
**File**: SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileResolver.swift
**Changes**: NEW — pure active-profile resolution + schedule-window math.

```swift
//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation

/// Pure engine computing which profile is currently active, given the profiles,
/// the manual override, and the current time. No DB / DI dependencies.
public struct NotificationProfileResolver {
    public init() {}

    public func activeProfile(
        profiles: [NotificationProfileRecord],
        manualOverride: NotificationProfileManualOverride,
        now: Date,
        calendar: Calendar = .current,
    ) -> NotificationProfileRecord? {
        // 1) Manual ON beats schedule.
        if case let .enabled(profileId, enabledUntilMs) = manualOverride,
           let profile = profiles.first(where: { $0.profileId == profileId }) {
            if let enabledUntilMs {
                if now.ows_millisecondsSince1970 < enabledUntilMs { return profile }
                // expired -> fall through to schedule
            } else {
                return profile // on forever
            }
        }

        // 2) Schedule resolution (first enabled+in-window profile, ordered by createdAtMs).
        let scheduled = profiles
            .sorted { $0.createdAtMs < $1.createdAtMs }
            .first { isScheduleActive($0, now: now, calendar: calendar) }
        guard let scheduled else { return nil }

        // 3) Manual OFF suppresses only the current window of the named profile.
        if case let .disabled(profileId, disabledAtMs) = manualOverride,
           scheduled.profileId == profileId,
           isTimestampInCurrentWindow(scheduled, timestampMs: disabledAtMs, now: now, calendar: calendar) {
            return nil
        }

        return scheduled
    }

    public func isScheduleActive(_ profile: NotificationProfileRecord, now: Date, calendar: Calendar) -> Bool {
        guard profile.scheduleEnabled else { return false }
        let comps = calendar.dateComponents([.weekday, .hour, .minute], from: now)
        guard let hour = comps.hour, let minute = comps.minute, let gregorianWeekday = comps.weekday else { return false }
        let nowMinutes = hour * 60 + minute
        let startMinutes = hhmmToMinutes(profile.scheduleStartTime)
        let endMinutes = hhmmToMinutes(profile.scheduleEndTime)
        let today = isoWeekday(fromGregorianWeekday: gregorianWeekday)
        let yesterday = today == 1 ? 7 : today - 1

        if startMinutes == endMinutes {
            return profile.scheduleDays.contains(dayOfWeek: today) // all-day on enabled days
        } else if startMinutes < endMinutes {
            return profile.scheduleDays.contains(dayOfWeek: today)
                && nowMinutes >= startMinutes && nowMinutes < endMinutes
        } else {
            // Midnight wrap (e.g. 21:00–05:00).
            if nowMinutes >= startMinutes {
                return profile.scheduleDays.contains(dayOfWeek: today)     // started today
            } else if nowMinutes < endMinutes {
                return profile.scheduleDays.contains(dayOfWeek: yesterday) // started yesterday
            }
            return false
        }
    }

    func isTimestampInCurrentWindow(_ profile: NotificationProfileRecord, timestampMs: UInt64, now: Date, calendar: Calendar) -> Bool {
        guard let window = currentWindow(profile, now: now, calendar: calendar) else { return false }
        let ts = Date(millisecondsSince1970: timestampMs)
        return ts >= window.start && ts < window.end
    }

    private func currentWindow(_ profile: NotificationProfileRecord, now: Date, calendar: Calendar) -> (start: Date, end: Date)? {
        guard isScheduleActive(profile, now: now, calendar: calendar) else { return nil }
        let startMinutes = hhmmToMinutes(profile.scheduleStartTime)
        let endMinutes = hhmmToMinutes(profile.scheduleEndTime)
        let startOfToday = calendar.startOfDay(for: now)
        if startMinutes == endMinutes {
            let end = calendar.date(byAdding: .day, value: 1, to: startOfToday)!
            return (startOfToday, end)
        } else if startMinutes < endMinutes {
            return (
                startOfToday.addingTimeInterval(TimeInterval(startMinutes * 60)),
                startOfToday.addingTimeInterval(TimeInterval(endMinutes * 60))
            )
        } else {
            let comps = calendar.dateComponents([.hour, .minute], from: now)
            let nowMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
            if nowMinutes >= startMinutes {
                // evening part: today start -> tomorrow end
                let start = startOfToday.addingTimeInterval(TimeInterval(startMinutes * 60))
                let end = calendar.date(byAdding: .day, value: 1, to: startOfToday)!.addingTimeInterval(TimeInterval(endMinutes * 60))
                return (start, end)
            } else {
                // morning part: yesterday start -> today end
                let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday)!
                let start = startOfYesterday.addingTimeInterval(TimeInterval(startMinutes * 60))
                let end = startOfToday.addingTimeInterval(TimeInterval(endMinutes * 60))
                return (start, end)
            }
        }
    }

    private func hhmmToMinutes(_ hhmm: Int) -> Int { (hhmm / 100) * 60 + (hhmm % 100) }

    /// Convert Gregorian weekday (Sun=1…Sat=7) to ISO (Mon=1…Sun=7).
    private func isoWeekday(fromGregorianWeekday g: Int) -> Int { g == 1 ? 7 : g - 1 }
}
```

#### 3. SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileRecord.swift
**File**: SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileRecord.swift
**Changes**: MODIFY — append an extension adding a public memberwise initializer (the Phase-2 `init(from:)` suppressed the synthesized memberwise init; the pure resolver tests build records in-memory).

```swift
// Append to NotificationProfileRecord.swift:

extension NotificationProfileRecord {
    /// In-memory initializer for constructing a record outside the database
    /// (the resolution engine's tests; building a record before persisting).
    public init(
        id: Int64,
        profileId: Data,
        name: String,
        emoji: String? = nil,
        color: UInt32 = 0,
        createdAtMs: UInt64 = 0,
        allowAllCalls: Bool = true,
        allowAllMentions: Bool = false,
        scheduleEnabled: Bool = false,
        scheduleStartTime: Int = 0,
        scheduleEndTime: Int = 0,
        scheduleDaysMask: Int = 0,
        storageServiceId: Data? = nil,
        storageServiceProto: Data? = nil,
    ) {
        self.id = id
        self.profileId = profileId
        self.name = name
        self.emoji = emoji
        self.color = color
        self.createdAtMs = createdAtMs
        self.allowAllCalls = allowAllCalls
        self.allowAllMentions = allowAllMentions
        self.scheduleEnabled = scheduleEnabled
        self.scheduleStartTime = scheduleStartTime
        self.scheduleEndTime = scheduleEndTime
        self.scheduleDaysMask = scheduleDaysMask
        self.storageServiceId = storageServiceId
        self.storageServiceProto = storageServiceProto
    }
}
```

#### 4. SignalServiceKit/tests/Notifications/NotificationProfileResolverTest.swift
**File**: SignalServiceKit/tests/Notifications/NotificationProfileResolverTest.swift
**Changes**: NEW — schedule/override permutation tests incl. midnight-wrap, all-day, on-forever, manual-disabled-current-window.

```swift
//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import XCTest
@testable import SignalServiceKit

final class NotificationProfileResolverTest: XCTestCase {
    private let resolver = NotificationProfileResolver()
    private let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()

    private func date(_ iso: String) -> Date {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")!
        return f.date(from: iso)!
    }

    private func profile(
        id: Int64 = 1, scheduleEnabled: Bool = true, start: Int, end: Int,
        days: NotificationProfileDays = .everyday, createdAtMs: UInt64 = 0
    ) -> NotificationProfileRecord {
        NotificationProfileRecord(
            id: id, profileId: Data([UInt8(id)] + Array(repeating: 0, count: 15)),
            name: "P\(id)", createdAtMs: createdAtMs,
            scheduleEnabled: scheduleEnabled, scheduleStartTime: start, scheduleEndTime: end,
            scheduleDaysMask: days.rawValue
        )
    }

    // 2024-06-25 = Tue, 2024-06-26 = Wed, 2024-06-29 = Sat.
    func testWithinNormalWindow() {
        let p = profile(start: 900, end: 1700, days: .weekdays)
        XCTAssertEqual(resolver.activeProfile(profiles: [p], manualOverride: .none,
            now: date("2024-06-25T10:00:00Z"), calendar: utcCalendar)?.id, p.id)
    }

    func testOutsideNormalWindow() {
        let p = profile(start: 900, end: 1700, days: .weekdays)
        XCTAssertNil(resolver.activeProfile(profiles: [p], manualOverride: .none,
            now: date("2024-06-25T18:00:00Z"), calendar: utcCalendar))
    }

    func testWeekendDisabled() {
        let p = profile(start: 900, end: 1700, days: .weekdays)
        XCTAssertNil(resolver.activeProfile(profiles: [p], manualOverride: .none,
            now: date("2024-06-29T10:00:00Z"), calendar: utcCalendar))
    }

    func testMidnightWrap() {
        let p = profile(start: 2100, end: 500, days: .everyday)
        XCTAssertEqual(resolver.activeProfile(profiles: [p], manualOverride: .none,
            now: date("2024-06-25T22:00:00Z"), calendar: utcCalendar)?.id, p.id) // evening
        XCTAssertEqual(resolver.activeProfile(profiles: [p], manualOverride: .none,
            now: date("2024-06-26T03:00:00Z"), calendar: utcCalendar)?.id, p.id) // morning
        XCTAssertNil(resolver.activeProfile(profiles: [p], manualOverride: .none,
            now: date("2024-06-26T12:00:00Z"), calendar: utcCalendar)) // midday
    }

    func testAllDayWindow() {
        let p = profile(start: 0, end: 0, days: .everyday)
        XCTAssertEqual(resolver.activeProfile(profiles: [p], manualOverride: .none,
            now: date("2024-06-25T03:00:00Z"), calendar: utcCalendar)?.id, p.id)
    }

    func testManualOnBeatsSchedule() {
        let p = profile(id: 2, scheduleEnabled: false, start: 0, end: 0)
        XCTAssertEqual(resolver.activeProfile(profiles: [p],
            manualOverride: .enabled(profileId: p.profileId, enabledUntilMs: nil),
            now: date("2024-06-25T10:00:00Z"), calendar: utcCalendar)?.id, p.id)
    }

    func testManualOnUntilExpires() {
        let p = profile(id: 2, scheduleEnabled: false, start: 0, end: 0)
        let now = date("2024-06-25T10:00:00Z")
        let until = now.ows_millisecondsSince1970 + 60_000
        XCTAssertEqual(resolver.activeProfile(profiles: [p],
            manualOverride: .enabled(profileId: p.profileId, enabledUntilMs: until),
            now: now, calendar: utcCalendar)?.id, p.id)
        XCTAssertNil(resolver.activeProfile(profiles: [p],
            manualOverride: .enabled(profileId: p.profileId, enabledUntilMs: until),
            now: date("2024-06-25T10:02:00Z"), calendar: utcCalendar))
    }

    func testManualDisabledSuppressesCurrentWindowOnly() {
        let p = profile(start: 900, end: 1700, days: .weekdays)
        let disabledAt = date("2024-06-25T09:30:00Z").ows_millisecondsSince1970
        XCTAssertNil(resolver.activeProfile(profiles: [p],
            manualOverride: .disabled(profileId: p.profileId, disabledAtMs: disabledAt),
            now: date("2024-06-25T10:00:00Z"), calendar: utcCalendar))
        XCTAssertEqual(resolver.activeProfile(profiles: [p],
            manualOverride: .disabled(profileId: p.profileId, disabledAtMs: disabledAt),
            now: date("2024-06-26T10:00:00Z"), calendar: utcCalendar)?.id, p.id)
    }
}
```

### Success Criteria:

#### Automated Verification:
- [ ] Resolver + override files present: `grep -n "struct NotificationProfileResolver\|enum NotificationProfileManualOverride" SignalServiceKit/Notifications/NotificationProfiles/*.swift`
- [ ] Memberwise init added: `grep -n "public init(\s*$\|public init(id: Int64" SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileRecord.swift`
- [ ] `NotificationProfileResolverTest` passes all 8 schedule/override permutations in the SignalServiceKit test target.

#### Manual Verification:
- [ ] An overnight schedule (e.g. 21:00–05:00) activates in the evening and the following morning, but not midday.
- [ ] "On until <time>" reverts to schedule resolution after the timestamp passes; "manually disabled" re-activates only at the next window.

## Phase 4: Manager + DI wiring

### Overview
Add `NotificationProfileManager` (wraps store + resolver + override KV; exposes create/update/`setSchedule`/`setAllowedMembers` plus the split per-message / per-call suppression decision `shouldAllowMessageNotification` / `shouldAllowCallNotification`) and register it on `DependenciesBridge` + `AppSetup`. Depends on Phases 2 and 3.

### Changes Required:

#### 1. SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileManager.swift
**File**: SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileManager.swift
**Changes**: NEW — the public manager façade + notifier decision.

```swift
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
```

#### 2. SignalServiceKit/Environment/DependenciesBridge.swift
**File**: SignalServiceKit/Environment/DependenciesBridge.swift
**Changes**: MODIFY — add `notificationProfileManager` property, init param, assignment (alongside `nicknameManager`).

```swift
// (a) Property — after `public let nicknameManager: any NicknameManager` (≈:146):
    public let notificationProfileManager: NotificationProfileManager

// (b) Init param — after `nicknameManager: any NicknameManager,` (≈:291):
        notificationProfileManager: NotificationProfileManager,

// (c) Assignment — after `self.nicknameManager = nicknameManager` (≈:435):
        self.notificationProfileManager = notificationProfileManager
```

#### 3. SignalServiceKit/Environment/AppSetup.swift
**File**: SignalServiceKit/Environment/AppSetup.swift
**Changes**: MODIFY — construct the store + manager and pass to the `DependenciesBridge(...)` call.

```swift
// (a) Construct — immediately after the `let nicknameManager = NicknameManagerImpl(...)` block (≈:348-352):
        let notificationProfileStore = NotificationProfileStore()
        let notificationProfileManager = NotificationProfileManager(
            store: notificationProfileStore,
            recipientDatabaseTable: recipientDatabaseTable,
            dateProvider: dateProvider,
        )

// (b) Pass into the DependenciesBridge(...) call — after `nicknameManager: nicknameManager,` (≈:1800):
            notificationProfileManager: notificationProfileManager,
```

### Success Criteria:

#### Automated Verification:
- [ ] DI wiring present (3 hits — property, param, assignment): `grep -n "notificationProfileManager" SignalServiceKit/Environment/DependenciesBridge.swift`
- [ ] Manager constructed + passed in AppSetup: `grep -n "NotificationProfileManager(\|notificationProfileManager: notificationProfileManager" SignalServiceKit/Environment/AppSetup.swift`
- [ ] Manager file present with the decision API: `grep -n "func shouldAllowMessageNotification\|func shouldAllowCallNotification\|func setSchedule\|func activeProfile" SignalServiceKit/Notifications/NotificationProfiles/NotificationProfileManager.swift`
- [ ] SignalServiceKit compiles (DI graph balanced — every bridge param has a matching argument).

#### Manual Verification:
- [ ] `DependenciesBridge.shared.notificationProfileManager.activeProfile(tx:)` returns the scheduled/manual active profile.
- [ ] Manual override round-trips through the `KeyValueStore` across app launches.

## Phase 5: Notifier suppression gate

### Overview
Hook the allow-list suppression into `canNotify` (and the sibling missed-call path) using `NotificationProfileManager.shouldAllowNotification`. Depends on Phase 4.

### Changes Required:

#### 1. SignalServiceKit/Notifications/NotificationPresenterImpl.swift
**File**: SignalServiceKit/Notifications/NotificationPresenterImpl.swift
**Changes**: MODIFY — add a `notificationProfileManager` accessor and a profile suppression check in `canNotify` + missed-call notify.

```swift
```

#### 2. SignalServiceKit/tests/Notifications/NotificationProfileSuppressionTest.swift
**File**: SignalServiceKit/tests/Notifications/NotificationProfileSuppressionTest.swift
**Changes**: NEW — allow-list / allowAllCalls / allowAllMentions decision permutations against the manager.

```swift
```

### Success Criteria:

#### Automated Verification:

#### Manual Verification:

## Phase 6: UI — profiles list + settings entry

### Overview
Add the profiles list screen (`OWSTableViewController2`) with add/edit/delete and a "Notification Profiles" disclosure row in notification settings. Depends on Phase 4.

### Changes Required:

#### 1. Signal/src/ViewControllers/AppSettings/Notifications/NotificationProfiles/NotificationProfilesListViewController.swift
**File**: Signal/src/ViewControllers/AppSettings/Notifications/NotificationProfiles/NotificationProfilesListViewController.swift
**Changes**: NEW — list of profiles + add row + delete; pushes the create/edit form.

```swift
```

#### 2. Signal/src/ViewControllers/AppSettings/Notifications/NotificationSettingsViewController.swift
**File**: Signal/src/ViewControllers/AppSettings/Notifications/NotificationSettingsViewController.swift
**Changes**: MODIFY — add a "Notification Profiles" disclosure row that pushes the list.

```swift
```

### Success Criteria:

#### Automated Verification:

#### Manual Verification:

## Phase 7: UI — create/edit form

### Overview
Add the create/edit form (`OWSTableViewController2`): name text field, emoji picker, color swatch palette, allow-all-calls/mentions toggles, schedule editing, and an allowed-members disclosure row. Depends on Phase 6.

### Changes Required:

#### 1. Signal/src/ViewControllers/AppSettings/Notifications/NotificationProfiles/NotificationProfileViewController.swift
**File**: Signal/src/ViewControllers/AppSettings/Notifications/NotificationProfiles/NotificationProfileViewController.swift
**Changes**: NEW — create/edit form with create vs edit modes.

```swift
```

### Success Criteria:

#### Automated Verification:

#### Manual Verification:

## Phase 8: UI — member picker + active-profile surface

### Overview
Add the allowed-members picker (`RecipientPickerContainerViewController`) for contacts + groups, persisting selections, and surface/toggle the active profile from the list. Depends on Phase 7.

### Changes Required:

#### 1. Signal/src/ViewControllers/AppSettings/Notifications/NotificationProfiles/NotificationProfileMembersViewController.swift
**File**: Signal/src/ViewControllers/AppSettings/Notifications/NotificationProfiles/NotificationProfileMembersViewController.swift
**Changes**: NEW — contacts + groups picker; persists allowed members; active-profile toggle in the list.

```swift
```

### Success Criteria:

#### Automated Verification:

#### Manual Verification:

## Ordering Constraints

- Phase 1 (schema) is the foundation — everything depends on it.
- Phase 2 (record + store) depends on Phase 1.
- Phase 3 (resolver) depends on Phase 2 (record type only); can run in parallel with the Store internals once the record exists.
- Phase 4 (manager + DI) depends on Phases 2 and 3.
- Phase 5 (notifier) and Phase 6 (UI list) both depend only on Phase 4 and can run in parallel.
- Phases 6 → 7 → 8 (UI) are sequential.

## Verification Notes

- **Dropped notifications risk**: an off-by-one in window/timezone/weekday math returns "suppress" too aggressively. Mitigation: exhaustive pure unit tests of `NotificationProfileResolver` (midnight-wrap `21:00–05:00`, all-day `00:00–00:00`, manual-on-beats-schedule, disabled-suppresses-only-current-window, on-forever sentinel) — Phase 3, before the gate is wired.
- **Forward-compat schema**: must store the 16-byte `id`, dual `recipientRowId`/`groupId` member columns, and reserved `storageServiceId`/`storageServiceProto` columns now, or Phase 2 sync forces a non-additive migration. Verify the migration creates these columns — Phase 1.
- **Recipient FK**: allowed-members must FK `model_SignalRecipient.id` `onDelete: .cascade` so a deleted recipient cascade-cleans. Assert with the `GRDBSchemaMigratorTest` recipient-FK pattern — Phase 1.
- **Migration is additive**: does NOT bump `grdbSchemaVersionLatest` (additive tables only). Verify the migration runs in `testSchemaMigrations`.
- **Notifier hot path**: the suppression check is one indexed recipient fetch + one join-table lookup per notify decision; must not decode all profiles per notify. Resolve the active profile + its allowed set, not the whole table — Phase 5.
- **Default values**: `allowAllCalls` defaults ON, `allowAllMentions` defaults OFF — verify in the create path and store defaults.

## Performance Considerations

- The notifier decision runs on every incoming-message notification. The manager resolves the active profile once (cheap: scan profiles + apply schedule math) and performs a single keyed lookup against the allowed-members join table for the sender's rowId / thread groupId. No launch-blocking migration (additive tables). Consider caching the resolved active profile within a single notify batch if profiling shows the resolution is hot.

## Migration Notes

- New empty tables; no data backfill. Override defaults to "none". Additive migration — no `grdbSchemaVersionLatest` bump, no rollback concern beyond the standard GRDB forward-only migration model.
- Phase 2 (sync) will add `storageServiceId`/`storageServiceProto` population and translate recipient rowId ↔ generated recipient id at the wire boundary; those columns are reserved here so that remains additive.

## Pattern References

- `SignalServiceKit/Calls/CallLinkRecord.swift:10-105` — record struct + manual Codable. `SignalServiceKit/Calls/CallLinkRecordStore.swift` — store CRUD surface.
- `SignalServiceKit/Storage/Database/GRDBSchemaMigrator.swift:6789-6845` (`createCallLinkTable`/`addCallLinkTable`), `:3350-3351` (`NicknameRecord` FK), `:7202-7218` (`AvatarDefaultColor` recipient FK + `groupId`).
- `SignalServiceKit/Environment/DependenciesBridge.swift:89/234/378`, `AppSetup.swift:799/1743` — DI registration.
- `SignalServiceKit/Notifications/NotificationPresenterImpl.swift:545` (`canNotify`), `:270-272` (dependency accessor convention).
- `SignalServiceKit/Contacts/RecipientDatabaseTable.swift` (`fetchAuthorRecipient`), `SignalServiceKit/Contacts/SignalRecipient/SignalRecipient.swift:43-44` (`id` rowId).
- UI: `Signal/src/ViewControllers/Wallpapers/ChatColorViewController.swift`, `…/AppSettings/Privacy/BlockListViewController.swift`, `…/AppSettings/Profile/ProfileNameViewController.swift`, `…/AppSettings/Notifications/NotificationSettingsViewController.swift:43`, `…/RecipientPicker/AddToBlockListViewController.swift`.

## Developer Context

- **Q (Data layer direction)**: Mirror `CallLinkRecord` (struct Codable + Store + DI registration) for the data layer? → **Follow CallLinkRecord** (`CallLinkRecord.swift:10`, `CallLinkRecordStore.swift`, `DependenciesBridge.swift:89/234/378`).
- **Q (UI stack)**: Build UI as UIKit `OWSTableViewController2` (no SwiftUI), matching all settings screens? → **Follow UIKit** (`ChatColorViewController`, `BlockListViewController`, `ProfileNameViewController`).
- **Q (UI scope)**: Foundation-only vs full UI in this plan? → **Include full UI** — list / create-edit / member picker as Phases 6-8.
- **Q (Schedule storage)**: Inline columns vs separate table? → **Inline on profile row** + `scheduleDaysMask` bitmask; only allowed_members is a join table (2 tables). Mirrors `AvatarDefaultColor`.
- **Q (Color)**: Picker approach (store raw UInt32 regardless)? → **Fixed swatch palette**; store raw `0xAARRGGBB`. Free-form editing deferred.

## Plan History

- Phase 1: GRDB schema + migration — approved as generated
- Phase 2: Record + Store — approved as generated
- Phase 3: Resolution engine + manual override — approved as generated
- Phase 4: Manager + DI wiring — approved as generated (added `setSchedule`; decision split into message/call variants; Desired End State + Overview prose realigned)
- Phase 5: Notifier suppression gate — pending
- Phase 6: UI — profiles list + settings entry — pending
- Phase 7: UI — create/edit form — pending
- Phase 8: UI — member picker + active-profile surface — pending

## References

- Parent solutions artifact: `.rpiv/artifacts/solutions/2026-06-24_13-07-33_notification-profiles-ios.md`
- `SignalServiceKit/Protos/Backups/Backup.proto:1420-1443` — iOS-side `NotificationProfile` field list (Phase 2 wire format reference).
- Android `StorageService.proto` — `NotificationProfile` fields 1–13, `ManifestRecord` type 9, `AccountRecord` 44/45 (Phase 2).
- Templates: `CallLinkRecord.swift`, `CallLinkRecordStore.swift`, `StorageServiceProto+Sync.swift:2237` (Phase 2 updater).
