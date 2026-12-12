import Cocoa
import XCTest
@testable import Rectangle

class SpaceManagerTests: XCTestCase {
    private final class SpaceState {
        var current: UInt64 = 57
        var memberships: [UInt64]? = [57]
        var target: AdjacentManagedSpace? = AdjacentManagedSpace(sourceID: 57, destinationID: 10, displayIdentifier: "display")
        var automaticArrival = true
        private let center: NotificationCenter
        private var observer: NSObjectProtocol?
        init(_ center: NotificationCenter) {
            self.center = center
            observer = center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.automaticArrival, let target = self.target else { return }
                self.current = target.destinationID
                self.memberships = [target.destinationID]
            }
        }
        deinit { if let observer { center.removeObserver(observer) } }
    }

    private final class TestElement: AccessibilityElement {
        var testWindowID: CGWindowID? = 42
        let testTitleBarFrame: CGRect?
        let testBundleIdentifier: String?
        var testFrame: CGRect
        var testSheet = false
        var testModal = false
        var testMinimized = false
        var testFullScreen = false
        var testPositionSettable = true

        init(titleBarFrame: CGRect?, bundleIdentifier: String? = nil, frame: CGRect? = nil) {
            testTitleBarFrame = titleBarFrame
            testBundleIdentifier = bundleIdentifier
            testFrame = frame ?? titleBarFrame.map {
                CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: max(300, $0.height))
            } ?? .null
            super.init(AXUIElementCreateSystemWide())
        }

        override var titleBarFrame: CGRect? { testTitleBarFrame }
        override var windowId: CGWindowID? { testWindowID }
        override var bundleIdentifier: String? { testBundleIdentifier }
        override var frame: CGRect { testFrame }
        override var pid: pid_t? { 42 }
        override var isSheet: Bool? { testSheet }
        override var isModal: Bool? { testModal }
        override var isMinimized: Bool? { testMinimized }
        override var isFullScreen: Bool? { testFullScreen }
        override var isPositionSettable: Bool? { testPositionSettable }
    }

    private final class DragResolverSpy: SpaceDragTargetResolving {
        var targets: [SpaceDragTarget]
        var valid = true
        private(set) var recorded = [SpaceDragTarget]()
        private(set) var forgotten = 0

        init(points: [CGPoint]) {
            targets = points.enumerated().map {
                SpaceDragTarget(point: $0.element,
                                source: .titleBar,
                                hitRole: .window,
                                score: 100 - $0.offset)
            }
        }

        func candidates(for windowElement: AccessibilityElement) -> [SpaceDragTarget] { targets }
        func isValid(_ target: SpaceDragTarget, for windowElement: AccessibilityElement) -> Bool { valid }
        func recordSuccess(_ target: SpaceDragTarget, for windowElement: AccessibilityElement) {
            recorded.append(target)
        }
        func forgetSuccess(for windowElement: AccessibilityElement) {
            forgotten += 1
        }
    }

    private final class EventPosterSpy: SpaceMoveEventPosting {
        var mouseLocation: CGPoint?
        var accessibilityAuthorized = true
        var leftMouseButtonPressed = false
        var gesturePhaseDelay: TimeInterval = 0
        var prepareResult = true
        var warpResult = true
        var mouseDownResult = true
        var failedDragPhase: SpaceMouseDragPhase?
        var failedPhase: SpaceGesturePhase?
        var dragHandler: ((SpaceMouseDragPhase) -> Void)?

        private(set) var prepared = [(SpaceDirection, CGPoint, CGPoint)]()
        private(set) var warps = [CGPoint]()
        private(set) var mouseDownCount = 0
        private(set) var dragPhases = [SpaceMouseDragPhase]()
        private(set) var phases = [SpaceGesturePhase]()
        private(set) var mouseUpPoints = [CGPoint]()
        private(set) var discardCount = 0

        init(mouseLocation: CGPoint?) {
            self.mouseLocation = mouseLocation
        }

        func prepare(direction: SpaceDirection, at dragPoint: CGPoint, probePoint: CGPoint) -> Bool {
            prepared.append((direction, dragPoint, probePoint))
            return prepareResult
        }

        func warpMouse(to point: CGPoint) -> Bool {
            warps.append(point)
            if warpResult {
                mouseLocation = point
            }
            return warpResult
        }

        func postMouseDown() -> Bool {
            mouseDownCount += 1
            return mouseDownResult
        }

        func postMouseDragged(_ phase: SpaceMouseDragPhase) -> Bool {
            dragPhases.append(phase)
            guard phase != failedDragPhase else { return false }
            if let prepared = prepared.last {
                mouseLocation = phase == .outward ? prepared.2 : prepared.1
            }
            dragHandler?(phase)
            return true
        }

        func postGesturePhase(_ phase: SpaceGesturePhase) -> Bool {
            phases.append(phase)
            return phase != failedPhase
        }

        func postMouseUp(at point: CGPoint) -> Bool {
            mouseUpPoints.append(point)
            return true
        }

        func discardPreparedEvents() {
            discardCount += 1
        }
    }

    private final class PhysicalInputMonitorSpy: SpacePhysicalInputMonitoring {
        private var handler: (() -> Void)?
        private(set) var startCount = 0
        private(set) var stopCount = 0

        func start(_ handler: @escaping () -> Void) {
            startCount += 1
            self.handler = handler
        }

        func stop() {
            stopCount += 1
            handler = nil
        }

        func trigger() {
            handler?()
        }
    }

    private final class SchedulerSpy {
        private struct Scheduled {
            let deadline: TimeInterval
            let order: Int
            let action: () -> Void
        }

        private(set) var delays = [TimeInterval]()
        private var scheduled = [Scheduled]()
        private var now: TimeInterval = 0
        private var nextOrder = 0

        func schedule(delay: TimeInterval, action: @escaping () -> Void) {
            delays.append(delay)
            scheduled.append(Scheduled(deadline: now + delay, order: nextOrder, action: action))
            nextOrder += 1
        }

        func runNext(file: StaticString = #filePath, line: UInt = #line) {
            guard let nextIndex = scheduled.indices.min(by: {
                let lhs = scheduled[$0]
                let rhs = scheduled[$1]
                return lhs.deadline == rhs.deadline ? lhs.order < rhs.order : lhs.deadline < rhs.deadline
            }) else {
                XCTFail("Expected a scheduled Space move event", file: file, line: line)
                return
            }
            let next = scheduled.remove(at: nextIndex)
            now = next.deadline
            next.action()
        }

        func runUntil(
            _ condition: () -> Bool,
            limit: Int = 100,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            for _ in 0..<limit {
                if condition() { return }
                runNext(file: file, line: line)
            }
            XCTFail("Scheduled Space move did not reach the expected state", file: file, line: line)
        }
    }

    private func manager(
        poster: EventPosterSpy,
        scheduler: SchedulerSpy,
        window: AccessibilityElement?,
        notificationCenter: NotificationCenter = NotificationCenter(),
        resolver: DragResolverSpy? = nil,
        physicalInputMonitor: PhysicalInputMonitorSpy = PhysicalInputMonitorSpy(),
        snapshotProvider: SpaceWindowSnapshotProvider? = nil,
        neighborAvailable: @escaping (SpaceDirection, CGPoint) -> Bool? = { _, _ in true },
        displayIdentifierAtPoint: @escaping (CGPoint) -> String? = { _ in "display" },
        windowDisplayIdentifier: @escaping (CGWindowID) -> String? = { _ in "display" },
        coordinator: SpaceOperationCoordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
        raise: @escaping (AccessibilityElement) -> Void = { _ in },
        frontmost: @escaping (CGWindowID, String) -> Bool? = { _, _ in true },
        spaceState: SpaceState? = nil
    ) -> SpaceManager {
        let testWindow = window as? TestElement
        let originalFrame = testWindow?.testFrame
        poster.dragHandler = { phase in
            guard let testWindow, let originalFrame else { return }
            switch phase {
            case .outward:
                testWindow.testFrame.origin.x = originalFrame.origin.x + 8
            case .back, .hold:
                testWindow.testFrame = originalFrame
            }
        }
        let dragPoint = window?.titleBarFrame.map {
            CGPoint(x: $0.minX + min(100, $0.width / 2), y: $0.midY)
        } ?? .zero
        let resolver = resolver ?? DragResolverSpy(points: [dragPoint])
        let spaceState = spaceState ?? SpaceState(notificationCenter)
        if let display = windowDisplayIdentifier(window?.windowId ?? 42), let target = spaceState.target {
            spaceState.target = AdjacentManagedSpace(sourceID: target.sourceID, destinationID: target.destinationID,
                                                     displayIdentifier: display)
        }
        return SpaceManager(
            eventPoster: poster,
            physicalInputMonitor: physicalInputMonitor,
            dragTargetResolver: resolver,
            scheduler: scheduler.schedule,
            frontWindowProvider: { window },
            windowSnapshotProvider: snapshotProvider ?? { element in
                SpaceWindowSnapshot(windowId: 42,
                                    pid: element.pid,
                                    frame: element.frame,
                                    level: 0,
                                    isOnScreen: !element.frame.isNull)
            },
            neighborAvailable: neighborAvailable,
            displayIdentifierAtPoint: displayIdentifierAtPoint,
            windowDisplayIdentifier: windowDisplayIdentifier,
            workspaceNotificationCenter: notificationCenter,
            coordinator: coordinator, raiseWindow: raise, windowIsFrontmost: frontmost,
            targetSpaceProvider: { _, _ in spaceState.target },
            windowSpacesProvider: { _ in spaceState.memberships }, currentSpaceProvider: { _ in spaceState.current }
        )
    }

    func testDragFallbackOnlyTriesTargetsOnTheWindowDisplay() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        let scheduler = SchedulerSpy()
        let resolver = DragResolverSpy(points: [
            CGPoint(x: 600, y: 115),
            CGPoint(x: 200, y: 115)
        ])
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 600, height: 30)),
            resolver: resolver,
            displayIdentifierAtPoint: { $0.x < 500 ? "left" : "right" },
            windowDisplayIdentifier: { _ in "left" }
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(poster.prepared.map(\.1), [CGPoint(x: 200, y: 115)])
        XCTAssertEqual(poster.warps, [CGPoint(x: 200, y: 115)])
    }

    func testFallbackIgnoresUnrelatedNotificationsUntilExactDesktopAndMembershipArrive() {
        let notifications = NotificationCenter(), state = SpaceState(NotificationCenter())
        state.automaticArrival = false
        let poster = EventPosterSpy(mouseLocation: .zero), scheduler = SchedulerSpy()
        var raises = 0
        let subject = manager(poster: poster, scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
            notificationCenter: notifications, raise: { _ in raises += 1 }, spaceState: state)
        XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        for _ in 0..<3 { scheduler.runNext() }
        XCTAssertEqual(raises, 0)
        XCTAssertTrue(poster.mouseUpPoints.isEmpty)
        state.current = 10 // Switching without the window is still incomplete.
        for _ in 0..<3 { scheduler.runNext() }
        XCTAssertEqual(raises, 0)
        state.memberships = [10]
        scheduler.runUntil { !subject.isSpaceActionInProgress } // No notification is necessary.
        XCTAssertEqual(raises, 1)
    }

    func testFallbackNeverRaisesAfterAnUnexpectedSpaceChange() {
        let notifications = NotificationCenter(), state = SpaceState(NotificationCenter())
        state.automaticArrival = false
        let poster = EventPosterSpy(mouseLocation: .zero), scheduler = SchedulerSpy()
        var raises = 0
        let subject = manager(poster: poster, scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
            notificationCenter: notifications, raise: { _ in raises += 1 }, spaceState: state)
        XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }
        state.current = 999
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertFalse(subject.isSpaceActionInProgress)
        XCTAssertEqual(raises, 0)
        XCTAssertEqual(poster.mouseUpPoints.count, 1)
    }

    func testFallbackRejectsUnknownTargetAndOffscreenSnapshotBeforeMouseDown() {
        for missingTarget in [true, false] {
            let state = SpaceState(NotificationCenter())
            if missingTarget { state.target = nil }
            let poster = EventPosterSpy(mouseLocation: .zero), scheduler = SchedulerSpy()
            let subject = manager(poster: poster, scheduler: scheduler,
                window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
                snapshotProvider: { element in SpaceWindowSnapshot(windowId: 42, pid: element.pid, frame: element.frame,
                                                                  level: 0, isOnScreen: missingTarget) }, spaceState: state)
            XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.nextSpace)))
            XCTAssertTrue(poster.prepared.isEmpty)
        }
    }

    func testDragFallbackRejectsWindowAssignedToAnotherDisplay() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        let scheduler = SchedulerSpy()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
            displayIdentifierAtPoint: { _ in "left" },
            windowDisplayIdentifier: { _ in "right" }
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(poster.prepared.isEmpty)
        XCTAssertTrue(poster.warps.isEmpty)
        XCTAssertTrue(scheduler.delays.isEmpty)
    }

    func testDragFallbackDoesNothingAtEitherSpaceBoundary() {
        let availabilities: [Bool?] = [false, nil]
        for hasNeighbor in availabilities {
            let poster = EventPosterSpy(mouseLocation: .zero)
            let scheduler = SchedulerSpy()
            let window = TestElement(titleBarFrame: CGRect(x: 20, y: 60, width: 600, height: 24))
            let manager = manager(
                poster: poster,
                scheduler: scheduler,
                window: window,
                neighborAvailable: { _, _ in hasNeighbor }
            )

            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.prevSpace)))
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
            XCTAssertTrue(poster.prepared.isEmpty)
            XCTAssertTrue(poster.warps.isEmpty)
            XCTAssertEqual(poster.mouseDownCount, 0)
            XCTAssertTrue(scheduler.delays.isEmpty)
        }
    }

    func testMovePostsCompleteGestureAndReleasesAfterSpaceChange() {
        let window = TestElement(titleBarFrame: CGRect(x: 1_200, y: 40, width: 800, height: 28))
        let originalCursor = CGPoint(x: -400, y: 300)
        let poster = EventPosterSpy(mouseLocation: originalCursor)
        let scheduler = SchedulerSpy()
        let notifications = NotificationCenter()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: window,
            notificationCenter: notifications
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))

        let dragPoint = CGPoint(x: 1_300, y: 54)
        XCTAssertEqual(poster.prepared.first?.0, .next)
        XCTAssertEqual(poster.prepared.first?.1, dragPoint)
        XCTAssertEqual(poster.warps, [dragPoint])
        XCTAssertEqual(poster.mouseDownCount, 1)
        XCTAssertEqual(scheduler.delays, [1.5, 0.035])

        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }

        XCTAssertEqual(poster.phases, [.began, .changed, .ended])
        XCTAssertEqual(poster.dragPhases, [.outward, .back])
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        scheduler.runUntil { !manager.isSpaceActionInProgress }

        XCTAssertEqual(poster.mouseUpPoints, [dragPoint])
        XCTAssertEqual(poster.warps, [dragPoint, originalCursor])
        XCTAssertEqual(poster.discardCount, 1)

        // The timeout remains queued but is invalidated by the transaction ID.
        scheduler.runNext()
        XCTAssertEqual(poster.mouseUpPoints.count, 1)
    }

    func testMacOS27GesturePhasesArePaced() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        poster.gesturePhaseDelay = 0.01
        let scheduler = SchedulerSpy()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began] }
        XCTAssertEqual(poster.phases, [.began])
        XCTAssertEqual(scheduler.delays.last, 0.01)

        scheduler.runNext()
        XCTAssertEqual(poster.phases, [.began, .changed])

        scheduler.runNext()
        XCTAssertEqual(poster.phases, [.began, .changed, .ended])
    }

    func testDragReleasesBeforeRaisingAndRetriesUntilDestinationOrderIsStable() {
        let window = TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        let poster = EventPosterSpy(mouseLocation: .zero)
        let scheduler = SchedulerSpy()
        let notifications = NotificationCenter()
        var frontmost = false
        var raises = 0
        let manager = manager(poster: poster, scheduler: scheduler, window: window,
                              notificationCenter: notifications, raise: { _ in
            XCTAssertEqual(poster.mouseUpPoints.count, 1)
            raises += 1
            if raises == 2 { frontmost = true }
        }, frontmost: { _, _ in frontmost })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(raises, 2)
        XCTAssertEqual(poster.mouseUpPoints.count, 1)
        XCTAssertEqual(poster.warps.last, .zero)
    }

    func testUserInputAfterDragReleaseCancelsDestinationRaiseRetries() {
        let window = TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        let poster = EventPosterSpy(mouseLocation: .zero)
        let scheduler = SchedulerSpy()
        let notifications = NotificationCenter()
        let input = PhysicalInputMonitorSpy()
        var raises = 0
        let manager = manager(poster: poster, scheduler: scheduler, window: window,
                              notificationCenter: notifications, physicalInputMonitor: input,
                              raise: { _ in raises += 1 }, frontmost: { _, _ in false })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        scheduler.runUntil { raises == 1 }
        input.trigger()
        scheduler.runNext()
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertEqual(raises, 1)
        XCTAssertEqual(poster.mouseUpPoints.count, 1)
        XCTAssertNotEqual(poster.warps.last, .zero)
    }

    func testTimeoutAlwaysReleasesDragAndAllowsAnotherMove() {
        let poster = EventPosterSpy(mouseLocation: CGPoint(x: 300, y: 300))
        let scheduler = SchedulerSpy()
        let window = TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        let manager = manager(poster: poster, scheduler: scheduler, window: window)

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(poster.mouseDownCount, 1)

        scheduler.runUntil { poster.mouseUpPoints.count == 1 }

        XCTAssertEqual(poster.mouseUpPoints.count, 1)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(poster.mouseDownCount, 2)
    }

    func testDeinitReleasesDragAndRestoresUntouchedCursor() {
        let originalCursor = CGPoint(x: 300, y: 300)
        let poster = EventPosterSpy(mouseLocation: originalCursor)
        let scheduler = SchedulerSpy()
        var subject: SpaceManager? = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        )

        XCTAssertTrue(subject?.execute(parameters: ExecutionParameters(.nextSpace)) == true)
        subject = nil

        XCTAssertEqual(poster.mouseUpPoints, [CGPoint(x: 200, y: 115)])
        XCTAssertEqual(poster.warps, [CGPoint(x: 200, y: 115), originalCursor])
    }

    func testCursorIsNotRestoredAfterUserMovesIt() {
        let poster = EventPosterSpy(mouseLocation: CGPoint(x: 300, y: 300))
        let scheduler = SchedulerSpy()
        let notifications = NotificationCenter()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
            notificationCenter: notifications
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }
        let userLocation = CGPoint(x: 900, y: 700)
        poster.mouseLocation = userLocation
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        scheduler.runNext()

        XCTAssertEqual(poster.mouseUpPoints, [userLocation])
        XCTAssertEqual(poster.warps.count, 1)
    }

    func testGestureFailureImmediatelyReleasesDrag() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        poster.failedPhase = .changed
        let scheduler = SchedulerSpy()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.prevSpace)))
        scheduler.runUntil { poster.mouseUpPoints.count == 1 }

        XCTAssertEqual(poster.phases, [.began, .changed, .ended])
        XCTAssertEqual(poster.mouseUpPoints.count, 1)
        XCTAssertEqual(poster.discardCount, 1)
    }

    func testPhysicalInputAfterGestureBeganClosesGestureBeforeReleasingDrag() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        poster.gesturePhaseDelay = 0.01
        let scheduler = SchedulerSpy()
        let monitor = PhysicalInputMonitorSpy()
        let manager = manager(poster: poster, scheduler: scheduler,
                              window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
                              physicalInputMonitor: monitor)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began] }
        monitor.trigger()
        XCTAssertEqual(poster.phases, [.began, .ended])
        XCTAssertEqual(poster.mouseUpPoints.count, 1)
        scheduler.runNext()
        XCTAssertEqual(poster.phases, [.began, .ended])
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testDeinitClosesAnUnfinishedDragGesture() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        poster.gesturePhaseDelay = 0.01
        let scheduler = SchedulerSpy()
        var manager: SpaceManager? = manager(poster: poster, scheduler: scheduler,
                                              window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)))
        XCTAssertTrue(manager!.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began] }
        manager = nil
        XCTAssertEqual(poster.phases, [.began, .ended])
        XCTAssertEqual(poster.mouseUpPoints.count, 1)
    }

    func testDragDoesNotStartDuringMissionControlOrAnotherSpaceOperation() throws {
        for missionControl in [true, false] {
            let coordinator = SpaceOperationCoordinator(environmentIsSafe: { !missionControl }, workspaceNotificationCenter: NotificationCenter())
            let operation = missionControl ? nil : try XCTUnwrap(coordinator.begin())
            let poster = EventPosterSpy(mouseLocation: .zero)
            let scheduler = SchedulerSpy()
            let manager = manager(poster: poster, scheduler: scheduler,
                                  window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
                                  coordinator: coordinator)
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
            XCTAssertTrue(poster.prepared.isEmpty)
            XCTAssertEqual(poster.mouseDownCount, 0)
            withExtendedLifetime(operation) {}
        }
    }

    func testPreparationFailureDoesNotMoveCursorOrPressMouse() {
        let poster = EventPosterSpy(mouseLocation: CGPoint(x: 40, y: 50))
        poster.prepareResult = false
        let scheduler = SchedulerSpy()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 20, y: 60, width: 600, height: 24))
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(poster.warps.isEmpty)
        XCTAssertEqual(poster.mouseDownCount, 0)
        XCTAssertEqual(scheduler.delays, [1.5])
    }

    func testRejectsMoveWhilePhysicalLeftButtonIsPressed() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        poster.leftMouseButtonPressed = true
        let scheduler = SchedulerSpy()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 20, y: 60, width: 600, height: 24))
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(poster.prepared.isEmpty)
    }

    func testRejectsMoveWithoutAccessibilityPermission() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        poster.accessibilityAuthorized = false
        let scheduler = SchedulerSpy()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 20, y: 60, width: 600, height: 24))
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(poster.prepared.isEmpty)
    }

    func testIgnoresOtherActions() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        let scheduler = SchedulerSpy()
        let manager = manager(poster: poster, scheduler: scheduler, window: nil)

        XCTAssertFalse(manager.execute(parameters: ExecutionParameters(.leftHalf)))
        XCTAssertTrue(poster.prepared.isEmpty)
        XCTAssertTrue(scheduler.delays.isEmpty)
    }

    func testProvidedWindowTakesPrecedenceAndMapsPreviousDirection() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        let scheduler = SchedulerSpy()
        let provided = TestElement(titleBarFrame: CGRect(x: 20, y: 60, width: 600, height: 24))
        let manager = manager(poster: poster, scheduler: scheduler, window: nil)

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.prevSpace, windowElement: provided)))
        XCTAssertEqual(poster.prepared.first?.0, .previous)
    }

    func testRejectsUnsupportedWindowStatesBeforeResolvingTargets() {
        let poster = EventPosterSpy(mouseLocation: .zero)
        let scheduler = SchedulerSpy()
        let resolver = DragResolverSpy(points: [CGPoint(x: 100, y: 100)])
        let window = TestElement(titleBarFrame: CGRect(x: 10, y: 20, width: 500, height: 30))

        window.testSheet = true
        XCTAssertTrue(manager(poster: poster, scheduler: scheduler, window: window, resolver: resolver)
            .execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(poster.prepared.isEmpty)

        window.testSheet = false
        window.testFullScreen = true
        XCTAssertTrue(manager(poster: poster, scheduler: scheduler, window: window, resolver: resolver)
            .execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(poster.prepared.isEmpty)
    }

    func testRetriesAnotherCandidateWhenTheFirstPointDoesNotAcquireADrag() {
        let window = TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        let originalFrame = window.testFrame
        let poster = EventPosterSpy(mouseLocation: CGPoint(x: 40, y: 50))
        let scheduler = SchedulerSpy()
        let notifications = NotificationCenter()
        let resolver = DragResolverSpy(points: [
            CGPoint(x: 200, y: 115),
            CGPoint(x: 350, y: 115)
        ])
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: window,
            notificationCenter: notifications,
            resolver: resolver
        )
        poster.dragHandler = { phase in
            guard poster.prepared.count == 2 else { return }
            window.testFrame = phase == .outward
                ? originalFrame.offsetBy(dx: 8, dy: 0)
                : originalFrame
        }

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }

        XCTAssertEqual(poster.prepared.map(\.1), [
            CGPoint(x: 200, y: 115),
            CGPoint(x: 350, y: 115)
        ])
        XCTAssertEqual(poster.mouseDownCount, 2)
        XCTAssertEqual(poster.mouseUpPoints.count, 1)

        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        scheduler.runUntil { poster.mouseUpPoints.count == 2 }
        scheduler.runUntil { !manager.isSpaceActionInProgress }

        XCTAssertEqual(resolver.recorded, [resolver.targets[1]])
    }

    func testDoesNotSwitchSpacesWhenNoCandidateAcquiresADrag() {
        let poster = EventPosterSpy(mouseLocation: CGPoint(x: 40, y: 50))
        let scheduler = SchedulerSpy()
        let resolver = DragResolverSpy(points: [
            CGPoint(x: 200, y: 115),
            CGPoint(x: 350, y: 115)
        ])
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
            resolver: resolver
        )
        poster.dragHandler = { _ in }

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.mouseUpPoints.count == 2 }

        XCTAssertTrue(poster.phases.isEmpty)
        XCTAssertTrue(resolver.recorded.isEmpty)
    }

    func testEarlySpaceChangeWaitsForGestureEndAndStableDestinationWindow() {
        let window = TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        window.testWindowID = 12
        let poster = EventPosterSpy(mouseLocation: .zero)
        poster.gesturePhaseDelay = 0.01
        let scheduler = SchedulerSpy()
        let notifications = NotificationCenter()
        var spaceChanged = false
        var confirmationPoll = 0
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: window,
            notificationCenter: notifications,
            snapshotProvider: { element in
                guard spaceChanged else {
                    return SpaceWindowSnapshot(windowId: 12, pid: element.pid,
                                               frame: element.frame, level: 0, isOnScreen: true)
                }
                confirmationPoll += 1
                switch confirmationPoll {
                case 1:
                    return nil
                case 2:
                    return SpaceWindowSnapshot(windowId: 12, pid: element.pid,
                                               frame: element.frame, level: 0, isOnScreen: false)
                case 3:
                    return SpaceWindowSnapshot(windowId: 12, pid: element.pid,
                                               frame: element.frame.offsetBy(dx: 12, dy: 0),
                                               level: 0, isOnScreen: true)
                default:
                    return SpaceWindowSnapshot(windowId: 12, pid: element.pid,
                                               frame: element.frame.offsetBy(dx: 20, dy: 0),
                                               level: 0, isOnScreen: true)
                }
            }
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began] }
        spaceChanged = true
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertTrue(poster.mouseUpPoints.isEmpty)

        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }
        XCTAssertTrue(poster.mouseUpPoints.isEmpty)
        scheduler.runUntil { poster.mouseUpPoints.count == 1 }

        XCTAssertGreaterThanOrEqual(confirmationPoll, 5)
    }

    func testPhysicalMouseInputCancelsHeldDragWithoutRestoringCursor() {
        let poster = EventPosterSpy(mouseLocation: CGPoint(x: 40, y: 50))
        let scheduler = SchedulerSpy()
        let monitor = PhysicalInputMonitorSpy()
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30)),
            physicalInputMonitor: monitor
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(monitor.startCount, 1)
        monitor.trigger()

        XCTAssertEqual(poster.mouseUpPoints.count, 1)
        XCTAssertEqual(poster.warps.count, 1)
        XCTAssertGreaterThanOrEqual(monitor.stopCount, 1)
    }

    func testMaximizedWindowUsesStationaryHoldWithoutChangingGeometry() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let frame = screen.visibleFrame.screenFlipped
        let titleBar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 30)
        let window = TestElement(titleBarFrame: titleBar, frame: frame)
        let poster = EventPosterSpy(mouseLocation: CGPoint(x: 40, y: 50))
        let scheduler = SchedulerSpy()
        let manager = manager(poster: poster, scheduler: scheduler, window: window)

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { poster.phases == [.began, .changed, .ended] }

        XCTAssertEqual(poster.dragPhases, [.hold])
        XCTAssertEqual(window.testFrame, frame)
    }

    func testMissingStableWindowIdentityDoesNotStartADrag() {
        let poster = EventPosterSpy(mouseLocation: CGPoint(x: 40, y: 50))
        let scheduler = SchedulerSpy()
        let notifications = NotificationCenter()
        let resolver = DragResolverSpy(points: [CGPoint(x: 200, y: 115)])
        let window = TestElement(titleBarFrame: CGRect(x: 100, y: 100, width: 500, height: 30))
        window.testWindowID = nil
        let manager = manager(
            poster: poster,
            scheduler: scheduler,
            window: window,
            notificationCenter: notifications,
            resolver: resolver,
            snapshotProvider: { element in
                SpaceWindowSnapshot(windowId: nil, pid: element.pid,
                                    frame: element.frame, level: 0, isOnScreen: true)
            }
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(poster.prepared.isEmpty)
        XCTAssertTrue(poster.phases.isEmpty)
        XCTAssertTrue(scheduler.delays.isEmpty)
        XCTAssertTrue(resolver.recorded.isEmpty)
    }

    func testPersistedLocalActionsKeepTheirMeaningAfterUpstreamActionAdditions() throws {
        let saved = Data("[131,132,133,134,135,136,137,138,139,140,141,142,143,144,145,146,147,148,149,150,151,152,153]".utf8)
        let decoded = try JSONDecoder().decode([WindowAction].self, from: saved)
        XCTAssertEqual(decoded, [.nextSpace, .prevSpace, .switchNextSpace, .switchPrevSpace,
            .focusNextDisplay, .switchSpaceOne, .switchSpaceTwo, .switchSpaceThree,
            .switchSpaceFour, .switchSpaceFive, .switchSpaceSix, .switchSpaceSeven,
            .switchSpaceEight, .switchSpaceNine, .moveSpaceOne, .moveSpaceTwo,
            .moveSpaceThree, .moveSpaceFour, .moveSpaceFive, .moveSpaceSix,
            .moveSpaceSeven, .moveSpaceEight, .moveSpaceNine])
        XCTAssertFalse(decoded.contains(.cycleStackedWindows))
        XCTAssertFalse(decoded.contains(.firstVerticalSixth))
    }

    func testWindowActionsHaveStableSpaceMetadata() {
        XCTAssertEqual(WindowAction.nextSpace.rawValue, 131)
        XCTAssertEqual(WindowAction.prevSpace.rawValue, 132)
        XCTAssertEqual(WindowAction.switchNextSpace.rawValue, 133)
        XCTAssertEqual(WindowAction.switchPrevSpace.rawValue, 134)
        XCTAssertEqual(WindowAction.nextSpace.name, "nextSpace")
        XCTAssertEqual(WindowAction.prevSpace.name, "prevSpace")
        XCTAssertEqual(WindowAction.switchNextSpace.name, "switchNextSpace")
        XCTAssertEqual(WindowAction.switchPrevSpace.name, "switchPrevSpace")
        XCTAssertTrue(WindowAction.active.contains(.nextSpace))
        XCTAssertTrue(WindowAction.active.contains(.prevSpace))
        XCTAssertTrue(WindowAction.active.contains(.switchNextSpace))
        XCTAssertTrue(WindowAction.active.contains(.switchPrevSpace))

        for action in [WindowAction.nextSpace, .prevSpace, .switchNextSpace, .switchPrevSpace] {
            XCTAssertFalse(action.resizes)
            XCTAssertFalse(action.isDragSnappable)
            XCTAssertFalse(action.positionCycles)
            XCTAssertEqual(action.classification, .display)
            XCTAssertEqual(action.gapsApplicable, .none)
        }
    }
}

