---
date: 2026-06-24T13:07:33-0700
author: Tim Vergenz
commit: 4a369b6639
branch: main
repository: Signal-iOS
topic: "Notification Profiles on Signal-iOS"
confidence: high
complexity: high
status: ready
verdict: pass
tags: [solutions, notifications, storage-service, grdb, notification-profiles]
last_updated: 2026-06-24T13:07:33-0700
last_updated_by: Tim Vergenz
---

# Solution Analysis: Notification Profiles on Signal-iOS

**Date**: 2026-06-24T13:07:33-0700
**Author**: Tim Vergenz
**Commit**: 4a369b6639
**Branch**: main
**Repository**: Signal-iOS

## Research Question

How should we implement Notification Profiles on Signal-iOS? The feature already ships on Signal-Desktop (beta 7.76, ~Oct 2025) and Signal-Android (since late 2021), and iOS does not have it yet.

## Summary

**Problem**: Bring Notification Profiles — user-defined profiles (name, emoji, color) that suppress notifications except from an allowed contact/group list, with allow-all-calls / allow-all-mentions toggles, manual on/off, and a recurring weekly schedule — to iOS, ideally with cross-device sync to match the other platforms.

**Recommended**: **Option 3 — GRDB now, sync deferred**, explicitly structured as **Phase 1 of the full-parity end state** (Option 1). Ship a properly-modeled local feature (GRDB tables + notifier filter + scheduling engine + UI), then bolt on the Storage Service sync record + `AccountRecord` manual-override as a clean Phase 2 that reads from the same store.

**Effort**: High overall (~700–1000 LOC + UI), but split into a lower-risk Phase 1 (~3 new files, ~3 modified, several hundred LOC) and a Phase 2 that isolates the interop-critical proto/manifest work.

**Confidence**: High — every persisted piece has a near-1:1 iOS template (`CallLinkRecord`), the wire format is fully specified by Android/Desktop, and the iOS `Backup.proto` already pins the exact field list.

## Problem Statement

**Requirements:**
- Create/edit/delete profiles: name, emoji, color (`0xAARRGGBB`), allow-all-calls (default ON), allow-all-mentions (default OFF), allowed members (contacts + groups).
- Weekly schedule: enabled flag, start/end time (HHMM int), days-of-week (1=MON…7=SUN).
- Manual on/off override: "on", "on until <time>", and "manually disabled this schedule window".
- At notification-display time, suppress notifications from senders not in the active profile's allow-list, with rescue paths for calls (`allowAllCalls`) and self-mentions/quotes (`allowAllMentions`).
- (Strongly desired) Cross-device sync via Storage Service, interoperable with Android/Desktop.

**Constraints (hard — must respect):**
- **Wire-format interop**: the Storage Service record MUST use the same field numbers as Android/Desktop — `ManifestRecord.Key.Type.NOTIFICATION_PROFILE = 9`, `StorageRecord` oneof `notificationProfile = 9`, and `AccountRecord` manual-override fields `44` & `45`. The iOS proto already reserves these (`StorageService.proto:281` comment "// 44 and 45 related to notification profiles"). Using the free slot `6` compiles cleanly but silently breaks interop.
- **Member-reference convention**: iOS `Backup.proto:1438` models `allowedMembers` as **generated recipient IDs** ("generated recipient id for allowed groups and contacts"), not embedded ACI strings.
- **Forward-compat**: preserve unknown proto fields (`storageServiceProto` blob) so older clients don't drop newer fields — matches Android's `serializedUnknowns`.
- **Notifier hot path**: the suppression check runs on every incoming-message notification decision; must not introduce a launch-blocking migration or an expensive per-notify decode.

**Soft constraints (should consider):**
- Manual override is **account-scoped** (single `AccountRecord` field), not per-profile.
- Conflict resolution rule for the sync record: deleted-beats-undeleted; earlier-deletion-beats-later; else remote wins.
- Active-profile resolution: manual-on beats schedule; `manuallyDisabledAt` suppresses only the *current* schedule window; "on forever" is a sentinel timestamp.

**Success criteria:**
- A user can create a profile with a schedule and allowed members; when active, non-allowed senders are silenced and allowed senders / calls / self-mentions still notify.
- (End state) Profiles + manual override sync to Android/Desktop and back without data loss.

## Current State

