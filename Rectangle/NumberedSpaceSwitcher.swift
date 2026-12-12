import Cocoa
import Darwin

struct ManagedDisplaySpaceSwitch: Equatable {
    let sourceID: UInt64
    let destinationID: UInt64
    let displayIdentifier: String

    var reversed: ManagedDisplaySpaceSwitch {
        ManagedDisplaySpaceSwitch(sourceID: destinationID, destinationID: sourceID,
                                  displayIdentifier: displayIdentifier)
    }
}

extension ManagedSpaceTopology {
    struct Space: Equatable {
        let id: UInt64
        let type: Int
    }

    struct Display {
        let identifier: String
        let current: UInt64
        let spaces: [Space]
    }

    static func parse(_ raw: [[String: Any]]) -> [Display]? {
        guard isValid(raw) else { return nil }
        var displays = [Display]()
        for entry in raw {
            guard let identifier = entry["Display Identifier"] as? String,
                  let current = entry["Current Space"] as? [String: Any],
                  let currentID = (current["id64"] as? NSNumber)?.uint64Value,
                  let entries = entry["Spaces"] as? [[String: Any]] else { return nil }
            var spaces = [Space]()
            for entry in entries {
                guard let id = (entry["id64"] as? NSNumber)?.uint64Value,
                      let type = (entry["type"] as? NSNumber)?.intValue else { return nil }
                spaces.append(Space(id: id, type: type))
            }
            displays.append(Display(identifier: identifier, current: currentID, spaces: spaces))
        }
        return displays
    }

    /// The inverse of desktop(number:in:), using the same numbering as numbered shortcuts.
    /// Native full-screen Spaces have no desktop number.
    static func currentDesktopNumber(on displayIdentifier: String, in displays: [[String: Any]]) -> Int? {
        guard let currentID = currentSpace(for: displayIdentifier, in: displays) else { return nil }
        var ordinal = 0
        for display in displays {
            guard let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
            for space in spaces where (space["type"] as? NSNumber)?.intValue == 0 {
                ordinal += 1
                if (display["Display Identifier"] as? String) == displayIdentifier,
                   (space["id64"] as? NSNumber)?.uint64Value == currentID { return ordinal }
            }
        }
        return nil
    }

    /// Desktop numbers span displays, but exclude native full-screen Spaces.
    /// Resolve a fresh ID each time: Mission Control can reorder/remove desktops.
    static func desktop(number: Int, in displays: [[String: Any]]) -> ManagedDisplaySpaceSwitch? {
        guard let layout = parse(displays) else { return nil }
        return desktop(number: number, inLayout: layout)
    }

    static func desktop(number: Int, inLayout displays: [Display]) -> ManagedDisplaySpaceSwitch? {
        guard number > 0 else { return nil }
        var ordinal = 0
        for display in displays {
            for space in display.spaces where space.type == 0 {
                ordinal += 1
                if ordinal == number {
                    return ManagedDisplaySpaceSwitch(sourceID: display.current, destinationID: space.id,
                                                     displayIdentifier: display.identifier)
                }
            }
        }
        return nil
    }
}

protocol ManagedDisplaySpaceActivating: AnyObject {
    var isAvailable: Bool { get }
    func desktop(number: Int) -> ManagedDisplaySpaceSwitch?
    func currentSpace(on displayIdentifier: String) -> UInt64?
    func destinationIsVisible(_ target: ManagedDisplaySpaceSwitch) -> Bool?
    /// False guarantees that no part of the switch was submitted.
    func activate(_ target: ManagedDisplaySpaceSwitch) -> Bool
}

/// On macOS 27 the setter is asynchronous, despite the published header's
/// synchronous declaration. Changing the ID alone leaves both Spaces visible:
/// submit WillSwitch/Show/Hide/SetCurrent together, then verify asynchronously.
final class SkyLightDisplaySpaceActivation: ManagedDisplaySpaceActivating {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private let framework: UnsafeMutableRawPointer?
    private let connection: Int32?
    private let copySpacesForWindows: CopySpacesForWindows?
    private let operationNames = [
        "SLSBridgedWillSwitchSpacesOperation", "SLSBridgedShowSpacesOperation",
        "SLSBridgedHideSpacesOperation", "SLSBridgedManagedDisplaySetCurrentSpaceOperation"
    ]

