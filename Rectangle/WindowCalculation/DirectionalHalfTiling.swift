import Cocoa

/// A short-lived keyboard sequence with independent horizontal and vertical placement.
struct DirectionalHalfTiling {
    struct Move {
        let calculation: WindowCalculationResult
        let preservedDimension: Dimension
        let cooperativeAction: WindowAction?
        var isReposition = false

        var continuesSequence: Bool { isReposition || preservedDimension != .none }
    }

    static let expiration: TimeInterval = 1.5

    static let repositionCommands = WindowAction.active.filter { action in
        !accepts(action, source: .keyboardShortcut)
            && action.classification != .display
            && action != .leftTodo && action != .rightTodo
            && WindowCalculationFactory.calculationsByAction[action] != nil
    }

    static var repositionCommand: WindowAction? {
        guard let name = Defaults.directionalTilingRepositionCommand.value else { return .maximize }
        if name.isEmpty { return nil }
        return repositionCommands.first { $0.name == name } ?? .maximize
    }

    static func isRepositionCommand(_ action: WindowAction, source: ExecutionSource) -> Bool {
        source == .keyboardShortcut && action == repositionCommand
    }

    private var windowId: CGWindowID?
    private var screenFrame: CGRect = .null
    private var horizontalAnchor: WindowAction?
    private var horizontalDirection: WindowAction?
    private var horizontalStep = 0
    private var verticalHalf: WindowAction?
    private var originalX: CGFloat?
    private var lastPress: TimeInterval = -.infinity

    static func accepts(_ action: WindowAction, source: ExecutionSource) -> Bool {
        guard source == .keyboardShortcut else { return false }
        switch action {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: return true
        default: return false
        }
    }

    mutating func reset() {
        self = Self()
    }

    func isActive(for windowId: CGWindowID?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        windowId != nil && windowId == self.windowId && now - lastPress < Self.expiration
    }

    func matchesScreenFrame(_ frame: CGRect) -> Bool {
        frame == screenFrame
    }

    mutating func calculate(_ params: WindowCalculationParameters, source: ExecutionSource,
                            now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Move? {
        let action = params.action
        let isHalfCommand = Self.accepts(action, source: source)
        guard isHalfCommand || Self.isRepositionCommand(action, source: source) else {
            reset()
            return nil
        }
        let screen = params.usableScreens.currentScreen
        let frame = screen.adjustedVisibleFrame(params.ignoreTodo)
        let continues = isActive(for: params.window.id, now: now) && matchesScreenFrame(frame)
        if !continues { reset() }

        if !isHalfCommand {
            guard continues else { return nil }
            lastPress = now
            let (rect, resultingAction) = reposition(params.window.rect, in: frame)
            return Move(calculation: WindowCalculationResult(rect: rect, screen: screen, resultingAction: resultingAction),
                        preservedDimension: .none, cooperativeAction: nil, isReposition: true)
        }

        windowId = params.window.id
        screenFrame = frame
        lastPress = now

        let horizontal = action == .leftHalf || action == .rightHalf
        if horizontal {
            advanceHorizontal(action)
        } else {
            verticalHalf = verticalHalf == nil || verticalHalf == action ? action : nil
        }

        var rect = frame
        if let horizontalAnchor {
            let side: HalfSplitSide = horizontalAnchor == .rightHalf ? .trailing : .leading
            rect = HalfSplitFrameCalculation.horizontalRect(in: frame, side: side, fraction: horizontalFraction)
        }
        if let verticalHalf {
            let side: HalfSplitSide = verticalHalf == .topHalf ? .leading : .trailing
            let verticalRect = HalfSplitFrameCalculation.verticalRect(in: frame, side: side, fraction: 0.5)
            rect.origin.y = verticalRect.minY
            rect.size.height = verticalRect.height
        }
        return Move(calculation: WindowCalculationResult(rect: rect, screen: screen, resultingAction: anchoredAction),
                    preservedDimension: continues ? (horizontal ? .vertical : .horizontal) : .none,
                    cooperativeAction: horizontal ? horizontalAnchor : verticalHalf)
    }

    private mutating func reposition(_ current: CGRect, in frame: CGRect) -> (CGRect, WindowAction) {
        guard let horizontalAnchor else { return (current, anchoredAction) }
        var target = current
        if let originalX {
            target.origin.x = originalX
            self.originalX = nil
            return (target, anchoredAction)
        }

        originalX = current.minX
        let anchoredRight = horizontalAnchor == .rightHalf
        let centeredX = floor(frame.midX - current.width / 2)
        switch horizontalStep {
        case 0:
            target.origin.x = centeredX
            return (target, .centerHalf)
        case 1 where horizontalDirection == horizontalAnchor:
            target.origin.x = centeredX
            return (target, .centerThird)
        case 2 where horizontalDirection == horizontalAnchor:
            let quarter = floor(frame.width / 4)
            target.origin.x += anchoredRight ? -quarter : quarter
            return (target, anchoredRight ? .thirdFourth : .secondFourth)
        default:
            let gap = CGFloat(max(0, Defaults.gapSize.value))
            target.origin.x = anchoredRight ? frame.minX + gap : frame.maxX - gap - current.width
            if horizontalStep == 1 {
                return (target, anchoredRight ? .firstTwoThirds : .lastTwoThirds)
            }
            return (target, anchoredRight ? .firstThreeFourths : .lastThreeFourths)
        }
    }

    private mutating func advanceHorizontal(_ action: WindowAction) {
        originalX = nil
        if horizontalAnchor == nil {
            horizontalAnchor = action
        } else if let horizontalDirection, horizontalDirection != action {
            self.horizontalDirection = nil
            horizontalStep = 0
        } else {
            horizontalDirection = action
            horizontalStep = min(horizontalStep + 1, 2)
        }
    }

    private var horizontalFraction: Float {
        if horizontalStep == 0 { return 0.5 }
        if horizontalDirection == horizontalAnchor {
            return horizontalStep == 1 ? 1.0 / 3.0 : 0.25
        }
        return horizontalStep == 1 ? 2.0 / 3.0 : 0.75
    }

    private var anchoredAction: WindowAction {
        switch (horizontalAnchor, verticalHalf) {
        case (.leftHalf?, .topHalf?): return .topLeft
        case (.rightHalf?, .topHalf?): return .topRight
        case (.leftHalf?, .bottomHalf?): return .bottomLeft
        case (.rightHalf?, .bottomHalf?): return .bottomRight
        default: return horizontalAnchor ?? verticalHalf ?? .maximizeHeight
        }
    }
}