**Existing implementation:** None — greenfield. No `NotificationProfile` code exists in iOS; the only adjacent hook is the per-conversation **mute** feature, which is the closest precedent.

**Relevant patterns:**
- **Storage Service record template** — `CallLinkRecord`: model `SignalServiceKit/Calls/CallLinkRecord.swift:10` (`databaseTableName :11`, manual `encode`/`init(from:)` `:68-105`), store `CallLinkRecordStore.swift` (fetch/insert/update/fetchAll), updater `StorageServiceProto+Sync.swift:2237` (`StorageServiceCallLinkRecordUpdater`, `buildStorageItem :2256`, `buildRecord :2261`, `mergeRecord :2292`). Used as a full end-to-end template for one synced record type.
- **GRDB recipient-FK join table** — `NicknameRecord` (`GRDBSchemaMigrator.swift:3350-3351`) and `AvatarDefaultColor` (`:7207-7214`) both `.references("model_SignalRecipient", column: "id", onDelete: .cascade)`. Proves the allowed-members join pattern; `AvatarDefaultColor.groupId :7215` shows the group-vs-contact dual-reference idiom.
- **KeyValueStore Codable-array blob** — `EarlyMessageManager` round-trips arrays (`getCodableValue ... ?? []` at `EarlyMessageManager.swift:208`, `setCodable :227`); `ExternalPendingDonationStore.swift:60-98` is a clean per-feature store template.
- **Mute suppression (closest behavioral precedent)** — `NotificationPresenterImpl.canNotify(...) ~:545-602`, `isThreadMuted :542` reading `ThreadAssociatedData.fetchOrDefault(...).isMuted` (`ThreadAssociatedData.swift:26`). Mute even has the group-mention exception (`:655-680`) that mirrors `allowAllMentions`.
- **Migration pattern** — `GRDBSchemaMigrator.swift`: `MigrationId` enum `:73`, `registerMigration(.addCallLinkTable) :4077`, table-create helpers `:6789-6845`. Additive tables don't bump `grdbSchemaVersionLatest :465`.

**Integration points:**
- `SignalServiceKit/Notifications/NotificationPresenterImpl.swift:545` (`canNotify`) — the single per-incoming-message suppression gate; plus sibling `guard !isThreadMuted(...)` sites for reactions/poll/etc. (`:651, :714, :979, :1041, :1451`).
- `SignalServiceKit/Protos/Specifications/StorageService.proto` — `StorageRecord` oneof (lines ~72-81, field 6 free), `ManifestRecord.Key.Type` (~49-58, `CALL_LINK=7`), `AccountRecord` 44/45 reserved (`:281`).
- `SignalServiceKit/StorageService/StorageServiceManager.swift` — `mergeItems :1844`, `isKnownKeyType :1920`, `buildCallLinkUpdater :2268`, `PendingMutations :706`, State maps `~2377-2391`, `allIdentifiers`.
- `SignalServiceKit/StorageService/StorageService.swift` — `StorageItem` init `:170`, typed `callLinkRecord` accessor `:131`, `StorageIdentifier.generate :58`.
- `Scripts/protos/ProtoWrappers.py` — regenerates BOTH `StorageService.pb.swift` (raw) and `StorageServiceProto.swift` (hand-wrapper) from the `.proto`.

## Solution Options

### Option 1: Full Android-parity (GRDB + Storage Service sync from day one)

**How it works:**
Implement everything at once — three GRDB tables (profile / schedule / allowed-members join), a new Storage Service record type `9`, `AccountRecord` manual-override fields `44`/`45`, the notifier suppression gate, and the active-profile resolution engine. Full interoperable cross-device sync on first ship.

**Pros:**
- Feature-complete and interoperable immediately; matches Android/Desktop behavior including sync.
- 4 of 5 pieces have a near-1:1 iOS template (`CallLinkRecord` for the record/store/updater; `backupTier` field-add at `StorageServiceProto+Sync.swift:1440-1448` for the AccountRecord change; mute gate for the notifier hook).
- No data backfill (new empty tables; override defaults to unset).