class BridgedSpaceManagerTests: XCTestCase {
    private final class TestWindow: AccessibilityElement {
        var testWindowID: CGWindowID = 101
        var testFrame = CGRect(x: 100, y: 100, width: 500, height: 300)
        var writtenFrames = [CGRect]()
        var minimized = false
        var fullscreen = false
        var sheet = false
        var modal = false
        override var windowId: CGWindowID? { testWindowID }
        override var frame: CGRect { testFrame }
        override var isSheet: Bool? { sheet }
        override var isModal: Bool? { modal }
        override var isMinimized: Bool? { minimized }
        override var isFullScreen: Bool? { fullscreen }
        override func setFrame(_ frame: CGRect, adjustSizeFirst: Bool = true, adjustPosition: Bool = true) {
            writtenFrames.append(frame)
            testFrame = frame
        }

        init() { super.init(AXUIElementCreateSystemWide()) }
    }

    private final class TransferSpy: WindowSpaceTransferring {
        var isAvailable = true
        var memberships: [UInt64]? = [57]
        var displayedSpace: UInt64? = 57
        var displayedSpaces = [String: UInt64]()
        var updateMembershipOnMove = false
        var moveResult = true
        var adjacent: AdjacentManagedSpace? = AdjacentManagedSpace(
            sourceID: 57, destinationID: 10, displayIdentifier: "secondary"
        )
        var events = [String]()

