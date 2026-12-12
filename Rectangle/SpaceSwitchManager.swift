import Cocoa

/// Carbon hotkeys and NSEvent monitors can receive the same physical press in
/// either order. Only a bound, standalone switch shortcut extends a burst.
final class SpaceSwitchShortcutPolicy {
    static let shared = SpaceSwitchShortcutPolicy()

    struct Shortcut: Hashable {
        let keyCode: Int
        let modifiers: UInt

        init(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
            self.keyCode = keyCode
            self.modifiers = modifiers.intersection([.command, .option, .control, .shift]).rawValue
        }
    }

    var shortcuts = Set<Shortcut>()

    func matches(_ event: NSEvent) -> Bool {
        event.type == .keyDown && shortcuts.contains(
            Shortcut(keyCode: Int(event.keyCode), modifiers: event.modifierFlags)
        )
    }
}

/// Serializes switch-only bursts while keeping one bounded destination per
/// display. Window moves continue to use the coordinator's stricter entry path.
final class SpaceSwitchManager: SpaceActionExecuting {
    private typealias Display = ManagedSpaceTopology.Display
    private struct Intent {
        let display: String
        let destination: UInt64
        let screen: NSScreen?
        let requiresDirect: Bool
    }
    private struct Transition {
        let target: ManagedDisplaySpaceSwitch
        let direct: Bool
    }

    private let activation: ManagedDisplaySpaceActivating
    private let directSwitcher: NumberedSpaceSwitcher
    private let gestureSwitcher: SpaceSwitcher
    private let coordinator: SpaceOperationCoordinator
    private let topologyProvider: () -> [[String: Any]]?
    private let displayProvider: (NSScreen?) -> String?
    private let screenProvider: (String) -> NSScreen?
    private let scheduler: SpaceMoveScheduler
    private let clock: () -> TimeInterval
    private let mousePressed: () -> Bool
    private let missionControlActive: () -> Bool
    private let inputMonitor: SpacePhysicalInputMonitoring
    private let workspaceNotificationCenter: NotificationCenter
    private var spaceObserver: NSObjectProtocol?
    private var operation: SpaceOperationCoordinator.Operation?
    private var pending = [Intent]()
    private var active: Transition?
    private var expectedState = [String: UInt64]()
    private var expectedLayout = [Display]()
    private var interrupted = false
    private var verifyingGesture = false
    private var confirmation = SpaceSwitchConfirmation()
    private var deadline: TimeInterval = 0
    private var pollScheduled = false
    private var executionID: UInt64 = 0
    private var missionControlSwitch = false
    private var relativeSwitchRejected = false

    var isSpaceActionInProgress: Bool { operation != nil }