**Cons:**
- **Concentrates all risk into one change** touching the proto contract, the storage-sync state machine (`mergeItems`, `isKnownKeyType`, State maps, `allIdentifiers`, `PendingMutations`), the single most central synced record (`AccountRecord`), the migrator, AND the notifier hot path simultaneously.
- **Interop landmine**: a wrong field number (e.g. the compiler-legal `6`) silently corrupts Android/Desktop interop — local tests cannot detect cross-platform disagreement.
- **Dual proto regen**: both `StorageService.pb.swift` and the ~125-LOC-per-record hand-wrapper in `StorageServiceProto.swift` (`:4267-4392` for CallLink) must regenerate consistently; a partial regen yields a silently-dropped oneof arm.
- **Test surface mostly absent**: there is no existing `buildRecord`→`mergeRecord` round-trip test, no `StorageServiceManagerTest`, no real `canNotify` unit test — a grep for `buildRecord|mergeRecord` in `tests/` returns zero hits. The two highest-value tests must be authored from scratch.

**Complexity:** High (~700–1000 LOC hand-written + large generated diff)
- Files to create: ~5–7 (record model, store, record-updater, resolution engine, applier/observer; 3 tables).
- Files to modify: ~6 (proto + 2 generated, `StorageService.swift`, `StorageServiceManager.swift` ≥6 sites, `StorageServiceProto+Sync.swift`, `GRDBSchemaMigrator.swift`, `NotificationPresenterImpl.swift`).
- Risk level: High (broad simultaneous seam exposure + invisible interop failure mode).

### Option 2: Local-only first (KeyValueStore Codable blob, no sync)

**How it works:**
Store the whole profiles list (incl. manual-override state) as a `Codable` blob in a dedicated `KeyValueStore`-backed store (Preferences pattern). No `.proto` changes, no new Storage Service record, no `AccountRecord` changes, no GRDB migration. Same notifier gate + resolution engine, reading the active profile from the store via the existing `DBReadTransaction`.

**Pros:**
- **Smallest build cost** — ~1–2 new files (~150–250 LOC), 1 core modified file (`canNotify`) + UI. Textbook iOS settings-store shape with many templates (`ExternalPendingDonationStore.swift:60-98`, `OWSDeviceStore.swift:94/110`).
- Lowest immediate integration risk — no proto, no manifest merge, no migration. KV access is serialized by the DB layer.
- Resolution engine + suppression hook are **fully reusable** if sync is added later.

**Cons:**
- **No cross-device sync** — a real UX gap for a feature users expect to sync (Desktop/Android both sync it).
- **Diverges from project member-reference convention**: a `[SignalServiceAddress]` blob persists ACI strings (`SignalServiceAddress.encode → serviceIdUppercaseString`), whereas `Backup.proto:1438` uses generated recipient IDs. Adding sync later forces an ACI↔recipient-id remapping.
- **Recipient identity drift / no referential integrity**: no FK, so a deleted/re-registered recipient leaves stale blob entries that never cascade-clean.
- **Future-sync debt**: a single monolithic `[NotificationProfile]` blob has no per-record identity or dirty-tracking; to sync you must split it into per-`id` records, add pending-update tracking, add the record type + proto regen, and write a merge resolver. (Mitigable by including a stable 16-byte `id` per profile in v1.)

**Complexity:** Low now / Moderate future debt (~150–250 LOC)
- Files to create: ~1–2. Files to modify: ~1 core + UI. Risk level: Low now, but reorders + adds rework later.

### Option 3: GRDB now, sync deferred (recommended — Phase 1 of Option 1)

**How it works:**
Build the proper local GRDB data model now — profile + schedule + allowed-members join, modeled on `CallLinkRecord`/`CallLinkRecordStore`, with the allowed-members join FK'ing `model_SignalRecipient` (and a nullable `groupId` column for group members). Store the stable 16-byte profile `id` and reserve `storageServiceId`/`storageServiceProto` columns from the start. Hook suppression into `canNotify`; compute active-profile resolution locally; store manual override locally for now. **Defer** the Storage Service record type + `AccountRecord` change to a clean Phase 2 that reads from the same store.