        func spaces(for windowID: CGWindowID) -> [UInt64]? { memberships }
        func adjacentSpace(for windowID: CGWindowID,
                           direction: SpaceDirection) -> AdjacentManagedSpace? {
            adjacent
        }
        func currentSpace(for displayIdentifier: String) -> UInt64? {
            displayedSpaces[displayIdentifier] ?? displayedSpace
        }
        func move(windowID: CGWindowID, to spaceID: UInt64) -> Bool {
            events.append("move:\(windowID):\(spaceID)")
            if moveResult, updateMembershipOnMove { memberships = [spaceID] }
            return moveResult
        }
    }

    private final class NumberedActivationSpy: ManagedDisplaySpaceActivating {
        let transfer: TransferSpy
        var isAvailable = true
        var destination: ManagedDisplaySpaceSwitch? = ManagedDisplaySpaceSwitch(
            sourceID: 57, destinationID: 10, displayIdentifier: "secondary"
        )
        var visible = true
        var acceptsSwitch = true
        var updatesDisplay = true
        var restoresVisibility = true
        var requestedNumbers = [Int]()
        init(_ transfer: TransferSpy) { self.transfer = transfer }
        func desktop(number: Int) -> ManagedDisplaySpaceSwitch? {
            requestedNumbers.append(number)
            return destination
        }
        func currentSpace(on displayIdentifier: String) -> UInt64? { transfer.currentSpace(for: displayIdentifier) }
        func destinationIsVisible(_ target: ManagedDisplaySpaceSwitch) -> Bool? {
            currentSpace(on: target.displayIdentifier) == target.destinationID && visible
        }
        func activate(_ target: ManagedDisplaySpaceSwitch) -> Bool {
            transfer.events.append("direct:\(target.displayIdentifier):\(target.destinationID)")
            if acceptsSwitch, updatesDisplay {
                transfer.displayedSpaces[target.displayIdentifier] = target.destinationID
                if target.destinationID == destination?.sourceID, restoresVisibility { visible = true }
            }
            return acceptsSwitch
        }
    }

