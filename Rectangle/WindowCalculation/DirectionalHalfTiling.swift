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

    private struct Axis {
        private(set) var anchor: WindowAction?
        private(set) var step = 0
        private var direction: WindowAction?

        var isShrinking: Bool { direction == anchor }

        var fraction: Float {
            switch step {
            case 0: return 0.5
            case 1: return isShrinking ? 1.0 / 3.0 : 2.0 / 3.0
            default: return isShrinking ? 0.25 : 0.75
            }
        }

        mutating func advance(_ action: WindowAction, maximumStep: Int) {
            if anchor == nil {
                anchor = action
            } else if let direction, direction != action {
                self.direction = nil
                step = 0
            } else {
                direction = action
                step = min(step + 1, maximumStep)
            }
        }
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
    private var horizontalTiling = Axis()
    private var verticalTiling = Axis()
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
            originalX = nil
            horizontalTiling.advance(action, maximumStep: 2)
        } else {
            verticalTiling.advance(action, maximumStep: 1)
        }

        var rect = frame
        if let anchor = horizontalTiling.anchor {
            let side: HalfSplitSide = anchor == .rightHalf ? .trailing : .leading
            rect = HalfSplitFrameCalculation.horizontalRect(in: frame, side: side, fraction: horizontalTiling.fraction)
        }
        if let anchor = verticalTiling.anchor {
            let side: HalfSplitSide = anchor == .topHalf ? .leading : .trailing
            let verticalRect = HalfSplitFrameCalculation.verticalRect(in: frame, side: side, fraction: verticalTiling.fraction)
            rect.origin.y = verticalRect.minY
            rect.size.height = verticalRect.height
        }
        return Move(calculation: WindowCalculationResult(rect: rect, screen: screen, resultingAction: anchoredAction),
                    preservedDimension: continues ? (horizontal ? .vertical : .horizontal) : .none,
                    cooperativeAction: horizontal ? horizontalTiling.anchor : verticalTiling.anchor)
    }

    private mutating func reposition(_ current: CGRect, in frame: CGRect) -> (CGRect, WindowAction) {
        guard let horizontalAnchor = horizontalTiling.anchor else { return (current, anchoredAction) }
        var target = current
        if let originalX {
            target.origin.x = originalX
            self.originalX = nil
            return (target, anchoredAction)
        }

        originalX = current.minX
        let anchoredRight = horizontalAnchor == .rightHalf
        let centeredX = floor(frame.midX - current.width / 2)
        switch horizontalTiling.step {
        case 0:
            target.origin.x = centeredX
            return (target, .centerHalf)
        case 1 where horizontalTiling.isShrinking:
            target.origin.x = centeredX
            return (target, .centerThird)
        case 2 where horizontalTiling.isShrinking:
            let quarter = floor(frame.width / 4)
            target.origin.x += anchoredRight ? -quarter : quarter
            return (target, anchoredRight ? .thirdFourth : .secondFourth)
        default:
            let gap = CGFloat(max(0, Defaults.gapSize.value))
            target.origin.x = anchoredRight ? frame.minX + gap : frame.maxX - gap - current.width
            if horizontalTiling.step == 1 {
                return (target, anchoredRight ? .firstTwoThirds : .lastTwoThirds)
            }
            return (target, anchoredRight ? .firstThreeFourths : .lastThreeFourths)
        }
    }

    private var anchoredAction: WindowAction {
        switch (horizontalTiling.anchor, verticalTiling.anchor) {
        case (.leftHalf?, .topHalf?): return .topLeft
        case (.rightHalf?, .topHalf?): return .topRight
        case (.leftHalf?, .bottomHalf?): return .bottomLeft
        case (.rightHalf?, .bottomHalf?): return .bottomRight
        default: return horizontalTiling.anchor ?? verticalTiling.anchor ?? .maximizeHeight
        }
    }
}