**Pros:**
- **Lowest risk that still produces a correctly-modeled feature** — never enters the manifest-merge path in v1, so zero risk to remote reconciliation (`isKnownKeyType`, the updater builders, `AccountRecord` all untouched).
- **Work is reused, not wasted**: the later `StorageServiceNotificationProfileRecordUpdater` reads/writes exactly this `NotificationProfileStore` — mirroring how `StorageServiceCallLinkRecordUpdater` holds `callLinkStore` and calls `fetch`/`fetchOrInsert`/`update` (`StorageServiceProto+Sync.swift:2241,2271,2300,2313`).
- **Near-exact precedent** for every local piece: store/model = `CallLinkRecord` (`CallLinkRecordStore` has the full fetch/insert/update/fetchAll/deleteIfPossible surface); join table = `NicknameRecord`/`AvatarDefaultColor`; DI = one-line mirror of `callLinkStore` (`DependenciesBridge.swift:89/234/378`).
- **Strong test precedent** for everything except the (pure, easily unit-tested) scheduling engine: migration test (`GRDBSchemaMigratorTest.swift:746-769` even shows the recipient-FK assertion), store CRUD (`CallRecordStoreTest.swift`), notifier branch (existing mute/mention permutations in `canNotify`).
- Aligns with the project member-reference convention (recipient IDs, not ACI strings), avoiding Option 2's remapping debt.

**Cons:**
- **Total program cost is unchanged** — sync work is reordered, not reduced; Phase 2 still needs the proto + manifest wiring + `AccountRecord` change.
- **Forward-compat schema traps** that, if mis-modeled now, force a *non-additive* migration later: (a) must store the stable 16-byte `id`; (b) must model group members (nullable `recipientRowId` FK + `groupId` blob) not just contacts; (c) the local FK keys on `model_SignalRecipient.id` (autoincrement rowId) while the wire format uses generated recipient IDs — Phase 2 must translate at the boundary.
- Ships without sync in v1 (same UX gap as Option 2, but with a clean upgrade path).

**Complexity:** Medium now / High end-to-end (~several hundred LOC now)
- Files to create: ~3 (record model, store, optional join record). Files to modify: ~3 (`GRDBSchemaMigrator.swift`, `DependenciesBridge.swift`, `NotificationPresenterImpl.swift`) + UI.
- Risk level: Low–Medium (contained seams; main risk is forward-compat schema design).

## Comparison

| Criteria | Option 1 (Full parity) | Option 2 (Local blob) | Option 3 (GRDB, sync deferred) |
|----------|------------------------|-----------------------|--------------------------------|
| Complexity (now) | H | L | M |
| Complexity (end-to-end) | H | M+ | H |
| Codebase fit | H | M | H |
| Integration risk | H | L (now) | L–M |
| Cross-device sync in v1 | Yes | No | No |
| Member-reference convention | Matches | Diverges (ACI strings) | Matches (recipient IDs) |
| Future-sync rework | n/a | Moderate (reshape blob) | Minimal (reused) |
| Test precedent | Weak (2 critical gaps) | Good | Good (engine only greenfield) |

## Recommendation

**Selected:** Option 3 — GRDB now, sync deferred, executed as **Phase 1 of the Option 1 end state**.

**Rationale:**
- It delivers a correctly-modeled, usable feature while isolating the interop-critical proto/manifest work (the one place a defect is invisible to local tests) into its own later phase — `isKnownKeyType :1920`, the updaters, and `AccountRecord` stay untouched in v1.
- The local work is **reused, not thrown away**: Phase 2's record-updater reads from the same `NotificationProfileStore`, exactly as `StorageServiceCallLinkRecordUpdater` reads from `callLinkStore` (`StorageServiceProto+Sync.swift:2241+`).
- It matches the project's recipient-ID member-reference convention (`Backup.proto:1438`), avoiding Option 2's ACI↔ID remapping debt and stale-reference risk.
- Every local piece has a near-1:1 template and an existing test pattern; only the resolution engine is greenfield, and it's pure logic that's the cheapest thing to unit-test.

**Why not alternatives:**
- **Option 1**: correct end state, but landing the proto contract, manifest state machine, `AccountRecord`, migrator, and notifier hot path in one change maximizes blast radius and exposes the silent interop landmine with the weakest test scaffold. Better to reach the same destination in two phases.
- **Option 2**: cheapest now, but diverges from the member-reference convention, has no referential integrity, and forces a blob-reshape + remapping to ever sync — paying twice for the storage layer.

**Trade-offs:**
- Accepting **no cross-device sync in v1** in exchange for a dramatically de-risked, reviewable first landing and a clean upgrade path.
- Accepting **unchanged total program cost** (work reordered) in exchange for isolating the highest-risk change.

