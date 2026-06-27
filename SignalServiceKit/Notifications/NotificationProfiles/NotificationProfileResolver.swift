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
