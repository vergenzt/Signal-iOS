//
// Copyright 2026 Signal Messenger, LLC
// SPDX-License-Identifier: AGPL-3.0-only
//

import XCTest
@testable import SignalServiceKit

final class NotificationProfileSuppressionTest: XCTestCase {
    private var inMemoryDB: InMemoryDB!
    private var store: NotificationProfileStore!
    private var manager: NotificationProfileManager!

    override func setUp() {
        inMemoryDB = InMemoryDB()
        store = NotificationProfileStore()
        manager = NotificationProfileManager(
            store: store,
            recipientDatabaseTable: RecipientDatabaseTable(),
            dateProvider: { Date() },
        )
    }

    private func makeProfileId() -> Data { Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }) }

    @discardableResult
    private func makeActiveProfile(allowAllCalls: Bool, allowAllMentions: Bool, tx: DBWriteTransaction) -> NotificationProfileRecord {
        let p = store.insert(profileId: makeProfileId(), name: "P", emoji: nil, color: 0,
                             createdAtMs: 0, allowAllCalls: allowAllCalls, allowAllMentions: allowAllMentions, tx: tx)
        manager.setManualOverride(.enabled(profileId: p.profileId, enabledUntilMs: nil), tx: tx)
        return p
    }

    func testNoActiveProfileAllowsEverything() {
        let groupThread = TSGroupThread.forUnitTest(groupId: Data(repeating: 1, count: 32))
        inMemoryDB.read { tx in
            XCTAssertTrue(manager.shouldAllowCallNotification(thread: groupThread, tx: tx))
        }
    }

    func testCallAllowedByAllowAllCalls() {
        let groupThread = TSGroupThread.forUnitTest(groupId: Data(repeating: 2, count: 32))
        inMemoryDB.write { tx in _ = makeActiveProfile(allowAllCalls: true, allowAllMentions: false, tx: tx) }
        inMemoryDB.read { tx in
            XCTAssertTrue(manager.shouldAllowCallNotification(thread: groupThread, tx: tx))
        }
    }

    func testCallSuppressedWhenGroupNotAllowed() {
        let groupThread = TSGroupThread.forUnitTest(groupId: Data(repeating: 3, count: 32))
        inMemoryDB.write { tx in _ = makeActiveProfile(allowAllCalls: false, allowAllMentions: false, tx: tx) }
        inMemoryDB.read { tx in
            XCTAssertFalse(manager.shouldAllowCallNotification(thread: groupThread, tx: tx))
        }
    }

    func testCallAllowedWhenGroupIsAllowed() {
        let groupId = Data(repeating: 4, count: 32)
        let groupThread = TSGroupThread.forUnitTest(groupId: groupId)
        inMemoryDB.write { tx in
            let p = makeActiveProfile(allowAllCalls: false, allowAllMentions: false, tx: tx)
            store.addAllowedGroup(profileRowId: p.id, groupId: groupId, tx: tx)
        }
        inMemoryDB.read { tx in
            XCTAssertTrue(manager.shouldAllowCallNotification(thread: groupThread, tx: tx))
        }
    }

    func testMessageSuppressedThenRescuedByMention() {
        let groupId = Data(repeating: 5, count: 32)
        let groupThread = TSGroupThread.forUnitTest(groupId: groupId)
        let message = TSIncomingMessageBuilder.withDefaultValues(thread: groupThread).build()
        inMemoryDB.write { tx in _ = makeActiveProfile(allowAllCalls: false, allowAllMentions: true, tx: tx) }
        inMemoryDB.read { tx in
            XCTAssertFalse(manager.shouldAllowMessageNotification(
                incomingMessage: message, thread: groupThread, isSelfMentionedOrQuoted: false, tx: tx))
            XCTAssertTrue(manager.shouldAllowMessageNotification(
                incomingMessage: message, thread: groupThread, isSelfMentionedOrQuoted: true, tx: tx))
        }
    }
}