**Implementation approach:**
1. **Phase 1 (this option):**
   1. GRDB schema — `notification_profile`, `notification_profile_schedule`, `notification_profile_allowed_members` (FK `model_SignalRecipient.id` `onDelete: .cascade` + nullable `groupId`); include stable 16-byte `id` + reserved `storageServiceId`/`storageServiceProto` columns. Mirror `addCallLinkTable` (`GRDBSchemaMigrator.swift:6789-6845`, register `:4077`, `MigrationId :73`).
   2. `NotificationProfileRecord` model + `NotificationProfileStore` (fetch/insert/update/fetchAll) — mirror `CallLinkRecord.swift` / `CallLinkRecordStore.swift`; register in `DependenciesBridge.swift:89/234/378`.
   3. Active-profile **resolution engine** (pure) — manual-on beats schedule; `manuallyDisabledAt` suppresses only the current window; "on forever" sentinel; HHMM/day-of-week math with midnight-wrap handling.
   4. Notifier **suppression gate** in `canNotify` (`NotificationPresenterImpl.swift:545`) + sibling `isThreadMuted` guard sites — allow-list check with `allowAllCalls` / `allowAllMentions` rescue, mirroring the mute group-mention exception.
   5. UI — profile create/edit/list + active-profile chip (Signal app target).
