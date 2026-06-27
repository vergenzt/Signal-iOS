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