    private final class TestScreen: NSScreen {
        let testFrame: CGRect
        init(_ frame: CGRect) { testFrame = frame; super.init() }
        override var frame: NSRect { testFrame }
        override var visibleFrame: NSRect { testFrame }
        override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }
        override var hash: Int { ObjectIdentifier(self).hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as AnyObject?) === self }
    }

    private final class InputMonitorSpy: SpacePhysicalInputMonitoring {
        var handler: (() -> Void)?
        func start(_ handler: @escaping () -> Void) { self.handler = handler }
        func stop() { handler = nil }
        func trigger() { handler?() }
    }

    private final class SwitchSpy: DisplaySpaceSwitching {
        var isSpaceActionInProgress = false
        weak var receivedOperation: SpaceOperationCoordinator.Operation?
        var defersCommit = false
        var acceptsSwitch = true
        private var beforeSwitch: (() -> Void)?
        let transfer: TransferSpy
        init(transfer: TransferSpy) { self.transfer = transfer }
        func execute(parameters: ExecutionParameters) -> Bool {
            transfer.events.append("switch:\(parameters.action.name)")
            return true
        }
        func execute(parameters: ExecutionParameters, continuing operation: SpaceOperationCoordinator.Operation?) -> Bool {
            execute(parameters: parameters, continuing: operation, beforeSwitch: nil)
        }
        func execute(parameters: ExecutionParameters,
                     continuing operation: SpaceOperationCoordinator.Operation?,
                     beforeSwitch: (() -> Void)?) -> Bool {
            guard acceptsSwitch else { return true }
            receivedOperation = operation
            _ = execute(parameters: parameters)
            if defersCommit {
                isSpaceActionInProgress = true
                self.beforeSwitch = beforeSwitch
            } else {
                beforeSwitch?()
            }
            return true
        }
        func commit() {
            let action = beforeSwitch
            beforeSwitch = nil
            action?()
        }
        func finish() {
            beforeSwitch = nil
            isSpaceActionInProgress = false
        }
    }

    private final class MoveScheduler {
        var actions = [() -> Void]()
        func schedule(_ delay: TimeInterval, _ action: @escaping () -> Void) { actions.append(action) }
        func runNext() {
            guard !actions.isEmpty else { return XCTFail("Expected a Space move callback") }
            actions.removeFirst()()
        }
        func runUntil(_ condition: () -> Bool, limit: Int = 60) {
            for _ in 0..<limit {
                if condition() { return }
                runNext()
            }
            XCTFail("Space move did not finish")
        }
    }

    private func unavailableActivation(_ transfer: TransferSpy) -> NumberedActivationSpy {
        let activation = NumberedActivationSpy(transfer)
        activation.isAvailable = false
        return activation
    }

    private func makeManager(transfer: TransferSpy, window: TestWindow, scheduler: MoveScheduler,
                             switcher: SwitchSpy? = nil,
                             coordinator: SpaceOperationCoordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                             input: InputMonitorSpy = InputMonitorSpy(),
                             focusedWindow: (() -> AccessibilityElement?)? = nil,
                             snapshot: SpaceWindowSnapshotProvider? = nil,
                             raise: ((AccessibilityElement, Bool) -> Void)? = nil,
                             frontmost: @escaping (CGWindowID, AdjacentManagedSpace) -> Bool? = { _, _ in true },
                             follow: @escaping () -> Bool = { true },
                             numberedActivation: NumberedActivationSpy? = nil,
                             numberedFollow: (() -> Bool)? = nil,
                             sourceDisplay: String = "secondary",
                             sourceScreen: NSScreen? = nil, destinationScreen: NSScreen? = nil,
                             dragging: Bool = false,
                             adjacentActivation: NumberedActivationSpy? = nil,
                             gestureTargetIsAdjacent: @escaping (AdjacentManagedSpace, SpaceDirection) -> Bool = { _, _ in true }) -> BridgedSpaceManager {
        let gestureOnlyActivation = NumberedActivationSpy(transfer)
        gestureOnlyActivation.isAvailable = false
        return BridgedSpaceManager(
            transfer: transfer, switcher: switcher ?? SwitchSpy(transfer: transfer), scheduler: scheduler.schedule,
            frontWindowProvider: focusedWindow ?? { window },
            windowSnapshotProvider: snapshot ?? { _ in
                SpaceWindowSnapshot(windowId: 101, pid: 42, frame: window.frame, level: 0, isOnScreen: true)
            },
            accessibilityAuthorized: { true }, screenProvider: { _ in sourceScreen ?? NSScreen.screens.first },
            displayIdentifierAtPoint: { _ in sourceDisplay },
            raiseWindow: raise ?? { _, activate in transfer.events.append(activate ? "raise" : "order") },
            windowIsFrontmost: frontmost, followMovedWindowProvider: follow,
            numberedActivation: numberedActivation ?? NumberedActivationSpy(transfer),
            followNumberedWindowProvider: numberedFollow ?? { !Defaults.followMovedWindowToNumberedSpace.userDisabled },
            screenForDisplay: { _ in destinationScreen ?? NSScreen.screens.first }, mousePressed: { dragging },
            coordinator: coordinator, physicalInputMonitor: input,
            adjacentActivation: adjacentActivation ?? gestureOnlyActivation,
            gestureTargetIsAdjacent: gestureTargetIsAdjacent
        )
    }

    func testNumberedMoveCommandsHaveSeparateStableMetadataAndNoDefaultBindings() {
        XCTAssertEqual(WindowAction.numberedSpaceMoves.count, 9)
        XCTAssertTrue(Set(WindowAction.numberedSpaceMoves).isDisjoint(with: WindowAction.numberedSpaceSwitches))
        for (index, action) in WindowAction.numberedSpaceMoves.enumerated() {
            XCTAssertEqual(action.rawValue, 145 + index)
            XCTAssertEqual(action.moveDesktopNumber, index + 1)
            XCTAssertNil(action.desktopNumber)
            XCTAssertEqual(action.displayName, "Move to Desktop \(index + 1)")
            XCTAssertTrue(WindowAction.active.contains(action))
            XCTAssertFalse(action.resizes)
            XCTAssertFalse(action.isDragSnappable)
            XCTAssertFalse(action.positionCycles)
            XCTAssertEqual(action.gapsApplicable, .none)
            XCTAssertEqual(action.classification, .display)
            XCTAssertNil(action.spectacleDefault)
            XCTAssertNil(action.alternateDefault)
        }
        XCTAssertNil(WindowAction.switchSpaceOne.moveDesktopNumber)
        XCTAssertEqual(Set(WindowAction.numberedSpaceMoves.map(\.name)).count, 9)
    }

    func testUnreachableGestureTargetDoesNotMoveWindowOrSwitchDesktop() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        let switcher = SwitchSpy(transfer: transfer)
        let subject = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  switcher: switcher, gestureTargetIsAdjacent: { _, _ in false })
        XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(transfer.events.isEmpty)
        XCTAssertNil(switcher.receivedOperation)
        XCTAssertFalse(subject.isSpaceActionInProgress)
    }

    func testDirectAdjacentFollowMovesAndSwitchesTogetherWithoutGesture() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.updateMembershipOnMove = true
        let activation = NumberedActivationSpy(transfer)
        let subject = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler, adjacentActivation: activation)
        XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(transfer.events, ["move:101:10", "direct:secondary:10"])
        scheduler.runUntil { !subject.isSpaceActionInProgress }
        XCTAssertEqual(transfer.events.last, "raise")
        XCTAssertEqual(transfer.memberships, [10])
    }

    func testInterruptedSubmittedMoveKeepsLeaseUntilArrivalWithoutFocusOrRollback() {
        let transfer = TransferSpy(), scheduler = MoveScheduler(), input = InputMonitorSpy()
        let activation = NumberedActivationSpy(transfer)
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let subject = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  coordinator: coordinator, input: input, adjacentActivation: activation)
        XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.nextSpace)))
        input.trigger()
        scheduler.runNext()
        XCTAssertTrue(subject.isSpaceActionInProgress)
        XCTAssertNil(coordinator.begin())
        transfer.memberships = [10]
        scheduler.runUntil { !subject.isSpaceActionInProgress }
        XCTAssertEqual(transfer.events, ["move:101:10", "direct:secondary:10"])
        XCTAssertNotNil(coordinator.begin())
    }

    func testFailedAdjacentDirectFollowRestoresWindowToItsSource() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.updateMembershipOnMove = true
        let activation = NumberedActivationSpy(transfer)
        activation.acceptsSwitch = false
        let subject = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler, adjacentActivation: activation)
        XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.nextSpace)))
        scheduler.runUntil { !subject.isSpaceActionInProgress }
        XCTAssertEqual(transfer.memberships, [57])
        XCTAssertFalse(transfer.events.contains("raise"))
    }

    func testDeferredTransferRechecksWindowAndSourceSpaceBeforeCommitting() {
        for minimized in [true, false] {
            let transfer = TransferSpy(), scheduler = MoveScheduler(), window = TestWindow()
            let switcher = SwitchSpy(transfer: transfer)
            switcher.defersCommit = true
            let subject = makeManager(transfer: transfer, window: window, scheduler: scheduler, switcher: switcher)
            XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.nextSpace)))
            if minimized { window.minimized = true } else { transfer.memberships = [999] }
            switcher.commit()
            XCTAssertFalse(transfer.events.contains("move:101:10"))
            switcher.finish()
            scheduler.runUntil { !subject.isSpaceActionInProgress }
        }
    }

    func testCrossDisplayMoveStopsRestoringFocusIfSourceDisplayChangesSpace() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.updateMembershipOnMove = true
        transfer.displayedSpaces = ["main": 57, "secondary": 300]
        let activation = NumberedActivationSpy(transfer)
        activation.destination = ManagedDisplaySpaceSwitch(sourceID: 300, destinationID: 10, displayIdentifier: "secondary")
        let subject = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  numberedActivation: activation, numberedFollow: { true }, sourceDisplay: "main")
        XCTAssertTrue(subject.execute(parameters: ExecutionParameters(.moveSpaceOne)))
        transfer.displayedSpaces["main"] = 999
        scheduler.runUntil { !subject.isSpaceActionInProgress }
        XCTAssertFalse(transfer.events.contains("raise"))
        XCTAssertFalse(transfer.events.contains("move:101:57"))
    }

    func testNumberedMoveOnlyUsesResolvedIDWithoutSwitching() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.adjacent = nil
        transfer.updateMembershipOnMove = true
        let activation = NumberedActivationSpy(transfer)
        activation.destination = ManagedDisplaySpaceSwitch(sourceID: 57, destinationID: 9001, displayIdentifier: "secondary")
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  numberedActivation: activation, numberedFollow: { false })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceFive)))
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(activation.requestedNumbers, [5])
        XCTAssertEqual(transfer.memberships, [9001])
        XCTAssertEqual(transfer.currentSpace(for: "secondary"), 57)
        XCTAssertEqual(transfer.events, ["move:101:9001", "order"])
    }

    func testNumberedFollowSubmitsSwitchImmediatelyAndWaitsForWindowArrival() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        let activation = NumberedActivationSpy(transfer)
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  coordinator: coordinator, numberedActivation: activation, numberedFollow: { true })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceNine)))
        XCTAssertEqual(transfer.events, ["move:101:10", "direct:secondary:10"])
        XCTAssertTrue(manager.isSpaceActionInProgress)
        XCTAssertNil(coordinator.begin())
        scheduler.runNext()
        XCTAssertFalse(transfer.events.contains("raise"))
        transfer.memberships = [10]
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(activation.requestedNumbers, [9])
        XCTAssertEqual(transfer.events.last, "raise")
        XCTAssertNotNil(coordinator.begin())
    }

    func testNumberedFollowDoesNotRaiseWhenOnlySpaceMetadataChanges() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.updateMembershipOnMove = true
        let activation = NumberedActivationSpy(transfer)
        activation.visible = false
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  numberedActivation: activation, numberedFollow: { true })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
        for _ in 0..<5 { scheduler.runNext() }
        XCTAssertFalse(transfer.events.contains("raise"))
        XCTAssertTrue(manager.isSpaceActionInProgress)
        activation.visible = true
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(transfer.events.last, "raise")
    }

    func testNumberedFollowRestoresTheMovedWindowAfterAutomaticFocusChange() {
        let transfer = TransferSpy(), scheduler = MoveScheduler(), window = TestWindow(), other = TestWindow()
        other.testWindowID = 202
        var focused: AccessibilityElement? = other
        transfer.updateMembershipOnMove = true
        let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                  focusedWindow: { focused }, raise: { element, activate in
            XCTAssertTrue(activate)
            transfer.events.append("raise")
            focused = element
        }, numberedFollow: { true })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceTwo, windowElement: window)))
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(focused?.windowId, 101)
        XCTAssertEqual(transfer.events.filter { $0 == "raise" }.count, 1)
    }

    func testNumberedMissingAndCurrentDesktopDoNothing() {
        for missing in [true, false] {
            let transfer = TransferSpy(), scheduler = MoveScheduler()
            let activation = NumberedActivationSpy(transfer)
            activation.destination = missing ? nil : ManagedDisplaySpaceSwitch(
                sourceID: 57, destinationID: 57, displayIdentifier: "secondary")
            let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                      numberedActivation: activation, numberedFollow: { true })
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
            XCTAssertTrue(transfer.events.isEmpty)
            XCTAssertTrue(scheduler.actions.isEmpty)
            XCTAssertFalse(manager.isSpaceActionInProgress)
        }
    }

    func testNumberedFollowPreferenceIsIndependentOfAdjacentMoves() {
        let adjacent = Defaults.followMovedWindowToSpace.enabled
        let numbered = Defaults.followMovedWindowToNumberedSpace.enabled
        defer {
            Defaults.followMovedWindowToSpace.enabled = adjacent
            Defaults.followMovedWindowToNumberedSpace.enabled = numbered
        }
        XCTAssertTrue(Defaults.array.contains { $0.key == Defaults.followMovedWindowToNumberedSpace.key })
        for follows in [false, true] {
            Defaults.followMovedWindowToSpace.enabled = !follows
            Defaults.followMovedWindowToNumberedSpace.enabled = follows
            let transfer = TransferSpy(), scheduler = MoveScheduler()
            transfer.updateMembershipOnMove = true
            let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                      follow: { !Defaults.followMovedWindowToSpace.userDisabled })
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceThree)))
            scheduler.runUntil { !manager.isSpaceActionInProgress }
            XCTAssertEqual(transfer.events.contains("direct:secondary:10"), follows)
            XCTAssertEqual(transfer.events.last, follows ? "raise" : "order")
            XCTAssertEqual(Defaults.followMovedWindowToSpace.enabled, !follows)
        }
    }

    func testNumberedMoveRejectsUnsafeWindowsAndMembershipsBeforeSubmission() {
        for scenario in 0..<8 {
            let transfer = TransferSpy(), scheduler = MoveScheduler(), window = TestWindow()
            switch scenario {
            case 0: transfer.memberships = [57, 99]
            case 1: transfer.memberships = nil
            case 2: transfer.memberships = [99]
            case 3: window.minimized = true
            case 4: window.fullscreen = true
            case 5: window.sheet = true
            case 6: window.modal = true
            default: break
            }
            let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                      numberedFollow: { true }, dragging: scenario == 7)
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
            XCTAssertTrue(transfer.events.isEmpty)
            XCTAssertFalse(manager.isSpaceActionInProgress)
        }
    }

    func testNumberedMoveRequiresTransferAndFollowRequiresActivation() {
        for scenario in 0..<3 {
            let transfer = TransferSpy(), scheduler = MoveScheduler()
            transfer.updateMembershipOnMove = true
            let activation = NumberedActivationSpy(transfer)
            transfer.isAvailable = scenario != 0
            activation.isAvailable = false
            let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                      numberedActivation: activation, numberedFollow: { scenario != 2 })
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
            if scenario == 2 {
                scheduler.runUntil { !manager.isSpaceActionInProgress }
                XCTAssertEqual(transfer.events, ["move:101:10", "order"])
            } else {
                XCTAssertTrue(transfer.events.isEmpty)
                XCTAssertFalse(manager.isSpaceActionInProgress)
            }
        }
    }

    func testNumberedCrossDisplayMoveKeepsWindowSourceAndDisplaySourceDistinct() {
        for follows in [false, true] {
            let transfer = TransferSpy(), scheduler = MoveScheduler(), window = TestWindow()
            transfer.updateMembershipOnMove = true
            transfer.displayedSpaces = ["main": 57, "secondary": 300]
            let activation = NumberedActivationSpy(transfer)
            activation.destination = ManagedDisplaySpaceSwitch(sourceID: 300, destinationID: 10, displayIdentifier: "secondary")
            let source = TestScreen(CGRect(x: 0, y: 0, width: 1200, height: 800))
            let destination = TestScreen(CGRect(x: 1200, y: 0, width: 800, height: 600))
            window.testFrame = source.frame.insetBy(dx: 100, dy: 100).screenFlipped
            let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                      numberedActivation: activation, numberedFollow: { follows },
                                      sourceDisplay: "main", sourceScreen: source, destinationScreen: destination)
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceSeven)))
            scheduler.runUntil { !manager.isSpaceActionInProgress }
            XCTAssertEqual(transfer.memberships, [10])
            XCTAssertEqual(transfer.currentSpace(for: "main"), 57)
            XCTAssertEqual(transfer.currentSpace(for: "secondary"), follows ? 10 : 300)
            XCTAssertEqual(window.writtenFrames.count, 1)
            XCTAssertTrue(destination.frame.screenFlipped.contains(window.frame))
            XCTAssertEqual(transfer.events.last, follows ? "raise" : "order")
        }
    }

    func testNumberedMoveToVisibleDesktopDoesNotRequireASwitchOperation() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.updateMembershipOnMove = true
        transfer.displayedSpaces = ["main": 57, "secondary": 10]
        let activation = NumberedActivationSpy(transfer)
        activation.isAvailable = false
        activation.acceptsSwitch = false
        activation.destination = ManagedDisplaySpaceSwitch(sourceID: 10, destinationID: 10, displayIdentifier: "secondary")
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  numberedActivation: activation, numberedFollow: { true }, sourceDisplay: "main")
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(transfer.events, ["move:101:10", "raise"])
        XCTAssertEqual(transfer.currentSpace(for: "main"), 57)
    }

    func testNumberedCrossDisplayPlacementHonorsCenterAndMaximizeSettings() {
        let center = Defaults.centerAcrossDisplays.enabled
        let maximize = Defaults.autoMaximize.enabled
        defer {
            Defaults.centerAcrossDisplays.enabled = center
            Defaults.autoMaximize.enabled = maximize
        }
        let source = TestScreen(CGRect(x: 0, y: 0, width: 1200, height: 800))
        let destination = TestScreen(CGRect(x: 1200, y: 0, width: 2400, height: 1600))
        for maximized in [false, true] {
            for preserve in [false, true] {
                Defaults.centerAcrossDisplays.enabled = true
                Defaults.autoMaximize.enabled = preserve
                let transfer = TransferSpy(), scheduler = MoveScheduler(), window = TestWindow()
                transfer.updateMembershipOnMove = true
                transfer.displayedSpaces = ["main": 57, "secondary": 300]
                let activation = NumberedActivationSpy(transfer)
                activation.destination = ManagedDisplaySpaceSwitch(sourceID: 300, destinationID: 10, displayIdentifier: "secondary")
                window.testFrame = (maximized ? source.adjustedVisibleFrame()
                    : CGRect(x: 50, y: 50, width: 400, height: 300)).screenFlipped
                let size = window.frame.size
                let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                          numberedActivation: activation, numberedFollow: { false }, sourceDisplay: "main",
                                          sourceScreen: source, destinationScreen: destination)
                XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
                scheduler.runUntil { !manager.isSpaceActionInProgress }
                let bounds = destination.adjustedVisibleFrame().screenFlipped
                let expected = maximized && preserve ? bounds : CGRect(
                    x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                    width: size.width, height: size.height)
                XCTAssertEqual(window.frame, expected)
            }
        }
    }

    func testNumberedPhysicalInputAndExternalSpaceChangesCancelRestoration() {
        for physical in [false, true] {
            let transfer = TransferSpy(), scheduler = MoveScheduler(), input = InputMonitorSpy()
            transfer.updateMembershipOnMove = true
            let activation = NumberedActivationSpy(transfer)
            activation.visible = false
            let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                      input: input, numberedActivation: activation, numberedFollow: { true })
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
            if physical { input.trigger() } else { transfer.displayedSpaces["secondary"] = 999 }
            scheduler.runUntil { !manager.isSpaceActionInProgress }
            XCTAssertEqual(transfer.events, ["move:101:10", "direct:secondary:10"])
            XCTAssertNil(input.handler)
        }
    }

    func testNumberedRejectedSwitchRestoresWindowAndRetainsTheOperationLock() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.updateMembershipOnMove = true
        let activation = NumberedActivationSpy(transfer)
        activation.acceptsSwitch = false
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  coordinator: coordinator, numberedActivation: activation, numberedFollow: { true })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
        XCTAssertEqual(transfer.events, ["move:101:10", "direct:secondary:10", "move:101:57"])
        XCTAssertTrue(manager.isSpaceActionInProgress)
        XCTAssertNil(coordinator.begin())
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(transfer.memberships, [57])
        XCTAssertEqual(transfer.currentSpace(for: "secondary"), 57)
        XCTAssertNotNil(coordinator.begin())
    }

    func testNumberedPartialCrossDisplaySwitchRestoresTheActualWindowSource() {
        let transfer = TransferSpy(), scheduler = MoveScheduler(), window = TestWindow()
        transfer.updateMembershipOnMove = true
        transfer.displayedSpaces = ["main": 57, "secondary": 300]
        let activation = NumberedActivationSpy(transfer)
        activation.destination = ManagedDisplaySpaceSwitch(sourceID: 300, destinationID: 10, displayIdentifier: "secondary")
        activation.visible = false
        let originalFrame = window.frame
        let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                  numberedActivation: activation, numberedFollow: { true }, sourceDisplay: "main")
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(transfer.memberships, [57])
        XCTAssertEqual(transfer.displayedSpaces, ["main": 57, "secondary": 300])
        XCTAssertEqual(transfer.events, ["move:101:10", "direct:secondary:10", "move:101:57", "direct:secondary:300"])
        XCTAssertEqual(window.frame, originalFrame)
    }

    func testNumberedChangedWindowIsNotPositionedAfterTransfer() {
        let transfer = TransferSpy(), scheduler = MoveScheduler(), window = TestWindow()
        transfer.displayedSpaces = ["main": 57, "secondary": 300]
        let activation = NumberedActivationSpy(transfer)
        activation.destination = ManagedDisplaySpaceSwitch(sourceID: 300, destinationID: 10, displayIdentifier: "secondary")
        let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                  numberedActivation: activation, numberedFollow: { false }, sourceDisplay: "main")
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
        window.testWindowID = 202
        transfer.memberships = [10]
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertTrue(window.writtenFrames.isEmpty)
        XCTAssertEqual(transfer.events, ["move:101:10"])
    }

    func testNumberedRecoveryWaitsForRestoredVisibilityBeforeReleasingTheLock() {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.updateMembershipOnMove = true
        let activation = NumberedActivationSpy(transfer)
        activation.visible = false
        activation.restoresVisibility = false
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  coordinator: coordinator, numberedActivation: activation, numberedFollow: { true })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
        scheduler.runUntil { transfer.events.contains("direct:secondary:57") }
        for _ in 0..<5 { scheduler.runNext() }
        XCTAssertTrue(manager.isSpaceActionInProgress)
        XCTAssertNil(coordinator.begin())
        activation.visible = true
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(transfer.memberships, [57])
        XCTAssertNotNil(coordinator.begin())
    }

    func testNumberedStaleRecoveryCallbackCannotAffectANewerMove() throws {
        let transfer = TransferSpy(), scheduler = MoveScheduler()
        transfer.updateMembershipOnMove = true
        let activation = NumberedActivationSpy(transfer)
        activation.acceptsSwitch = false
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  numberedActivation: activation, numberedFollow: { true })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceOne)))
        let stale = try XCTUnwrap(scheduler.actions.first)
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        activation.acceptsSwitch = true
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.moveSpaceTwo)))
        let events = transfer.events
        stale()
        XCTAssertEqual(transfer.events, events)
        XCTAssertTrue(manager.isSpaceActionInProgress)
        scheduler.runUntil { !manager.isSpaceActionInProgress }
    }

    func testUserFocusChangeCancelsDestinationRestoration() {
        let transfer = TransferSpy()
        let window = TestWindow()
        let other = TestWindow()
        other.testWindowID = 202
        var focused: AccessibilityElement? = window
        let scheduler = MoveScheduler()
        let input = InputMonitorSpy()
        let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                  input: input, focusedWindow: { focused })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        scheduler.runNext()
        focused = other
        input.trigger()
        transfer.displayedSpace = 10
        scheduler.runNext()
        XCTAssertEqual(transfer.events, ["switch:switchNextSpace", "move:101:10"])
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testAutomaticDestinationFocusDoesNotSuppressTheMovedWindowRaise() {
        let transfer = TransferSpy()
        let window = TestWindow()
        let other = TestWindow()
        other.testWindowID = 202
        var focused: AccessibilityElement? = other
        let scheduler = MoveScheduler()
        let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                  focusedWindow: { focused }, raise: { element, activate in
            XCTAssertTrue(activate)
            XCTAssertEqual(element.windowId, 101)
            transfer.events.append("raise")
            focused = window
        })

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace, windowElement: window)))
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        scheduler.runNext()
        XCTAssertEqual(transfer.events.last, "raise")
        XCTAssertTrue(manager.isSpaceActionInProgress)
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(focused?.windowId, 101)
        XCTAssertEqual(transfer.events.filter { $0 == "raise" }.count, 1)
    }

    func testLateDestinationOrderingChangeRestartsConfirmationAndRetriesTheRaise() {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        var frontmost = false
        var raises = 0
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  raise: { _, _ in raises += 1; frontmost = true },
                                  frontmost: { _, _ in frontmost })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        scheduler.runNext()
        scheduler.runNext()
        scheduler.runNext()
        XCTAssertTrue(manager.isSpaceActionInProgress)

        frontmost = false
        scheduler.runNext()
        XCTAssertEqual(raises, 2)
        for _ in 0..<2 { scheduler.runNext() }
        XCTAssertTrue(manager.isSpaceActionInProgress)
        scheduler.runNext()
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testVisibilityLagAfterSpaceArrivalIsRetriedInsteadOfSkippingTheRaise() {
        let transfer = TransferSpy()
        let window = TestWindow()
        let scheduler = MoveScheduler()
        var visible = true
        var raises = 0
        var frontmost = false
        let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                  snapshot: { _ in
            SpaceWindowSnapshot(windowId: 101, pid: 42, frame: window.frame, level: 0, isOnScreen: visible)
        }, raise: { _, _ in raises += 1; frontmost = true }, frontmost: { _, _ in frontmost })

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        visible = false
        scheduler.runNext()
        XCTAssertEqual(raises, 0)
        XCTAssertTrue(manager.isSpaceActionInProgress)
        visible = true
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(raises, 1)
    }

    func testPhysicalInputCancelsOrderRetriesAfterTheFirstRaise() {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        let input = InputMonitorSpy()
        var raises = 0
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  input: input, raise: { _, _ in raises += 1 }, frontmost: { _, _ in false })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        scheduler.runNext()
        input.trigger()
        scheduler.runNext()
        XCTAssertEqual(raises, 1)
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertNil(input.handler)
    }

    func testOrderRetryStopsWhenTheWindowOrDisplayLeavesTheDestination() {
        for windowLeaves in [true, false] {
            let transfer = TransferSpy()
            let scheduler = MoveScheduler()
            var raises = 0
            let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                      raise: { _, _ in raises += 1 }, frontmost: { _, _ in false })
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
            transfer.memberships = [10]
            transfer.displayedSpace = 10
            scheduler.runNext()
            if windowLeaves { transfer.memberships = [57] } else { transfer.displayedSpace = 57 }
            scheduler.runNext()
            XCTAssertEqual(raises, 1)
            XCTAssertFalse(manager.isSpaceActionInProgress)
        }
    }

    func testChangedWindowIdentityIsNeverRaisedOnTheDestination() {
        let transfer = TransferSpy()
        let window = TestWindow()
        let scheduler = MoveScheduler()
        var raises = 0
        let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                  raise: { _, _ in raises += 1 })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        window.testWindowID = 202
        scheduler.runNext()
        XCTAssertEqual(raises, 0)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testOldOrderCallbackCannotRaiseDuringANewerMove() throws {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        var raises = 0
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  raise: { _, _ in raises += 1 })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        scheduler.runNext()
        let oldCallback = try XCTUnwrap(scheduler.actions.first)
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        transfer.memberships = [57]
        transfer.displayedSpace = 57
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        oldCallback()
        XCTAssertEqual(raises, 1)
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(raises, 2)
    }

    func testMissionControlCancelsAWindowOrderRetry() {
        var safe = true
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { safe }, workspaceNotificationCenter: NotificationCenter())
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        var raises = 0
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  coordinator: coordinator, raise: { _, _ in raises += 1 }, frontmost: { _, _ in false })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        scheduler.runNext()
        safe = false
        scheduler.runNext()
        XCTAssertEqual(raises, 1)
        XCTAssertFalse(manager.isSpaceActionInProgress)
        safe = true
        XCTAssertNotNil(coordinator.begin())
    }

    func testDeinitCancelsOrderRetriesAndReleasesTheOperation() {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        let input = InputMonitorSpy()
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        var raises = 0
        var manager: BridgedSpaceManager? = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                                        coordinator: coordinator, input: input,
                                                        raise: { _, _ in raises += 1 }, frontmost: { _, _ in false })
        XCTAssertTrue(manager?.execute(parameters: ExecutionParameters(.nextSpace)) == true)
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        scheduler.runNext()
        manager = nil
        scheduler.runNext()
        XCTAssertEqual(raises, 1)
        XCTAssertNil(input.handler)
        XCTAssertNotNil(coordinator.begin())
    }

    func testUnconfirmedOrderHasABoundedRetryAndReleasesTheOperation() {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        var raises = 0
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  coordinator: coordinator, raise: { _, _ in raises += 1 }, frontmost: { _, _ in nil })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        transfer.displayedSpace = 10
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(raises, 21)
        XCTAssertNotNil(coordinator.begin())
    }

    func testBackgroundArrivalIsOrderedWithoutActivatingOrFollowingIt() {
        let transfer = TransferSpy()
        let window = TestWindow()
        let scheduler = MoveScheduler()
        var visible = true
        var frontmost = false
        var raises = 0
        let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                  focusedWindow: { nil }, snapshot: { _ in
            SpaceWindowSnapshot(windowId: 101, pid: 42, frame: window.frame, level: 0, isOnScreen: visible)
        }, raise: { _, activate in
            XCTAssertFalse(activate)
            raises += 1
            frontmost = true
        }, frontmost: { _, _ in frontmost }, follow: { false })
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace, windowElement: window)))
        visible = false
        transfer.memberships = [10]
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(raises, 1)
        XCTAssertEqual(transfer.displayedSpace, 57)
        XCTAssertEqual(transfer.events, ["move:101:10"])
    }

    func testPhysicalInputPreventsDeferredTransferOrRaisingTheMovedWindow() {
        for interruptBeforeCommit in [true, false] {
            let transfer = TransferSpy()
            let window = TestWindow()
            let scheduler = MoveScheduler()
            let input = InputMonitorSpy()
            let switcher = SwitchSpy(transfer: transfer)
            switcher.defersCommit = true
            let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler,
                                      switcher: switcher, input: input)
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
            if !interruptBeforeCommit { switcher.commit() }
            input.trigger()
            switcher.commit()
            switcher.finish()
            transfer.memberships = [10]
            transfer.displayedSpace = 10
            scheduler.runUntil { !manager.isSpaceActionInProgress }
            XCTAssertFalse(transfer.events.contains("raise"))
            XCTAssertEqual(transfer.events.contains("move:101:10"), !interruptBeforeCommit)
            XCTAssertFalse(manager.isSpaceActionInProgress)
            XCTAssertNil(input.handler)
        }
    }

    func testQueuedInputFromAnOlderMoveDoesNotCancelANewMove() throws {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        let input = InputMonitorSpy()
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler, input: input)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        let staleInput = try XCTUnwrap(input.handler)
        transfer.memberships = [10]
        scheduler.runNext()
        transfer.displayedSpace = 10
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertFalse(manager.isSpaceActionInProgress)

        transfer.memberships = [57]
        transfer.displayedSpace = 57
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        staleInput()
        transfer.memberships = [10]
        scheduler.runNext()
        transfer.displayedSpace = 10
        scheduler.runUntil { !manager.isSpaceActionInProgress }
        XCTAssertEqual(transfer.events.filter { $0 == "raise" }.count, 2)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testMoveDoesNotStartInMissionControlOrDuringAnotherSpaceOperation() throws {
        for missionControl in [true, false] {
            let coordinator = SpaceOperationCoordinator(environmentIsSafe: { !missionControl }, workspaceNotificationCenter: NotificationCenter())
            let operation = missionControl ? nil : try XCTUnwrap(coordinator.begin())
            let transfer = TransferSpy()
            let scheduler = MoveScheduler()
            let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler, coordinator: coordinator)
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
            XCTAssertTrue(transfer.events.isEmpty)
            XCTAssertTrue(scheduler.actions.isEmpty)
            withExtendedLifetime(operation) {}
        }
    }

    func testMissionControlOpeningBeforeCommitPreventsTheWindowTransfer() {
        var safe = true
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { safe }, workspaceNotificationCenter: NotificationCenter())
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        let switcher = SwitchSpy(transfer: transfer)
        switcher.defersCommit = true
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  switcher: switcher, coordinator: coordinator)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        safe = false
        switcher.commit()
        switcher.finish()
        scheduler.runNext()
        XCTAssertEqual(transfer.events, ["switch:switchNextSpace"])
        XCTAssertFalse(manager.isSpaceActionInProgress)
        safe = true
        XCTAssertNotNil(coordinator.begin())
    }

    func testRaiseWaitsUntilTheFollowGestureFinishes() throws {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let switcher = SwitchSpy(transfer: transfer)
        switcher.isSpaceActionInProgress = true
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  switcher: switcher, coordinator: coordinator)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        transfer.memberships = [10]
        scheduler.runNext()
        let operation = try XCTUnwrap(switcher.receivedOperation)
        XCTAssertTrue(coordinator.begin(continuing: operation) === operation)
        transfer.displayedSpace = 10
        scheduler.runNext()
        XCTAssertFalse(transfer.events.contains("raise"))
        switcher.isSpaceActionInProgress = false
        scheduler.runNext()
        XCTAssertEqual(transfer.events.last, "raise")
    }

    func testChangedWindowVisibilityOrLevelPreventsRaising() {
        for hidden in [true, false] {
            let transfer = TransferSpy()
            let scheduler = MoveScheduler()
            let window = TestWindow()
            var moving = false
            let manager = makeManager(transfer: transfer, window: window, scheduler: scheduler, snapshot: { _ in
                SpaceWindowSnapshot(windowId: 101, pid: 42, frame: window.frame,
                                    level: moving && !hidden ? 3 : 0, isOnScreen: !moving || !hidden)
            })
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
            moving = true
            transfer.memberships = [10]
            scheduler.runNext()
            transfer.displayedSpace = 10
            scheduler.runUntil { !manager.isSpaceActionInProgress }
            XCTAssertFalse(transfer.events.contains("raise"))
        }
    }

    private func display(_ identifier: String, current: UInt64,
                         spaces: [(UInt64, Int)]) -> [String: Any] {
        ["Display Identifier": identifier,
         "Current Space": ["id64": NSNumber(value: current)],
         "Spaces": spaces.map { ["id64": NSNumber(value: $0.0),
                                  "type": NSNumber(value: $0.1)] }]
    }

    func testAdjacentSpaceUsesWindowDisplayAndSkipsFullScreenSpaces() {
        let displays = [
            display("main", current: 9, spaces: [(4, 0), (9, 0)]),
            display("secondary", current: 57, spaces: [(57, 0), (81, 4), (10, 0)])
        ]

        XCTAssertEqual(ManagedSpaceTopology.adjacent(to: [57], direction: .next,
                                                     on: "secondary", in: displays),
                       AdjacentManagedSpace(sourceID: 57, destinationID: 10,
                                            displayIdentifier: "secondary"))
        XCTAssertNil(ManagedSpaceTopology.adjacent(to: [57], direction: .previous,
                                                   on: "secondary", in: displays))
        XCTAssertNil(ManagedSpaceTopology.adjacent(to: [57, 9], direction: .next,
                                                   on: "secondary", in: displays))
        XCTAssertNil(ManagedSpaceTopology.adjacent(to: [57], direction: .next,
                                                   on: "main", in: displays))
        XCTAssertNil(ManagedSpaceTopology.adjacent(to: [9], direction: .next,
                                                   on: "main", in: displays))
        XCTAssertEqual(ManagedSpaceTopology.currentSpace(for: "main", in: displays), 9)
    }

    func testPreviousSpaceUsesTheEarlierDesktopOnTheSameDisplay() {
        let displays = [
            display("main", current: 9, spaces: [(4, 0), (9, 0)]),
            display("secondary", current: 10, spaces: [(57, 0), (81, 4), (10, 0)])
        ]

        XCTAssertEqual(ManagedSpaceTopology.adjacent(to: [10], direction: .previous,
                                                     on: "secondary", in: displays),
                       AdjacentManagedSpace(sourceID: 10, destinationID: 57,
                                            displayIdentifier: "secondary"))
    }

    func testDisplayedSpaceBoundaryUsesTheSelectedDisplayAndIncludesFullScreenSpaces() {
        let displays = [
            display("main", current: 9, spaces: [(4, 0), (9, 0)]),
            display("secondary", current: 57, spaces: [(57, 0), (81, 4), (10, 0)])
        ]

        XCTAssertEqual(ManagedSpaceTopology.hasAdjacentDisplayedSpace(
            on: "main", direction: .next, scope: .all, in: displays
        ), false)
        XCTAssertEqual(ManagedSpaceTopology.hasAdjacentDisplayedSpace(
            on: "secondary", direction: .previous, scope: .all, in: displays
        ), false)
        XCTAssertEqual(ManagedSpaceTopology.hasAdjacentDisplayedSpace(
            on: "secondary", direction: .next, scope: .all, in: displays
        ), true)
        XCTAssertEqual(ManagedSpaceTopology.hasAdjacentDisplayedSpace(
            on: "secondary", direction: .next, scope: .normal, in: displays
        ), true)
        XCTAssertNil(ManagedSpaceTopology.hasAdjacentDisplayedSpace(
            on: "missing", direction: .next, scope: .all, in: displays
        ))
    }

    func testBridgedMoveDoesNothingWhenThereIsNoAdjacentSpace() {
        let transfer = TransferSpy()
        transfer.adjacent = nil
        let window = TestWindow()
        var scheduled = [() -> Void]()
        let manager = BridgedSpaceManager(
            transfer: transfer,
            scheduler: { _, action in scheduled.append(action) },
            frontWindowProvider: { window },
            windowSnapshotProvider: { _ in
                SpaceWindowSnapshot(windowId: 101, pid: 42,
                                    frame: window.frame, level: 0, isOnScreen: true)
            },
            accessibilityAuthorized: { true },
            coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
            physicalInputMonitor: InputMonitorSpy(), adjacentActivation: unavailableActivation(transfer), gestureTargetIsAdjacent: { _, _ in true }
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.prevSpace)))
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(transfer.events.isEmpty)
        XCTAssertTrue(scheduled.isEmpty)
    }

    func testFollowSwitchStartsWithoutWaitingForMoveConfirmation() {
        let transfer = TransferSpy()
        let window = TestWindow()
        let screen = NSScreen.screens.first
        var scheduled = [() -> Void]()
        let manager = BridgedSpaceManager(
            transfer: transfer,
            switcher: SwitchSpy(transfer: transfer),
            scheduler: { _, action in scheduled.append(action) },
            frontWindowProvider: { window },
            windowSnapshotProvider: { _ in
                SpaceWindowSnapshot(windowId: 101, pid: 42,
                                    frame: window.frame, level: 0, isOnScreen: true)
            },
            accessibilityAuthorized: { true },
            screenProvider: { _ in screen },
            displayIdentifierAtPoint: { _ in "secondary" },
            raiseWindow: { _, activate in transfer.events.append(activate ? "raise" : "order") }, windowIsFrontmost: { _, _ in true },
            followMovedWindowProvider: { true },
            coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
            physicalInputMonitor: InputMonitorSpy(), adjacentActivation: unavailableActivation(transfer), gestureTargetIsAdjacent: { _, _ in true }
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(transfer.events, ["switch:switchNextSpace", "move:101:10"])
        XCTAssertEqual(scheduled.count, 1)

        transfer.memberships = [10]
        scheduled.removeFirst()()
        XCTAssertEqual(transfer.events, ["switch:switchNextSpace", "move:101:10"])
        XCTAssertEqual(scheduled.count, 1)

        transfer.displayedSpace = 10
        scheduled.removeFirst()()
        for _ in 0..<3 { scheduled.removeFirst()() }
        XCTAssertEqual(transfer.events, ["switch:switchNextSpace", "move:101:10", "raise"])
        XCTAssertTrue(scheduled.isEmpty)
    }

    func testRejectedFollowSwitchLeavesWindowOnItsOriginalSpace() {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        let switcher = SwitchSpy(transfer: transfer)
        switcher.acceptsSwitch = false
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler,
                                  switcher: switcher, coordinator: coordinator)

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(transfer.events.isEmpty)
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertTrue(scheduler.actions.isEmpty)
        XCTAssertNotNil(coordinator.begin())
    }

    func testCancelledFollowSwitchDoesNotSubmitALateWindowTransfer() {
        let transfer = TransferSpy()
        let scheduler = MoveScheduler()
        let switcher = SwitchSpy(transfer: transfer)
        switcher.defersCommit = true
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler, switcher: switcher)

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(transfer.events, ["switch:switchNextSpace"])
        switcher.finish()
        scheduler.runNext()
        switcher.commit()
        XCTAssertEqual(transfer.events, ["switch:switchNextSpace"])
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testFailedTransferDoesNotRaiseTheWindowOrHoldTheOperation() {
        let transfer = TransferSpy()
        transfer.moveResult = false
        let scheduler = MoveScheduler()
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let manager = makeManager(transfer: transfer, window: TestWindow(), scheduler: scheduler, coordinator: coordinator)

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(transfer.events, ["switch:switchNextSpace", "move:101:10"])
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertTrue(scheduler.actions.isEmpty)
        XCTAssertNotNil(coordinator.begin())
    }

    func testMoveWithoutFollowingLeavesDisplayedSpaceAlone() {
        let transfer = TransferSpy()
        let window = TestWindow()
        let screen = NSScreen.screens.first
        var scheduled = [() -> Void]()
        var followMovedWindow = false
        let manager = BridgedSpaceManager(
            transfer: transfer,
            switcher: SwitchSpy(transfer: transfer),
            scheduler: { _, action in scheduled.append(action) },
            frontWindowProvider: { window },
            windowSnapshotProvider: { _ in
                SpaceWindowSnapshot(windowId: 101, pid: 42,
                                    frame: window.frame, level: 0, isOnScreen: true)
            },
            accessibilityAuthorized: { true },
            screenProvider: { _ in screen },
            displayIdentifierAtPoint: { _ in "secondary" },
            raiseWindow: { _, activate in transfer.events.append(activate ? "raise" : "order") }, windowIsFrontmost: { _, _ in true },
            followMovedWindowProvider: { followMovedWindow },
            coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
            physicalInputMonitor: InputMonitorSpy(), adjacentActivation: unavailableActivation(transfer), gestureTargetIsAdjacent: { _, _ in true }
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(transfer.events, ["move:101:10"])
        XCTAssertEqual(scheduled.count, 1)

        // Changing the preference during an in-flight move does not change that move's behavior.
        followMovedWindow = true
        transfer.memberships = [10]
        scheduled.removeFirst()()
        for _ in 0..<3 { scheduled.removeFirst()() }
        XCTAssertEqual(transfer.events, ["move:101:10", "order"])
        XCTAssertEqual(transfer.displayedSpace, 57)
        XCTAssertTrue(scheduled.isEmpty)
    }

    func testBridgedMoveRejectsWindowSpaceOnAnotherDisplay() {
        let transfer = TransferSpy()
        let window = TestWindow()
        let screen = NSScreen.screens.first
        var scheduled = [() -> Void]()
        let manager = BridgedSpaceManager(
            transfer: transfer,
            scheduler: { _, action in scheduled.append(action) },
            frontWindowProvider: { window },
            windowSnapshotProvider: { _ in
                SpaceWindowSnapshot(windowId: 101, pid: 42,
                                    frame: window.frame, level: 0, isOnScreen: true)
            },
            accessibilityAuthorized: { true },
            screenProvider: { _ in screen },
            displayIdentifierAtPoint: { _ in "main" },
            coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
            physicalInputMonitor: InputMonitorSpy(), adjacentActivation: unavailableActivation(transfer), gestureTargetIsAdjacent: { _, _ in true }
        )

        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertTrue(transfer.events.isEmpty)
        XCTAssertTrue(scheduled.isEmpty)
    }
}