    init() {
        let framework = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW)
        self.framework = framework
        if let framework, let main = dlsym(framework, "SLSMainConnectionID"),
           let spaces = dlsym(framework, "SLSCopySpacesForWindows") {
            connection = unsafeBitCast(main, to: MainConnection.self)()
            copySpacesForWindows = unsafeBitCast(spaces, to: CopySpacesForWindows.self)
        } else {
            connection = nil
            copySpacesForWindows = nil
        }
    }

    var isAvailable: Bool {
        guard framework != nil, connection != nil, copySpacesForWindows != nil else { return false }
        return operationNames.allSatisfy { name in
            guard let cls = NSClassFromString(name),
                  hasMethod(cls, "performWithWMBridgeDelegate", encoding: "v16@0:8") else { return false }
            if name == "SLSBridgedManagedDisplaySetCurrentSpaceOperation" {
                return hasMethod(cls, "initWithDisplayIdentifier:spaceID:", encoding: "@32@0:8@16Q24")
            }
            return hasMethod(cls, "initWithSpaces:", encoding: "@24@0:8@16")
        }
    }

    private func hasMethod(_ cls: AnyClass, _ name: String, encoding: String) -> Bool {
        guard let method = class_getInstanceMethod(cls, NSSelectorFromString(name)),
              let actual = method_getTypeEncoding(method) else { return false }
        return String(cString: actual) == encoding
    }

    func desktop(number: Int) -> ManagedDisplaySpaceSwitch? {
        guard let displays = SkyLightSpaceNeighborChecker.shared.managedDisplaySpaces() else { return nil }
        return ManagedSpaceTopology.desktop(number: number, in: displays)
    }

    func currentSpace(on displayIdentifier: String) -> UInt64? {
        guard let displays = SkyLightSpaceNeighborChecker.shared.managedDisplaySpaces() else { return nil }
        return ManagedSpaceTopology.currentSpace(for: displayIdentifier, in: displays)
    }

    func destinationIsVisible(_ target: ManagedDisplaySpaceSwitch) -> Bool? {
        guard let current = currentSpace(on: target.displayIdentifier) else { return nil }
        guard current == target.destinationID else { return false }
        if target.sourceID == target.destinationID { return true }
        guard let connection, let copySpacesForWindows,
              let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for window in visible {
            guard (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let id = window[kCGWindowNumber as String] as? NSNumber else { continue }
            let windows = [id] as NSArray
            guard let memberships = copySpacesForWindows(connection, 7, unsafeBitCast(windows, to: CFArray.self))?
                .takeRetainedValue() as? [NSNumber] else { return nil }
            // Sticky windows may be visible on both Spaces. A resident source
            // window still visible indicates the setter-only failure mode.
            if memberships.count == 1, memberships[0].uint64Value == target.sourceID { return false }
        }
        return true
    }

    func activate(_ target: ManagedDisplaySpaceSwitch) -> Bool {
        guard isAvailable, target.sourceID != 0, target.destinationID != 0,
              let displays = SkyLightSpaceNeighborChecker.shared.managedDisplaySpaces(),
              ManagedSpaceTopology.currentSpace(for: target.displayIdentifier, in: displays) == target.sourceID,
              let display = displays.first(where: { ($0["Display Identifier"] as? String) == target.displayIdentifier }),
              let spaces = display["Spaces"] as? [[String: Any]],
              spaces.contains(where: { ($0["id64"] as? NSNumber)?.uint64Value == target.destinationID })
        else { return false }
        if target.sourceID == target.destinationID { return true }
        // Prepare the entire batch before changing any WindowServer state.
        var operations = [AnyObject]()
        for name in operationNames {
            guard let cls = NSClassFromString(name),
                  let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
            else { return false }
            let operation: AnyObject?
            if name == "SLSBridgedManagedDisplaySetCurrentSpaceOperation" {
                let selector = NSSelectorFromString("initWithDisplayIdentifier:spaceID:")
                typealias Initialize = @convention(c) (AnyObject, Selector, NSString, UInt64) -> AnyObject?
                let initialize = unsafeBitCast(allocated.method(for: selector), to: Initialize.self)
                operation = initialize(allocated, selector, target.displayIdentifier as NSString, target.destinationID)
            } else {
                let selector = NSSelectorFromString("initWithSpaces:")
                typealias Initialize = @convention(c) (AnyObject, Selector, NSArray) -> AnyObject?
                let initialize = unsafeBitCast(allocated.method(for: selector), to: Initialize.self)
                let spaceID = name == "SLSBridgedHideSpacesOperation" ? target.sourceID : target.destinationID
                operation = initialize(allocated, selector, [NSNumber(value: spaceID)] as NSArray)
            }
            guard let operation else { return false }
            operations.append(operation)
        }
        let selector = NSSelectorFromString("performWithWMBridgeDelegate")
        typealias Perform = @convention(c) (AnyObject, Selector) -> Void
        for operation in operations {
            let perform = unsafeBitCast(operation.method(for: selector), to: Perform.self)
            perform(operation, selector)
        }
        return true
    }
}

