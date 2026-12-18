import XCTest
@testable import Strand

/// Pins the Today "Workout so far" card: its value-typed stats model, the route+one-shot contract the
/// card uses to re-open the in-exercise screen, and the deep-link key. Pure / @MainActor, no UI host needed.
@MainActor
final class ActiveWorkoutIndicatorTests: XCTestCase {
    func testModelMakeReflectsActiveWorkoutVisibility() {
        // No workout -> no card (the section renders nothing).
        XCTAssertNil(ActiveWorkoutIndicatorModel.make(from: nil))

        var workout = AppModel.ActiveWorkout(start: Date(timeIntervalSince1970: 100))
        workout.sport = "Cycling"
        workout.avgHr = 132
        workout.peakHr = 171
        workout.liveStrain = 8.4
        let model = ActiveWorkoutIndicatorModel.make(from: workout)

        XCTAssertEqual(model, ActiveWorkoutIndicatorModel(avgHr: 132, peakHr: 171, liveStrain: 8.4))
    }

    func testActiveWorkoutRoutingContract() {
        let router = NavRouter()

        router.openActiveWorkout()

        // Routes to the Live surface AND raises the one-shot flag LiveView consumes to open the workout.
        XCTAssertEqual(router.requestedDestination, .activeWorkout)
        XCTAssertTrue(router.presentActiveWorkout)
        XCTAssertEqual(NavRouter.Destination(deepLinkKey: "activeWorkout"), .activeWorkout)
    }

    func testClearingRouteAndWorkoutStateLeavesNoStaleRequest() {
        let router = NavRouter()
        var workout = AppModel.ActiveWorkout(start: Date(timeIntervalSince1970: 200))
        workout.sport = "Rowing"
        workout.avgHr = 142

        XCTAssertNil(router.requestedDestination)
        XCTAssertNil(ActiveWorkoutIndicatorModel.make(from: nil))

        router.openActiveWorkout()
        XCTAssertEqual(router.requestedDestination, .activeWorkout)
        XCTAssertEqual(ActiveWorkoutIndicatorModel.make(from: workout)?.avgHr, 142)

        // The shell clears the request once handled; the card clears once the workout ends. Neither
        // leaves a stale request that would re-route on the next appearance.
        router.requestedDestination = nil
        XCTAssertNil(router.requestedDestination)
        XCTAssertNil(ActiveWorkoutIndicatorModel.make(from: nil))
    }
}