class SpaceDragTargetResolverTests: XCTestCase {

    private final class TestElement: AccessibilityElement {
        let testPid: pid_t
        let testRole: NSAccessibility.Role
        let testFrame: CGRect
        let testTitleBarFrame: CGRect?
        let testWindowId: CGWindowID?
        let testActions: [String]
        var testTopLevel: AccessibilityElement?
        var testTitleElement: AccessibilityElement?
        var testToolbar: AccessibilityElement?
        var testChildren = [AccessibilityElement]()

        init(pid: pid_t = 123,
             role: NSAccessibility.Role,
             frame: CGRect,
             titleBarFrame: CGRect? = nil,
             windowId: CGWindowID? = 77,
             actions: [String] = []) {
            testPid = pid
            testRole = role
            testFrame = frame
            testTitleBarFrame = titleBarFrame
            testWindowId = windowId
            testActions = actions
            super.init(AXUIElementCreateApplication(pid))
        }

        override var pid: pid_t? { testPid }
        override var role: NSAccessibility.Role? { testRole }
        override var frame: CGRect { testFrame }
        override var titleBarFrame: CGRect? { testTitleBarFrame }
        override var windowId: CGWindowID? { testWindowId }
        override var bundleIdentifier: String? { "test.drag-target" }
        override var actionNames: [String] { testActions }
        override var childElements: [AccessibilityElement]? { testChildren }
        override var titleElement: AccessibilityElement? { testTitleElement }
        override func getChildElement(_ role: NSAccessibility.Role) -> AccessibilityElement? {
            role == .toolbar ? testToolbar : nil
        }
        override var topLevelElement: AccessibilityElement? {
            testRole == .window ? self : testTopLevel
        }
        override var windowElement: AccessibilityElement? {
            testRole == .window ? self : testTopLevel
        }
    }