/// Three independent visibility samples, paced from the start of each scan
/// so time spent querying WindowServer counts toward the interval.
struct SpaceSwitchConfirmation {
    private var lastSampleTime: TimeInterval?
    private var stableSamples = 0
    var verified: Bool { stableSamples >= 3 }

    func nextDelay(at now: TimeInterval) -> TimeInterval {
        guard let lastSampleTime else { return 0.01 }
        return max(0, lastSampleTime + 0.01 - now)
    }

    func canSample(at now: TimeInterval) -> Bool {
        lastSampleTime == nil || nextDelay(at: now) <= 0.000001
    }

    mutating func record(visible: Bool, at now: TimeInterval) {
        stableSamples = visible ? stableSamples + 1 : 0
        lastSampleTime = visible ? now : nil
    }
}

final class NumberedSpaceSwitcher: SpaceActionExecuting {
    enum Outcome {
        case verified
        case rejected // Activation failed before submitting any operations.
        case failed
    }

    private let activation: ManagedDisplaySpaceActivating
    private let coordinator: SpaceOperationCoordinator
    private let scheduler: SpaceMoveScheduler
    private let accessibilityAuthorized: () -> Bool
    private let mousePressed: () -> Bool
    private let inputMonitor: SpacePhysicalInputMonitoring
    private let clock: () -> TimeInterval
    private let workspaceNotificationCenter: NotificationCenter
    private var spaceObserver: NSObjectProtocol?
    private var operation: SpaceOperationCoordinator.Operation?
    private var target: ManagedDisplaySpaceSwitch?
    private var interrupted = false
    private var recovering = false
    private var deadline: TimeInterval = 0
    private var confirmation = SpaceSwitchConfirmation()
    private var pollScheduled = false
    private var completion: ((Outcome) -> Void)?
    private var ownershipIsValid: () -> Bool = { true }
    private var executionID: UInt64 = 0
    var isSpaceActionInProgress: Bool { operation != nil }

