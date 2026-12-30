#if os(iOS)
import Foundation
import HealthKit
import WhoopProtocol
import CoreLocation
import UIKit
import WhoopStore
import StrandAnalytics
import StrandImport

/// Two-way Apple Health bridge for the iOS app.
///
/// iOS has HealthKit (macOS does not), so the iOS target can do far more than parse a static export:
/// it reads the user's own Health data live and maps it onto the **same** `WhoopStore` rows the
/// macOS importer produces (under the `apple-health` source id), and it writes NOOP-computed metrics
/// back into Apple Health. Everything stays on-device and strictly opt-in.
@MainActor
final class HealthKitBridge: ObservableObject {

    enum AuthState: Equatable {
        case unknown, unavailable, denied, authorized
        /// The build can't talk to HealthKit at all: it was re-signed (free Apple ID / AltStore /
        /// Sideloadly) WITHOUT the `com.apple.developer.healthkit` entitlement, so the framework is
        /// present but the app can never read/write Health and can never appear under
        /// Settings › Health › Data Access & Devices. Distinct from `.denied` (entitled build, user
        /// said no) and `.unavailable` (no HealthKit hardware) so the UI can route to the honest
        /// file/Shortcuts import path instead of giving impossible Settings instructions (#348).
        case entitlementMissing
    }

    @Published private(set) var auth: AuthState = .unknown
    @Published private(set) var lastSync: Date?
    @Published private(set) var syncing = false
    /// Coalesces a fresh-data notification that arrives while another HealthKit pass owns the bridge.
    /// Without this, a strap offload finishing during the foreground read/write pass was deferred until
    /// the next app open even though the newly-banked rows were already available locally.
    private var writeBackPending = false
    /// Result handed to `syncAndWait` callers that joined the currently running full sync pass.
    private struct SyncPassResult {
        let outcome: HealthSyncOutcome
        let repositoryPublished: Bool
    }
    /// A `syncAndWait` waiter tagged with the day window it requires.
    private struct SyncWaiter {
        let days: Int
        let continuation: CheckedContinuation<SyncPassResult, Never>
    }
    /// Waiters from `syncAndWait` that joined or need a full sync pass.
    private var syncWaiters: [SyncWaiter] = []
    /// Waiters for a non-sync pass (write-back / cleanup) to release `syncing` so they can start a sync.
    private var passEndWaiters: [CheckedContinuation<Void, Never>] = []
    /// True only while `syncing` is owned by a full read/write sync pass (so `syncAndWait` can join it).
    private var syncingFullPass = false
    /// Outcome of the full sync pass currently owning `syncing`, captured before `finishHealthPass`.
    private var inFlightSyncResult: SyncPassResult?
    /// Day window of the full sync pass currently owning `syncing`.
    private var inFlightSyncDays = 0
    /// Max days needed by waiters the in-flight pass does not cover; drives one covering follow-up.
    private var pendingSyncFollowUpDays = 0
    private var syncFollowUpTaskScheduled = false
    /// Set when an observer wake needs one more sync after the pass that owns the bridge finishes;
    /// a burst of wakes during that pass collapses into a single follow-up pass.
    private var observerSyncPending = false
    private var observerSyncPendingDays = 0
    /// How many days the last COMPLETED sync covered, so an observer wake can tell whether a sync that
    /// just ran already read its window. Paired with `lastSync` (the time) and `lastSyncCutoff` (the
    /// query end). Reset to 0 by a failed sync, so a failure never lets a later wake be skipped on the
    /// strength of it.
    private var lastSyncDays = 0
    /// Query cutoff (`end`) of the last SUCCESSFUL sync's reads. Completion time alone does not prove
    /// coverage: a sync that started before a wake finished after it but never queried the new sample.
    private var lastSyncCutoff: Date?
    /// Timestamp of the last completed 30-day full sync in this session. Warm automatic foreground
    /// resumes after this only need an incremental 3-day window instead of re-reading 30 full days.
    private var lastFull30DaySync: Date?
    /// Per-writer fingerprints so repeated write-backs skip HealthKit delete+save churn when NOOP's
    /// outgoing data has not changed.
    private var lastVitalsWriteFingerprint: String?
    private var lastSleepWriteFingerprint: String?
    private var lastWorkoutsWriteFingerprint: String?
    /// Session caches avoiding N+1 HealthKit route/HR/step queries for already-settled workouts.
    private var checkedWorkoutRouteUUIDs: Set<UUID> = []
    private var checkedWorkoutHRUUIDs: Set<UUID> = []
    private var settledAppleWorkoutsByUUID: [UUID: WorkoutRow] = [:]
    /// The most recent failure surfaced by `sync` / `writeBack`. Cleared on a successful run. UI binds
    /// here so an Apple Health auth revoke, quota hit, or invalid sample is visible instead of silent.
    @Published private(set) var lastError: String?

    private let store = HKHealthStore()
    private let repo: Repository
    /// Source id imported HealthKit data lands under (matches `AppModel.appleDeviceId`).
    private let appleDeviceId: String
    /// NOOP's own strap-derived source id, read back when writing into Health.
    private let noopDeviceId: String
    /// NOOP's on-device COMPUTED daily scores (recovery/HRV/RHR/SpO₂/resp) live under the sibling
    /// `deviceId + "-noop"` id — mirrors `Repository.computedDeviceId` / `IntelligenceEngine.computedId`.
    /// `writeBack` must read this, not the raw import id: a Bluetooth-only WHOOP user has no imported
    /// `noopDeviceId` daily row, so those metrics exist ONLY here.
    private var computedDeviceId: String { noopDeviceId + "-noop" }

    init(repo: Repository, appleDeviceId: String, noopDeviceId: String) {
        self.repo = repo
        self.appleDeviceId = appleDeviceId
        self.noopDeviceId = noopDeviceId
        // Order matters: a free-signed build with no HealthKit entitlement is dead in the water even
        // where the hardware supports Health, so surface that first. `.unavailable` (no HealthKit at
        // all, e.g. iPad without the framework) still wins where it applies because we only reach the
        // entitlement check when `isHealthDataAvailable()` is true.
        if !HKHealthStore.isHealthDataAvailable() {
            auth = .unavailable
        } else if !HealthKitBridge.hasHealthKitEntitlement {
            auth = .entitlementMissing
        }
    }

    // MARK: - Types

    private var readTypes: Set<HKObjectType> {
        var s = Set<HKObjectType>()
        for id in HealthKitBridge.quantityReadIds { if let t = HKObjectType.quantityType(forIdentifier: id) { s.insert(t) } }
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { s.insert(sleep) }
        s.insert(HKObjectType.workoutType())
        // #1205: workout routes (GPS) so imported workouts can show their map. Routes are separate
        // samples associated with each HKWorkout; without this in readTypes the route query returns
        // empty and the imported workout shows distance but no map — same as today, so the addition
        // is strictly additive.
        s.insert(HKSeriesType.workoutRoute())
        return s
    }

    private var writeTypes: Set<HKSampleType> {
        var s = Set<HKSampleType>()
        for id in HealthKitBridge.quantityWriteIds + HealthKitBridge.highResQuantityWriteIds
            where !HealthKitBridge.writeDenied.contains(id) {
            if let t = HKObjectType.quantityType(forIdentifier: id) { s.insert(t) }
        }
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { s.insert(sleep) }
        s.insert(HKObjectType.workoutType())
        s.insert(HKSeriesType.workoutRoute())
        return s
    }

    // Every id here ends up in the HealthKit permission dialog. Only request what `sync` actually
    // aggregates into `DayAgg`; adding read scopes the app never consumes makes the consent prompt
    // noisier and surfaces a privacy ask we don't honour.
    private static let quantityReadIds: [HKQuantityTypeIdentifier] = [
        .heartRate, .restingHeartRate, .heartRateVariabilitySDNN, .oxygenSaturation,
        .respiratoryRate, .bodyTemperature, .stepCount, .activeEnergyBurned,
        .basalEnergyBurned, .vo2Max,
        // Body composition — READ-ONLY (#20). Imported under the apple-health source like the file
        // importer already ingests; deliberately NOT in quantityWriteIds (we never write these back).
        .bodyMass, .bodyFatPercentage, .leanBodyMass, .bodyMassIndex,
        // Water — READ-ONLY (#949), so drinks logged in a dedicated hydration app (or by a smart bottle)
        // show up without being typed in twice. Lands in the hydration source rather than apple-health,
        // because the hydration screen is what consumes it. Never written back.
        .dietaryWater,
        // Caffeine — READ-ONLY (#949). Feeds the caffeine window's decay estimate, which already stores
        // time + optional mg per intake, so a Health sample maps onto it directly. Apple exposes this as
        // its own narrow type; Health Connect has no caffeine-only scope (caffeine is a field on
        // NutritionRecord, behind READ_NUTRITION — the whole food log), which is why Android is not
        // matched here. Never written back.
        .dietaryCaffeine,
        // Netto: calories eaten (e.g. Yazio) — READ-ONLY, feeds the Energy screen's intake. Never written back.
        .dietaryEnergyConsumed
    ]
    private static let quantityWriteIds: [HKQuantityTypeIdentifier] = [
        .restingHeartRate, .heartRateVariabilitySDNN, .oxygenSaturation, .respiratoryRate
    ]
    /// Identifiers that must NEVER enter a `requestAuthorization(toShare:)` set, filtered out of every
    /// write set below (#1366). HealthKit reserves some quantity types to Apple Watch —
    /// `.appleSleepingWristTemperature`, the only type that fits a worn wrist skin temperature, is one —
    /// and asking to SHARE such a type does not fail softly: it raises an uncatchable ObjC
    /// `NSInvalidArgumentException` ("Authorization to share the following types is disallowed") that
    /// terminates the app on launch (verified on device, iOS 27). Swift `try/catch` cannot intercept an
    /// `NSException`, so the ONLY defense is to keep read-only ids out of the share set. Filtering here
    /// makes that structural: a read-only id added to a write list by mistake is dropped from the ask
    /// instead of bricking launch, turning a ship-and-crash into a no-op.
    private static let writeDenied: Set<HKQuantityTypeIdentifier> = [.appleSleepingWristTemperature]
    // High-res write-back shares: the continuous 1-minute HR stream, and the energy/distance samples
    // attached to written workouts. Kept separate from the four nightly-vital ids so the permission
    // expansion and each independently-authorized writer remain explicit.
    private static let highResQuantityWriteIds: [HKQuantityTypeIdentifier] = [
        .heartRate, .activeEnergyBurned, .distanceWalkingRunning, .distanceCycling
    ]

    // MARK: - Authorization

    /// UserDefaults key holding the authorization set the user was last asked about.
    /// Retains the old key so an existing read-only fingerprint triggers one expanded request.
    private static let readTypeSignatureKey = "noop.health.readTypeSignature"

    /// UserDefaults flag gating the one-time 365-day `dietaryEnergyConsumed` backfill (Netto Energy screen).
    private static let intakeBackfilledKey = "applehealth.intake365.backfilled"
    private static let intakeBackfillCheckedAtKey = "applehealth.intake365.lastCheckedAt"

    /// UserDefaults flag gating the one-time 365-day `vo2Max` backfill (Netto: history WHOOP wrote to Health).
    private static let vo2max365BackfilledKey = "applehealth.vo2max365.backfilled"
    private static let vo2maxBackfillCheckedAtKey = "applehealth.vo2max365.lastCheckedAt"

    /// UserDefaults key gating the one-time 90-day hourly-step backfill (see the hourly collection
    /// below). Set once the first hourly-step HealthKit query actually returns rows; every later
    /// `sync()` only walks the same window the daily collectors already use.
    private static let hourlyStepsBackfilledKey = "applehealth.hourlySteps.backfilled"
    private static let hourlyStepsBackfillCheckedAtKey = "applehealth.hourlySteps.lastCheckedAt"

    /// Automatic foreground/launch cooldown so quick app switches do not re-run HealthKit queries.
    private static let foregroundSyncCooldown: TimeInterval = 120
    /// Minimum spacing before retrying a one-time deep backfill that returned 0 samples.
    private static let emptyBackfillRetryInterval: TimeInterval = 86_400

