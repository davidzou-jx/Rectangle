import XCTest
@testable import Rectangle

final class DirectionalHalfTilingTests: XCTestCase {
    private let screen = TestScreen()

    private func press(_ action: WindowAction, state: inout DirectionalHalfTiling,
                       time: TimeInterval = 0, windowId: CGWindowID? = 42,
                       source: ExecutionSource = .keyboardShortcut, rect: CGRect = .zero) -> WindowCalculationResult? {
        state.calculate(WindowCalculationParameters(window: Window(id: windowId, rect: rect),
                                                    usableScreens: UsableScreens(currentScreen: screen, numScreens: 1),
                                                    action: action, lastAction: nil, ignoreTodo: true),
                        source: source, now: time)?.calculation
    }

    func testAllThreePressPathsAndHoldingAtTheLimitAreMirrored() {
        for anchor in [WindowAction.leftHalf, .rightHalf] {
            let opposite: WindowAction = anchor == .leftHalf ? .rightHalf : .leftHalf
            for second in [anchor, opposite] {
                for third in [anchor, opposite] {
                    var state = DirectionalHalfTiling()
                    let first = press(anchor, state: &state)!
                    XCTAssertEqual(first.rect.width, 600)
                    let next = press(second, state: &state)!
                    XCTAssertEqual(next.rect.width, second == anchor ? 400 : 800)
                    let last = press(third, state: &state)!
                    XCTAssertEqual(last.rect.width, third != second ? 600 : (third == anchor ? 300 : 900))
                    for result in [first, next, last] {
                        XCTAssertEqual(result.resultingAction, anchor)
                        XCTAssertEqual(anchor == .leftHalf ? result.rect.minX : result.rect.maxX,
                                       anchor == .leftHalf ? first.rect.minX : first.rect.maxX)
                    }
                    if third == second {
                        for _ in 0..<5 {
                            XCTAssertEqual(press(third, state: &state)!.rect, last.rect)
                        }
                        XCTAssertEqual(press(third == anchor ? opposite : anchor, state: &state)!.rect, first.rect)
                    }
                }
            }
        }
    }

    func testVerticalThirdsHoldAndReversalReturnsToTheAnchoredHalf() throws {
        for anchor in [WindowAction.topHalf, .bottomHalf] {
            let opposite: WindowAction = anchor == .topHalf ? .bottomHalf : .topHalf
            for direction in [anchor, opposite] {
                var state = DirectionalHalfTiling()
                let half = try XCTUnwrap(press(anchor, state: &state)).rect
                let height: CGFloat = direction == anchor ? 300 : 600
                let expected = CGRect(x: -1200, y: anchor == .topHalf ? 920 - height : 20,
                                      width: 1200, height: height)

                XCTAssertEqual(press(direction, state: &state)?.rect, expected)
                XCTAssertEqual(press(direction, state: &state)?.rect, expected)
                let reverse = direction == anchor ? opposite : anchor
                XCTAssertEqual(press(reverse, state: &state)?.rect, half)
            }
        }
    }

    func testTimerRefreshesOnEachPressAndExpiresAtTheBoundary() {
        var state = DirectionalHalfTiling()
        _ = press(.rightHalf, state: &state, time: 10)
        XCTAssertEqual(press(.leftHalf, state: &state, time: 11)!.rect.width, 800)
        XCTAssertEqual(press(.leftHalf, state: &state, time: 12)!.rect.width, 900)
        XCTAssertEqual(press(.leftHalf, state: &state, time: 13)!.rect.width, 900)
        let expired = press(.leftHalf, state: &state, time: 14.5)!
        XCTAssertEqual(expired.rect.width, 600)
        XCTAssertEqual(expired.resultingAction, .leftHalf)
    }

    func testVerticalFirstAndHorizontalReversalPreserveTheOtherAxis() {
        var state = DirectionalHalfTiling()
        let actions: [WindowAction] = [.bottomHalf, .leftHalf, .rightHalf, .topHalf, .leftHalf, .bottomHalf, .bottomHalf]
        let expected = [
            CGRect(x: -1200, y: 20, width: 1200, height: 450),
            CGRect(x: -1200, y: 20, width: 600, height: 450),
            CGRect(x: -1200, y: 20, width: 800, height: 450),
            CGRect(x: -1200, y: 20, width: 800, height: 600),
            CGRect(x: -1200, y: 20, width: 600, height: 600),
            CGRect(x: -1200, y: 20, width: 600, height: 450),
            CGRect(x: -1200, y: 20, width: 600, height: 300)
        ]
        XCTAssertEqual(actions.compactMap { press($0, state: &state)?.rect }, expected)
    }

    func testBothAxesRefreshTheTimerAndExpireTogether() {
        var state = DirectionalHalfTiling()
        _ = press(.rightHalf, state: &state, time: 10)
        XCTAssertEqual(press(.topHalf, state: &state, time: 11)?.rect,
                       CGRect(x: -600, y: 470, width: 600, height: 450))
        XCTAssertEqual(press(.rightHalf, state: &state, time: 12)?.rect,
                       CGRect(x: -400, y: 470, width: 400, height: 450))
        XCTAssertEqual(press(.bottomHalf, state: &state, time: 13.5)?.rect,
                       CGRect(x: -1200, y: 20, width: 1200, height: 450))
        XCTAssertEqual(press(.topHalf, state: &state, time: 14)?.rect,
                       CGRect(x: -1200, y: 20, width: 1200, height: 600))
        XCTAssertEqual(press(.rightHalf, state: &state, time: 15.5)?.rect,
                       CGRect(x: -600, y: 20, width: 600, height: 900))
    }

    func testRepositionRefreshesTheTimerAndExpiresWithTheSequence() throws {
        let setting = Defaults.directionalTilingRepositionCommand
        let saved = setting.value
        defer { setting.value = saved }
        setting.value = nil
        var state = DirectionalHalfTiling()
        let rightHalf = try XCTUnwrap(press(.rightHalf, state: &state, time: 10)).rect
        let centered = try XCTUnwrap(press(.maximize, state: &state, time: 11, rect: rightHalf)).rect
        XCTAssertEqual(centered, CGRect(x: -900, y: 20, width: 600, height: 900))
        XCTAssertEqual(press(.maximize, state: &state, time: 12, rect: centered)?.rect, rightHalf)
        XCTAssertNil(press(.maximize, state: &state, time: 13.5, rect: rightHalf))
    }

    func testOtherActionsSourcesAndWindowsStartFresh() {
        for source in [ExecutionSource.menuItem, .dragToSnap, .url, .titleBar, .newWindow] {
            var state = DirectionalHalfTiling()
            _ = press(.rightHalf, state: &state)
            XCTAssertNil(press(.leftHalf, state: &state, source: source))
            XCTAssertEqual(press(.leftHalf, state: &state)!.resultingAction, .leftHalf)
        }
        var state = DirectionalHalfTiling()
        _ = press(.rightHalf, state: &state)
        XCTAssertNil(press(.restore, state: &state))
        XCTAssertEqual(press(.leftHalf, state: &state)!.resultingAction, .leftHalf)
        XCTAssertEqual(press(.rightHalf, state: &state, windowId: 43)!.rect.width, 600)
        XCTAssertEqual(press(.leftHalf, state: &state, windowId: nil)!.rect.width, 600)
        XCTAssertEqual(press(.leftHalf, state: &state, windowId: nil)!.rect.width, 600)
    }

    private final class TestScreen: NSScreen {
        override var frame: NSRect { CGRect(x: -1200, y: 20, width: 1200, height: 900) }
        override var visibleFrame: NSRect { frame }
        override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }
    }
}