    init(activation: ManagedDisplaySpaceActivating = SkyLightDisplaySpaceActivation(),
         coordinator: SpaceOperationCoordinator = .shared,
         topologyProvider: @escaping () -> [[String: Any]]? = {
             SkyLightSpaceNeighborChecker.shared.managedDisplaySpaces()
         },
         displayProvider: @escaping (NSScreen?) -> String? = { screen in
             guard let point = screen.map({ $0.frame.screenFlipped.centerPoint })
                 ?? CGEvent(source: nil)?.location else { return nil }
             return SkyLightSpaceNeighborChecker.shared.displayIdentifier(at: point)
         },
         screenProvider: @escaping (String) -> NSScreen? = { identifier in
             NSScreen.screens.first {
                 SkyLightSpaceNeighborChecker.shared.displayIdentifier(at: $0.frame.screenFlipped.centerPoint) == identifier
             }
         },
         scheduler: @escaping SpaceMoveScheduler = { delay, action in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
         },
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         accessibilityAuthorized: @escaping () -> Bool = AXIsProcessTrusted,
         mousePressed: @escaping () -> Bool = { CGEventSource.buttonState(.combinedSessionState, button: .left) },
         inputMonitor: SpacePhysicalInputMonitoring = SpacePhysicalInputMonitor(ignoringEvent: SpaceSwitchShortcutPolicy.shared.matches),
         directInputMonitor: SpacePhysicalInputMonitoring = SpacePhysicalInputMonitor(ignoringEvent: SpaceSwitchShortcutPolicy.shared.matches),
         gestureInputMonitor: SpacePhysicalInputMonitoring = SpacePhysicalInputMonitor(ignoringEvent: SpaceSwitchShortcutPolicy.shared.matches),
         eventPoster: DisplaySpaceSwitchEventPosting = CoreGraphicsDisplaySpaceSwitchEventPoster(),
         workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         missionControlActive: @escaping () -> Bool = { WindowAnimationInterruptionPolicy.missionControlActive }) {
        self.activation = activation
        self.coordinator = coordinator
        self.topologyProvider = topologyProvider
        self.displayProvider = displayProvider
        self.screenProvider = screenProvider
        self.scheduler = scheduler
        self.clock = clock
        self.mousePressed = mousePressed
        self.missionControlActive = missionControlActive
        self.inputMonitor = inputMonitor
        self.workspaceNotificationCenter = workspaceNotificationCenter
        directSwitcher = NumberedSpaceSwitcher(
            activation: activation, coordinator: coordinator, scheduler: scheduler,
            accessibilityAuthorized: accessibilityAuthorized, mousePressed: mousePressed,
            inputMonitor: directInputMonitor, clock: clock, workspaceNotificationCenter: workspaceNotificationCenter
        )
        gestureSwitcher = SpaceSwitcher(
            eventPoster: eventPoster, scheduler: scheduler,
            neighborAvailable: { direction, screen in
                guard let raw = topologyProvider(), let display = displayProvider(screen) else { return nil }
                return ManagedSpaceTopology.hasAdjacentDisplayedSpace(on: display, direction: direction, scope: .all, in: raw)
            }, settleDelay: 0, coordinator: coordinator,
            currentSpaceProvider: { screen in
                guard let raw = topologyProvider(), let display = displayProvider(screen) else { return nil }
                return ManagedSpaceTopology.currentSpace(for: display, in: raw)
            }, leftMouseButtonPressed: mousePressed, physicalInputMonitor: gestureInputMonitor,
            clock: clock, workspaceNotificationCenter: workspaceNotificationCenter
        )
        spaceObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.operation != nil {
                guard let displays = self.readTopology(), self.owns(displays) else { self.cancel(); return }
                if self.verifyingGesture { self.confirmGesture() }
            } else if self.readTopology().map(Self.state) != self.expectedState {
                self.coordinator.invalidateVerifiedSwitch()
            }
        }
    }

    func execute(parameters: ExecutionParameters) -> Bool {
        let direction = SpaceDirection(switchAction: parameters.action)
        let number = parameters.action.desktopNumber
        guard direction != nil || number != nil else { return false }
        guard !interrupted, !mousePressed(), operation == nil || coordinator.canContinue else {
            cancel()
            return true
        }
        // Queuing changes only the intended destination. Notifications, polls
        // and handoffs still validate fresh state before another switch runs.
        let displays: [Display]
        if operation != nil {
            displays = expectedLayout
        } else {
            guard let fresh = readTopology() else { cancel(); return true }
            displays = fresh
        }
        // Only standalone relative navigation gets the overview-specific lease.
        guard direction != nil || !missionControlSwitch else { return true }

        let intent: Intent
        if let number {
            guard let target = ManagedSpaceTopology.desktop(number: number, inLayout: displays) else { return true }
            if operation == nil && target.sourceID == target.destinationID { return true }
            intent = Intent(display: target.displayIdentifier, destination: target.destinationID,
                            screen: nil, requiresDirect: true)
        } else {
            guard let direction, let identifier = displayProvider(parameters.screen),
                  let display = displays.first(where: { $0.identifier == identifier }) else { return true }
            // Current Space IDs can lag behind submission. Advance from intent,
            // clamping every press, rather than accumulating a signed delta.
            let base = pending.first(where: { $0.display == identifier })?.destination
                ?? (active?.target.displayIdentifier == identifier ? active?.target.destinationID : nil)
                ?? display.current
            guard let index = display.spaces.firstIndex(where: { $0.id == base }) else { cancel(); return true }
            let next = min(max(index + (direction == .next ? 1 : -1), 0), display.spaces.count - 1)
            guard next != index else { return true }
            intent = Intent(display: identifier, destination: display.spaces[next].id,
                            screen: parameters.screen, requiresDirect: false)
        }

        if operation == nil {
            let inMissionControl = missionControlActive()
            guard direction != nil || !inMissionControl else { return true }
            let state = Self.state(displays)
            guard let operation = coordinator.beginSwitch(currentState: state, allowingMissionControl: inMissionControl) else { return true }
            self.operation = operation
            missionControlSwitch = inMissionControl
            expectedState = state
            expectedLayout = displays
            executionID &+= 1
            // Remains installed after completion to invalidate the short-lived
            // fast path on native gestures, clicks, or unrelated keyboard input.
            inputMonitor.start { [weak self, weak operation] in
                // The monitor dispatches asynchronously. An old callback must
                // not cancel a new burst, but still invalidates an idle fast path.
                guard let self, self.operation == nil || self.operation === operation else { return }
                self.cancel()
            }
        }
        if let index = pending.firstIndex(where: { $0.display == intent.display }) {
            pending[index] = intent
        } else {
            pending.append(intent)
        }
        if active == nil { advance() }
        return true
    }

    private func advance(using verifiedDisplays: [Display]? = nil) {
        guard let operation, !interrupted, coordinator.canContinue,
              let displays = verifiedDisplays ?? readTopology(), owns(displays) else { finish(verified: false); return }
        guard !pending.isEmpty else { finish(verified: true); return }
        let intent = pending.removeFirst()
        guard let display = displays.first(where: { $0.identifier == intent.display }),
              let sourceIndex = display.spaces.firstIndex(where: { $0.id == display.current }),
              let destinationIndex = display.spaces.firstIndex(where: { $0.id == intent.destination })
        else { finish(verified: false); return }
        if sourceIndex == destinationIndex { advance(using: displays); return }
        let directAvailable = activation.isAvailable
        if intent.requiresDirect && !directAvailable { NSSound.beep(); finish(verified: false); return }
        // Dock owns Mission Control navigation. Numbered desktop commands still
        // leave full screen one step at a time.
        let useDirect: Bool
        if intent.requiresDirect {
            useDirect = display.spaces[sourceIndex].type == 0 && display.spaces[destinationIndex].type == 0
        } else {
            useDirect = !missionControlSwitch && directAvailable && !relativeSwitchRejected
        }
        let stepIndex = useDirect ? destinationIndex
            : sourceIndex + (destinationIndex > sourceIndex ? 1 : -1)
        let target = ManagedDisplaySpaceSwitch(sourceID: display.current, destinationID: display.spaces[stepIndex].id,
                                              displayIdentifier: intent.display)
        active = Transition(target: target, direct: useDirect)
        if stepIndex != destinationIndex { pending.insert(intent, at: 0) }
        let id = executionID
        if useDirect {
            directSwitcher.switchSpace(to: target, continuing: operation, ownershipIsValid: { [weak self] in
                guard let self, let displays = self.readTopology() else { return false }
                return self.owns(displays)
            }) { [weak self] outcome in
                guard let self, self.executionID == id else { return }
                if outcome == .rejected {
                    // Only an unsubmitted relative switch is safe to retry.
                    // Clear active so advance() requires the original source
                    // on every display before taking the first gesture step.
                    guard !intent.requiresDirect else {
                        NSSound.beep()
                        self.finish(verified: false)
                        return
                    }
                    self.relativeSwitchRejected = true
                    self.active = nil
                    self.pending.insert(intent, at: 0)
                    self.advance()
                    return
                }
                self.completed(success: outcome == .verified)
            }
        } else {
            // Resolve the captured display only when a gesture needs a screen.
            guard let screen = intent.screen ?? screenProvider(intent.display),
                  displayProvider(screen) == intent.display else {
                finish(verified: false)
                return
            }
            let action: WindowAction = destinationIndex > sourceIndex ? .switchNextSpace : .switchPrevSpace
            gestureSwitcher.switchSpace(parameters: ExecutionParameters(action, screen: screen),
                                        target: target, continuing: operation) { [weak self] success in
                guard let self, self.executionID == id else { return }
                guard success, !self.interrupted else { self.finish(verified: false); return }
                self.verifyingGesture = true
                self.confirmation = SpaceSwitchConfirmation()
                self.deadline = self.clock() + 1.5
                self.confirmGesture()
            }
        }
    }

    private func confirmGesture() {
        guard verifyingGesture, let active else { return }
        guard !interrupted, coordinator.canContinue, let displays = readTopology(), owns(displays) else {
            completed(success: false); return
        }
        let now = clock()
        // Older systems may lack the visibility reader. Preserve their gesture
        // fallback with stable exact-ID checks; never relax direct verification.
        // Mission Control can expose windows from other desktops; its Dock gesture
        // is confirmed by the selected Space ID, not the direct-API visibility test.
        let current = displays.first { $0.identifier == active.target.displayIdentifier }?.current
        if current != active.target.destinationID {
            confirmation.record(visible: false, at: now)
        } else if confirmation.canSample(at: now) {
            let visible = missionControlSwitch || activation.destinationIsVisible(active.target) != false
            confirmation.record(visible: visible, at: now)
        }
        if confirmation.verified { completed(success: true); return }
        if now >= deadline { completed(success: false); return }
        guard !pollScheduled else { return }
        pollScheduled = true
        let id = executionID
        scheduler(confirmation.nextDelay(at: clock())) { [weak self] in
            guard let self, self.executionID == id, self.verifyingGesture else { return }
            self.pollScheduled = false
            self.confirmGesture()
        }
    }

    private func completed(success: Bool) {
        guard success, !interrupted, let active, let displays = readTopology(), owns(displays),
              Self.state(displays)[active.target.displayIdentifier] == active.target.destinationID else {
            finish(verified: false); return
        }
        expectedState[active.target.displayIdentifier] = active.target.destinationID
        expectedLayout = displays
        self.active = nil
        verifyingGesture = false
        pollScheduled = false
        executionID &+= 1
        advance(using: displays)
    }

    private func cancel() {
        coordinator.invalidateVerifiedSwitch()
        pending.removeAll()
        guard operation != nil else { return }
        interrupted = true
        if active?.direct == true, directSwitcher.isSpaceActionInProgress {
            directSwitcher.interrupt()
        } else {
            gestureSwitcher.cancel()
            if operation != nil { finish(verified: false) }
        }
    }

    private func finish(verified: Bool) {
        if verified, let operation {
            coordinator.verifiedSwitch(operation, currentState: expectedState)
        } else {
            coordinator.invalidateVerifiedSwitch()
        }
        operation = nil
        missionControlSwitch = false
        relativeSwitchRejected = false
        pending.removeAll()
        active = nil
        interrupted = false
        verifyingGesture = false
        pollScheduled = false
        executionID &+= 1
    }

    private func owns(_ displays: [Display]) -> Bool {
        // Display order determines desktop numbers across screens.
        guard displays.elementsEqual(expectedLayout, by: {
            $0.identifier == $1.identifier && $0.spaces == $1.spaces
        }) else { return false }
        return displays.allSatisfy { display in
            if let active, active.target.displayIdentifier == display.identifier {
                return display.current == active.target.sourceID || display.current == active.target.destinationID
            }
            return display.current == expectedState[display.identifier]
        }
    }

    private func readTopology() -> [Display]? { topologyProvider().flatMap(ManagedSpaceTopology.parse) }
    private static func state(_ displays: [Display]) -> [String: UInt64] {
        Dictionary(uniqueKeysWithValues: displays.map { ($0.identifier, $0.current) })
    }

    deinit {
        inputMonitor.stop()
        if let spaceObserver { workspaceNotificationCenter.removeObserver(spaceObserver) }
    }
}
