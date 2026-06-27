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

    /// In-memory initializer for constructing a record outside the database
    /// (tests; building a record before persisting).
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