    func testUsesDisplayContainingMostOfTitleBarAndRemembersSuccessfulPoint() throws {
        let frame = CGRect(x: 900, y: 100, width: 400, height: 400)
        let window = TestElement(role: .window,
                                 frame: frame,
                                 titleBarFrame: CGRect(x: 900, y: 100, width: 400, height: 40))
        let hit = TestElement(role: .staticText, frame: frame)
        hit.testTopLevel = window
        let resolver = SpaceDragTargetResolver(
            displayFramesProvider: {
                [CGRect(x: 0, y: 0, width: 1_000, height: 800),
                 CGRect(x: 1_000, y: 0, width: 1_000, height: 800)]
            },
            systemHitTest: { _ in hit },
            applicationHitTest: { _, _ in hit }
        )

        let candidates = resolver.candidates(for: window)
        XCTAssertFalse(candidates.isEmpty)
        XCTAssertTrue(candidates.allSatisfy { $0.point.x >= 1_002 && $0.point.x <= 1_298 })

        let successful = try XCTUnwrap(candidates.first)
        resolver.recordSuccess(successful, for: window)
        let remembered = try XCTUnwrap(resolver.candidates(for: window).first)

        XCTAssertEqual(remembered.source, .remembered)
        XCTAssertEqual(remembered.point, successful.point)
    }

    func testRejectsHitTargetsThatExposeAnAction() {
        let frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let window = TestElement(role: .window,
                                 frame: frame,
                                 titleBarFrame: CGRect(x: 100, y: 100, width: 600, height: 40))
        let button = TestElement(role: .button, frame: frame, actions: ["AXPress"])
        button.testTopLevel = window
        let resolver = SpaceDragTargetResolver(
            displayFramesProvider: { [CGRect(x: 0, y: 0, width: 1_000, height: 800)] },
            systemHitTest: { _ in button },
            applicationHitTest: { _, _ in button }
        )

        XCTAssertTrue(resolver.candidates(for: window).isEmpty)
    }

    func testRejectsUnknownContentRoleEvenWithoutAdvertisedActions() {
        let frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let window = TestElement(role: .window,
                                 frame: frame,
                                 titleBarFrame: CGRect(x: 100, y: 100, width: 600, height: 40))
        let webArea = TestElement(role: NSAccessibility.Role(rawValue: "AXWebArea"), frame: frame)
        webArea.testTopLevel = window
        let resolver = SpaceDragTargetResolver(
            displayFramesProvider: { [CGRect(x: 0, y: 0, width: 1_000, height: 800)] },
            systemHitTest: { _ in webArea },
            applicationHitTest: { _, _ in webArea }
        )

        XCTAssertTrue(resolver.candidates(for: window).isEmpty)
    }

    func testCandidateRevalidationRejectsChangedHitRoleAndDisconnectedDisplay() throws {
        let frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let window = TestElement(role: .window, frame: frame,
                                 titleBarFrame: CGRect(x: 100, y: 100, width: 600, height: 40))
        let title = TestElement(role: .staticText, frame: frame)
        let webArea = TestElement(role: NSAccessibility.Role(rawValue: "AXWebArea"), frame: frame)
        title.testTopLevel = window; webArea.testTopLevel = window
        var hit = title
        var displays = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
        let resolver = SpaceDragTargetResolver(displayFramesProvider: { displays }, systemHitTest: { _ in hit },
                                              applicationHitTest: { _, _ in hit })
        let target = try XCTUnwrap(resolver.candidates(for: window).first)
        XCTAssertTrue(resolver.isValid(target, for: window))
        hit = webArea
        XCTAssertFalse(resolver.isValid(target, for: window))
        hit = title
        displays = []
        XCTAssertFalse(resolver.isValid(target, for: window))
    }

    func testFindsClearBrowserTabStripBelowTabs() {
        let frame = CGRect(x: 100, y: 100, width: 1_000, height: 650)
        let window = TestElement(role: .window,
                                 frame: frame,
                                 titleBarFrame: CGRect(x: 100, y: 100, width: 1_000, height: 40))
        let tab = TestElement(role: NSAccessibility.Role(rawValue: "AXTab"),
                              frame: CGRect(x: 100, y: 100, width: 1_000, height: 43),
                              actions: ["AXPress"])
        let clearTabGroup = TestElement(role: .tabGroup,
                                        frame: CGRect(x: 100, y: 143, width: 1_000, height: 20))
        tab.testTopLevel = window
        clearTabGroup.testTopLevel = window
        window.testChildren = [tab]
        window.testTitleElement = tab
        window.testToolbar = TestElement(role: .toolbar,
                                         frame: CGRect(x: 100, y: 140, width: 1_000, height: 24))
        let hitTest: (CGPoint) -> AccessibilityElement? = { point in
            point.y < 143 ? tab : clearTabGroup
        }
        let resolver = SpaceDragTargetResolver(
            displayFramesProvider: { [CGRect(x: 0, y: 0, width: 1_200, height: 900)] },
            systemHitTest: hitTest,
            applicationHitTest: { _, point in hitTest(point) }
        )

        let candidates = resolver.candidates(for: window)
        XCTAssertTrue(candidates.contains { $0.point.y >= 143 && $0.hitRole == .tabGroup })
        XCTAssertTrue(candidates.allSatisfy { $0.point.y >= 143 })
    }