    private func shouldRunBackfill(doneKey: String, checkedAtKey: String, now: Date) -> Bool {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: doneKey) { return false }
        let lastChecked = defaults.double(forKey: checkedAtKey)
        if lastChecked <= 0 { return true }
        let elapsed = now.timeIntervalSince1970 - lastChecked
        return elapsed < 0 || elapsed >= Self.emptyBackfillRetryInterval
    }

    /// Fingerprint the actual read and share sets, including categories and series (#2644).
    /// Keep the roles distinct: adding share access for an already-readable type must change it.
    /// `writeTypes` applies `writeDenied`, so forbidden share types never expand the request.
    private var authorizationTypeSignature: String {
        let reads = readTypes.map { "read:" + $0.identifier }
        let writes = writeTypes.map { "write:" + $0.identifier }
        return (reads + writes).sorted().joined(separator: ",")
    }

    private func persistAuthorizationTypeSignature() {
        UserDefaults.standard.set(authorizationTypeSignature, forKey: Self.readTypeSignatureKey)
    }

    /// Re-request authorization when the app adds a read or share type (#949, #2644).
    ///
    /// HealthKit never reports read authorization. Without a refresh, a read type added in an update
    /// stays unrequested for everyone who granted access before it existed, and its queries return
    /// empty forever — indistinguishable from "you have
    /// no water in Health", and silent. Water and caffeine would have done nothing at all for every
    /// existing user, which is most of them.
    ///
    /// The same gap affects newly-added write types: their writers require `.sharingAuthorized`.
    /// Comparing a stored fingerprint of both sets catches either expansion. Re-requesting is quiet:
    /// HealthKit presents the sheet ONLY for types that are still undetermined, so a user whose set is
    /// unchanged sees no UI, and a returning user is asked about exactly the new ones. The signature is
    /// stored only on success, so a failed request is retried rather than silently swallowed.
    private func requestNewAuthorizationTypesIfNeeded() async {
        // FOREGROUND only. `sync` is also driven by background observer wakes, and asking there would
        // spend the one request we get where no sheet can be presented — if that call reported success
        // without showing anything, the signature would be stored and the user never asked at all.
        guard auth == .authorized,
              UIApplication.shared.applicationState == .active,
              UserDefaults.standard.string(forKey: HealthKitBridge.readTypeSignatureKey)
                  != authorizationTypeSignature
        else { return }
        do {
            try await store.requestAuthorization(toShare: writeTypes, read: readTypes)
            persistAuthorizationTypeSignature()
        } catch {
            // Leave the signature unset so the next sync tries again. Not surfaced in `lastError`: the
            // user did not ask for this, and the rest of the sync is unaffected.
        }
    }

    /// Request read + write permission. HealthKit never reveals whether *read* was granted, so we
    /// treat a successful request as `.authorized` and let queries return empty if the user declined.
    func requestAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable() else { auth = .unavailable; return }
        // A free-signed build (no `com.apple.developer.healthkit` entitlement) can NEVER reach Health:
        // `requestAuthorization` either throws "Missing application-identifier"/"missing entitlement"
        // or returns without ever presenting the sheet and leaves every type `.notDetermined`. Either
        // way the honest answer is "this build can't use Apple Health directly", NOT "you denied it" —
        // so never fall through to `.denied` (which tells the user to fix it in Settings, where the app
        // can never appear). Detect via the embedded provisioning profile up front (#348).
        guard HealthKitBridge.hasHealthKitEntitlement else { auth = .entitlementMissing; return }
        do {
            try await store.requestAuthorization(toShare: writeTypes, read: readTypes)
            // The entitlement is present (the guard above proved it via the embedded profile, or there's
            // no profile = App Store build), so a successful request means the bridge is usable. We do
            // NOT reclassify to `.entitlementMissing` off the post-request `.notDetermined` heuristic
            // here: on a genuinely-entitled build the user could grant only reads (writes stay
            // `.notDetermined`) or dismiss the share sheet, and that must stay `.authorized` with the
            // normal Settings guidance — never the file-import reroute. The provisioning-profile check is
            // the authoritative signal; the `.notDetermined` fallback only matters when that check can't
            // run, which on iOS means an App Store build that by definition has the entitlement.
            auth = .authorized
            // Record the current read and share sets — see `requestNewAuthorizationTypesIfNeeded`.
            persistAuthorizationTypeSignature()
        } catch {
            // A thrown error here is on a build that carries the entitlement (guarded above), so it's a
            // genuine denial / request failure — keep the normal `.denied` "enable in Settings" path,
            // never the entitlement-missing reroute.
            auth = .denied
        }
        // First successful grant in this process: arm the live HealthKit stream so a watch-only user
        // gets continuous ingestion (new SDNN/RHR/sleep/etc. land within the hour) instead of only on
        // app foreground. Guarded inside enableLiveDelivery on auth == .authorized, so the .denied path
        // above is a no-op.
        enableLiveDelivery()
    }

    /// Resume a prior grant on launch without re-prompting. `auth` is a fresh `.unknown` every
    /// process (the bridge isn't persisted), so a user who already enabled Apple Health would
    /// otherwise have to re-tap "Enable" each session before the scenePhase sync runs. HealthKit
    /// never reveals *read* status, but *write*/share status is observable — if the user already
    /// authorized all of our write types, treat the bridge as `.authorized`. This only reads
    /// status, so no system permission sheet is shown.
    func refreshAuthIfPreviouslyGranted() {
        guard auth == .unknown, HKHealthStore.isHealthDataAvailable() else { return }
        // Share authorization is per type. Resume when at least one write type is granted so a person
        // who intentionally declined (for example) workouts still gets sleep/vitals exported after a
        // relaunch. Requiring every legacy type made partial grants look wholly disconnected.
        let granted = writeTypes.contains { store.authorizationStatus(for: $0) == .sharingAuthorized }
        if granted {
            auth = .authorized
            // A returning user who already granted access should get the live stream re-armed for this
            // process. enableLiveDelivery is idempotent (HealthKit dedups observers + background
            // delivery per type), so calling it here as well as after a fresh requestAuthorization is safe.
            enableLiveDelivery()
            // The high-res write-back added share types (HR stream, workouts, energy/distance) that a
            // pre-update grant has as `.notDetermined`. Re-request once: HealthKit shows a single sheet
            // listing ONLY the new types, and each write feature independently guards on its own type's
            // share status, so declining any checkbox just skips that feature.
            // Raw request, NOT requestAuthorization(): that method reclassifies a thrown error as
            // `.denied`, which must never demote a bridge that just resumed a valid legacy grant.
            //
            // FOREGROUND only, for the same reason `requestNewAuthorizationTypesIfNeeded` is: this resume is now
            // also called from the offload write-back (#1021), which runs in processes that were never
            // foregrounded. Asking there would spend the one request we get where no sheet can be
            // presented. The status read above is unaffected, so a legacy grant still resumes.
            let newTypesPending = writeTypes.contains { store.authorizationStatus(for: $0) == .notDetermined }
            if newTypesPending, UIApplication.shared.applicationState == .active {
                Task { try? await store.requestAuthorization(toShare: writeTypes, read: readTypes) }
            }
        }
    }

    // MARK: - Live delivery (continuous ingestion)

    /// The QUANTITY types we want a live observer + hourly background delivery on. This is the subset of
    /// `quantityReadIds` that actually feeds Charge/Rest/Effort/Fitness Age, so a watch-only user's numbers
    /// refresh on their own rather than only when the app is foregrounded. `enableLiveDelivery` observes
    /// these plus sleep, workouts and dietary intake; this list is not the whole observed set.
    /// We deliberately do NOT observe the body-composition reads (weight/BMI/etc.) — those don't move a
    /// score and a manual weigh-in shouldn't wake the app every hour.
    private static let liveQuantityIds: [HKQuantityTypeIdentifier] = [
        .heartRateVariabilitySDNN, .restingHeartRate, .activeEnergyBurned, .heartRate, .vo2Max
    ]

    /// Long-lived observer queries, retained so HealthKit doesn't tear them down. Keyed by the sample
    /// type's identifier so a second `enableLiveDelivery()` call replaces rather than duplicates.
    private var observerQueries: [String: HKObserverQuery] = [:]

    /// Register one `HKObserverQuery` per scored read type and turn on hourly background delivery, so
    /// new Apple Watch data is ingested continuously. Each observer's update handler runs an anchored
    /// delta sync of just the affected window and then calls HealthKit's completion handler (required —
    /// HealthKit stops delivering to an observer that never acknowledges). Idempotent and guarded behind
    /// `auth == .authorized`; safe to call from several entry points.
    func enableLiveDelivery() {
        guard auth == .authorized, HKHealthStore.isHealthDataAvailable() else { return }

        var types: [HKSampleType] = []
        for id in HealthKitBridge.liveQuantityIds {
            if let t = HKObjectType.quantityType(forIdentifier: id) { types.append(t) }
        }
        if let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { types.append(sleep) }
        // Food logged in another app (Yazio → Apple Health) feeds Net Energy, so observe it too; without
        // this a meal never woke NOOP and net intake only refreshed on an unrelated wake or app open.
        if let dietary = HKObjectType.quantityType(forIdentifier: .dietaryEnergyConsumed) { types.append(dietary) }
        // Workouts, for the same reason the scored reads are here: without an observer a Watch workout
        // reached NOOP only at the next foreground open, or whenever an unrelated type happened to wake
        // the app, so up to an hour late and sometimes longer (#2265).
        //
        // The lag is not only cosmetic. A strap offload can score, detect a bout and write it to Apple
        // Health entirely in the background while the Watch workout covering the same session is still
        // unknown here, so the overlap check that would have suppressed that bout has nothing to compare
        // against, and the wearer is asked to confirm a session the Watch already recorded.
        //
        // Nothing else needs widening: the loop below is already over `HKSampleType`, and
        // `collectWorkouts` already filters on `notNoopAuthored`, so a workout THIS app wrote cannot wake
        // it into re-importing its own row.
        //
        // This NARROWS the race rather than closing it. An observer wake is not instantaneous, so an
        // offload that completes inside the wake latency still sees no Apple workout. Whether HealthKit
        // honours background delivery on `workoutType` at the quantity-type cadence is also unverified,
        // and unverifiable off-device: HealthKit has no simulator support.
        types.append(HKObjectType.workoutType())

        for type in types {
            let key = type.identifier
            // Tear down a prior observer for this type before re-registering, so a re-arm (e.g. a
            // returning user hitting both requestAuthorization and refreshAuthIfPreviouslyGranted) can
            // never leave two live observers fighting over the same completion handler.
            if let existing = observerQueries[key] {
                store.stop(existing)
                observerQueries[key] = nil
            }
            let observer = HKObserverQuery(sampleType: type, predicate: nil) { [weak self] _, completion, _ in
                // HealthKit invokes this on a background queue. Hop to the main actor (the bridge is
                // @MainActor and `sync` mutates published state), run the incremental catch-up, then
                // ALWAYS call completion so HealthKit keeps delivering. We don't tie completion to sync
                // success: a transient store error shouldn't make HealthKit think we never handled the
                // update and back off — the next foreground catch-up will reconcile.
                guard let self else { completion(); return }
                Task { @MainActor in
                    await self.syncFromObserver(type: type)
                    completion()
                }
            }
            store.execute(observer)
            observerQueries[key] = observer

            // Ask for immediate delivery for dietary intake so a fresh food log reaches the banner's Net
            // Energy promptly; HealthKit may coalesce or downgrade it to hourly, in which case the next
            // wake or foreground catch-up picks it up. Hourly is plenty for daily aggregate scores and is
            // the finest cadence HealthKit honours for most types. Failure is non-fatal: the foreground
            // catch-up still backfills.
            let frequency: HKUpdateFrequency = type.identifier == Self.dietaryEnergyTypeId ? .immediate : .hourly
            store.enableBackgroundDelivery(for: type, frequency: frequency) { _, _ in }
        }
    }

    private static let dietaryEnergyTypeId = HKQuantityTypeIdentifier.dietaryEnergyConsumed.rawValue

    /// Drive an incremental sync off an observer wake. We use an `HKAnchoredObjectQuery` per type to
    /// learn the span of days touched since we last looked (persisting the anchor so the same samples
    /// aren't walked twice and nothing between wakes is missed), then re-aggregate just that day window
    /// via the existing `sync(days:)` path. Re-aggregating the window (rather than the deltas alone)
    /// keeps every per-day average correct and idempotent — `sync` upserts are keyed by day.
    private func syncFromObserver(type: HKSampleType) async {
        guard auth == .authorized else { return }
        let wakeAt = Date()
        // #1578: counted before any early return, so the ratio of wakes to syncs is honest. Coalescing
        // cuts the work per wake, not the wakes — this is what shows whether the wake itself is the cost.
        HealthSyncStats.recordWake()
        let (touched, newAnchor) = await fetchTouchedDayWindow(type: type)
        // No new samples since the last anchor (a spurious wake): nothing to ingest, so advancing the
        // anchor now loses nothing and skips a redundant re-query next wake.
        guard let touched else {
            HealthSyncStats.recordEmptyWake()
            if let newAnchor { persistAnchor(newAnchor, for: type) }
            return
        }
        let cal = Calendar.current
        let daysBack = cal.dateComponents([.day], from: cal.startOfDay(for: touched),
                                          to: cal.startOfDay(for: Date())).day ?? 0
        // Clamp to a sane window: at least today, and never re-walk more than a month from one wake.
        let window = max(1, min(31, daysBack + 1))
        // A sync completed moments ago and covered at least this wake's window, so a second full pass
        // would burn ~15 HealthKit aggregate queries and a write-back to re-derive rows that sync just
        // wrote. Stand down. This is what collapses the hourly burst of observers into one sync (seven of
        // them since workouts joined the set, #2265 — a count worth not restating as a literal again).
        // FOREGROUND catch-up deliberately does not consult this: an explicit resume should always read.
        // `age >= 0` is not defensive noise. This is WALL-CLOCK time, and it can move backwards — an NTP
        // correction, or a user changing the date. A negative age satisfies `< window`, so every wake would
        // skip; and because `lastSync` is only written by a sync that RAN, the skipping would keep it stale
        // and background Health ingestion would stay dead until a foreground catch-up (which ignores this
        // gate) broke the loop. Cheap to exclude, so exclude it.
        if HealthObserverWakePolicy.shouldCoalesce(wakeAt: wakeAt, lastSync: lastSync,
                                                    lastSyncCutoff: lastSyncCutoff,
                                                    lastSyncDays: lastSyncDays, windowDays: window,
                                                    now: Date()) {
            HealthSyncStats.recordCoalesced()
            // Deliberately do NOT advance the anchor here. Samples that landed AFTER that sync's reads but
            // before this wake are not in the store yet, and advancing past them would leave them to be
            // picked up only incidentally — by whatever later sync happens to re-read the same day. Leaving
            // the anchor put means the next wake sees the same window and syncs it for certain. The cost is
            // one more delta query on that wake, which is the cheap half; the ~15 aggregate reads and the
            // write-back are what this is avoiding.
            return
        }
        // Another pass already owns the bridge. Its reads began before this wake (or will not cover it),
        // so queue exactly one follow-up sync to run after it finishes; extra wakes collapse into it.
        if syncing {
            observerSyncPending = true
            observerSyncPendingDays = max(observerSyncPendingDays, window)
            return
        }
        // Advance the anchor ONLY after the ingestion commits (@bhelm). If sync() bails (another sync holds
        // `syncing`, or the store is unavailable), the anchor stays put so the next wake re-fetches this
        // window and re-ingests — sync re-reads aggregates, so the replay is idempotent.
        if await sync(days: window), let newAnchor {
            persistAnchor(newAnchor, for: type)
        }
    }

    /// Advance this type's stored anchor over any new samples and return the OLDEST sample date seen,
    /// or nil when there were no new samples. Anchors are persisted in UserDefaults per type so live
    /// deltas are neither re-ingested nor missed across launches. We don't consume the samples here —
    /// `sync(days:)` re-reads the aggregate for the affected window — the anchor's only job is to tell
    /// us how far back the change reached.
    private func fetchTouchedDayWindow(type: HKSampleType) async -> (oldest: Date?, newAnchor: HKQueryAnchor?) {
        let key = HealthKitBridge.anchorDefaultsKey(for: type)
        let priorAnchor: HKQueryAnchor? = {
            guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
            return try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
        }()

        // Observer ingestion already caps its re-aggregation window at 31 days. Match that bound
        // here so a fresh anchor does not decode years of Watch samples that cannot be ingested by
        // this path. Explicit historical imports keep their existing query windows, and anchors
        // still advance only after the corresponding aggregate sync commits.
        let cal = Calendar.current
        guard let oldestRelevant = cal.date(byAdding: .day, value: -31,
                                            to: cal.startOfDay(for: Date())) else { return (nil, nil) }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: oldestRelevant, end: nil, options: []),
            Self.notNoopAuthored,
        ])
        return await withCheckedContinuation { (cont: CheckedContinuation<(Date?, HKQueryAnchor?), Never>) in
            let q = HKAnchoredObjectQuery(
                type: type, predicate: predicate,
                anchor: priorAnchor, limit: HKObjectQueryNoLimit
            ) { _, samples, _, newAnchor, _ in
                // Return the advanced anchor but do NOT persist it here: the caller commits it only after
                // the ensuing sync has actually stored the window (@bhelm). Persisting in this callback,
                // before ingestion was known to run, advanced the cursor past samples a later-bailed
                // sync() never stored — silently losing days for the background/watch-only path.
                let oldest = (samples ?? []).map { $0.startDate }.min()
                cont.resume(returning: (oldest, newAnchor))
            }
            store.execute(q)
        }
    }

    /// Commit a type's advanced HealthKit anchor to UserDefaults. Called only once the sync that consumes
    /// the window has committed (or when there was nothing to ingest), so a bailed sync leaves the prior
    /// anchor in place for the next observer wake to re-fetch. Skips a nil-archive rather than clobber a
    /// good cursor. (@bhelm)
    private func persistAnchor(_ anchor: HKQueryAnchor, for type: HKSampleType) {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true) else { return }
        UserDefaults.standard.set(data, forKey: HealthKitBridge.anchorDefaultsKey(for: type))
    }

    /// UserDefaults key for a type's persisted HealthKit anchor. Namespaced so it can't collide with
    /// other app defaults, and keyed by the stable HK identifier so it survives across launches.
    private static func anchorDefaultsKey(for type: HKSampleType) -> String {
        "hkAnchor.v1.\(type.identifier)"
    }

    // MARK: - Read → store

    /// Pull the last `days` of Apple Health into the on-device store under the `apple-health` source,
    /// then write NOOP's own computed metrics back into Health. Safe to call repeatedly (idempotent
    /// upserts keyed by day).
    @discardableResult
    func sync(days: Int = 30) async -> Bool {
        guard auth == .authorized else { return false }
        guard !syncing else {
            // A full sync includes write-back. If new strap data is landing concurrently, guarantee one
            // final write-only reconciliation after the current owner releases the bridge.
            writeBackPending = true
            return false
        }
        let result = await runOwnedSync(days: days, publishRepository: false)
        return result.outcome == .imported || result.outcome == .unchanged
    }

    /// Coordinator-facing Health read pass: applies a short foreground cooldown and incremental 3-day
    /// window once a 30-day sync has already succeeded this session, while manual pulls always run a
    /// fresh 30-day read. Skips repository publication because the coordinator publishes once at the end.
    func syncForCoordinator(reason: RefreshCoordinator.Reason) async -> HealthSyncOutcome {
        guard auth == .authorized else { return .notAuthorized }
        switch reason {
        case .afterOffload:
            return .unchanged
        case .pull:
            return await syncAndWait(days: 30, publishRepository: false)
        case .launch, .foreground:
            if !syncing, let last = lastSync {
                let age = Date().timeIntervalSince(last)
                if age >= 0, age < Self.foregroundSyncCooldown {
                    return .unchanged
                }
            }
            let days = (lastFull30DaySync == nil) ? 30 : 3
            return await syncAndWait(days: days, publishRepository: false)
        }
    }

    /// Awaitable sync that joins an in-flight full sync instead of returning false immediately. When the
    /// running pass covers fewer days than requested, a covering follow-up is scheduled and the joiner
    /// resumes after it. Resumes after the pass (and, when `publishRepository` is true and it imported
    /// data, the repository publication that follows) finishes.
    func syncAndWait(days: Int = 30, publishRepository: Bool = true) async -> HealthSyncOutcome {
        while true {
            guard auth == .authorized else { return .notAuthorized }
            if syncing {
                if syncingFullPass {
                    let result = await withCheckedContinuation { (continuation: CheckedContinuation<SyncPassResult, Never>) in
                        syncWaiters.append(SyncWaiter(days: days, continuation: continuation))
                        if days > inFlightSyncDays {
                            pendingSyncFollowUpDays = max(pendingSyncFollowUpDays, days)
                        }
                    }
                    return await publishAndReturn(result, publishRepository: publishRepository)
                }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    passEndWaiters.append(continuation)
                }
                continue
            }
            let result = await runOwnedSync(days: days, publishRepository: publishRepository)
            return result.outcome
        }
    }

    /// Ensure a sync that joined an older `sync` (which does not publish) still hands the caller a
    /// published repository snapshot before returning `.imported`.
    private func publishAndReturn(_ result: SyncPassResult, publishRepository: Bool) async -> HealthSyncOutcome {
        if publishRepository, result.outcome == .imported, !result.repositoryPublished {
            _ = await repo.refreshAndWait()
        }
        return result.outcome
    }

    private func runOwnedSync(days: Int, publishRepository: Bool) async -> SyncPassResult {
        syncing = true
        syncingFullPass = true
        inFlightSyncResult = nil
        inFlightSyncDays = days
        var outcome: HealthSyncOutcome = .failed
        var repositoryPublished = false
        // #1578: time the read pass + upserts. Recorded in `defer` so an early or thrown exit still
        // contributes; outbound write-back runs asynchronously afterwards so Reading Health stays fast.
        let passStart = Date()
        defer {
            inFlightSyncResult = SyncPassResult(outcome: outcome, repositoryPublished: repositoryPublished)
            HealthSyncStats.recordSync(millis: Int(Date().timeIntervalSince(passStart) * 1000))
            finishHealthPass()
        }
        // Before syncing: pick up any read or share type this version added (#949, #2644).
        // No-op once the stored signature matches, which is every sync after the first.
        await requestNewAuthorizationTypesIfNeeded()
        guard let store = await repo.storeHandle() else {
            return SyncPassResult(outcome: .failed, repositoryPublished: false)
        }

        let cal = Calendar.current
        let end = Date()
        guard let start = cal.date(byAdding: .day, value: -days, to: cal.startOfDay(for: end)) else {
            return SyncPassResult(outcome: .failed, repositoryPublished: false)
        }

        let hkStore = self.store
        let hydrationEnabled = UserDefaults.standard.bool(forKey: HydrationStore.enabledKey)
        let shouldBackfillIntake = shouldRunBackfill(doneKey: Self.intakeBackfilledKey,
                                                     checkedAtKey: Self.intakeBackfillCheckedAtKey,
                                                     now: end)
        let shouldBackfillVo2 = shouldRunBackfill(doneKey: Self.vo2max365BackfilledKey,
                                                  checkedAtKey: Self.vo2maxBackfillCheckedAtKey,
                                                  now: end)
        let shouldBackfillHourlySteps = shouldRunBackfill(doneKey: Self.hourlyStepsBackfilledKey,
                                                          checkedAtKey: Self.hourlyStepsBackfillCheckedAtKey,
                                                          now: end)
        let deepStart = cal.date(byAdding: .day, value: -365, to: cal.startOfDay(for: end))
        let caffeineStart = cal.date(byAdding: .hour, value: -Int(CaffeineLogStore.retentionHours), to: end)
        let hourlyStepsStart: Date = shouldBackfillHourlySteps
            ? (cal.date(byAdding: .day, value: -90, to: cal.startOfDay(for: end)) ?? start)
            : start

        // Run all independent HealthKit queries in parallel instead of serially. Heart rate average and
        // max share a single HKStatisticsCollectionQuery; hydration is skipped when the feature is off;
        // empty 365-day / 90-day backfills retry at most once per 24 hours.
        async let restingHrQ = Self.collectValues(store: hkStore, .restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()), start: start, end: end, op: .discreteAverage)
        async let heartRateAvgMaxQ = Self.collectHeartRateAvgMax(store: hkStore, start: start, end: end)
        async let hrvQ = Self.collectValues(store: hkStore, .heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), start: start, end: end, op: .discreteAverage)
        async let spo2Q = Self.collectValues(store: hkStore, .oxygenSaturation, unit: .percent(), start: start, end: end, op: .discreteAverage)
        async let respQ = Self.collectValues(store: hkStore, .respiratoryRate, unit: HKUnit.count().unitDivided(by: .minute()), start: start, end: end, op: .discreteAverage)
        async let stepsQ = Self.collectValues(store: hkStore, .stepCount, unit: .count(), start: start, end: end, op: .cumulativeSum)
        async let activeKcalQ = Self.collectValues(store: hkStore, .activeEnergyBurned, unit: .kilocalorie(), start: start, end: end, op: .cumulativeSum)
        async let basalKcalQ = Self.collectValues(store: hkStore, .basalEnergyBurned, unit: .kilocalorie(), start: start, end: end, op: .cumulativeSum)
        async let dietaryKcalQ = Self.collectValues(store: hkStore, .dietaryEnergyConsumed, unit: .kilocalorie(), start: start, end: end, op: .cumulativeSum)
        async let deepIntakeQ: (HealthRead, [String: Double])? = {
            guard shouldBackfillIntake, let deepStart else { return nil }
            return await Self.collectValues(store: hkStore, .dietaryEnergyConsumed, unit: .kilocalorie(), start: deepStart, end: start, op: .cumulativeSum)
        }()
        async let deepVo2Q: (HealthRead, [String: Double])? = {
            guard shouldBackfillVo2, let deepStart else { return nil }
            return await Self.collectValues(store: hkStore, .vo2Max, unit: HKUnit(from: "ml/kg*min"), start: deepStart, end: start, op: .discreteAverage)
        }()
        async let vo2Q = Self.collectValues(store: hkStore, .vo2Max, unit: HKUnit(from: "ml/kg*min"), start: start, end: end, op: .discreteAverage)
        async let bodyMassQ = Self.collectValues(store: hkStore, .bodyMass, unit: .gramUnit(with: .kilo), start: start, end: end, op: .discreteMostRecent)
        async let bodyFatQ = Self.collectValues(store: hkStore, .bodyFatPercentage, unit: .percent(), start: start, end: end, op: .discreteAverage)
        async let leanMassQ = Self.collectValues(store: hkStore, .leanBodyMass, unit: .gramUnit(with: .kilo), start: start, end: end, op: .discreteMostRecent)
        async let bmiQ = Self.collectValues(store: hkStore, .bodyMassIndex, unit: .count(), start: start, end: end, op: .discreteMostRecent)
        async let waterQ: (HealthRead, [String: Double]) = {
            guard hydrationEnabled else { return (.unavailable, [:]) }
            return await Self.collectValues(store: hkStore, .dietaryWater, unit: .literUnit(with: .milli), start: start, end: end, op: .cumulativeSum)
        }()
        async let sleepQ = Self.collectSleepValues(store: hkStore, start: start, end: end)
        async let caffeineQ: [CaffeineIntake]? = {
            guard let caffeineStart else { return nil }
            return await Self.collectCaffeineValues(store: hkStore, start: caffeineStart, end: end)
        }()
        async let hourlyStepsQ: Result<[(ts: Int, steps: Int)], Error> = {
            do { return .success(try await Self.collectHourlyStepsValues(store: hkStore, start: hourlyStepsStart, end: end)) }
            catch { return .failure(error) }
        }()
        async let existingWorkoutsQ = (try? await store.workouts(deviceId: appleDeviceId,
                                                                 from: Int(start.timeIntervalSince1970) - 3600,
                                                                 to: Int(end.timeIntervalSince1970) + 3600,
                                                                 limit: 2000)) ?? []

        let (restingHeartRateRead, restingHrVals) = await restingHrQ
        let (heartRateRead, hrAvgVals, hrMaxVals) = await heartRateAvgMaxQ
        let (heartRateVariabilitySDNNRead, hrvVals) = await hrvQ
        let (oxygenSaturationRead, spo2Vals) = await spo2Q
        let (respiratoryRateRead, respVals) = await respQ
        let (stepsReadOk, stepsVals) = await stepsQ
        let (activeEnergyBurnedRead, activeKcalVals) = await activeKcalQ
        let (basalEnergyBurnedRead, basalKcalVals) = await basalKcalQ
        let (dietaryEnergyRead, dietaryKcalVals) = await dietaryKcalQ
        let deepIntakeResult = await deepIntakeQ
        let deepVo2Result = await deepVo2Q
        let (vo2MaxRead, vo2Vals) = await vo2Q
        let (bodyMassRead, bodyMassVals) = await bodyMassQ
        let (bodyFatPercentageRead, bodyFatVals) = await bodyFatQ
        let (leanBodyMassRead, leanMassVals) = await leanMassQ
        let (bodyMassIndexRead, bmiVals) = await bmiQ
        let (waterReadOk, waterVals) = await waterQ
        let sleepVals = await sleepQ
        let caffeineImported = await caffeineQ
        let hourlyStepsResult = await hourlyStepsQ
        let existingAppleWorkouts = await existingWorkoutsQ

        var failedReads: [String] = []
        func note(_ outcome: HealthRead, _ label: String) {
            if outcome == .failed { failedReads.append(label) }
        }
        note(restingHeartRateRead, "restingHeartRate")
        note(heartRateRead, "heartRateAvg")
        note(heartRateRead, "heartRateMax")
        note(heartRateVariabilitySDNNRead, "heartRateVariabilitySDNN")
        note(oxygenSaturationRead, "oxygenSaturation")
        note(respiratoryRateRead, "respiratoryRate")
        note(stepsReadOk, "stepCount")
        guard stepsReadOk != .failed else {
            lastSyncDays = 0
            lastSyncCutoff = nil
            lastError = String(localized: "Apple Health sync failed: \(String(localized: "Steps"))")
            return SyncPassResult(outcome: .failed, repositoryPublished: false)
        }
        note(activeEnergyBurnedRead, "activeEnergyBurned")
        note(basalEnergyBurnedRead, "basalEnergyBurned")
        note(dietaryEnergyRead, "dietaryEnergyConsumed")
        note(vo2MaxRead, "vo2Max")
        note(bodyMassRead, "bodyMass")
        note(bodyFatPercentageRead, "bodyFatPercentage")
        note(leanBodyMassRead, "leanBodyMass")
        note(bodyMassIndexRead, "bodyMassIndex")

        guard failedReads.isEmpty else {
            lastSyncDays = 0
            lastSyncCutoff = nil
            lastError = String(localized: "Apple Health sync failed: \(failedReads.joined(separator: ", "))")
            return SyncPassResult(outcome: .failed, repositoryPublished: false)
        }

        var byDay: [String: DayAgg] = [:]
        func agg(_ day: String) -> DayAgg { byDay[day] ?? DayAgg() }
        for (day, v) in restingHrVals { var a = agg(day); a.restingHr = v; byDay[day] = a }
        for (day, v) in hrAvgVals { var a = agg(day); a.avgHr = v; byDay[day] = a }
        for (day, v) in hrMaxVals { var a = agg(day); a.maxHr = v; byDay[day] = a }
        for (day, v) in hrvVals { var a = agg(day); a.hrv = v; byDay[day] = a }
        for (day, v) in spo2Vals { var a = agg(day); a.spo2 = v * 100; byDay[day] = a }
        for (day, v) in respVals { var a = agg(day); a.respRate = v; byDay[day] = a }
        for (day, v) in stepsVals { var a = agg(day); a.steps = v; byDay[day] = a }
        for (day, v) in activeKcalVals { var a = agg(day); a.activeKcal = v; byDay[day] = a }
        for (day, v) in basalKcalVals { var a = agg(day); a.basalKcal = v; byDay[day] = a }
        for (day, v) in dietaryKcalVals { var a = agg(day); a.dietaryKcal = v; byDay[day] = a }
        for (day, v) in vo2Vals { var a = agg(day); a.vo2max = v; byDay[day] = a }
        for (day, v) in bodyMassVals { var a = agg(day); a.weightKg = v; byDay[day] = a }
        for (day, v) in bodyFatVals { var a = agg(day); a.bodyFatPct = v * 100; byDay[day] = a }
        for (day, v) in leanMassVals { var a = agg(day); a.leanMassKg = v; byDay[day] = a }
        for (day, v) in bmiVals { var a = agg(day); a.bmi = v; byDay[day] = a }
        for (day, v) in waterVals { var a = agg(day); a.waterMl = v; byDay[day] = a }
        for (day, s) in sleepVals {
            var a = agg(day)
            a.asleepMin = s.asleep; a.deepMin = s.deep; a.remMin = s.rem; a.coreMin = s.core
            byDay[day] = a
        }

        let deepIntake = deepIntakeResult?.1 ?? [:]
        let deepVo2 = deepVo2Result?.1 ?? [:]
        if let deepVo2Result, deepVo2Result.0 == .read, deepVo2.isEmpty {
            NSLog("Apple Health VO2 max: 0 samples in 365 days (no data or read not allowed)")
        }

        // Build + upsert the store rows under the apple-health source.
        let appleRows = byDay.map { (day, a) in
            AppleDaily(day: day, steps: a.steps.map { Int($0) },
                       activeKcal: a.activeKcal, basalKcal: a.basalKcal, vo2max: a.vo2max,
                       avgHr: a.avgHr.map { Int($0.rounded()) }, maxHr: a.maxHr.map { Int($0.rounded()) },
                       walkingHr: nil, weightKg: a.weightKg)
        }
        let dmRows = byDay.map { (day, a) in
            DailyMetric(day: day, totalSleepMin: a.asleepMin, efficiency: nil,
                        deepMin: a.deepMin, remMin: a.remMin, lightMin: a.coreMin, disturbances: nil,
                        restingHr: a.restingHr.map { Int($0.rounded()) }, avgHrv: a.hrv,
                        recovery: nil, strain: nil, exerciseCount: nil,
                        spo2Pct: a.spo2, skinTempDevC: nil, respRateBpm: a.respRate,
                        avgSdnn: a.hrv)   // Apple's HRV IS SDNN — mirror it into the SDNN field too
        }
        let aggregates = byDay.map { (day, a) in
            AppleDailyAggregate(
                day: day,
                restingHr: a.restingHr,
                hrvSDNN: a.hrv,
                spo2Pct: a.spo2,
                respRate: a.respRate,
                avgHr: a.avgHr,
                maxHr: a.maxHr,
                steps: a.steps,
                activeKcal: a.activeKcal,
                basalKcal: a.basalKcal,
                vo2max: a.vo2max,
                weightKg: a.weightKg,
                bodyFatPct: a.bodyFatPct,
                leanMassKg: a.leanMassKg,
                bmi: a.bmi,
                asleepMin: a.asleepMin,
                deepMin: a.deepMin,
                remMin: a.remMin,
                coreMin: a.coreMin
            )
        }
        let points = AppleHealthAggregator.metricPoints(aggregates)
            .map { MetricPoint(day: $0.day, key: $0.key, value: $0.value) }
            // Netto: intake for the Energy screen, the same key the nutrition CSV import uses.
            + byDay.compactMap { day, a in a.dietaryKcal.map { MetricPoint(day: day, key: "calories_in", value: $0) } }
            + deepIntake.map { MetricPoint(day: $0.key, key: "calories_in", value: $0.value) }
            + deepVo2.map { MetricPoint(day: $0.key, key: "vo2max", value: $0.value) }

        // Workouts the user logged in Apple Health (Apple Watch rings, gym apps, etc.), reusing already-
        // settled stored rows and routes so warm syncs do not repeat N+1 HealthKit queries. (#835)
        let workoutRows = await collectWorkouts(start: start, end: end, existing: existingAppleWorkouts)
        var importedData = !appleRows.isEmpty || !dmRows.isEmpty || !points.isEmpty || !workoutRows.isEmpty

        do {
            try await store.upsertAppleDaily(appleRows, deviceId: appleDeviceId)
            try await store.upsertDailyMetrics(dmRows, deviceId: appleDeviceId)
            try await store.upsertMetricSeries(points, deviceId: appleDeviceId)
            if let deepIntakeResult, deepIntakeResult.0 == .read {
                UserDefaults.standard.set(end.timeIntervalSince1970, forKey: Self.intakeBackfillCheckedAtKey)
                if !deepIntake.isEmpty { UserDefaults.standard.set(true, forKey: Self.intakeBackfilledKey) }
            }
            if let deepVo2Result, deepVo2Result.0 == .read {
                UserDefaults.standard.set(end.timeIntervalSince1970, forKey: Self.vo2maxBackfillCheckedAtKey)
                if !deepVo2.isEmpty { UserDefaults.standard.set(true, forKey: Self.vo2max365BackfilledKey) }
            }
            if !workoutRows.isEmpty { try await store.upsertWorkouts(workoutRows, deviceId: appleDeviceId) }
            if waterReadOk == .read, hydrationEnabled {
                var waterByDay: [String: Double] = [:]
                var cursor = cal.startOfDay(for: start)
                while cursor <= end {
                    waterByDay[HealthKitBridge.dayString(cursor)] = 0
                    guard let next = cal.date(byAdding: .day, value: 1, to: cursor) else { break }
                    cursor = next
                }
                for (day, a) in byDay { if let ml = a.waterMl { waterByDay[day] = ml } }
                await repo.setImportedHydration(waterByDay)
            }
            if let imported = caffeineImported {
                if !imported.isEmpty { importedData = true }
                CaffeineLogStore.shared.replaceImported(imported)
            }
            let hourlySteps = try hourlyStepsResult.get()
            if !hourlySteps.isEmpty {
                importedData = true
                try await store.upsertAppleStepHours(hourlySteps, deviceId: appleDeviceId)
                if shouldBackfillHourlySteps {
                    UserDefaults.standard.set(true, forKey: Self.hourlyStepsBackfilledKey)
                }
            }
            if shouldBackfillHourlySteps {
                UserDefaults.standard.set(end.timeIntervalSince1970, forKey: Self.hourlyStepsBackfillCheckedAtKey)
            }
            // Outbound write-back runs asynchronously after this read pass releases so Reading Health
            // never blocks Today on HealthKit saves/deletes.
            writeBackPending = true
            lastSync = Date()
            if days >= 30 { lastFull30DaySync = lastSync }
            repo.noteEnergyIntakeChanged()   // Today's Net Energy tiles re-read the freshly synced intake
            lastSyncCutoff = end
            lastSyncDays = days
            lastError = nil
            outcome = importedData ? .imported : .unchanged
            if publishRepository, outcome == .imported {
                _ = await repo.refreshAndWait()
                repositoryPublished = true
            }
            return SyncPassResult(outcome: outcome, repositoryPublished: repositoryPublished)
        } catch {
            lastSyncDays = 0
            lastSyncCutoff = nil
            lastError = String(localized: "Apple Health sync failed: \(error.localizedDescription)")
            return SyncPassResult(outcome: .failed, repositoryPublished: false)
        }
    }

    /// Write-back only, for when fresh strap data lands (#1021).
    ///
    /// `sync` is the two-way pass and runs on foreground entry, which is the wrong moment: the same
    /// scenePhase block kicks the strap offload, so the write raced the data it was meant to publish and
    /// last night's sleep only reached Health on the NEXT app open. `AppModel.refreshAfterCompletedBackfill`
    /// is the real "new data landed" signal - the same one #980 already publishes the widget from - and it
    /// also fires for a backfill that completes while the app is backgrounded.
    ///
    /// Deliberately not `sync()`: that would re-read 30 days out of Health and re-run the hydration /
    /// caffeine imports on every offload, to write the same rows. The Android twin is the same shape -
    /// `WhoopBleClient` calls `HealthConnectWriter.write` after the backfill, not a full re-sync.
    ///
    /// `lastSync` is left alone: it marks the last full two-way pass, and a write-only run advancing it
    /// would misreport when NOOP last READ from Health.
    ///
    /// Shares the `syncing` flag with `sync()` on purpose: two write-backs must never interleave, because
    /// the vitals dedup deletes our prior samples for a key before saving the fresh batch. A call that
    /// arrives while another pass owns the bridge is coalesced into one final reconciliation rather than
    /// being dropped until the next app open.
    @discardableResult
    func writeBackAfterNewData() async -> Bool {
        // A backfill routinely completes in a process that was never foregrounded (a background offload,
        // or a BLE relaunch) - the case this exists for. `auth` is still `.unknown` there, because the
        // only resume runs on scenePhase == .active, so without this the guard below would silently drop
        // exactly the writes this is meant to deliver. Idempotent, and never prompts: it reads share
        // status, and its re-request for new types is foreground-gated.
        refreshAuthIfPreviouslyGranted()
        // No authorization is a successful no-op for a background task. The scheduler is cancelled by
        // its app-owned operation after observing this state, so it does not keep waking unnecessarily.
        guard auth == .authorized else { return true }
        guard !syncing else {
            writeBackPending = true
            return true
        }
        syncing = true
        syncingFullPass = false
        inFlightSyncResult = nil
        inFlightSyncDays = 0
        defer { finishHealthPass() }
        guard let store = await repo.storeHandle() else { return false }
        do {
            try await writeBack(whoopStore: store)
            lastError = nil
            return true
        } catch {
            lastError = String(localized: "Apple Health sync failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Release the single-flight gate and service one coalesced fresh-data signal. Scheduling a new task
    /// (rather than recursing in the defer) guarantees the current pass has fully returned first.
    private func finishHealthPass() {
        syncing = false
        let passEnd = passEndWaiters
        passEndWaiters.removeAll()
        let completedFullPass = syncingFullPass
        let syncResult = completedFullPass ? inFlightSyncResult : nil
        let completedSyncDays = completedFullPass ? inFlightSyncDays : 0
        syncingFullPass = false
        inFlightSyncResult = nil
        inFlightSyncDays = 0
        if observerSyncPending {
            observerSyncPending = false
            let days = max(1, observerSyncPendingDays)
            observerSyncPendingDays = 0
            Task { await runPendingObserverSync(days: days) }
        }
        if writeBackPending {
            writeBackPending = false
            Task { await writeBackAfterNewData() }
        }
        for continuation in passEnd { continuation.resume() }
        if let syncResult {
            var remaining: [SyncWaiter] = []
            var satisfied: [SyncWaiter] = []
            for waiter in syncWaiters {
                if completedFullPass && waiter.days <= completedSyncDays {
                    satisfied.append(waiter)
                } else {
                    remaining.append(waiter)
                }
            }
            syncWaiters = remaining
            pendingSyncFollowUpDays = remaining.map(\.days).max() ?? 0
            for waiter in satisfied { waiter.continuation.resume(returning: syncResult) }
        }
        scheduleSyncFollowUpIfNeeded()
    }

    /// Schedule one covering follow-up for waiters the finished pass did not satisfy.
    private func scheduleSyncFollowUpIfNeeded() {
        guard !syncWaiters.isEmpty, !syncFollowUpTaskScheduled else { return }
        syncFollowUpTaskScheduled = true
        Task { [weak self] in await self?.runPendingSyncFollowUp() }
    }

    /// Run the single follow-up full sync covering every remaining waiter's day window.
    private func runPendingSyncFollowUp() async {
        syncFollowUpTaskScheduled = false
        // Another pass claimed the bridge first; its finish reschedules if waiters remain.
        guard !syncing, !syncWaiters.isEmpty else { return }
        let days = max(1, max(pendingSyncFollowUpDays, syncWaiters.map(\.days).max() ?? 0))
        pendingSyncFollowUpDays = 0
        _ = await runOwnedSync(days: days, publishRepository: true)
    }

    /// Run the one follow-up observer sync queued while an earlier pass owned the bridge, re-queueing
    /// if another pass claimed it before this task could start.
    private func runPendingObserverSync(days: Int) async {
        if syncing {
            observerSyncPending = true
            observerSyncPendingDays = max(observerSyncPendingDays, days)
            return
        }
        _ = await sync(days: days)
    }

    // MARK: - Write back (NOOP → Health)

    /// Write NOOP's strap-derived data into Apple Health: sleep sessions with full stage segments,
    /// the continuous 1-minute heart-rate stream, strap/manual workouts, and the nightly vitals
    /// (resting HR, HRV, SpO₂, respiratory rate) stamped at that day's wake time.
    ///
    /// Each feature saves independently and guards on ITS OWN type's share status, so one declined
    /// Health checkbox (or a save error) skips that feature without sinking the rest; the first error
    /// is rethrown at the end so `sync` still surfaces it in `lastError` without advancing `lastSync`.
    ///
    /// Dedup model (vitals): each emitted sample carries a deterministic `HKMetadataKeyExternalUUID`
    /// from `noopDeviceId + metric + day`. Before saving, we delete any of *our* prior samples that
    /// carry the same key (scoped to `HKSource.default()` so we never touch another app's data) and
    /// then save the fresh batch. HealthKit assigns a new UUID per save, so the previous strategy
    /// (no metadata, no delete) flooded Health with duplicates on every `sync()`.
    ///
    /// Throws on save failure so the caller can decide whether to advance `lastSync`.
    private func writeBack(whoopStore: WhoopStore, days: Int = 14) async throws {
        guard auth == .authorized else { return }
        let now = Date()
        guard let fromDate = Calendar.current.date(byAdding: .day, value: -days, to: now) else { return }
        let fromTs = Int(fromDate.timeIntervalSince1970)
        let nowTs = Int(now.timeIntervalSince1970)

        // Sleep sessions drive both the sleep write and the vitals' wake-time stamps: computed
        // sessions (deviceId + "-noop") first, imported rows override on startTs collision — the
        // same source precedence as the dailies union below and IntelligenceEngine's sleep reads.
        let computedSleeps = (try? await whoopStore.sleepSessions(deviceId: computedDeviceId, from: fromTs, to: nowTs, limit: 200)) ?? []
        let importedSleeps = (try? await whoopStore.sleepSessions(deviceId: noopDeviceId, from: fromTs, to: nowTs, limit: 200)) ?? []
        var sleepsByStart: [Int: CachedSleepSession] = [:]
        for s in computedSleeps { sleepsByStart[s.startTs] = s }
        for s in importedSleeps { sleepsByStart[s.startTs] = s }
        // A night the strap may still be recording is held back, with its day's vitals, until it closes
        // (`HealthWriteback.nightIsStillOpen`).
        // The strap's own heart rate, the same stream the HR write reads, so an Apple Watch still recording
        // cannot make a strap night that stopped at its sync frontier look finished.
        let newestHeartRateTs = (try? await whoopStore.hrFingerprint(deviceId: noopDeviceId, from: nowTs - 2 * 86_400,
                                                                     to: nowTs).maxTs) ?? 0
        let openStarts = Set(computedSleeps.filter {
            HealthWriteback.nightIsStillOpen(endTs: $0.endTs, newestHeartRateTs: newestHeartRateTs, now: nowTs)
        }.map(\.startTs))
        let sessions = sleepsByStart.keys.sorted().filter { !openStarts.contains($0) }.map { sleepsByStart[$0]! }
        let openDays = Set(computedSleeps.filter { openStarts.contains($0.startTs) }
            .map { HealthKitBridge.dayString(Date(timeIntervalSince1970: TimeInterval($0.endTs))) })

        var firstError: Error?
        func attempt(_ op: () async throws -> Void) async {
            do { try await op() } catch { if firstError == nil { firstError = error } }
        }
        // #1503: one-off sweep to clear records stranded under the OLD device-id-keyed scheme.
        // The old keys embedded the active strap id (`noop:<deviceId>:<kind>:<identity>`), which
        // became unreachable after a re-pair. The new keys drop the id segment, so the normal
        // delete-then-write can never find the old records. This sweep deletes ALL of our prior
        // records in the write-back window by `HKSource.default()` + date range (the same pattern
        // the HR path uses), then the normal writes re-add them under the new keys. Runs once,
        // gated by a UserDefaults flag, BEFORE the new-key writes so nothing is lost.
        await attempt { try await migrateStrandedHealthRecords(fromTs: fromTs, nowTs: nowTs) }
        await attempt { try await writeVitals(whoopStore: whoopStore, days: days, sessions: sessions, holdingDays: openDays) }
        await attempt { try await writeSleep(sessions: sessions) }
        await attempt { try await writeHeartRate(fromTs: fromTs, nowTs: nowTs) }
        await attempt { try await writeWorkouts(whoopStore: whoopStore, fromTs: fromTs, toTs: nowTs) }
        if let firstError { throw firstError }
    }

    /// UserDefaults key for the #1503 stranded-records sweep completion set. Stores the set of
    /// type ids whose sweep delete has SUCCEEDED, so a type that was unauthorized or whose delete
    /// failed is retried on a later write-back run rather than abandoned. Per-type (not a single
    /// boolean) because partial authorization is a supported state: a user who granted sleep but
    /// declined workouts must still get the stranded workouts swept once they later grant workouts,
    /// and a `deleteObjects` that threw must not read as "already done".
    private static let strandedRecordsSweptKey = "hkStrandedRecordsSweptTypes.v1"

    /// Stable type ids used in the per-type swept set. The quantity identifiers are the
    /// `HKQuantityTypeIdentifier` raw values; sleep and workout use fixed labels so the set is
    /// round-trippable through UserDefaults without depending on HealthKit type object identity.
    private static let sleepSweepTypeId = "sleepAnalysis"
    private static let workoutSweepTypeId = "workout"

    /// One-off migration (#1503): delete ALL of our prior Apple Health records in the write-back
    /// window that were written under the old device-id-keyed scheme. The old keys embedded the
    /// active strap id, which became unreachable after a re-pair; the new keys drop the id segment.
    /// This sweep uses `HKSource.default()` + date range (like the HR path) to reach records the
    /// new key-based delete predicate can never find. Runs BEFORE the new-key writes so the fresh
    /// batch re-adds everything under the stable keys.
    ///
    /// Completion is tracked PER-TYPE (not a single boolean): a type is marked swept only when its
    /// `deleteObjects` call returned a result (succeeded, even if it deleted zero records). A type
    /// that was unauthorized or whose delete threw is left un-swept, so a later authorization grant
    /// or a successful retry finishes the migration instead of abandoning the stranded records.
    /// The decision helpers live in `HealthWriteback` so they are unit-tested without HealthKit.
    private func migrateStrandedHealthRecords(fromTs: Int, nowTs: Int) async throws {
        let defaults = UserDefaults.standard
        let swept: Set<String> = Set(defaults.stringArray(forKey: Self.strandedRecordsSweptKey) ?? [])
        let bySource = HKQuery.predicateForObjects(from: HKSource.default())
        let byDate = HKQuery.predicateForSamples(
            withStart: Date(timeIntervalSince1970: TimeInterval(fromTs)),
            end: Date(timeIntervalSince1970: TimeInterval(nowTs) + 60),
            options: [])
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [bySource, byDate])
        var succeededThisRun: Set<String> = []
        // Vitals: each quantity type that carried an id-keyed external UUID.
        for id in Self.quantityWriteIds {
            let typeId = id.rawValue
            guard !swept.contains(typeId),
                  let type = HKQuantityType.quantityType(forIdentifier: id),
                  store.authorizationStatus(for: type) == .sharingAuthorized else { continue }
            // `try?` returns nil on throw — a failure is NOT recorded as swept, so it retries next run.
            if (try? await store.deleteObjects(of: type, predicate: pred)) != nil {
                succeededThisRun.insert(typeId)
            }
        }
        // Sleep.
        if !swept.contains(Self.sleepSweepTypeId),
           let sleep = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
           store.authorizationStatus(for: sleep) == .sharingAuthorized {
            if (try? await store.deleteObjects(of: sleep, predicate: pred)) != nil {
                succeededThisRun.insert(Self.sleepSweepTypeId)
            }
        }
        // Workouts.
        if !swept.contains(Self.workoutSweepTypeId),
           store.authorizationStatus(for: .workoutType()) == .sharingAuthorized {
            if (try? await store.deleteObjects(of: .workoutType(), predicate: pred)) != nil {
                succeededThisRun.insert(Self.workoutSweepTypeId)
            }
        }
        // Persist only the types that actually succeeded this run; the rest stay pending.
        if !succeededThisRun.isEmpty {
            let updated = HealthWriteback.strandedSweepResult(swept: swept, succeededThisRun: succeededThisRun)
            defaults.set(Array(updated), forKey: Self.strandedRecordsSweptKey)
        }
    }

    /// The nightly vitals write (the original write-back), now stamped at the day's wake time when
    /// that day has a sleep session — a real timestamp inside the night the value describes, instead
    /// of a fabricated noon. Keys are unchanged, so re-stamped samples replace their noon ancestors.
    private func writeVitals(whoopStore: WhoopStore, days: Int, sessions: [CachedSleepSession],
                             holdingDays: Set<String> = []) async throws {
        let cal = Calendar.current
        let to = HealthKitBridge.dayString(Date())
        guard let fromDate = cal.date(byAdding: .day, value: -days, to: Date()) else { return }
        let from = HealthKitBridge.dayString(fromDate)

        // day (of wake) → wake instant. Ascending session order means the latest wake of a day wins,
        // matching collectSleep's end-date day attribution.
        var wakeByDay: [String: Date] = [:]
        for s in sessions where s.endTs > s.effectiveStartTs {
            let wake = Date(timeIntervalSince1970: TimeInterval(s.endTs))
            wakeByDay[HealthKitBridge.dayString(wake)] = wake
        }
        // Read NOOP's COMPUTED dailies (deviceId + "-noop"), which is the only place a strap-only
        // user's recovery/HRV/RHR/SpO₂/resp lives, then union with any imported `noopDeviceId` rows so
        // a user who ALSO imported a WHOOP export still gets the imported values. Imported overrides
        // computed per day, matching the dashboard's source precedence.
        let computed = (try? await whoopStore.dailyMetrics(deviceId: computedDeviceId, from: from, to: to)) ?? []
        let imported = (try? await whoopStore.dailyMetrics(deviceId: noopDeviceId, from: from, to: to)) ?? []
        var byDay: [String: DailyMetric] = [:]
        for r in computed { byDay[r.day] = r }   // computed first
        // Imported overrides, EXCEPT for a field the importer cannot populate. See HealthExportMerge: a
        // CSV carries no raw R-R, so an imported row never has `avgSdnn`, and replacing the row wholesale
        // threw away a computed SDNN that was already correct. The export then fell back to `avgHrv`
        // (RMSSD for a strap row) under the SDNN type, turning a right value into a wrong one on every day
        // an import happened to cover (#2264).
        for r in imported { byDay[r.day] = HealthExportMerge.merged(computed: byDay[r.day], imported: r) }
        let rows = byDay.keys.sorted().filter { !holdingDays.contains($0) }.map { byDay[$0]! }

        struct Candidate { let type: HKQuantityType; let key: String; let sample: HKQuantitySample }
        var candidates: [Candidate] = []
        func add(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ value: Double, _ day: String, _ at: Date) {
            guard let type = HKQuantityType.quantityType(forIdentifier: id),
                  store.authorizationStatus(for: type) == .sharingAuthorized else { return }
            // #1503: the key carries NO device-id segment. The previous scheme embedded the active
            // strap id, which is not durable — a re-pair changed it and stranded every prior record
            // in Apple Health as unreachable duplicates. The natural key (`noop:<metric>:<day>`)
            // matches the Android twin and is stable across strap lifecycle changes.
            let key = HealthWriteback.appleHealthVitalKey(metricId: id.rawValue, day: day)
            let sample = HKQuantitySample(
                type: type,
                quantity: .init(unit: unit, doubleValue: value),
                start: at, end: at,
                metadata: [HKMetadataKeyExternalUUID: key]
            )
            candidates.append(Candidate(type: type, key: key, sample: sample))
        }
        // Keys of OUR earlier samples to delete with no replacement: a value this build no longer writes
        // must not survive from a build that did.
        var retracted: [HKQuantityType: [String]] = [:]
        func retract(_ id: HKQuantityTypeIdentifier, _ day: String) {
            guard let type = HKQuantityType.quantityType(forIdentifier: id),
                  store.authorizationStatus(for: type) == .sharingAuthorized else { return }
            retracted[type, default: []].append(HealthWriteback.appleHealthVitalKey(metricId: id.rawValue, day: day))
        }

        for row in rows {
            guard let date = HealthKitBridge.date(from: row.day) else { continue }
            let noon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
            let at = wakeByDay[row.day] ?? noon
            if let rhr = row.restingHr {
                add(.restingHeartRate, HKUnit.count().unitDivided(by: .minute()), Double(rhr), row.day, at)
            }
            // Export only the GENUINE SDNN (v31). `avgSdnn` is the 5-min SDNN index, deliberately
            // window-matched to Apple's own short-window SDNN samples so the written values sit consistently
            // in the user's Health SDNN history (a whole-night SD would land 2-3× high).
            //
            // No `avgHrv` fallback (#2264). Every row here is a strap-computed or WHOOP-imported daily (rows
            // imported FROM Apple Health live under `appleDeviceId` and are never read back out), so `avgHrv` is always
            // RMSSD — a different magnitude that HealthKit has no type for. Writing it under
            // `.heartRateVariabilitySDNN` put a step into the series that no physiology produced, and a
            // Health reader that scores off SDNN took it at face value. A night without an SDNN (not yet
            // re-scored from raw R-R, or a summary-only source such as Oura) exports no HRV instead, and any
            // mislabelled sample an earlier build wrote for that day is retracted.
            if let sdnn = row.avgSdnn {
                add(.heartRateVariabilitySDNN, .secondUnit(with: .milli), sdnn, row.day, at)
            } else {
                retract(.heartRateVariabilitySDNN, row.day)
            }
            if let spo2 = row.spo2Pct {
                add(.oxygenSaturation, .percent(), spo2 / 100, row.day, at)
            }
            if let rr = row.respRateBpm {
                add(.respiratoryRate, HKUnit.count().unitDivided(by: .minute()), rr, row.day, at)
            }
        }
        guard !candidates.isEmpty || !retracted.isEmpty else { return }

        let vitalsFingerprint = (
            candidates.map { "\($0.type.identifier)|\($0.key)|\(Int($0.sample.startDate.timeIntervalSince1970))|\($0.sample.quantity)" }
            + retracted.flatMap { type, keys in keys.map { "del|\(type.identifier)|\($0)" } }
        ).sorted().joined(separator: ";")
        if vitalsFingerprint == lastVitalsWriteFingerprint { return }

        // Delete any of OUR prior samples that carry the same metadata keys, then write the fresh
        // batch. Scoped to HKSource.default() so we never touch a sample written by another app
        // that happens to use the same external UUID. Delete failures are non-fatal (e.g., nothing
        // to delete on first run) — only the save throws.
        let bySource = HKQuery.predicateForObjects(from: HKSource.default())
        var keysByType = Dictionary(grouping: candidates, by: { $0.type }).mapValues { $0.map { $0.key } }
        for (type, keys) in retracted { keysByType[type, default: []] += keys }
        for (type, allKeys) in keysByType {
            let keys = Array(Set(allKeys))
            let byKey = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID,
                                                    allowedValues: keys)
            let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [bySource, byKey])
            _ = try? await self.store.deleteObjects(of: type, predicate: pred)
        }
        if !candidates.isEmpty {
            try await self.store.save(candidates.map { $0.sample })
        }
        lastVitalsWriteFingerprint = vitalsFingerprint
    }

    /// Write each BRIDGED NIGHT (#364) as one `.inBed` sample plus one category sample per stage
    /// segment (`deep → .asleepDeep`, `rem → .asleepREM`, `light → .asleepCore`, `wake → .awake`) —
    /// the same shape Oura and Apple Watch write, so Health renders the full hypnogram. A night the
    /// detector split on a brief mid-night wake exports as ONE entry whose gap is an explicit
    /// `.awake` segment (grouped by `SleepStageTotals.bridgedNightGroups`, the SAME bridge the daily
    /// totals score with, #561); naps never bridge and stay their own entries. Fragments whose
    /// `stagesJSON` carries no timing (the legacy aggregate-minutes shapes) get one honest
    /// `.asleepUnspecified` block instead of fabricated stage placement.
    ///
    /// Dedup: every sample of a night carries `HKMetadataKeyExternalUUID =
    /// noop:sleep:<startTs>` keyed by the group's EARLIEST fragment's immutable detected
    /// onset (a user edit moves the span, never the key). The delete predicate carries EVERY
    /// fragment's key, so a night previously written as two entries fully clears when it becomes
    /// one; delete-then-write scoped to our own `HKSource`, like the vitals. The key carries NO
    /// device-id segment (#1503): the active strap id is not durable, and embedding it stranded
    /// every prior record as unreachable duplicates after a re-pair.
    private func writeSleep(sessions: [CachedSleepSession]) async throws {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis),
              store.authorizationStatus(for: type) == .sharingAuthorized else { return }
        let blocks = sessions.map { SleepStageTotals.NightBlock(start: $0.effectiveStartTs, end: $0.endTs) }
        let groups = SleepStageTotals.bridgedNightGroups(blocks, offsetSec: TimeZone.current.secondsFromGMT())
            .map { g in
                g.indices.map { i -> HealthWriteback.SleepFragment in
                    let s = sessions[i]
                    return .init(startTs: s.startTs, effectiveStartTs: s.effectiveStartTs,
                                 endTs: s.endTs, stagesJSON: s.stagesJSON)
                }
            }
        var samples: [HKCategorySample] = []
        var keys: [String] = []
        for entry in HealthWriteback.mergedSleepPlan(groups: groups) {
            let key = HealthWriteback.appleHealthSleepKey(startTs: entry.keyStartTs)
            let meta = [HKMetadataKeyExternalUUID: key]
            keys.append(contentsOf: entry.allKeyStartTs.map { HealthWriteback.appleHealthSleepKey(startTs: $0) })
            samples.append(HKCategorySample(type: type, value: HKCategoryValueSleepAnalysis.inBed.rawValue,
                                            start: Date(timeIntervalSince1970: TimeInterval(entry.spanStart)),
                                            end: Date(timeIntervalSince1970: TimeInterval(entry.spanEnd)),
                                            metadata: meta))
            for seg in entry.intervals {
                let value: HKCategoryValueSleepAnalysis
                switch seg.kind {
                case .awake:       value = .awake
                case .light:       value = .asleepCore
                case .deep:        value = .asleepDeep
                case .rem:         value = .asleepREM
                case .unspecified: value = .asleepUnspecified
                }
                samples.append(HKCategorySample(
                    type: type, value: value.rawValue,
                    start: Date(timeIntervalSince1970: TimeInterval(seg.start)),
                    end: Date(timeIntervalSince1970: TimeInterval(seg.end)),
                    metadata: meta))
            }
        }
        guard !samples.isEmpty else { return }
        let sleepFingerprint = samples.map {
            "\($0.value)|\(Int($0.startDate.timeIntervalSince1970))|\(Int($0.endDate.timeIntervalSince1970))"
        }.joined(separator: ";")
        if sleepFingerprint == lastSleepWriteFingerprint { return }
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID, allowedValues: keys),
        ])
        _ = try? await store.deleteObjects(of: type, predicate: pred)
        try await store.save(samples)
        lastSleepWriteFingerprint = sleepFingerprint
    }

    /// UserDefaults key for the HR write cursor (the newest bucket ts we've written). Per-strap so a
    /// device switch restarts the backfill for the new strap instead of resuming mid-stream.
    private var hrWriteCursorKey: String { "hkHRWriteCursor.v1.\(noopDeviceId)" }
    private var hrWriteFingerprintKey: String { "hkHRWriteFP.v1.\(noopDeviceId)" }

    /// Write the strap's continuous heart rate as 1-minute mean samples — the same `hrBuckets` SQL
    /// the charts read (measured-first, PPG fallback), so Health sees exactly what NOOP plots. Raw
    /// ~1 Hz is deliberately downsampled: a fully-worn day is ~86k samples, which bloats the Health
    /// store; 1/min matches Apple Watch's background cadence.
    ///
    /// Dedup: forward-only cursor plus a 48 h rewrite window. Each run deletes OUR OWN prior HR
    /// samples in `[windowStart, now]` (source-scoped, date-range predicate — far cheaper than per-
    /// sample external-UUID keys at this volume) and rewrites the window, so a strap offload that
    /// backfills a recent night reconciles. Offloads older than 48 h behind the cursor are missed
    /// until the cursor is cleared — accepted trade-off for not re-walking 14 days every sync.
    private func writeHeartRate(fromTs: Int, nowTs: Int) async throws {
        guard let type = HKQuantityType.quantityType(forIdentifier: .heartRate),
              store.authorizationStatus(for: type) == .sharingAuthorized else { return }
        let cursor = UserDefaults.standard.integer(forKey: hrWriteCursorKey)
        let windowStart = cursor > 0 ? max(fromTs, cursor - 48 * 3600) : fromTs
        // Use the same active/registered/canonical union as the charts (#2644). Re-pairing
        // banks HR under a registry id, so reading only `noopDeviceId` silently misses it.
        let buckets = await repo.hrBuckets(from: windowStart, to: nowTs, bucketSeconds: 60)
        guard !buckets.isEmpty else { return }
        let hrFingerprint = "\(windowStart)|\(buckets.count)|\(buckets.first?.ts ?? 0)|\(buckets.last?.ts ?? 0)|\(Int((buckets.last?.bpm ?? 0).rounded()))"
        if UserDefaults.standard.string(forKey: hrWriteFingerprintKey) == hrFingerprint { return }

        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForSamples(withStart: Date(timeIntervalSince1970: TimeInterval(windowStart)),
                                        end: Date(timeIntervalSince1970: TimeInterval(nowTs) + 60),
                                        options: []),
        ])
        _ = try? await store.deleteObjects(of: type, predicate: pred)

        // Built off the main actor: ~2.9k samples per run, ~20k on the first. Same values as before.
        let samples = await Task.detached(priority: .utility) {
            Self.heartRateSamples(type: type, buckets: buckets, nowTs: nowTs)
        }.value
        // First run backfills ~20k samples (14 d × 1440/day); chunk the saves so no single HealthKit
        // transaction is oversized. Cursor only advances past what actually saved.
        var lastSaved = cursor
        var pending = samples[...]
        var pendingTs = buckets.map(\.ts)[...]
        while !pending.isEmpty {
            let chunk = Array(pending.prefix(5000))
            let chunkTs = Array(pendingTs.prefix(5000))
            pending = pending.dropFirst(chunk.count)
            pendingTs = pendingTs.dropFirst(chunk.count)
            try await store.save(chunk)
            lastSaved = max(lastSaved, chunkTs.last ?? lastSaved)
            UserDefaults.standard.set(lastSaved, forKey: hrWriteCursorKey)
        }
        UserDefaults.standard.set(hrFingerprint, forKey: hrWriteFingerprintKey)
    }

    nonisolated private static func heartRateSamples(type: HKQuantityType, buckets: [HRBucket],
                                                     nowTs: Int) -> [HKQuantitySample] {
        let unit = HKUnit.count().unitDivided(by: .minute())
        return buckets.map { b in
            let start = Date(timeIntervalSince1970: TimeInterval(b.ts))
            // Span the bucket, clamped so a bucket at the window edge can't end in the future
            // (HealthKit rejects future-dated samples).
            let end = Date(timeIntervalSince1970: TimeInterval(min(b.ts + 60, nowTs)))
            return HKQuantitySample(type: type, quantity: .init(unit: unit, doubleValue: b.bpm),
                                    start: start, end: max(start, end))
        }
    }

    /// Write strap-detected and manual workouts into Health via `HKWorkoutBuilder`, with an
    /// `activeEnergyBurned` sample when the row has energy and a distance sample for distance
    /// sports. Workouts whose source is `apple-health` are EXCLUDED — those were imported FROM
    /// Health, and writing them back would duplicate the user's own Apple Watch/gym-app workouts.
    ///
    /// Dedup: `HKMetadataKeyExternalUUID = noop:workout:<startTs>` in the workout
    /// metadata; delete-then-write scoped to our own source, like sleep and the vitals. The key
    /// carries NO device-id segment (#1503): the active strap id is not durable, and embedding it
    /// stranded every prior workout as unreachable duplicates after a re-pair. Matches the Android
    /// twin's `noop-workout-<startTs>` `clientRecordId`.
    /// How many workout rows each write-back read asks the store for, per source.
    ///
    /// Named rather than inline because [deleteOrphanedWorkouts] has to compare against it: a read that
    /// comes back holding exactly this many rows may have been truncated, and a truncated read cannot be
    /// used to decide that a Health workout has no counterpart. (#2210)
    private static let workoutReadLimit = 500

    /// Delete the workouts we wrote into [fromTs, toTs] whose key is no longer among [keeping].
    ///
    /// Reads the window back from Health and deletes only objects that are ours by source AND carry a
    /// `noop:workout:` external UUID, so a workout written by another app, or by us under some future
    /// scheme, is never touched. Everything removed was observed first; nothing is deleted by range.
    ///
    /// A workout of ours with no external UUID at all is LEFT ALONE. It cannot be matched against the
    /// store, so deleting it would be guessing, and the #1503 sweep already exists for that class.
    ///
    /// Deleting an `HKWorkout` does NOT delete the energy and distance samples `writeWorkouts` attached
    /// through its `HKWorkoutBuilder`; they stay in Health as orphans. So `writeWorkouts` tags each of
    /// them with the workout's own external UUID, and this function removes them by that key first
    /// (`deleteWorkoutChildren`). Samples written by an older build carry no key and cannot be reached
    /// here; the user-initiated `removeDuplicateNoopActiveEnergy` dedupes those.
    ///
    /// Note also that this reads. `authorizationStatus` reports SHARE permission only, and HealthKit
    /// does not let an app ask whether it may read. With write granted and read withheld the query
    /// returns nothing rather than failing, so reconciliation quietly does nothing and the duplicates
    /// stay. That fails safe, but it fails silent.
    private func deleteOrphanedWorkouts(fromTs: Int, toTs: Int, keeping: Set<String>) async {
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            // `.strictStartDate`, and it is load-bearing. A workout is an INTERVAL, and the default
            // options match anything overlapping the window, while the store read this is compared
            // against filters `startTs >= from AND startTs <= to`. Without strict matching, a workout
            // that began before `fromTs` and was still running at it is matched here, is absent from the
            // store read, and would therefore be deleted as an orphan. `fromTs` is a rolling 14-day
            // boundary recomputed on every write-back, so it lands mid-workout sooner or later.
            //
            // The heart-rate writer this reconciliation is modelled on uses the default options, and is
            // right to: its samples are instantaneous, so overlapping the window and starting inside it
            // are the same question. For an interval type they are not.
            HKQuery.predicateForSamples(withStart: Date(timeIntervalSince1970: TimeInterval(fromTs)),
                                        end: Date(timeIntervalSince1970: TimeInterval(toTs)),
                                        options: [.strictStartDate]),
        ])
        let orphans: [HKWorkout] = await withCheckedContinuation { (cont: CheckedContinuation<[HKWorkout], Never>) in
            let q = HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: pred,
                                  limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                var out: [HKWorkout] = []
                for case let workout as HKWorkout in samples ?? [] {
                    guard let uuid = workout.metadata?[HKMetadataKeyExternalUUID] as? String,
                          uuid.hasPrefix(HealthWriteback.appleHealthWorkoutKeyPrefix) else { continue }
                    if !keeping.contains(uuid) { out.append(workout) }
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
        guard !orphans.isEmpty else { return }
        await deleteWorkoutChildren(keys: orphans.compactMap { $0.metadata?[HKMetadataKeyExternalUUID] as? String })
        _ = try? await store.delete(orphans)
    }

    /// Delete the active-energy and distance samples THIS app attached to workouts carrying [keys].
    /// Predicate per type: `HKQuery.predicateForObjects(from: HKSource.default())` AND
    /// `HKMetadataKeyExternalUUID in keys` (all keys start with `noop:workout:`). Another source's
    /// samples fail the source clause regardless of their metadata, so Apple Watch, Yazio and WHOOP
    /// samples are unreachable. Failures are non-fatal, as for every other delete here.
    private func deleteWorkoutChildren(keys: [String]) async {
        guard !keys.isEmpty else { return }
        let ids: [HKQuantityTypeIdentifier] = [.activeEnergyBurned, .distanceWalkingRunning, .distanceCycling]
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID, allowedValues: keys),
        ])
        for id in ids {
            guard let t = HKQuantityType.quantityType(forIdentifier: id) else { continue }
            _ = try? await store.deleteObjects(of: t, predicate: pred)
        }
    }

    /// Remove our Health copy of the workout keyed by `startTs` (workout, then its tagged energy/distance samples),
    /// then write back. Called with a re-timed workout's OLD start: the key follows the start, so the old copy
    /// would otherwise linger until the orphan sweep. Scoped to this app's own source and key, like every delete here.
    func removeWorkoutCopy(startTs: Int) async {
        refreshAuthIfPreviouslyGranted()
        guard auth == .authorized else { return }
        let key = HealthWriteback.appleHealthWorkoutKey(startTs: startTs)
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID, allowedValues: [key]),
        ])
        _ = try? await store.deleteObjects(of: .workoutType(), predicate: pred)
        await deleteWorkoutChildren(keys: [key])
        lastWorkoutsWriteFingerprint = nil
        _ = await writeBackAfterNewData()
    }

    /// nil on a query error, so a failed read is never taken for "nothing there".
    private func ownSamples(of type: HKSampleType, matching pred: NSPredicate) async -> [HKSample]? {
        await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit,
                                  sortDescriptors: nil) { _, samples, error in
                cont.resume(returning: error == nil ? (samples ?? []) : nil)
            }
            store.execute(q)
        }
    }

    /// User-initiated cleanup, never automatic. Runs the normal write-back FIRST so in-window workouts
    /// already hold their tagged, workout-linked copy. Then reads every `activeEnergyBurned` sample whose
    /// source is this app (`HKSource.default()` only), groups them by (start, end, kcal rounded to 0.001)
    /// and deletes all but ONE per group. The kept copy is the one an own HKWorkout points at, else the one
    /// carrying `HKMetadataKeyExternalUUID`, else the smallest UUID. A workout-linked copy is never deleted,
    /// so a workout older than the write-back window keeps its energy. If any read fails nothing is deleted.
    /// Returns (removed, kept), or nil if a read or a delete failed.
    func removeDuplicateNoopActiveEnergy() async -> (removed: Int, kept: Int)? {
        guard auth == .authorized, !syncing,
              let type = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
              store.authorizationStatus(for: type) == .sharingAuthorized else { return nil }
        syncing = true   // same single-flight gate as writeBackAfterNewData
        syncingFullPass = false
        inFlightSyncResult = nil
        inFlightSyncDays = 0
        defer { finishHealthPass() }
        guard let whoopStore = await repo.storeHandle() else { return nil }
        try? await writeBack(whoopStore: whoopStore)
        let mine = HKQuery.predicateForObjects(from: HKSource.default())
        guard let all = (await ownSamples(of: type, matching: mine))?.compactMap({ $0 as? HKQuantitySample }),
              let workouts = await ownSamples(of: .workoutType(), matching: mine) else { return nil }
        var linked = Set<UUID>()
        for w in workouts {
            guard let w = w as? HKWorkout,
                  let kids = await ownSamples(of: type, matching: HKQuery.predicateForObjects(from: w)) else { return nil }
            linked.formUnion(kids.map(\.uuid))
        }
        let groups = Dictionary(grouping: all) { s in
            "\(s.startDate.timeIntervalSince1970)|\(s.endDate.timeIntervalSince1970)|\((s.quantity.doubleValue(for: .kilocalorie()) * 1000).rounded())"
        }
        var doomed: [HKObject] = []
        for (_, g) in groups where g.count > 1 {
            let keep = g.first { linked.contains($0.uuid) }
                ?? g.first { $0.metadata?[HKMetadataKeyExternalUUID] != nil }
                ?? g.min { $0.uuid.uuidString < $1.uuid.uuidString }!
            doomed += g.filter { $0.uuid != keep.uuid && !linked.contains($0.uuid) }
        }
        for batch in stride(from: 0, to: doomed.count, by: 500) {
            do { try await store.delete(Array(doomed[batch..<min(batch + 500, doomed.count)])) } catch { return nil }
        }
        return (doomed.count, groups.count)
    }

    private func writeWorkouts(whoopStore: WhoopStore, fromTs: Int, toTs: Int) async throws {
        guard store.authorizationStatus(for: .workoutType()) == .sharingAuthorized else { return }
        // Read result kept OPTIONAL rather than collapsed with `?? []`, because the reconciliation below
        // has to tell "the store holds no workouts here" apart from "the read failed". Collapsed, a
        // transient read error would look like an empty window and delete every workout we had written
        // into it. (#2210)
        let mineRead = try? await whoopStore.workouts(deviceId: noopDeviceId, from: fromTs, to: toTs,
                                                      limit: Self.workoutReadLimit)
        let computedRead = try? await whoopStore.workouts(deviceId: computedDeviceId, from: fromTs, to: toTs,
                                                         limit: Self.workoutReadLimit)
        let mine = mineRead ?? []
        let computed = computedRead ?? []
        var byKey: [String: WorkoutRow] = [:]
        for w in computed + mine where w.source != HealthKitBridge.appleWorkoutSource {
            byKey["\(w.startTs):\(w.sport)"] = w
        }
        let rows = byKey.values.sorted { $0.startTs < $1.startTs }

        func key(_ row: WorkoutRow) -> String { HealthWriteback.appleHealthWorkoutKey(startTs: row.startTs) }

        // #2210: remove workouts we wrote that the store no longer holds. The delete below only ever
        // names the keys it is about to rewrite, so a row that LEFT the store keeps its Health copy for
        // good: a detected bout dropped for overlapping an Apple workout, a bout whose startTs drifted
        // and was rewritten under a new key, or a workout deleted, dismissed or merged in the app.
        //
        // Deliberately NOT a range delete. This reads the window back, keeps only what carries our own
        // key, and deletes the ones absent from `rows`, so nothing is removed that was not first
        // observed and identified as ours. A blind range delete would also have to trust that the store
        // read returned everything, and the two guards below are exactly the cases where it did not.
        //
        // Runs BEFORE the empty-rows return: a window whose last workout was deleted in the app is the
        // case where every Health copy is an orphan, and returning early would leave all of them.
        let workoutsAuthSig = [
            HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned).map { store.authorizationStatus(for: $0).rawValue } ?? -1,
            HKQuantityType.quantityType(forIdentifier: .distanceWalkingRunning).map { store.authorizationStatus(for: $0).rawValue } ?? -1,
            HKQuantityType.quantityType(forIdentifier: .distanceCycling).map { store.authorizationStatus(for: $0).rawValue } ?? -1,
            store.authorizationStatus(for: HKSeriesType.workoutRoute()).rawValue,
        ].map(String.init).joined(separator: ",")
        let routeMap = RouteStore.loadMap()
        let workoutsFingerprint = workoutsAuthSig + "|" + rows.map { r in
            let rLen = routeMap[RouteStore.key(startTs: r.startTs, sport: r.sport)]?.polyline.count ?? 0
            return "\(r.startTs):\(r.endTs):\(r.sport):\(r.energyKcal.map { Int(($0 * 10).rounded()) } ?? -1):\(r.distanceM.map { Int($0.rounded()) } ?? -1):\(rLen)"
        }.joined(separator: ";")
        if workoutsFingerprint == lastWorkoutsWriteFingerprint { return }

        if mineRead != nil, computedRead != nil,
           mine.count < Self.workoutReadLimit, computed.count < Self.workoutReadLimit {
            await deleteOrphanedWorkouts(fromTs: fromTs, toTs: toTs, keeping: Set(rows.map(key)))
        }

        guard !rows.isEmpty else {
            lastWorkoutsWriteFingerprint = workoutsFingerprint
            return
        }
        let pred = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeyExternalUUID,
                                        allowedValues: rows.map(key)),
        ])
        _ = try? await store.deleteObjects(of: .workoutType(), predicate: pred)
        // The workout delete leaves its attached energy/distance samples behind, so remove them by key too.
        await deleteWorkoutChildren(keys: rows.map(key))

        for row in rows {
            let start = Date(timeIntervalSince1970: TimeInterval(row.startTs))
            let end = Date(timeIntervalSince1970: TimeInterval(row.endTs))
            guard end > start else { continue }
            let config = HKWorkoutConfiguration()
            config.activityType = Self.activityType(forSport: row.sport)
            let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())
            do {
                try await builder.beginCollection(at: start)
                try await builder.addMetadata([HKMetadataKeyExternalUUID: key(row)])
                var extras: [HKSample] = []
                if let kcal = row.energyKcal, kcal > 0,
                   let t = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
                   store.authorizationStatus(for: t) == .sharingAuthorized {
                    extras.append(HKQuantitySample(type: t, quantity: .init(unit: .kilocalorie(), doubleValue: kcal),
                                                   start: start, end: end,
                                                   metadata: [HKMetadataKeyExternalUUID: key(row)]))
                }
                if let meters = row.distanceM, meters > 0,
                   let id = Self.distanceTypeId(forSport: row.sport),
                   let t = HKQuantityType.quantityType(forIdentifier: id),
                   store.authorizationStatus(for: t) == .sharingAuthorized {
                    extras.append(HKQuantitySample(type: t, quantity: .init(unit: .meter(), doubleValue: meters),
                                                   start: start, end: end,
                                                   metadata: [HKMetadataKeyExternalUUID: key(row)]))
                }
                if !extras.isEmpty { try await builder.addSamples(extras) }
                try await builder.endCollection(at: end)
                let workout = try await builder.finishWorkout()

                // #2340: workout route write-back. Load the encoded polyline and its original point
                // measurements from the Apple-only side-store and attach them to the finished workout.
                // We only do this if the workout type supports a distance (GPS) route.
                if let workout,
                   Self.distanceTypeId(forSport: row.sport) != nil,
                   store.authorizationStatus(for: HKSeriesType.workoutRoute()) == .sharingAuthorized,
                   let route = RouteStore.loadWithPoints(startTs: row.startTs, sport: row.sport),
                   !route.polyline.isEmpty,
                   route.hasExportableMeasurements,
                   let points = route.points {
                    let routeBuilder = HKWorkoutRouteBuilder(healthStore: store, device: .local())
                    do {
                        let locs = points.map { point in
                            CLLocation(coordinate: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon),
                                       altitude: 0, horizontalAccuracy: point.accuracyM, verticalAccuracy: -1,
                                       timestamp: Date(timeIntervalSince1970: Double(point.tMs) / 1000))
                        }
                        try await routeBuilder.insertRouteData(locs)
                        try await routeBuilder.finishRoute(with: workout, metadata: nil)
                    } catch {
                        // Route is optional enrichment. Discard its uncommitted series and retain the workout.
                        routeBuilder.discard()
                        // HealthKit route attachment failures are intentionally silent: writeBack's
                        // lastError describes workout/sync failures, while this enrichment can safely be retried.
                    }
                }
            } catch {
                builder.discardWorkout()
                throw error
            }
        }
        lastWorkoutsWriteFingerprint = workoutsFingerprint
    }

    /// Reverse of `sportName`: NOOP's sport label → the `HKWorkoutActivityType` written to Health.
    /// Labels the forward map collapses (e.g. boxing/kickboxing → "Boxing") reverse to the first
    /// member; unknown labels fall back to `.other`, never dropped.
    private static func activityType(forSport sport: String) -> HKWorkoutActivityType {
        if sport == LiftingImporter.sport { return .traditionalStrengthTraining }
        switch sport.lowercased() {
        case "running":       return .running
        case "walking":       return .walking
        case "hiking":        return .hiking
        case "cycling":       return .cycling
        case "hiit":          return .highIntensityIntervalTraining
        case "core training": return .coreTraining
        case "yoga":          return .yoga
        case "pilates":       return .pilates
        case "rowing":        return .rowing
        case "elliptical":    return .elliptical
        case "stairs":        return .stairClimbing
        case "jump rope":     return .jumpRope
        case "boxing":        return .boxing
        case "basketball":    return .basketball
        case "soccer":        return .soccer
        case "football":      return .americanFootball
        case "baseball":      return .baseball
        case "badminton":     return .badminton
        case "tennis":        return .tennis
        case "table tennis":  return .tableTennis
        case "volleyball":    return .volleyball
        case "squash":        return .squash
        case "martial arts":  return .martialArts
        case "dancing":       return .dance
        case "golf":          return .golf
        case "climbing":      return .climbing
        case "skiing":        return .downhillSkiing
        case "snowboarding":  return .snowboarding
        case "swimming":      return .swimming
        case "surfing":       return .surfingSports
        case "paddling":      return .paddleSports
        case "sauna":         return .preparationAndRecovery   // recovery, not exercise; no kcal row => no energy sample
        default:              return .other
        }
    }

    /// Which distance quantity a sport's `distanceM` maps to; nil for sports whose Health distance
    /// type NOOP doesn't request share access for (e.g. swimming).
    private static func distanceTypeId(forSport sport: String) -> HKQuantityTypeIdentifier? {
        switch sport.lowercased() {
        case "running", "walking", "hiking": return .distanceWalkingRunning
        case "cycling":                      return .distanceCycling
        default:                             return nil
        }
    }

    private struct DayAgg {
        var restingHr: Double?; var avgHr: Double?; var maxHr: Double?; var hrv: Double?
        var spo2: Double?; var respRate: Double?; var steps: Double?
        var activeKcal: Double?; var basalKcal: Double?; var vo2max: Double?
        var weightKg: Double?; var bodyFatPct: Double?; var leanMassKg: Double?; var bmi: Double?
        var asleepMin: Double?; var deepMin: Double?; var remMin: Double?; var coreMin: Double?
        var waterMl: Double?
        var dietaryKcal: Double?
    }

    /// Excludes NOOP's own write-back samples from reads, so the two-way sync never reads its own
    /// output back in as "apple-health" data — which would make the strap and "Apple Health" plot the
    /// same line for a strap-only user, and bias the apple-health average for someone who also has a
    /// watch. `HKSource.default()` is this app's own source. (Reimplemented from @vulnix0x4's PR #375.)
    nonisolated private static var notNoopAuthored: NSPredicate {
        NSCompoundPredicate(notPredicateWithSubpredicate: HKQuery.predicateForObjects(from: [HKSource.default()]))
    }

    /// Hourly cumulative step counts over `[start, end)`, bucketed by HOUR instead of day so a backfill
    /// can show the shape of a day rather than one flattened total. Throws on a HealthKit query error
    /// so a transient failure is never mistaken for an empty window.
    nonisolated private static func collectHourlyStepsValues(store: HKHealthStore,
                                                             start: Date, end: Date) async throws -> [(ts: Int, steps: Int)] {
        guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return [] }
        let cal = Calendar.current
        let anchor = cal.startOfDay(for: start)
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate),
            Self.notNoopAuthored,
        ])
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[(ts: Int, steps: Int)], Error>) in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate,
                                                options: .cumulativeSum, anchorDate: anchor,
                                                intervalComponents: DateComponents(hour: 1))
            q.initialResultsHandler = { _, results, error in
                if let error {
                    cont.resume(throwing: error)
                    return
                }
                var rows: [(ts: Int, steps: Int)] = []
                results?.enumerateStatistics(from: start, to: end) { stats, _ in
                    if let sum = stats.sumQuantity() {
                        let steps = Int(sum.doubleValue(for: .count()).rounded())
                        rows.append((ts: Int(stats.startDate.timeIntervalSince1970), steps: steps))
                    }
                }
                cont.resume(returning: rows)
            }
            store.execute(q)
        }
    }

    /// What one HealthKit aggregate read is worth to a caller that will WRITE the result.
    ///
    /// `appleDaily`, `dailyMetric` and `metricSeries` all upsert with `column = excluded.column`, so a
    /// nil carried into a write REPLACES a stored value. A nil that came from a failed query therefore
    /// erases a good reading rather than recording an absence, which is #2561.
    ///
    /// `unavailable` is deliberately NOT a failure. A quantity type this device does not have will never
    /// have one, so absence IS the true answer and writing it is correct. Folding the two together would
    /// let one missing type abort every Health sync forever on that device.
    enum HealthRead: Sendable {
        /// The query ran. Whatever it found, including nothing, is authoritative.
        case read
        /// The quantity type does not exist on this device. Nothing to read, now or later.
        case unavailable
        /// The query failed. The result says nothing about the metric and must not be written.
        case failed
    }

    nonisolated private static func collectValues(store: HKHealthStore,
                                                  _ id: HKQuantityTypeIdentifier, unit: HKUnit,
                                                  start: Date, end: Date,
                                                  op: HKStatisticsOptions) async -> (HealthRead, [String: Double]) {
        guard let type = HKQuantityType.quantityType(forIdentifier: id) else { return (.unavailable, [:]) }
        let cal = Calendar.current
        let anchor = cal.startOfDay(for: start)
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate),
            Self.notNoopAuthored,
        ])
        return await withCheckedContinuation { (cont: CheckedContinuation<(HealthRead, [String: Double]), Never>) in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate,
                                                options: op, anchorDate: anchor,
                                                intervalComponents: DateComponents(day: 1))
            q.initialResultsHandler = { _, results, error in
                guard error == nil, let results else { cont.resume(returning: (.failed, [:])); return }
                var out: [String: Double] = [:]
                results.enumerateStatistics(from: start, to: end) { stats, _ in
                    let q: HKQuantity?
                    switch op {
                    case .cumulativeSum:      q = stats.sumQuantity()
                    case .discreteAverage:    q = stats.averageQuantity()
                    case .discreteMax:        q = stats.maximumQuantity()
                    case .discreteMostRecent: q = stats.mostRecentQuantity()
                    default:                  q = stats.averageQuantity()
                    }
                    if let q { out[HealthKitBridge.dayString(stats.startDate)] = q.doubleValue(for: unit) }
                }
                cont.resume(returning: (.read, out))
            }
            store.execute(q)
        }
    }

    /// Fetch daily average and max heart rate in a single HKStatisticsCollectionQuery pass instead of
    /// scanning the heartRate table twice.
    nonisolated private static func collectHeartRateAvgMax(store: HKHealthStore,
                                                           start: Date, end: Date) async -> (HealthRead, [String: Double], [String: Double]) {
        guard let type = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return (.unavailable, [:], [:]) }
        let unit = HKUnit.count().unitDivided(by: .minute())
        let cal = Calendar.current
        let anchor = cal.startOfDay(for: start)
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate),
            Self.notNoopAuthored,
        ])
        return await withCheckedContinuation { (cont: CheckedContinuation<(HealthRead, [String: Double], [String: Double]), Never>) in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: predicate,
                                                options: [.discreteAverage, .discreteMax], anchorDate: anchor,
                                                intervalComponents: DateComponents(day: 1))
            q.initialResultsHandler = { _, results, error in
                guard error == nil, let results else { cont.resume(returning: (.failed, [:], [:])); return }
                var avgs: [String: Double] = [:]
                var maxs: [String: Double] = [:]
                results.enumerateStatistics(from: start, to: end) { stats, _ in
                    let day = HealthKitBridge.dayString(stats.startDate)
                    if let avg = stats.averageQuantity() { avgs[day] = avg.doubleValue(for: unit) }
                    if let mx = stats.maximumQuantity() { maxs[day] = mx.doubleValue(for: unit) }
                }
                cont.resume(returning: (.read, avgs, maxs))
            }
            store.execute(q)
        }
    }

    private struct SleepDayMinutes: Sendable {
        let asleep: Double?
        let deep: Double?
        let rem: Double?
        let core: Double?
    }

    nonisolated private static func collectSleepValues(store: HKHealthStore,
                                                       start: Date, end: Date) async -> [String: SleepDayMinutes] {
        guard let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return [:] }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: end, options: []),
            Self.notNoopAuthored,
        ])
        return await withCheckedContinuation { (cont: CheckedContinuation<[String: SleepDayMinutes], Never>) in
            let q = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                var asleep: [String: Double] = [:], deep: [String: Double] = [:]
                var rem: [String: Double] = [:], core: [String: Double] = [:]
                for case let s as HKCategorySample in samples ?? [] {
                    let mins = s.endDate.timeIntervalSince(s.startDate) / 60
                    let day = HealthKitBridge.dayString(s.endDate)
                    switch s.value {
                    case HKCategoryValueSleepAnalysis.asleepDeep.rawValue:
                        deep[day, default: 0] += mins; asleep[day, default: 0] += mins
                    case HKCategoryValueSleepAnalysis.asleepREM.rawValue:
                        rem[day, default: 0] += mins; asleep[day, default: 0] += mins
                    case HKCategoryValueSleepAnalysis.asleepCore.rawValue, HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue:
                        core[day, default: 0] += mins; asleep[day, default: 0] += mins
                    default:
                        break
                    }
                }
                var out: [String: SleepDayMinutes] = [:]
                for day in Set(asleep.keys) {
                    out[day] = SleepDayMinutes(asleep: asleep[day], deep: deep[day], rem: rem[day], core: core[day])
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }

    // MARK: - Workouts (#835)

    /// Individual caffeine samples in the window, newest first (#949).
    /// Returns nil when the read FAILED, as distinct from an empty array meaning "no caffeine logged".
    nonisolated private static func collectCaffeineValues(store: HKHealthStore,
                                                          start: Date, end: Date) async -> [CaffeineIntake]? {
        guard let type = HKQuantityType.quantityType(forIdentifier: .dietaryCaffeine) else { return nil }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate),
            Self.notNoopAuthored,
        ])
        return await withCheckedContinuation { (cont: CheckedContinuation<[CaffeineIntake]?, Never>) in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
            let q = HKSampleQuery(sampleType: type, predicate: predicate,
                                  limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, samples, error in
                guard error == nil, let samples = samples as? [HKQuantitySample] else {
                    cont.resume(returning: nil); return
                }
                let out: [CaffeineIntake] = samples.compactMap { s in
                    let mg = s.quantity.doubleValue(for: .gramUnit(with: .milli))
                    guard mg.isFinite, mg > 0 else { return nil }
                    return CaffeineIntake(id: s.uuid, at: s.startDate, mg: mg,
                                          externalId: s.uuid.uuidString)
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }

    private func collectWorkouts(start: Date, end: Date, existing: [WorkoutRow]) async -> [WorkoutRow] {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate),
            Self.notNoopAuthored,
        ])
        let hkStore = self.store
        let workoutsAndRows: [HKWorkout] = await withCheckedContinuation { (cont: CheckedContinuation<[HKWorkout], Never>) in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
            let q = HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: predicate,
                                  limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, samples, _ in
                cont.resume(returning: (samples ?? []).compactMap { $0 as? HKWorkout })
            }
            hkStore.execute(q)
        }
        guard !workoutsAndRows.isEmpty else { return [] }

        let existingByKey = Dictionary(existing.map { ("\($0.startTs)|\($0.sport)", $0) },
                                       uniquingKeysWith: { _, last in last })
        let existingRouteKeys = Set(RouteStore.loadMap().keys)
        let settleCutoff = end.addingTimeInterval(-6 * 3600)
        let profile = repo.strainProfile
        let effortMethod = PuffinExperiment.effortMethod
        let hrDeviceIds = Repository.workoutHrDeviceIds(
            source: Self.appleWorkoutSource,
            activeStrapId: repo.deviceId,
            importedIds: repo.importedReadIds)
        let whoopStore = await repo.storeHandle()

        // Partition workouts into already-settled rows (0 HealthKit queries!) vs ones that actually
        // need HealthKit route/HR/step enrichment.
        var rowsByIndex: [Int: WorkoutRow] = [:]
        var toFetch: [(index: Int, workout: HKWorkout, needRoute: Bool, needHRAndSteps: Bool)] = []
        for (index, workout) in workoutsAndRows.enumerated() {
            let startTs = Int(workout.startDate.timeIntervalSince1970)
            let endTs = max(Int(workout.endDate.timeIntervalSince1970), startTs)
            let sport = Self.sportName(workout.workoutActivityType)
            let routeKey = RouteStore.key(startTs: startTs, sport: sport)
            let settled = workout.endDate < settleCutoff

            if settled, let cached = settledAppleWorkoutsByUUID[workout.uuid] {
                rowsByIndex[index] = cached
                continue
            }

            let existingRow = existingByKey["\(startTs)|\(sport)"]
            let metadataMatches: Bool = {
                guard let e = existingRow else { return false }
                let kcal = workout.totalEnergyBurned?.doubleValue(for: .kilocalorie())
                let dist = workout.totalDistance?.doubleValue(for: .meter())
                let kcalSame = (e.energyKcal == nil && kcal == nil)
                    || (e.energyKcal != nil && kcal != nil && abs(e.energyKcal! - kcal!) < 0.5)
                let distSame = (e.distanceM == nil && dist == nil)
                    || (e.distanceM != nil && dist != nil && abs(e.distanceM! - dist!) < 1.0)
                return e.endTs == endTs && kcalSame && distSame
            }()

            let hasRouteOrChecked = existingRouteKeys.contains(routeKey) || checkedWorkoutRouteUUIDs.contains(workout.uuid)
            let needRoute = !hasRouteOrChecked && (workout.totalDistance?.doubleValue(for: .meter()) ?? 0 > 0 || !settled)
            let hasHRorChecked = metadataMatches && settled && (existingRow?.avgHr != nil || checkedWorkoutHRUUIDs.contains(workout.uuid))
            let needHRAndSteps = !hasHRorChecked

            if !needRoute, !needHRAndSteps, let existingRow {
                rowsByIndex[index] = existingRow
                settledAppleWorkoutsByUUID[workout.uuid] = existingRow
                continue
            }
            toFetch.append((index, workout, needRoute, needHRAndSteps))
        }

        // Enrich only new / unsettled workouts concurrently (bounded to 4 in flight) and run route
        // encoding + strain scoring off the main actor.
        struct EnrichedWorkout: Sendable {
            let index: Int
            let uuid: UUID
            let settled: Bool
            let checkedRoute: Bool
            let checkedHR: Bool
            let row: WorkoutRow
            let route: (route: WorkoutRoute, startTs: Int, sport: String)?
        }

        var importedRoutes: [(route: WorkoutRoute, startTs: Int, sport: String)] = []
        if !toFetch.isEmpty {
            let enriched: [EnrichedWorkout] = await withTaskGroup(of: EnrichedWorkout.self) { group in
                var nextIdx = 0
                let maxConcurrent = 4
                func enqueue(_ item: (index: Int, workout: HKWorkout, needRoute: Bool, needHRAndSteps: Bool)) {
                    let workout = item.workout
                    let settled = workout.endDate < settleCutoff
                    let existingRow = existingByKey["\(Int(workout.startDate.timeIntervalSince1970))|\(Self.sportName(workout.workoutActivityType))"]
                    group.addTask {
                        let startTs = Int(workout.startDate.timeIntervalSince1970)
                        let endTs = max(Int(workout.endDate.timeIntervalSince1970), startTs)
                        let sport = Self.sportName(workout.workoutActivityType)

                        async let routePointsTask: [WorkoutRoutePoint]? = item.needRoute
                            ? Self.fetchWorkoutRoute(for: workout, store: hkStore)
                            : nil
                        async let appleSamplesTask: [HRSample] = item.needHRAndSteps
                            ? Self.fetchWorkoutHeartRate(for: workout, store: hkStore)
                            : []
                        async let stepsTask: Int? = item.needHRAndSteps
                            ? Self.fetchWorkoutSteps(for: workout, store: hkStore)
                            : existingRow?.steps

                        let routePoints = await routePointsTask
                        let builtRoute: (route: WorkoutRoute, startTs: Int, sport: String)? = {
                            guard let routePoints, routePoints.count >= 2 else { return nil }
                            let latLngs = routePoints.map { RouteMath.LatLng($0.lat, $0.lon) }
                            let polyline = RouteMath.encode(latLngs)
                            let distanceM = RouteMath.totalMeters(latLngs)
                            return (WorkoutRoute(polyline: polyline, distanceM: distanceM, points: routePoints),
                                    startTs, sport)
                        }()

                        let row: WorkoutRow
                        if !item.needHRAndSteps, let existingRow {
                            row = existingRow
                        } else {
                            let appleSamples = await appleSamplesTask
                            let steps = await stepsTask
                            var samples = appleSamples
                            var effort = profile.flatMap { Self.scoredEffort(appleSamples, profile: $0, method: effortMethod) }
                            if effort == nil, let profile, let whoopStore, !hrDeviceIds.isEmpty {
                                let strapSamples: [HRSample]
                                if hrDeviceIds.count == 1 {
                                    strapSamples = (try? await whoopStore.hrSamples(deviceId: hrDeviceIds[0], from: startTs, to: endTs, limit: 20_000)) ?? []
                                } else {
                                    var byTs: [Int: HRSample] = [:]
                                    for devId in hrDeviceIds {
                                        let list = (try? await whoopStore.hrSamples(deviceId: devId, from: startTs, to: endTs, limit: 20_000)) ?? []
                                        for s in list where byTs[s.ts] == nil { byTs[s.ts] = s }
                                    }
                                    strapSamples = byTs.values.sorted { $0.ts < $1.ts }
                                }
                                if let strapEffort = Self.scoredEffort(strapSamples, profile: profile, method: effortMethod) {
                                    effort = strapEffort
                                    samples = strapSamples
                                }
                            }
                            let heartRate: (avg: Int, peak: Int)? = {
                                guard !samples.isEmpty else { return nil }
                                let mean = Int((Double(samples.reduce(0) { $0 + $1.bpm }) / Double(samples.count)).rounded())
                                return (mean, samples.map(\.bpm).max() ?? mean)
                            }()
                            row = WorkoutRow(
                                startTs: startTs, endTs: endTs,
                                sport: sport,
                                source: HealthKitBridge.appleWorkoutSource,
                                durationS: workout.duration > 0 ? workout.duration : Double(endTs - startTs),
                                energyKcal: workout.totalEnergyBurned?.doubleValue(for: .kilocalorie()),
                                avgHr: heartRate?.avg, maxHr: heartRate?.peak, strain: effort,
                                distanceM: workout.totalDistance?.doubleValue(for: .meter()),
                                zonesJSON: nil, notes: nil, steps: steps)
                        }
                        return EnrichedWorkout(index: item.index, uuid: workout.uuid, settled: settled,
                                               checkedRoute: item.needRoute, checkedHR: item.needHRAndSteps,
                                               row: row, route: builtRoute)
                    }
                }
                while nextIdx < min(maxConcurrent, toFetch.count) {
                    enqueue(toFetch[nextIdx])
                    nextIdx += 1
                }
                var results: [EnrichedWorkout] = []
                results.reserveCapacity(toFetch.count)
                for await result in group {
                    results.append(result)
                    if nextIdx < toFetch.count {
                        enqueue(toFetch[nextIdx])
                        nextIdx += 1
                    }
                }
                return results
            }
            for item in enriched {
                rowsByIndex[item.index] = item.row
                if item.checkedRoute { checkedWorkoutRouteUUIDs.insert(item.uuid) }
                if item.checkedHR { checkedWorkoutHRUUIDs.insert(item.uuid) }
                if item.settled { settledAppleWorkoutsByUUID[item.uuid] = item.row }
                if let route = item.route { importedRoutes.append(route) }
            }
        }
        if !importedRoutes.isEmpty { RouteStore.storeAll(importedRoutes) }
        return workoutsAndRows.indices.compactMap { rowsByIndex[$0] }
    }

    /// Beats an imported workout must carry before its EFFORT is scored.
    ///
    /// Effort integrates time in heart-rate zones, so it needs a session actually measured rather than a
    /// few beats sampled from one. Avg and Max deliberately do NOT sit behind this: they are honest at
    /// any sample count, and gating them here left workouts blank that HealthKit could answer.
    nonisolated private static let effortMinimumSamples = 20

    /// Seconds an imported workout's beats must span before its EFFORT is scored. See
    /// [effortMinimumSamples]; twenty beats crowded into a minute is not ten minutes of measurement.
    nonisolated private static let effortMinimumSpanSeconds = 600

    /// Score a workout only when its source stream has enough independent coverage to represent the
    /// session. Used first for HealthKit-associated HR and then for the WHOOP fallback; source samples
    /// are intentionally never combined.
    nonisolated private static func scoredEffort(_ samples: [HRSample],
                                                 profile: Repository.StrainProfile,
                                                 method: StrainScorer.Method) -> Double? {
        guard let first = samples.first, let last = samples.last,
              samples.count >= effortMinimumSamples,
              last.ts - first.ts >= effortMinimumSpanSeconds else { return nil }
        return StrainScorer.strain(samples, maxHR: profile.hrMax,
                                   method: method,
                                   sex: profile.sex)
    }

    /// HealthKit has no direct step-count property on HKWorkout; query step samples for its time window.
    /// Return nil on query failure or no usable samples, preserving "unknown" rather than reporting zero.
    nonisolated private static func fetchWorkoutSteps(for workout: HKWorkout,
                                                       store: HKHealthStore) async -> Int? {
        guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate,
                                                     options: .strictStartDate)
        return await withCheckedContinuation { (cont: CheckedContinuation<Int?, Never>) in
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate,
                                          options: .cumulativeSum) { _, statistics, error in
                guard error == nil,
                      let total = statistics?.sumQuantity()?.doubleValue(for: .count()),
                      total.isFinite, total >= 0 else {
                    cont.resume(returning: nil); return
                }
                cont.resume(returning: Int(total.rounded()))
            }
            store.execute(query)
        }
    }

    /// Read only HR samples associated with this HealthKit workout, excluding samples authored by NOOP.
    /// The workout association prevents same-window samples from unrelated sessions being counted.
    nonisolated private static func fetchWorkoutHeartRate(for workout: HKWorkout,
                                                           store: HKHealthStore) async -> [HRSample] {
        guard let type = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return [] }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: workout),
            Self.notNoopAuthored,
        ])
        return await withCheckedContinuation { (cont: CheckedContinuation<[HRSample], Never>) in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: [sort]) { _, samples, error in
                guard error == nil, let samples = samples as? [HKQuantitySample] else {
                    cont.resume(returning: []); return
                }
                let unit = HKUnit.count().unitDivided(by: .minute())
                let result = samples.compactMap { sample -> HRSample? in
                    let bpm = sample.quantity.doubleValue(for: unit)
                    guard bpm.isFinite, bpm >= 25, bpm <= 240 else { return nil }
                    return HRSample(ts: Int(sample.startDate.timeIntervalSince1970), bpm: Int(bpm.rounded()))
                }
                cont.resume(returning: result)
            }
            store.execute(query)
        }
    }

    /// #1205: fetch the GPS route and its original timing/accuracy for a single `HKWorkout`.
    /// Queries `HKWorkoutRoute` samples overlapping the workout's time range, then collects all
    /// `CLLocation` waypoints from each route via `HKWorkoutRouteQuery`. Returns `nil` when there
    /// is no route, the user has not granted route read access, or HealthKit reports an error —
    /// all of which are graceful skips (the workout imports without a map, same as today).
    nonisolated static func fetchWorkoutRoute(for workout: HKWorkout, store: HKHealthStore) async -> [WorkoutRoutePoint]? {
        let routeType = HKSeriesType.workoutRoute()
        let predicate = HKQuery.predicateForSamples(withStart: workout.startDate, end: workout.endDate, options: .strictStartDate)
        // First: query for HKWorkoutRoute samples associated with this workout.
        let routes: [HKWorkoutRoute] = await withCheckedContinuation { (cont: CheckedContinuation<[HKWorkoutRoute], Never>) in
            let q = HKSampleQuery(sampleType: routeType, predicate: predicate,
                                  limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                let routeSamples = (samples as? [HKWorkoutRoute]) ?? []
                cont.resume(returning: routeSamples)
            }
            store.execute(q)
        }
        guard !routes.isEmpty else { return nil }
        // Second: collect CLLocation waypoints from each route. HKWorkoutRouteQuery calls its
        // handler repeatedly with batches of locations; `done: true` marks the end of one route.
        var points: [WorkoutRoutePoint] = []
        for route in routes {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let query = HKWorkoutRouteQuery(route: route) { _, locations, done, _ in
                    for loc in locations ?? [] {
                        points.append(WorkoutRoutePoint(lat: loc.coordinate.latitude,
                                                        lon: loc.coordinate.longitude,
                                                        accuracyM: loc.horizontalAccuracy,
                                                        tMs: Int64(loc.timestamp.timeIntervalSince1970 * 1000)))
                    }
                    if done { cont.resume(returning: ()) }
                }
                store.execute(query)
            }
        }
        return points.isEmpty ? nil : points
    }

    /// Source tag stamped on workouts imported from Apple Health. Matches the macOS importer's
    /// `WorkoutSource.appleHealthSource` ("apple-health") and `appleDeviceId`, so the workout list and
    /// source filters treat an iOS-read workout exactly like a macOS-imported one.
    nonisolated static let appleWorkoutSource = "apple-health"

    /// Map an `HKWorkoutActivityType` to NOOP's human sport label. Strength training routes to the
    /// shared lifting sport so a gym session lands in the Lifting lane; anything we don't name explicitly
    /// falls back to a generic "Workout" rather than an opaque numeric type.
    nonisolated private static func sportName(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running:                    return "Running"
        case .walking:                    return "Walking"
        case .hiking:                     return "Hiking"
        case .cycling:                    return "Cycling"
        case .traditionalStrengthTraining,
             .functionalStrengthTraining: return LiftingImporter.sport
        case .highIntensityIntervalTraining: return "HIIT"
        case .coreTraining:               return "Core training"
        case .yoga:                       return "Yoga"
        case .pilates:                    return "Pilates"
        case .rowing:                     return "Rowing"
        case .elliptical:                 return "Elliptical"
        case .stairClimbing, .stairs:     return "Stairs"
        case .jumpRope:                   return "Jump rope"
        case .boxing, .kickboxing:        return "Boxing"
        case .basketball:                 return "Basketball"
        case .soccer:                     return "Soccer"
        case .americanFootball:           return "Football"
        case .baseball:                   return "Baseball"
        case .badminton:                  return "Badminton"
        case .tennis:                     return "Tennis"
        case .tableTennis:                return "Table tennis"
        case .volleyball:                 return "Volleyball"
        case .squash, .racquetball:       return "Squash"
        case .martialArts, .taiChi:       return "Martial arts"
        case .dance, .cardioDance, .socialDance: return "Dancing"
        case .golf:                       return "Golf"
        case .climbing:                   return "Climbing"
        case .downhillSkiing, .crossCountrySkiing: return "Skiing"
        case .snowboarding:               return "Snowboarding"
        case .swimming:                   return "Swimming"
        case .surfingSports:              return "Surfing"
        case .paddleSports:               return "Paddling"
        default:                          return "Workout"
        }
    }

    // MARK: - Entitlement detection (#348)

    /// True when this running build actually carries the `com.apple.developer.healthkit` entitlement —
    /// i.e. it can genuinely reach Apple Health. False for a free-Apple-ID / AltStore / Sideloadly
    /// re-sign, which strips the HealthKit capability: the framework links and `isHealthDataAvailable()`
    /// is still true, but `requestAuthorization` is a dead-end and the app can never appear under
    /// Settings › Health › Data Access & Devices.
    ///
    /// Resolution order (most authoritative first), mirroring `IOSDiagnostics`'s profile parse:
    ///  1. If an `embedded.mobileprovision` is present (every dev / sideloaded / TestFlight build ships
    ///     one), slice the wrapped XML plist and look for `com.apple.developer.healthkit` in its
    ///     `Entitlements` dict. A free re-sign re-writes this profile WITHOUT that key. This is the
    ///     definitive signal and is unaffected by whether the user later granted/denied permission.
    ///  2. No embedded profile → an App Store install (App Store strips it). Those are properly signed
    ///     with whatever capabilities the app declares, so treat the entitlement as PRESENT. This is the
    ///     conservative default: it never down-routes a legitimately-signed build, so a user who simply
    ///     denied permission keeps the normal Settings guidance rather than the file-import reroute.
    ///
    /// Computed once and cached: the bundle's profile can't change within a process lifetime.
    static let hasHealthKitEntitlement: Bool = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else {
            // No embedded profile = App Store build = properly signed. Assume present.
            return true
        }
        guard let xmlStart = data.range(of: Data("<?xml".utf8)),
              let xmlEnd = data.range(of: Data("</plist>".utf8)) else {
            // Profile present but unparseable — don't claim a missing entitlement off a parse failure;
            // assume present so we never wrongly down-route a real build.
            return true
        }
        let plistData = data.subdata(in: xmlStart.lowerBound..<xmlEnd.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else {
            return true
        }
        // The key is present (and truthy) on an entitled build; a free re-sign omits it entirely.
        return entitlements["com.apple.developer.healthkit"] != nil
    }()

    // MARK: - Date helpers

    // LOCAL civil day: the rest of the store keys days by the device-local civil day —
    // AppleHealthAggregator.localDay shifts each sample into its own offset, and
    // Repository.dayFormatter leaves timeZone at the default (local) zone. The
    // HKStatisticsCollectionQuery here already buckets in Calendar.current (anchor =
    // startOfDay, interval = 1 day), so labelling those local-midnight bucket starts with a
    // matching local formatter is strictly 1:1; using UTC instead mislabelled a full local day
    // under the previous UTC date for users east of UTC, so apple-health rows never merged with
    // the strap-computed/imported rows for the same civil day.
    // `nonisolated` so the HealthKit query completion handlers — which HealthKit invokes on a private
    // background queue (a nonisolated context) — can label day buckets without a main-actor-isolation
    // warning. They only read a thread-safe DateFormatter, so this is safe off the main actor.
    // Thread-safe local civil day formatting without a shared mutable DateFormatter (concurrent
    // HealthKit callbacks execute on multiple background queues simultaneously).
    nonisolated private static func dayString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    nonisolated private static func date(from day: String) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        return Calendar.current.date(from: DateComponents(year: y, month: m, day: d))
    }
}
#endif
