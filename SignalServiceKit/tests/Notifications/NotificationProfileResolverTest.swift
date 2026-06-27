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