2. **Phase 2 (later — Option 1's sync layer):** add `NotificationProfile` to `StorageService.proto` with `NOTIFICATION_PROFILE = 9` / oneof `notificationProfile = 9` + `AccountRecord` 44/45; regenerate both proto files via `Scripts/protos/ProtoWrappers.py`; add `StorageServiceNotificationProfileRecordUpdater` (mirror `:2237`); wire `StorageServiceManager` (`buildNotificationProfileUpdater`, `mergeItems`, `isKnownKeyType`, State maps, `allIdentifiers`, `PendingMutations`); add the `AccountRecord` manual-override; translate rowId↔generated-recipient-id at the boundary.

**Integration points:**
- `GRDBSchemaMigrator.swift:73 / :4077 / :6789` — new migration + tables (Phase 1).
- `DependenciesBridge.swift:89/234/378` — register `notificationProfileStore` (Phase 1).
- `NotificationPresenterImpl.swift:545` (`canNotify`) + guard sites `:651,:714,:979,:1041,:1451` — suppression (Phase 1).
- `StorageService.proto:72 / ~49 / :281` — record `9`, manifest `9`, AccountRecord 44/45 (Phase 2).
- `StorageServiceManager.swift:1844 / :1920 / :2268 / :706 / ~2377-2391` — sync wiring (Phase 2).

**Patterns to follow:**
- Record + store: `SignalServiceKit/Calls/CallLinkRecord.swift:10`, `CallLinkRecordStore.swift`.
- Join FK: `GRDBSchemaMigrator.swift:3350-3351` (`NicknameRecord`), `:7207-7215` (`AvatarDefaultColor`, incl. `groupId`).
- Notifier gate: `NotificationPresenterImpl.swift` mute logic `:550-680`.
- Sync record (Phase 2): `StorageServiceProto+Sync.swift:2237` (`StorageServiceCallLinkRecordUpdater`); field-add `:1440-1448` (`backupTier`).

**Risks:**
- *Forward-compat schema*: mis-modeling members (contact-only) or omitting the stable `id` → non-additive migration later. **Mitigation**: store 16-byte `id` + dual `recipientRowId`/`groupId` member columns + reserved storage-service columns in Phase 1.
- *Dropped notifications*: an off-by-one in window/timezone/weekday math returns "suppress" too aggressively. **Mitigation**: exhaustive pure unit tests of the resolution engine before wiring the gate.
- *Interop (Phase 2)*: wrong field number compiles but breaks Android/Desktop. **Mitigation**: assert field numbers `9`/`9`/`44`/`45` in code review against the Android `StorageService.proto`; add a build→encode→decode→merge round-trip test (note: cannot verify cross-platform agreement locally — irreducible gap, so review the numbers explicitly).

## Scope Boundaries
- **Building (Phase 1)**: local profiles CRUD, schedule, manual override, notifier suppression, active-profile chip/UI.
- **Building (Phase 2)**: Storage Service sync + `AccountRecord` manual-override sync + `notificationProfileSyncDisabled` toggle.
- **NOT doing**: live incoming-call ring suppression beyond the missed-call notification path is a separate enforcement point (Android does it in the WebRTC/CallKit layer) — flag for a follow-up; the message/missed-call notification path is in scope.

## Testing Strategy

**Unit tests:**
- Resolution engine (pure): schedule coverage incl. midnight-wrap (`21:00–05:00`), all-day (`00:00–00:00`), manual-on-beats-schedule, `manuallyDisabledAt` suppresses only current window, "on forever" sentinel. (No template — greenfield, but pure.)
- `NotificationProfileStore` CRUD round-trip — model on `CallRecordStoreTest.swift` / `InMemoryDB()`.
- Notifier branch in `canNotify` — allow-list match, `allowAllCalls`, `allowAllMentions` self-mention/quote rescue — model on existing mute/mention permutations (`:550-567`).

**Integration tests:**
- GRDB migration end-to-end + recipient-FK populated rows — `GRDBSchemaMigratorTest.swift:746-769` (`testSchemaMigrations` runs all migrations).
- (Phase 2) `buildRecord`→encode→decode→`mergeRecord` round-trip with field numbers asserted; conflict-resolution (deleted-beats-undeleted) — **no existing template, author new**.

**Manual verification:**
- [ ] Create profile with schedule; verify activation at start time, deactivation at end time.
- [ ] Allowed sender notifies while non-allowed sender is silenced during active profile.
- [ ] `allowAllCalls` lets a non-allowed caller's missed-call notify; `allowAllMentions` lets a self-mention in a non-allowed group notify.
- [ ] Manual "on until time" expires correctly; "manually disabled" re-activates only at the next schedule window.
- [ ] (Phase 2) Profile created on iOS appears on Android/Desktop and vice versa; manual override syncs.

## Open Questions

**Resolved during research:**
- *What's the wire format?* — Fully specified by Android `StorageService.proto` (`NotificationProfile` fields 1–13) + `AccountRecord.NotificationProfileManualOverride` (44) + `notificationProfileSyncDisabled` (45); iOS `Backup.proto:1420-1443` already pins the field list.
- *Does the iOS proto have the record?* — No. Field numbers 44/45 are reserved-by-comment (`StorageService.proto:281`); the record type does not exist yet.
- *How are members referenced?* — Generated recipient IDs (`Backup.proto:1438`), not ACI strings.
- *Where's the notifier choke point?* — `NotificationPresenterImpl.canNotify:545` (per-message), with `notifyViaPresenter:1660` as the universal funnel (less context).
- *What's the best record template?* — `CallLinkRecord` end-to-end (`CallLinkRecord.swift` → `CallLinkRecordStore` → `StorageServiceCallLinkRecordUpdater:2237`).

**Requires user input:**
- *Color mapping* — iOS has no `AvatarColor` enum identical to Android's; decide an iOS color mapping but preserve the raw `0xAARRGGBB` for round-trip. Default Android color is `A210`.
- *Phase split confirmation* — is shipping v1 without sync acceptable, or must sync land in the first release (→ Option 1)?

**Blockers:**
- None for Phase 1. Phase 2's only irreducible risk is the inability to verify cross-platform field agreement from iOS tests alone — mitigated by explicit code-review against the Android proto.

## References

- Android `StorageService.proto` — `NotificationProfile` (fields 1–13), `ManifestRecord` type 9, `AccountRecord` 44/45.
- Android `NotificationProfiles.kt` / `NotificationProfileSchedule.kt` — active-profile resolution + schedule math.
- Android `NotificationProfileRecordProcessor.kt` — merge/validation (deleted-beats-undeleted).
- Android `NotificationStateProvider.kt` — display-time `PROFILE_FILTERED` logic.
- `SignalServiceKit/Protos/Backups/Backup.proto:1420-1443` — iOS-side field list already specified.
- `SignalServiceKit/Calls/CallLinkRecord.swift:10`, `CallLinkRecordStore.swift`, `StorageServiceProto+Sync.swift:2237` — record template.
- `SignalServiceKit/Notifications/NotificationPresenterImpl.swift:545` — notifier gate; `ThreadAssociatedData.swift:26` — mute precedent.
- `SignalServiceKit/Storage/Database/GRDBSchemaMigrator.swift:3350-3351,:6789-6845` — migration + join-FK patterns.
- [Signal-Desktop Notification Profiles launch (aboutsignal.com)](https://aboutsignal.com/news/signal-desktop-introduces-notification-profiles/)
- [Signal Support — In-App Notification Options](https://support.signal.org/hc/en-us/articles/360043273491-In-App-Notification-Options)