    func testSearchesBeyondCenterWhenSafariToolbarCoversIt() {
        let frame = CGRect(x: 100, y: 100, width: 1_000, height: 650)
        let window = TestElement(role: .window,
                                 frame: frame,
                                 titleBarFrame: CGRect(x: 100, y: 100, width: 1_000, height: 40))
        let blocked = TestElement(role: .button, frame: frame, actions: ["AXPress"])
        let clear = TestElement(role: .group, frame: frame)
        blocked.testTopLevel = window
        clear.testTopLevel = window
        window.testTitleElement = blocked
        window.testToolbar = TestElement(role: .toolbar,
                                         frame: CGRect(x: 100, y: 140, width: 1_000, height: 24))
        let hitTest: (CGPoint) -> AccessibilityElement? = { point in
            abs(point.x - 300) < 10 && point.y >= 140 ? clear : blocked
        }
        let resolver = SpaceDragTargetResolver(
            displayFramesProvider: { [CGRect(x: 0, y: 0, width: 1_200, height: 900)] },
            systemHitTest: hitTest,
            applicationHitTest: { _, point in hitTest(point) }
        )

        let candidates = resolver.candidates(for: window)
        XCTAssertTrue(candidates.contains { abs($0.point.x - 300) < 10 && $0.point.y >= 140 })
    }

    func testSafariStructuralContainerDoesNotCoverClearDragArea() {
        let frame = CGRect(x: 100, y: 100, width: 1_000, height: 650)
        let window = TestElement(role: .window,
                                 frame: frame,
                                 titleBarFrame: CGRect(x: 100, y: 100, width: 1_000, height: 60))
        let container = TestElement(role: NSAccessibility.Role(rawValue: "AXSplitGroup"),
                                    frame: frame,
                                    actions: ["AXPress"])
        let button = TestElement(role: .button,
                                 frame: CGRect(x: 100, y: 100, width: 150, height: 60),
                                 actions: ["AXPress"])
        container.testTopLevel = window
        button.testTopLevel = window
        container.testChildren = [button]
        window.testChildren = [container]
        let hitTest: (CGPoint) -> AccessibilityElement? = { point in
            point.x < 250 ? button : container
        }
        let resolver = SpaceDragTargetResolver(
            displayFramesProvider: { [CGRect(x: 0, y: 0, width: 1_200, height: 900)] },
            systemHitTest: hitTest,
            applicationHitTest: { _, point in hitTest(point) }
        )

        let candidates = resolver.candidates(for: window)
        XCTAssertFalse(candidates.isEmpty)
        XCTAssertTrue(candidates.allSatisfy { $0.point.x >= 250 })
    }

    func testSafariActionableGroupUsesChildControlFrames() {
        let frame = CGRect(x: 100, y: 100, width: 1_000, height: 650)
        let window = TestElement(role: .window,
                                 frame: frame,
                                 titleBarFrame: CGRect(x: 100, y: 100, width: 1_000, height: 60))
        let group = TestElement(role: .group,
                                frame: CGRect(x: 100, y: 100, width: 1_000, height: 64),
                                actions: ["AXPress"])
        let button = TestElement(role: .button,
                                 frame: CGRect(x: 100, y: 100, width: 150, height: 60),
                                 actions: ["AXPress"])
        let clear = TestElement(role: .group, frame: frame)
        group.testTopLevel = window
        button.testTopLevel = window
        clear.testTopLevel = window
        group.testChildren = [button]
        window.testChildren = [group]
        let hitTest: (CGPoint) -> AccessibilityElement? = { point in
            point.x < 250 ? button : clear
        }
        let resolver = SpaceDragTargetResolver(
            displayFramesProvider: { [CGRect(x: 0, y: 0, width: 1_200, height: 900)] },
            systemHitTest: hitTest,
            applicationHitTest: { _, point in hitTest(point) }
        )

        let candidates = resolver.candidates(for: window)
        XCTAssertFalse(candidates.isEmpty)
        XCTAssertTrue(candidates.allSatisfy { $0.point.x >= 250 })
    }
}

class SpaceGestureTests: XCTestCase {

    func testLegacyFieldsCarryStableProgressAndVelocityOnEveryPhase() {
        for phase in SpaceGesturePhase.allCases {
            let fields = SpaceGesture.fields(
                for: phase,
                direction: .previous,
                augmented: false,
                timestamp: 123
            )

            XCTAssertEqual(integer(in: fields, raw: 55), 30)
            XCTAssertEqual(integer(in: fields, raw: 110), 23)
            XCTAssertEqual(integer(in: fields, raw: 132), phase.rawValue)
            XCTAssertEqual(double(in: fields, raw: 124), -0.0001)
            XCTAssertEqual(integer(in: fields, raw: 123), 1)
            XCTAssertEqual(double(in: fields, raw: 129), -1_000)
            XCTAssertEqual(double(in: fields, raw: 130), -1_000)
        }
    }

    func testAugmentedFieldsPutVelocityOnlyOnTerminalPhase() {
        let began = SpaceGesture.fields(
            for: .began,
            direction: .next,
            augmented: true,
            timestamp: 456
        )
        let ended = SpaceGesture.fields(
            for: .ended,
            direction: .next,
            augmented: true,
            timestamp: 456
        )

        XCTAssertEqual(double(in: began, raw: 124), 0.0001)
        XCTAssertEqual(integer(in: began, raw: 134), SpaceGesturePhase.began.rawValue)
        XCTAssertEqual(double(in: began, raw: 138), 3)
        XCTAssertEqual(double(in: began, raw: 169), 456)
        XCTAssertEqual(double(in: began, raw: 125), 0.1)
        XCTAssertNil(double(in: began, raw: 129))
        XCTAssertEqual(double(in: ended, raw: 129), 1_000)
    }

    func testAugmentedPayloadLengthsAndRecordHeader() {
        let began = SpaceGesture.payload(for: .began, direction: .next, timestamp: 123)
        let ended = SpaceGesture.payload(for: .ended, direction: .previous, timestamp: 123)
        let record = SpaceGesture.payloadRecord(for: .began, direction: .next, timestamp: 123)

        XCTAssertEqual(began.count, 68)
        XCTAssertEqual(ended.count, 96)
        XCTAssertEqual(record.count, 72)
        XCTAssertEqual(Array(record.prefix(4)), [0, 68, 0x10, 0x6d])
        XCTAssertEqual(Array(began.prefix(8)), [123, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Array(began[24..<28]), [1, 0, 0, 0])
        XCTAssertEqual(int32LittleEndian(in: began, at: 64), 6)
        XCTAssertEqual(int32LittleEndian(in: ended, at: 64), -6)
        XCTAssertEqual(int32LittleEndian(in: ended, at: 84), -65_536_000)
    }

    func testDisplaySwitchProfileMatchesTinycastProgressEncoding() {
        let legacy = SpaceGesture.fields(
            for: .began,
            direction: .next,
            augmented: false,
            timestamp: 123,
            profile: .displaySwitch
        )
        let augmented = SpaceGesture.fields(
            for: .ended,
            direction: .previous,
            augmented: true,
            timestamp: 123,
            profile: .displaySwitch
        )
        let payload = SpaceGesture.payload(
            for: .ended,
            direction: .previous,
            timestamp: 123,
            profile: .displaySwitch
        )

        XCTAssertEqual(double(in: legacy, raw: 124), Double(Float.leastNonzeroMagnitude))
        XCTAssertEqual(double(in: augmented, raw: 124), -0.000016)
        XCTAssertEqual(int32LittleEndian(in: payload, at: 64), -1)
        XCTAssertEqual(int32LittleEndian(in: payload, at: 84), -65_536_000)
    }

    func testFixedPointKeepsSmallDirectionAndUsesNormalProgress() {
        XCTAssertEqual(SpaceGesture.fixed1616(0.0001), 6)
        XCTAssertEqual(SpaceGesture.fixed1616(-0.0001), -6)
        XCTAssertEqual(SpaceGesture.fixed1616(Double.leastNonzeroMagnitude), 1)
        XCTAssertEqual(SpaceGesture.fixed1616(-Double.leastNonzeroMagnitude), -1)
    }

    func testCorePosterPrebuildsLegacyAndAugmentedTransactions() {
        let dragPoint = CGPoint(x: 100, y: 100)
        for augmented in [false, true] {
            let poster = CoreGraphicsSpaceMoveEventPoster(
                augmentedEvents: augmented,
                keyboardFallback: false,
                naturalScrollingProvider: { true }
            )
            XCTAssertTrue(poster.prepare(direction: .next,
                                         at: dragPoint,
                                         probePoint: CGPoint(x: 108, y: 100)))
            poster.discardPreparedEvents()
        }

        let fallback = CoreGraphicsSpaceMoveEventPoster(
            augmentedEvents: false,
            keyboardFallback: true
        )
        XCTAssertTrue(fallback.prepare(direction: .previous,
                                       at: dragPoint,
                                       probePoint: CGPoint(x: 108, y: 100)))
    }

    func testNaturalScrollingOnlyReversesAugmentedGestureDirection() {
        XCTAssertEqual(CoreGraphicsSpaceMoveEventPoster.dockDirection(
            requested: .next,
            augmented: true,
            naturalScrolling: true
        ), .previous)
        XCTAssertEqual(CoreGraphicsSpaceMoveEventPoster.dockDirection(
            requested: .next,
            augmented: true,
            naturalScrolling: false
        ), .next)
        XCTAssertEqual(CoreGraphicsSpaceMoveEventPoster.dockDirection(
            requested: .previous,
            augmented: false,
            naturalScrolling: true
        ), .previous)
    }

    func testMouseDragProbeUsesOneEventSequenceWithExplicitDeltas() throws {
        let poster = CoreGraphicsSpaceMoveEventPoster(
            augmentedEvents: false,
            keyboardFallback: true
        )
        let eventNumber: Int64 = 812
        let event = try XCTUnwrap(poster.makeMouseEvent(
            .leftMouseDragged,
            at: CGPoint(x: 108, y: 100),
            eventNumber: eventNumber,
            deltaFrom: CGPoint(x: 100, y: 100)
        ))

        XCTAssertEqual(event.getIntegerValueField(.mouseEventNumber), eventNumber)
        XCTAssertEqual(event.getIntegerValueField(.mouseEventClickState), 1)
        XCTAssertEqual(event.getIntegerValueField(.mouseEventDeltaX), 8)
        XCTAssertEqual(event.getIntegerValueField(.mouseEventDeltaY), 0)
        XCTAssertEqual(event.getIntegerValueField(.eventSourceUserData), spaceMoveSyntheticEventTag)
        XCTAssertTrue(event.flags.contains(.maskNonCoalesced))
    }

    private func integer(in fields: [SpaceGesture.Field], raw: UInt32) -> Int64? {
        guard let field = fields.first(where: { $0.raw == raw }),
              case let .integer(value) = field.value
        else {
            return nil
        }
        return value
    }

    private func double(in fields: [SpaceGesture.Field], raw: UInt32) -> Double? {
        guard let field = fields.first(where: { $0.raw == raw }),
              case let .double(value) = field.value
        else {
            return nil
        }
        return value
    }

    private func int32LittleEndian(in data: Data, at offset: Int) -> Int32 {
        let bytes = [UInt8](data[offset..<(offset + 4)])
        let value = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        return Int32(bitPattern: value)
    }
}

class SpaceSwitcherTests: XCTestCase {

    private final class PosterSpy: DisplaySpaceSwitchEventPosting {
        var accessibilityAuthorized = true
        var phaseDelay: TimeInterval = 0.01
        var prepareResult = true
        var failedPhase: SpaceGesturePhase?
        var currentSpaceID: UInt64 = 57
        var changesSpace = true
        private(set) var directions = [SpaceDirection]()
        private(set) var phases = [SpaceGesturePhase]()
        private(set) var discardCount = 0
        var onPrepare: (() -> Void)?
        var onPost: ((SpaceGesturePhase) -> Void)?

        func prepare(direction: SpaceDirection) -> Bool {
            directions.append(direction)
            onPrepare?()
            return prepareResult
        }

        func post(_ phase: SpaceGesturePhase) -> Bool {
            phases.append(phase)
            onPost?(phase)
            if phase == .ended, phase != failedPhase, changesSpace { currentSpaceID += 1 }
            return phase != failedPhase
        }

        func discardPreparedEvents() {
            discardCount += 1
        }
    }

    private final class SchedulerSpy {
        private(set) var delays = [TimeInterval]()
        private var actions = [(TimeInterval, () -> Void)]()
        var now: TimeInterval = 0

        func schedule(delay: TimeInterval, action: @escaping () -> Void) {
            delays.append(delay)
            actions.append((now + delay, action))
        }

        func runNext(file: StaticString = #filePath, line: UInt = #line) {
            guard !actions.isEmpty else {
                XCTFail("Expected a scheduled Space switch phase", file: file, line: line)
                return
            }
            let (time, action) = actions.removeFirst()
            now = max(now, time)
            action()
        }
    }

    private final class InputMonitorSpy: SpacePhysicalInputMonitoring {
        var handler: (() -> Void)?
        func start(_ handler: @escaping () -> Void) { self.handler = handler }
        func stop() { handler = nil }
        func trigger() { handler?() }
    }

    private func makeSwitcher(poster: PosterSpy, scheduler: SchedulerSpy,
                              coordinator: SpaceOperationCoordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                              currentSpace: ((NSScreen?) -> UInt64?)? = nil,
                              mousePressed: @escaping () -> Bool = { false },
                              input: InputMonitorSpy = InputMonitorSpy()) -> SpaceSwitcher {
        SpaceSwitcher(eventPoster: poster, scheduler: scheduler.schedule, neighborAvailable: { _, _ in true },
                      coordinator: coordinator, currentSpaceProvider: currentSpace ?? { _ in poster.currentSpaceID },
                      leftMouseButtonPressed: mousePressed, physicalInputMonitor: input, clock: { scheduler.now },
                      workspaceNotificationCenter: NotificationCenter())
    }

    func testResolvedGestureRequiresItsSourceThroughPreparation() throws {
        for changeDuringPreparation in [true, false] {
            let poster = PosterSpy(), scheduler = SchedulerSpy()
            let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
            let switcher = makeSwitcher(poster: poster, scheduler: scheduler, coordinator: coordinator)
            let operation = try XCTUnwrap(coordinator.begin())
            let target = ManagedDisplaySpaceSwitch(sourceID: 57, destinationID: 58, displayIdentifier: "A")
            if changeDuringPreparation {
                poster.onPrepare = { [unowned poster] in poster.currentSpaceID = 58 }
            } else {
                poster.currentSpaceID = 58
            }
            var result: Bool?
            switcher.switchSpace(parameters: ExecutionParameters(.switchNextSpace),
                                 target: target, continuing: operation) { result = $0 }
            XCTAssertEqual(result, false)
            XCTAssertTrue(poster.phases.isEmpty)
            XCTAssertFalse(switcher.isSpaceActionInProgress)
        }
    }