    init(activation: ManagedDisplaySpaceActivating = SkyLightDisplaySpaceActivation(),
         coordinator: SpaceOperationCoordinator = .shared,
         scheduler: @escaping SpaceMoveScheduler = { delay, action in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
         },
         accessibilityAuthorized: @escaping () -> Bool = AXIsProcessTrusted,
         mousePressed: @escaping () -> Bool = { CGEventSource.buttonState(.combinedSessionState, button: .left) },
         inputMonitor: SpacePhysicalInputMonitoring = SpacePhysicalInputMonitor(),
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.activation = activation
        self.coordinator = coordinator
        self.scheduler = scheduler
        self.accessibilityAuthorized = accessibilityAuthorized
        self.mousePressed = mousePressed
        self.inputMonitor = inputMonitor
        self.clock = clock
        self.workspaceNotificationCenter = workspaceNotificationCenter
        spaceObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.confirm() }
    }

    func execute(parameters: ExecutionParameters) -> Bool {
        guard let number = parameters.action.desktopNumber else { return false }
        guard let target = activation.desktop(number: number) else { return true }
        start(target, continuing: nil, ownershipIsValid: { true }) { outcome in
            if outcome == .rejected { NSSound.beep() }
        }
        return true
    }

    func switchSpace(to target: ManagedDisplaySpaceSwitch,
                     continuing operation: SpaceOperationCoordinator.Operation,
                     ownershipIsValid: @escaping () -> Bool = { true },
                     completion: @escaping (Outcome) -> Void) {
        start(target, continuing: operation, ownershipIsValid: ownershipIsValid, completion: completion)
    }

    private func start(_ target: ManagedDisplaySpaceSwitch,
                       continuing operation: SpaceOperationCoordinator.Operation?,
                       ownershipIsValid: @escaping () -> Bool,
                       completion: @escaping (Outcome) -> Void) {
        guard !isSpaceActionInProgress, !mousePressed(),
              let operation = coordinator.begin(continuing: operation) else { completion(.failed); return }
        guard activation.isAvailable, accessibilityAuthorized() else {
            NSSound.beep()
            Logger.log("Direct desktop switching requires the bridged Space operations and Accessibility permission")
            completion(.failed)
            return
        }
        guard target.sourceID != target.destinationID else { completion(.verified); return }
        self.operation = operation
        self.completion = completion
        self.ownershipIsValid = ownershipIsValid
        self.target = target
        interrupted = false
        recovering = false
        confirmation = SpaceSwitchConfirmation()
        pollScheduled = false
        deadline = clock() + 1.5
        executionID &+= 1
        let id = executionID
        inputMonitor.start { [weak self] in
            guard let self, self.executionID == id else { return }
            self.interrupt()
        }
        guard activation.activate(target) else {
            Logger.log("Unable to submit the direct desktop switch")
            finish(interrupted ? .failed : .rejected)
            return
        }
        // Queue the first read immediately without blocking the key handler.
        scheduleConfirmation(immediate: true)
    }

    // A submitted bridged operation cannot be cancelled. Retain its lease until
    // it settles, but discard queued intent and never undo the user's choice.
    func interrupt() { interrupted = true }

    private func scheduleConfirmation(immediate: Bool = false) {
        guard isSpaceActionInProgress, !pollScheduled else { return }
        pollScheduled = true
        let id = executionID
        scheduler(immediate ? 0 : confirmation.nextDelay(at: clock())) { [weak self] in
            guard let self, self.isSpaceActionInProgress, self.executionID == id else { return }
            self.pollScheduled = false
            self.confirm()
        }
    }

    private func confirm() {
        guard isSpaceActionInProgress, let target else { return }
        if !coordinator.canContinue { interrupted = true }
        // Validate every display before recovery, regardless of workspace
        // observer ordering. Keep the lease while a submitted switch settles.
        if !ownershipIsValid() { interrupted = true }
        let current = activation.currentSpace(on: target.displayIdentifier)
        if let current, current != target.sourceID, current != target.destinationID {
            // Another switch owns this display now. Never switch it back.
            finish(.failed)
            return
        }
        let now = clock()
        if current == target.destinationID, !confirmation.canSample(at: now) {
            scheduleConfirmation()
            return
        }
        let visible = current == target.destinationID ? activation.destinationIsVisible(target) : nil
        confirmation.record(visible: visible == true, at: now)
        if confirmation.verified { finish(recovering || interrupted ? .failed : .verified); return }
        // A late first positive sample still needs two spaced confirmations.
        // Bound the grace period even if visibility keeps fluctuating.
        guard now < deadline || (visible == true && now < deadline + 0.05) else {
            Logger.log("Direct desktop switch did not settle on its destination")
            // An unavailable visibility read is not evidence of a partial switch.
            if !recovering, !interrupted, visible == false {
                // A partial Show/Hide/SetCurrent must not strand visible windows
                // from two desktops. Restore only while our destination is current.
                let original = target.reversed
                // Arm recovery before submission: a workspace notification may
                // arrive from the activation call itself.
                self.target = original
                recovering = true
                confirmation = SpaceSwitchConfirmation()
                deadline = clock() + 1.5
                if activation.activate(original) {
                    scheduleConfirmation()
                    return
                }
            }
            finish(.failed)
            NSSound.beep()
            return
        }
        scheduleConfirmation()
    }

    private func finish(_ outcome: Outcome) {
        inputMonitor.stop()
        let completion = self.completion
        self.completion = nil
        ownershipIsValid = { true }
        target = nil
        pollScheduled = false
        operation = nil
        completion?(outcome)
    }

    deinit {
        inputMonitor.stop()
        if let spaceObserver { workspaceNotificationCenter.removeObserver(spaceObserver) }
    }
}
