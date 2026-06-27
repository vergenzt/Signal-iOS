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