    func testFollowedTransferRunsImmediatelyBeforeTheCommittingGesturePhase() {
        for phaseDelay in [0.0, 0.01] {
            let poster = PosterSpy()
            poster.phaseDelay = phaseDelay
            let scheduler = SchedulerSpy()
            let switcher = makeSwitcher(poster: poster, scheduler: scheduler)
            var events = [String]()
            poster.onPost = { events.append("phase:\($0)") }
            XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace), continuing: nil,
                                           beforeSwitch: { events.append("transfer") }))
            if phaseDelay > 0 {
                XCTAssertEqual(events, ["phase:began"])
                scheduler.runNext()
                XCTAssertEqual(events, ["phase:began", "phase:changed"])
                scheduler.runNext()
            }
            XCTAssertEqual(events, ["phase:began", "phase:changed", "transfer", "phase:ended"])
            scheduler.runNext()
            XCTAssertFalse(switcher.isSpaceActionInProgress)
            XCTAssertEqual(events.filter { $0 == "transfer" }.count, 1)
        }
    }

    func testInterruptingTheFollowGestureNeverRunsItsPendingTransfer() {
        for interruptAfterChanged in [false, true] {
            let poster = PosterSpy()
            let scheduler = SchedulerSpy()
            let input = InputMonitorSpy()
            let switcher = makeSwitcher(poster: poster, scheduler: scheduler, input: input)
            var transfers = 0
            XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace), continuing: nil,
                                           beforeSwitch: { transfers += 1 }))
            if interruptAfterChanged { scheduler.runNext() }
            input.trigger()
            scheduler.runNext()
            XCTAssertEqual(transfers, 0)
            XCTAssertFalse(switcher.isSpaceActionInProgress)
            XCTAssertEqual(poster.phases.last, .ended)
        }
    }

    func testFailedGesturePreparationDoesNotRetainThePendingTransfer() {
        let poster = PosterSpy()
        poster.prepareResult = false
        let scheduler = SchedulerSpy()
        let switcher = makeSwitcher(poster: poster, scheduler: scheduler)
        var transfers = 0
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace), continuing: nil,
                                       beforeSwitch: { transfers += 1 }))
        poster.prepareResult = true
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
        for _ in 0..<3 { scheduler.runNext() }
        XCTAssertEqual(transfers, 0)
    }

    func testSeparateSwitchersCannotInterleaveTheirGestures() {
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let firstPoster = PosterSpy()
        let secondPoster = PosterSpy()
        let scheduler = SchedulerSpy()
        let first = makeSwitcher(poster: firstPoster, scheduler: scheduler, coordinator: coordinator)
        let second = makeSwitcher(poster: secondPoster, scheduler: scheduler, coordinator: coordinator)
        XCTAssertTrue(first.execute(parameters: ExecutionParameters(.switchNextSpace)))
        XCTAssertTrue(second.execute(parameters: ExecutionParameters(.switchPrevSpace)))
        XCTAssertTrue(secondPoster.phases.isEmpty)
        scheduler.runNext()
        scheduler.runNext()
        scheduler.runNext()
        XCTAssertTrue(second.execute(parameters: ExecutionParameters(.switchPrevSpace)))
        XCTAssertEqual(secondPoster.phases, [.began])
    }

    func testMoveAndItsFollowGestureExcludeDirectSwitchesUntilBothFinish() throws {
        final class UnavailableActivation: ManagedDisplaySpaceActivating {
            let isAvailable = false
            func desktop(number: Int) -> ManagedDisplaySpaceSwitch? { nil }
            func currentSpace(on displayIdentifier: String) -> UInt64? { nil }
            func destinationIsVisible(_ target: ManagedDisplaySpaceSwitch) -> Bool? { nil }
            func activate(_ target: ManagedDisplaySpaceSwitch) -> Bool { false }
        }
        final class Window: AccessibilityElement {
            override var windowId: CGWindowID? { 101 }
            override var frame: CGRect { CGRect(x: 100, y: 100, width: 500, height: 300) }
            override var isSheet: Bool? { false }
            override var isModal: Bool? { false }
            override var isMinimized: Bool? { false }
            override var isFullScreen: Bool? { false }
            init() { super.init(AXUIElementCreateSystemWide()) }
        }
        final class Transfer: WindowSpaceTransferring {
            var isAvailable = true
            var memberships: [UInt64]? = [57]
            let current: () -> UInt64
            init(current: @escaping () -> UInt64) { self.current = current }
            func spaces(for windowID: CGWindowID) -> [UInt64]? { memberships }
            func adjacentSpace(for windowID: CGWindowID, direction: SpaceDirection) -> AdjacentManagedSpace? {
                AdjacentManagedSpace(sourceID: 57, destinationID: 58, displayIdentifier: "display")
            }
            func currentSpace(for displayIdentifier: String) -> UInt64? { current() }
            func move(windowID: CGWindowID, to spaceID: UInt64) -> Bool { memberships = [spaceID]; return true }
        }
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let poster = PosterSpy()
        let directPoster = PosterSpy()
        let scheduler = SchedulerSpy()
        let follow = makeSwitcher(poster: poster, scheduler: scheduler, coordinator: coordinator)
        let direct = makeSwitcher(poster: directPoster, scheduler: scheduler, coordinator: coordinator)
        let window = Window()
        let cursor = try XCTUnwrap(CGEvent(source: nil)).location
        let screen = try XCTUnwrap(NSScreen.screens.first { $0.frame.screenFlipped.contains(cursor) })
        let transfer = Transfer(current: { poster.currentSpaceID })
        var raises = 0
        let move = BridgedSpaceManager(
            transfer: transfer, switcher: follow, scheduler: scheduler.schedule,
            frontWindowProvider: { window },
            windowSnapshotProvider: { _ in SpaceWindowSnapshot(windowId: 101, pid: 42, frame: window.frame, level: 0, isOnScreen: true) },
            accessibilityAuthorized: { true }, screenProvider: { _ in screen },
            displayIdentifierAtPoint: { _ in "display" }, raiseWindow: { _, _ in raises += 1 }, windowIsFrontmost: { _, _ in true },
            followMovedWindowProvider: { true }, coordinator: coordinator, physicalInputMonitor: InputMonitorSpy(),
            adjacentActivation: UnavailableActivation(), gestureTargetIsAdjacent: { _, _ in true }
        )
        XCTAssertTrue(move.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertEqual(poster.phases, [.began])
        XCTAssertTrue(direct.execute(parameters: ExecutionParameters(.switchPrevSpace)))
        XCTAssertTrue(directPoster.phases.isEmpty)
        for _ in 0..<8 {
            if !follow.isSpaceActionInProgress { break }
            scheduler.runNext()
        }
        XCTAssertFalse(follow.isSpaceActionInProgress)
        XCTAssertTrue(move.isSpaceActionInProgress)
        XCTAssertTrue(direct.execute(parameters: ExecutionParameters(.switchPrevSpace)))
        XCTAssertTrue(directPoster.phases.isEmpty)
        scheduler.runNext()
        for _ in 0..<3 { scheduler.runNext() }
        XCTAssertEqual(raises, 1)
        XCTAssertFalse(move.isSpaceActionInProgress)
        XCTAssertTrue(direct.execute(parameters: ExecutionParameters(.switchPrevSpace)))
        XCTAssertEqual(directPoster.phases, [.began])
    }

    func testPhysicalInputEndsTheGestureAndReleasesTheOperation() {
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let poster = PosterSpy()
        let scheduler = SchedulerSpy()
        let input = InputMonitorSpy()
        let switcher = makeSwitcher(poster: poster, scheduler: scheduler, coordinator: coordinator, input: input)
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
        input.trigger()
        XCTAssertEqual(poster.phases, [.began, .ended])
        XCTAssertFalse(switcher.isSpaceActionInProgress)
        XCTAssertNil(input.handler)
        XCTAssertNotNil(coordinator.begin())
        scheduler.runNext()
        XCTAssertEqual(poster.phases, [.began, .ended])
    }

    func testOperationRemainsHeldUntilTheDisplayedSpaceChanges() {
        let poster = PosterSpy()
        poster.changesSpace = false
        let scheduler = SchedulerSpy()
        let switcher = makeSwitcher(poster: poster, scheduler: scheduler)
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
        scheduler.runNext()
        scheduler.runNext()
        scheduler.runNext()
        XCTAssertTrue(switcher.isSpaceActionInProgress)
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchPrevSpace)))
        XCTAssertEqual(poster.directions, [.next])
        poster.currentSpaceID += 1
        scheduler.runNext()
        XCTAssertFalse(switcher.isSpaceActionInProgress)
    }

    func testSpaceConfirmationTimeoutReleasesOperation() {
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        let poster = PosterSpy()
        poster.changesSpace = false
        let scheduler = SchedulerSpy()
        let switcher = makeSwitcher(poster: poster, scheduler: scheduler, coordinator: coordinator)
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
        for _ in 0..<160 {
            if !switcher.isSpaceActionInProgress { break }
            scheduler.runNext()
        }
        XCTAssertFalse(switcher.isSpaceActionInProgress)
        XCTAssertNotNil(coordinator.begin())
        XCTAssertEqual(poster.phases, [.began, .changed, .ended])
    }

    func testMissionControlInterruptsAndEndsAPacedGesture() {
        var safe = true
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { safe }, workspaceNotificationCenter: NotificationCenter())
        let poster = PosterSpy()
        let scheduler = SchedulerSpy()
        let switcher = makeSwitcher(poster: poster, scheduler: scheduler, coordinator: coordinator)
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
        safe = false
        scheduler.runNext()
        XCTAssertEqual(poster.phases, [.began, .ended])
        XCTAssertFalse(switcher.isSpaceActionInProgress)
        safe = true
        XCTAssertNotNil(coordinator.begin())
    }

    func testFailedPhaseAndDeinitCloseBegunGestures() {
        for deinitializing in [true, false] {
            let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
            let poster = PosterSpy()
            let scheduler = SchedulerSpy()
            var switcher: SpaceSwitcher? = makeSwitcher(poster: poster, scheduler: scheduler, coordinator: coordinator)
            XCTAssertTrue(switcher!.execute(parameters: ExecutionParameters(.switchNextSpace)))
            if deinitializing {
                switcher = nil
                XCTAssertEqual(poster.phases, [.began, .ended])
            } else {
                poster.failedPhase = .changed
                scheduler.runNext()
                XCTAssertEqual(poster.phases, [.began, .changed, .ended])
            }
            XCTAssertNotNil(coordinator.begin())
            XCTAssertEqual(poster.discardCount, 1)
        }
    }

    func testPreflightFailuresAndMissionControlNeverPostAGesture() {
        for failure in 0..<4 {
            let coordinator = SpaceOperationCoordinator(environmentIsSafe: { failure != 0 }, workspaceNotificationCenter: NotificationCenter())
            let poster = PosterSpy()
            poster.prepareResult = failure != 1
            let scheduler = SchedulerSpy()
            let switcher = makeSwitcher(poster: poster, scheduler: scheduler, coordinator: coordinator,
                                         currentSpace: { _ in failure == 2 ? nil : 57 },
                                         mousePressed: { failure == 3 })
            XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
            XCTAssertTrue(poster.phases.isEmpty)
            if failure != 0 { XCTAssertNotNil(coordinator.begin()) }
        }
    }

    func testPostsTinycastPhasesAndDropsOverlappingSwitch() {
        let poster = PosterSpy()
        let scheduler = SchedulerSpy()
        let switcher = SpaceSwitcher(eventPoster: poster, scheduler: scheduler.schedule,
                                    neighborAvailable: { _, _ in true },
                                    coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                                    currentSpaceProvider: { _ in poster.currentSpaceID }, leftMouseButtonPressed: { false }, physicalInputMonitor: InputMonitorSpy())

        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
        XCTAssertEqual(poster.directions, [.next])
        XCTAssertEqual(poster.phases, [.began])
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchPrevSpace)))
        XCTAssertEqual(poster.directions, [.next])

        scheduler.runNext()
        scheduler.runNext()
        XCTAssertEqual(poster.phases, [.began, .changed, .ended])
        XCTAssertEqual(scheduler.delays, [0.01, 0.01, 0.01])

        scheduler.runNext()
        XCTAssertEqual(poster.discardCount, 1)
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchPrevSpace)))
        XCTAssertEqual(poster.directions, [.next, .previous])
    }

    func testIgnoresWindowMoveActionsAndRequiresAccessibility() {
        let poster = PosterSpy()
        let scheduler = SchedulerSpy()
        let switcher = SpaceSwitcher(eventPoster: poster, scheduler: scheduler.schedule,
                                    neighborAvailable: { _, _ in true },
                                    coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                                    currentSpaceProvider: { _ in poster.currentSpaceID }, leftMouseButtonPressed: { false }, physicalInputMonitor: InputMonitorSpy())

        XCTAssertFalse(switcher.execute(parameters: ExecutionParameters(.nextSpace)))
        poster.accessibilityAuthorized = false
        XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
        XCTAssertTrue(poster.directions.isEmpty)
    }

    func testSwitchDoesNothingAtEitherSpaceBoundary() {
        let availabilities: [Bool?] = [false, nil]
        for hasNeighbor in availabilities {
            let poster = PosterSpy()
            let scheduler = SchedulerSpy()
            let switcher = SpaceSwitcher(
                eventPoster: poster,
                scheduler: scheduler.schedule,
                neighborAvailable: { _, _ in hasNeighbor },
                coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                currentSpaceProvider: { _ in poster.currentSpaceID }, leftMouseButtonPressed: { false }, physicalInputMonitor: InputMonitorSpy()
            )

            XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchPrevSpace)))
            XCTAssertTrue(switcher.execute(parameters: ExecutionParameters(.switchNextSpace)))
            XCTAssertTrue(poster.directions.isEmpty)
            XCTAssertTrue(poster.phases.isEmpty)
            XCTAssertTrue(scheduler.delays.isEmpty)
        }
    }

    func testCorePosterPrebuildsLegacyAndAugmentedGestures() {
        for augmented in [false, true] {
            let poster = CoreGraphicsDisplaySpaceSwitchEventPoster(
                augmentedEvents: augmented,
                naturalScrollingProvider: { true }
            )
            XCTAssertTrue(poster.prepare(direction: .next))
            XCTAssertEqual(poster.phaseDelay, augmented ? 0.01 : 0)
            poster.discardPreparedEvents()
        }
    }
}

class SpaceMoveEventTagTests: XCTestCase {

    func testSnappingRecognizesTaggedSpaceMoveMouseEvents() throws {
        let cgEvent = try XCTUnwrap(CGEvent(
            mouseEventSource: nil,
            mouseType: .leftMouseDown,
            mouseCursorPosition: .zero,
            mouseButton: .left
        ))
        cgEvent.setIntegerValueField(.eventSourceUserData, value: spaceMoveSyntheticEventTag)
        let event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))

        XCTAssertTrue(SnappingManager.isSpaceMoveEvent(event))
    }
}
