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
            store.insert(profileId: profileId, name: "Work", emoji: "💼", color: 0xFFEE5C4C,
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
