import Cocoa
import XCTest
@testable import Rectangle

final class YabaiSpaceLabelTests: XCTestCase {
    func testUsesFirstLiteralDelimiterSeparatedPartAndThreeCharacters() {
        XCTAssertEqual(YabaiSpaceLabel.abbreviated("Work-project", delimiter: "-"), "Wor")
        XCTAssertEqual(YabaiSpaceLabel.abbreviated(" Web :: browser :: docs ", delimiter: "::"), "Web")
        XCTAssertEqual(YabaiSpaceLabel.abbreviated("Dev*project", delimiter: "*"), "Dev")
        XCTAssertEqual(YabaiSpaceLabel.abbreviated("Tools-project", delimiter: ""), "Too")
        XCTAssertEqual(YabaiSpaceLabel.abbreviated("Hi", delimiter: "-"), "Hi")
        XCTAssertEqual(YabaiSpaceLabel.abbreviated("👩🏽‍💻研究室-work", delimiter: "-"), "👩🏽‍💻研究")
    }

    func testMissingLabelsAndEmptyPrefixesFallBackToTheIcon() {
        for label in [nil, "", "  \n ", "-suffix", "  -suffix"] as [String?] {
            XCTAssertNil(YabaiSpaceLabel.abbreviated(label, delimiter: "-"))
        }
    }

    func testDecodesFocusedSpaceResponseAndRejectsInvalidResponses() {
        XCTAssertEqual(YabaiSpaceLabel.label(from: Data(#"{"id":57,"label":"Code-app","has-focus":true}"#.utf8)), "Code-app")
        for invalid in ["not JSON", "[]", "{}", #"{"label":null}"#, #"{"label":42}"#] {
            XCTAssertNil(YabaiSpaceLabel.label(from: Data(invalid.utf8)))
        }
    }

    private func executable(_ script: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("yabai")
        try ("#!/bin/sh\n" + script).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func testReaderQueriesFocusedSpaceOffMainAndCompletesOnMain() throws {
        let url = try executable(#"if [ "$*" != '-m query --spaces --space' ]; then exit 3; fi"# + "\n" +
                                 #"printf '%s' '{"label":"Work-project"}'"#)
        let completed = expectation(description: "Yabai label")
        let reader = YabaiSpaceLabelReader(executableProvider: {
            XCTAssertFalse(Thread.isMainThread)
            return url
        })
        reader.read { label in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(label, "Work-project")
            completed.fulfill()
        }
        wait(for: [completed], timeout: 2)
    }

    func testMissingExecutableFailedCommandAndBadJSONReturnNoLabel() throws {
        let invalid = try executable("printf '%s' 'invalid JSON'")
        let urls: [URL?] = [nil, URL(fileURLWithPath: "/nonexistent/yabai"),
                            URL(fileURLWithPath: "/usr/bin/false"), invalid]
        let completed = urls.map { _ in expectation(description: "Fallback") }
        for (index, url) in urls.enumerated() {
            YabaiSpaceLabelReader(executableProvider: { url }).read { label in
                XCTAssertNil(label)
                completed[index].fulfill()
            }
        }
        wait(for: completed, timeout: 2)
    }

    func testUnresponsiveYabaiTimesOut() throws {
        let url = try executable("exec /bin/sleep 10")
        let completed = expectation(description: "Timed out")
        YabaiSpaceLabelReader(executableProvider: { url }, timeout: 0.05).read { label in
            XCTAssertNil(label)
            completed.fulfill()
        }
        wait(for: [completed], timeout: 1)
    }
}

final class StatusItemSpaceBadgeTests: XCTestCase {
    private let displays: [[String: Any]] = [
        ["Display Identifier": "A", "Current Space": ["id64": 57],
         "Spaces": [["id64": 10, "type": 0], ["id64": 99, "type": 4], ["id64": 57, "type": 0]]],
        ["Display Identifier": "B", "Current Space": ["id64": 901],
         "Spaces": [["id64": 900, "type": 0], ["id64": 901, "type": 0]]]
    ]

    func testBadgeNumbersMatchNumberedShortcutsAcrossDisplays() {
        for identifier in ["A", "B"] {
            let number = ManagedSpaceTopology.currentDesktopNumber(on: identifier, in: displays)
            XCTAssertEqual(number, identifier == "A" ? 2 : 4)
            let target = number.flatMap { ManagedSpaceTopology.desktop(number: $0, in: displays) }
            XCTAssertEqual(target?.displayIdentifier, identifier)
            XCTAssertEqual(target?.destinationID, ManagedSpaceTopology.currentSpace(for: identifier, in: displays))
        }
    }

    func testDesktopReorderingRefreshesTheNumberWithoutChangingTheSpaceID() {
        var reordered = displays
        reordered[0]["Spaces"] = [["id64": 57, "type": 0], ["id64": 10, "type": 0], ["id64": 99, "type": 4]]
        XCTAssertEqual(ManagedSpaceTopology.currentDesktopNumber(on: "A", in: reordered), 1)
    }

    func testFullscreenUnknownDisplayAndIncompleteTopologyHaveNoNumber() {
        var fullscreen = displays
        fullscreen[0]["Current Space"] = ["id64": 99]
        XCTAssertNil(ManagedSpaceTopology.currentDesktopNumber(on: "A", in: fullscreen))
        XCTAssertNil(ManagedSpaceTopology.currentDesktopNumber(on: "missing", in: displays))
        var malformed = displays
        malformed[0]["Spaces"] = [["id64": 57, "type": 0], ["type": 0]]
        // A malformed earlier display must not silently renumber the later display.
        XCTAssertNil(ManagedSpaceTopology.currentDesktopNumber(on: "B", in: malformed))
        XCTAssertNil(ManagedSpaceTopology.currentDesktopNumber(on: "A", in: []))
    }

    func testInternalAndExternalNumbersFollowHardwareRolesInsteadOfScreenOrder() {
        let screens = [(identifier: "B", isBuiltIn: false), (identifier: "A", isBuiltIn: true)]
        let expected = StatusItemSpaceNumbers(internalDisplay: 2, externalDisplay: 4)
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: screens, in: displays), expected)
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: Array(screens.reversed()), in: displays), expected)

        var changed = displays
        changed[1]["Current Space"] = ["id64": 900]
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: screens, in: changed),
                       StatusItemSpaceNumbers(internalDisplay: 2, externalDisplay: 3))
        changed[0]["Current Space"] = ["id64": 10]
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: screens, in: changed),
                       StatusItemSpaceNumbers(internalDisplay: 1, externalDisplay: 3))
    }

    func testDisconnectAndFullscreenOnlyRemoveTheAffectedDisplaysNumber() {
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: [("A", true)], in: displays),
                       StatusItemSpaceNumbers(internalDisplay: 2))
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: [("B", false)], in: displays),
                       StatusItemSpaceNumbers(externalDisplay: 4))
        var fullscreen = displays
        fullscreen[0]["Current Space"] = ["id64": 99]
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: [("A", true), ("B", false)], in: fullscreen),
                       StatusItemSpaceNumbers(externalDisplay: 4))
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: [], in: displays), StatusItemSpaceNumbers())
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: [("unknown", true)], in: []), StatusItemSpaceNumbers())
    }

    func testAdditionalDisplaysAreSafelyIgnoredAfterTheFirstOfEachKind() {
        let screens = [("A", true), ("B", false), ("unused", false), ("unusedInternal", true)]
        XCTAssertEqual(StatusItemSpaceNumbers.current(for: screens, in: displays),
                       StatusItemSpaceNumbers(internalDisplay: 2, externalDisplay: 4))
    }

    private func baseImage() -> NSImage {
        NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
            NSColor.black.setFill()
            rect.fill()
            return true
        }
    }

    private func bitmap(_ image: NSImage, scale: Int) -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                      pixelsWide: Int(ceil(image.size.width * CGFloat(scale))),
                                      pixelsHigh: Int(ceil(image.size.height * CGFloat(scale))),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        image.draw(in: NSRect(origin: .zero, size: image.size), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    func testOutlineClearsPixelsInsteadOfPaintingAContrastingColorAtBothScales() throws {
        for scale in [1, 2] {
            let base = baseImage()
            let numbers = StatusItemSpaceNumbers(internalDisplay: 8)
            let style = StatusItemSpaceBadgeStyle()
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers, style: style))
            let pixels = bitmap(StatusItemSpaceBadge.image(base: base, numbers: numbers, style: style), scale: scale)
            var clearedPixels = 0
            for y in 0..<pixels.pixelsHigh {
                for x in 0..<pixels.pixelsWide {
                    let pointX = (CGFloat(x) + 0.5) / CGFloat(scale)
                    let color = pixels.colorAt(x: x, y: y)!
                    if pointX > layout.graphicFrame.minX + 1, pointX < layout.graphicFrame.maxX - 1,
                       color.alphaComponent < 0.1 {
                        clearedPixels += 1
                        XCTAssertGreaterThan(pointX, layout.graphicFrame.midX)
                    }
                    if color.alphaComponent > 0.1 {
                        XCTAssertLessThan(color.redComponent, 0.01)
                        XCTAssertLessThan(color.greenComponent, 0.01)
                        XCTAssertLessThan(color.blueComponent, 0.01)
                    }
                }
            }
            XCTAssertGreaterThan(clearedPixels, 0, "The outline must clear the opaque graphic underneath")
        }
    }

    func testBothCornersRetainTheirDigitsAndTransparentOutlinesAtBothScales() throws {
        let style = StatusItemSpaceBadgeStyle(borderWidth: 1.5)
        for scale in [1, 2] {
            let base = baseImage()
            let numbers = StatusItemSpaceNumbers(internalDisplay: 2, externalDisplay: 8)
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers, style: style))
            let empty = NSImage(size: base.size)
            let digits = bitmap(StatusItemSpaceBadge.image(base: empty, numbers: numbers, style: style), scale: scale)
            let outlined = bitmap(StatusItemSpaceBadge.image(base: base, numbers: numbers, style: style), scale: scale)
            for number in layout.numbers {
                var visible = 0, cleared = 0
                for y in 0..<digits.pixelsHigh {
                    for x in 0..<digits.pixelsWide {
                        let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(scale),
                                            y: base.size.height - (CGFloat(y) + 0.5) / CGFloat(scale))
                        if number.frame.contains(point), digits.colorAt(x: x, y: y)!.alphaComponent > 0.9 { visible += 1 }
                        if layout.graphicFrame.contains(point), number.frame.insetBy(dx: -style.borderWidth, dy: -style.borderWidth).contains(point),
                           outlined.colorAt(x: x, y: y)!.alphaComponent < 0.1 { cleared += 1 }
                    }
                }
                XCTAssertGreaterThan(visible, 0)
                XCTAssertGreaterThan(cleared, 0)
            }
        }
    }

    func testTwoMultiDigitNumbersRemainVisibleWithCustomizedInsets() throws {
        let base = NSImage(size: NSSize(width: 22, height: 22))
        let numbers = StatusItemSpaceNumbers(internalDisplay: 12, externalDisplay: 34)
        for style in [StatusItemSpaceBadgeStyle(),
                      StatusItemSpaceBadgeStyle(fontSize: 14, borderWidth: 1.5,
                                               rightInset: 100, leftInset: -100, bottomInset: -100)] {
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers, style: style))
            let image = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: style)
            XCTAssertEqual(image.size.height, base.size.height)
            let pixels = bitmap(image, scale: 2)
            for number in layout.numbers {
                XCTAssertGreaterThanOrEqual(number.frame.minX - style.borderWidth, 0)
                XCTAssertLessThanOrEqual(number.frame.maxX + style.borderWidth, image.size.width)
                XCTAssertTrue((0..<pixels.pixelsHigh).contains { y in
                    (0..<pixels.pixelsWide).contains { x in
                        let point = CGPoint(x: (CGFloat(x) + 0.5) / 2, y: base.size.height - (CGFloat(y) + 0.5) / 2)
                        return number.frame.contains(point) && pixels.colorAt(x: x, y: y)!.alphaComponent > 0.1
                    }
                })
            }
        }
    }

    func testWideNumbersAndExtremeStylesFitADynamicCanvas() {
        let base = NSImage(size: NSSize(width: 22, height: 22))
        for number in [1, 12, 123, Int.max] {
            for style in [StatusItemSpaceBadgeStyle(),
                          StatusItemSpaceBadgeStyle(fontSize: 14, borderWidth: 3, rightInset: 100, bottomInset: -100),
                          StatusItemSpaceBadgeStyle(fontSize: .nan, borderWidth: .infinity)] {
                let image = StatusItemSpaceBadge.image(base: base, numbers: .init(internalDisplay: number), style: style)
                XCTAssertEqual(image.size.height, base.size.height)
                XCTAssertLessThan(image.size.width, 200)
                XCTAssertTrue(image.isTemplate)
                let pixels = bitmap(image, scale: 2)
                XCTAssertTrue((0..<pixels.pixelsHigh).contains { y in
                    (0..<pixels.pixelsWide).contains { pixels.colorAt(x: $0, y: y)!.alphaComponent > 0.1 }
                }, "The digits should remain visible after fitting and clamping")
            }
        }
        let plain = StatusItemSpaceBadge.image(base: base, numbers: .init(), style: .init())
        let invalid = StatusItemSpaceBadge.image(base: base, numbers: .init(internalDisplay: 0, externalDisplay: -1), style: .init())
        XCTAssertEqual(plain.size.width, StatusItemIconLayout.minimumWidth)
        XCTAssertEqual(invalid.size, plain.size)
        XCTAssertEqual(bitmap(invalid, scale: 2).tiffRepresentation, bitmap(plain, scale: 2).tiffRepresentation)
    }

    func testSpaceNumbersOverlayTheLabelWithTransparentOutlines() throws {
        for scale in [1, 2] {
            let base = baseImage()
            let style = StatusItemSpaceBadgeStyle()
            let numbers = StatusItemSpaceNumbers(internalDisplay: 2, externalDisplay: 8)
            let labelOnly = StatusItemSpaceBadge.image(base: base, numbers: .init(), style: style, label: "Web")
            let labelLayout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: .init(), style: style, label: "Web"))
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers, style: style, label: "Web"))
            let withNumbers = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: style, label: "Web")
            XCTAssertTrue(withNumbers.isTemplate)
            XCTAssertEqual(withNumbers.size.height, base.size.height)
            let alignedLabel = NSImage(size: layout.size, flipped: false) { _ in
                let origin = CGPoint(x: layout.graphicFrame.minX - labelLayout.graphicFrame.minX,
                                     y: layout.graphicFrame.minY - labelLayout.graphicFrame.minY)
                labelOnly.draw(in: CGRect(origin: origin, size: labelOnly.size))
                return true
            }
            let labelPixels = bitmap(alignedLabel, scale: scale)
            let pixels = bitmap(withNumbers, scale: scale)
            var clearedLabelPixels = 0
            for y in 0..<pixels.pixelsHigh {
                for x in 0..<pixels.pixelsWide {
                    if labelPixels.colorAt(x: x, y: y)!.alphaComponent > 0.5,
                       pixels.colorAt(x: x, y: y)!.alphaComponent < 0.1 { clearedLabelPixels += 1 }
                }
            }
            for number in layout.numbers {
                XCTAssertFalse(number.frame.intersection(layout.graphicFrame).isEmpty)
            }
            XCTAssertGreaterThan(clearedLabelPixels, 0, "The outlines should clear the label behind the numbers")
        }
    }

    func testRenderedIconsKeepVerticalPaddingWithLabelsAndCustomizedBadges() throws {
        let base = try XCTUnwrap(NSImage(named: "StatusTemplate"))
        for scale in [1, 2] {
            for label in [nil, "Web", "eee", "gjp", "Éee", "研究室", "👩🏽‍💻We"] as [String?] {
                for style in [StatusItemSpaceBadgeStyle(),
                              StatusItemSpaceBadgeStyle(fontSize: 14, borderWidth: 3, bottomInset: -100),
                              StatusItemSpaceBadgeStyle(fontSize: 14, borderWidth: 3, bottomInset: 100)] {
                    let pixels = bitmap(StatusItemSpaceBadge.image(base: base,
                        numbers: .init(internalDisplay: 2, externalDisplay: 8), style: style, label: label), scale: scale)
                    let top = Int(StatusItemIconLayout.topMargin) * scale
                    let bottom = Int(StatusItemIconLayout.bottomMargin) * scale
                    for y in Array(0..<top) + Array((pixels.pixelsHigh - bottom)..<pixels.pixelsHigh) {
                        for x in 0..<pixels.pixelsWide {
                            XCTAssertEqual(pixels.colorAt(x: x, y: y)!.alphaComponent, 0,
                                           "The top and bottom padding must stay transparent")
                        }
                    }
                }
            }
        }
    }

    func testZeroInsetsHaveNoOverlapAndWidthTracksOutwardPlacement() throws {
        let base = NSImage(size: NSSize(width: 22, height: 22))
        let numbers = StatusItemSpaceNumbers(internalDisplay: 2, externalDisplay: 8)
        let zero = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers,
            style: .init(rightInset: 0, leftInset: 0), label: "Hbb"))
        for number in zero.numbers {
            if number.isInternal {
                XCTAssertEqual(number.frame.minX - zero.border, zero.graphicFrame.maxX, accuracy: 0.001)
            } else {
                XCTAssertEqual(number.frame.maxX + zero.border, zero.graphicFrame.minX, accuracy: 0.001)
            }
        }
        let half = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers, style: .init(), label: "Hbb"))
        let gap = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers,
            style: .init(rightInset: -5, leftInset: -5), label: "Hbb"))
        XCTAssertLessThanOrEqual(half.size.width, zero.size.width)
        XCTAssertGreaterThanOrEqual(gap.size.width, zero.size.width)
        // Once outside the minimum width, five more points of gap on each side add ten points.
        let outward = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers,
            style: .init(rightInset: -20, leftInset: -20), label: "Hbb"))
        let further = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers,
            style: .init(rightInset: -25, leftInset: -25), label: "Hbb"))
        XCTAssertEqual(further.size.width - outward.size.width, 10, accuracy: 0.001)
        for number in half.numbers {
            let overlap = number.frame.intersection(half.graphicFrame).width / number.frame.width
            XCTAssertGreaterThan(overlap, 0.35)
            XCTAssertLessThan(overlap, 0.65)
        }
    }

    func testDefaultBadgesUseTheExtraSpaceAtTheBottom() throws {
        let base = NSImage(size: NSSize(width: 22, height: 22))
        let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base,
            numbers: .init(internalDisplay: 2, externalDisplay: 8), style: .init(), label: "Web"))
        for number in layout.numbers {
            XCTAssertLessThanOrEqual(number.frame.minY, 2)
            XCTAssertGreaterThanOrEqual(number.frame.minY - layout.border, 0)
        }
    }

    func testMinimumWidthStabilizesLabelsAndFallbackWhileAllowingWiderNumbers() throws {
        for alignment in [StatusItemSpaceLabelAlignment.ink, .letterShapes] {
            for text in ["I", "II", "Ill"] {
                for numbers in [StatusItemSpaceNumbers(), .init(internalDisplay: 5),
                                .init(internalDisplay: 5, externalDisplay: 8)] {
                    let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(), numbers: numbers,
                        style: .init(), label: text, labelAlignment: alignment))
                    XCTAssertEqual(layout.size.width, StatusItemIconLayout.minimumWidth, text)
                    if alignment == .ink || numbers == StatusItemSpaceNumbers() {
                        XCTAssertEqual(layout.graphicFrame.midX, layout.size.width / 2, accuracy: 0.001)
                    }
                }
            }
            for text in [nil, ""] as [String?] {
                // A single display stays compact without resizing between single-digit Spaces.
                for number in [nil] + (1...9).map(Optional.some) {
                    let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(),
                        numbers: .init(internalDisplay: number), style: .init(), label: text, labelAlignment: alignment))
                    XCTAssertEqual(layout.size.width, StatusItemIconLayout.minimumWidth)
                }
            }
            let wide = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(),
                numbers: .init(internalDisplay: Int.max, externalDisplay: Int.max),
                style: .init(), label: "mmm", labelAlignment: alignment))
            XCTAssertGreaterThan(wide.size.width, StatusItemIconLayout.minimumWidth)
            for number in wide.numbers {
                XCTAssertGreaterThanOrEqual(number.frame.minX - wide.border, StatusItemIconLayout.horizontalMargin - 0.001)
                XCTAssertLessThanOrEqual(number.frame.maxX + wide.border, wide.size.width - StatusItemIconLayout.horizontalMargin + 0.001)
            }
        }
    }

    func testOpticalCenteringMovesWebLeftAndReducesItsVisualImbalance() throws {
        let base = NSImage(size: NSSize(width: 22, height: 22))
        let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: .init(), style: .init(), label: "Web"))
        let label = try XCTUnwrap(layout.label)
        let frame = try XCTUnwrap(layout.labelFrame)
        XCTAssertLessThan(label.horizontalOffset, -0.1)
        XCTAssertLessThan(frame.midX, layout.size.width / 2)

        // Evaluate visible ink in the lowercase body band, rather than the rectangle's midpoint.
        let scale: CGFloat = 4
        let pixels = bitmap(StatusItemSpaceBadge.image(base: base, numbers: .init(), style: .init(), label: "Web"), scale: Int(scale))
        let xHeight = NSFont.systemFont(ofSize: StatusItemSpaceLabelStyle.fontSize, weight: .bold).xHeight
        var weight: CGFloat = 0, moment: CGFloat = 0
        for y in 0..<pixels.pixelsHigh {
            let fontY = (layout.size.height - (CGFloat(y) + 0.5) / scale - frame.minY) / label.scale + label.bounds.minY
            let bodyWeight: CGFloat = fontY >= 0 && fontY <= xHeight ? 1 : StatusItemSpaceLabelStyle.ascenderDescenderWeight
            for x in 0..<pixels.pixelsWide {
                let alpha = pixels.colorAt(x: x, y: y)!.alphaComponent * bodyWeight
                weight += alpha
                moment += (CGFloat(x) + 0.5) / scale * alpha
            }
        }
        XCTAssertGreaterThan(weight, 0)
        let center = moment / weight
        let correctedError = abs(center - layout.size.width / 2)
        let uncorrectedError = abs(center - label.horizontalOffset - layout.size.width / 2)
        XCTAssertLessThan(correctedError, uncorrectedError)
    }

    func testUnequalBadgesDoNotPullTheLabelOffCenter() throws {
        let base = NSImage(size: NSSize(width: 22, height: 22))
        for inset: CGFloat in [0, 4] {
            let style = StatusItemSpaceBadgeStyle(rightInset: inset, leftInset: inset)
            for numbers in [StatusItemSpaceNumbers(internalDisplay: 1, externalDisplay: 88),
                            .init(internalDisplay: 88, externalDisplay: 1),
                            .init(internalDisplay: 7), .init(externalDisplay: 7)] {
                let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers, style: style, label: "Web"))
                XCTAssertEqual(layout.graphicFrame.midX, layout.size.width / 2, accuracy: 0.001)
                for number in layout.numbers {
                    XCTAssertGreaterThanOrEqual(number.frame.minX - layout.border, 0)
                    XCTAssertLessThanOrEqual(number.frame.maxX + layout.border, layout.size.width)
                }
            }
        }
    }

    func testOpticalCorrectionIsBoundedAndPreservesZeroInsetSeparation() throws {
        let base = NSImage(size: NSSize(width: 22, height: 22))
        let neutral = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: .init(), style: .init(), label: "WWW"))
        XCTAssertEqual(try XCTUnwrap(neutral.label).horizontalOffset, 0, accuracy: 0.01)
        for text in ["Web", "Cal", "Foo", "iii", "研究室", "👩🏽‍💻ab", "I"] {
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base,
                numbers: .init(internalDisplay: 2, externalDisplay: 8),
                style: .init(rightInset: 0, leftInset: 0), label: text))
            let label = try XCTUnwrap(layout.label)
            let frame = try XCTUnwrap(layout.labelFrame)
            XCTAssertLessThanOrEqual(abs(label.horizontalOffset), StatusItemSpaceLabelStyle.maximumOpticalOffset)
            XCTAssertLessThanOrEqual(abs(label.horizontalOffset), frame.width * 0.05 + 0.001)
            XCTAssertGreaterThanOrEqual(frame.minX, layout.graphicFrame.minX - 0.001)
            XCTAssertLessThanOrEqual(frame.maxX, layout.graphicFrame.maxX + 0.001)
            for number in layout.numbers {
                XCTAssertFalse(number.frame.insetBy(dx: -layout.border, dy: 0).intersects(frame))
            }
        }
    }

    func testLabelRenderingTruncatesAndMissingLabelsPreserveTheIconLayout() {
        let base = baseImage()
        let numbers = StatusItemSpaceNumbers(internalDisplay: 2, externalDisplay: 8)
        let style = StatusItemSpaceBadgeStyle()
        let short = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: style, label: "Wor")
        let long = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: style, label: "Workplace")
        XCTAssertEqual(short.size, long.size)
        XCTAssertEqual(bitmap(short, scale: 2).tiffRepresentation, bitmap(long, scale: 2).tiffRepresentation)
        let originalImage = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: style)
        let original = bitmap(originalImage, scale: 2)
        for label in ["", "   "] {
            let fallback = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: style, label: label)
            XCTAssertEqual(fallback.size, originalImage.size)
            XCTAssertEqual(original.tiffRepresentation, bitmap(fallback, scale: 2).tiffRepresentation)
        }
    }

    func testLabelsShareTheBaselineAndVerticalScaleRegardlessOfTextOrBadges() throws {
        var referenceBaseline: CGFloat?, referenceScale: CGFloat?
        for alignment in [StatusItemSpaceLabelAlignment.ink, .letterShapes] {
            for text in ["eee", "Wee", "gee", "Éee", "WWW", "研究室", "👩🏽‍💻We"] {
                for numbers in [StatusItemSpaceNumbers(), .init(internalDisplay: 5, externalDisplay: 8),
                                .init(internalDisplay: 5), .init(externalDisplay: 8)] {
                    let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(), numbers: numbers,
                        style: .init(), label: text, labelAlignment: alignment))
                    let label = try XCTUnwrap(layout.label), frame = try XCTUnwrap(layout.labelFrame)
                    let baseline = frame.minY - label.bounds.minY * label.scale
                    if referenceBaseline == nil { referenceBaseline = baseline; referenceScale = label.scale }
                    XCTAssertEqual(baseline, try XCTUnwrap(referenceBaseline), accuracy: 0.001, text)
                    XCTAssertEqual(label.scale, try XCTUnwrap(referenceScale), accuracy: 0.001, text)
                    XCTAssertLessThanOrEqual(label.horizontalScale, label.scale)
                    XCTAssertGreaterThanOrEqual(frame.minY, layout.contentRect.minY - 0.001)
                    XCTAssertLessThanOrEqual(frame.maxY, layout.contentRect.maxY + 0.001)
                    if text == "WWW" || text == "👩🏽‍💻We" {
                        XCTAssertLessThan(label.horizontalScale, label.scale, "Wide labels should fit without shrinking letter height")
                    }
                }
            }
        }
    }

    func testRenderedEStaysAtTheSameHeightWithAscendersDescendersAndWidthFitting() throws {
        for scale in [1, 2] {
            var referenceRows: Set<Int>?
            for text in ["eee", "Wee", "Vee", "gee", "Éee", "👩🏽‍💻We"] {
                let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(), numbers: .init(), style: .init(), label: text))
                let label = try XCTUnwrap(layout.label), frame = try XCTUnwrap(layout.labelFrame)
                let start = CTLineGetOffsetForStringIndex(label.line, text.utf16.count - 1, nil)
                let end = CTLineGetOffsetForStringIndex(label.line, text.utf16.count, nil)
                let minX = frame.minX + (start - label.bounds.minX) * label.horizontalScale
                let maxX = frame.minX + (end - label.bounds.minX) * label.horizontalScale
                let pixels = bitmap(StatusItemSpaceBadge.image(base: baseImage(), numbers: .init(), style: .init(), label: text), scale: scale)
                var rows: Set<Int> = []
                for y in 0..<pixels.pixelsHigh {
                    var coverage: CGFloat = 0
                    for x in 0..<pixels.pixelsWide {
                        let pointX = (CGFloat(x) + 0.5) / CGFloat(scale)
                        if pointX >= minX, pointX < maxX { coverage += pixels.colorAt(x: x, y: y)!.alphaComponent }
                    }
                    // Ignore weak antialias fringes and the preceding glyph's small overhang.
                    if coverage / (CGFloat(scale) * label.horizontalScale) > 0.5 { rows.insert(y) }
                }
                XCTAssertFalse(rows.isEmpty)
                if referenceRows == nil { referenceRows = rows }
                XCTAssertEqual(rows, referenceRows, "The final e must retain its rendered vertical position: \(text) at \(scale)x")
            }
        }
    }

    func testInkAlignmentAddsStrongerTucksOnlyAtOpenCornersAndKeepsItsInkCorrection() throws {
        let numbers = StatusItemSpaceNumbers(internalDisplay: 5, externalDisplay: 8)
        func insets(_ text: String) throws -> (left: CGFloat, right: CGFloat) {
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(), numbers: numbers, style: .init(), label: text))
            let left = try XCTUnwrap(layout.numbers.first { !$0.isInternal }).frame
            let right = try XCTUnwrap(layout.numbers.first { $0.isInternal }).frame
            return (left.maxX + layout.border - layout.graphicFrame.minX,
                    layout.graphicFrame.maxX + layout.border - right.minX)
        }
        let flat = try insets("HeH")
        XCTAssertEqual(flat.left, 4, accuracy: 0.001)
        XCTAssertEqual(flat.right, 4, accuracy: 0.001)
        for letter in "WVYT7vwy" {
            let tuck = try insets("\(letter)ee")
            XCTAssertGreaterThan(tuck.left, flat.left + 1)
            XCTAssertEqual(tuck.right, flat.right, accuracy: 0.001)
        }
        for letter in "WVYTFP7rfvwy" {
            let tuck = try insets("ee\(letter)")
            XCTAssertGreaterThan(tuck.right, flat.right + 1)
            XCTAssertEqual(tuck.left, flat.left, accuracy: 0.001)
        }
        let web = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(), numbers: numbers, style: .init(), label: "Web"))
        XCTAssertLessThan(try XCTUnwrap(web.label).horizontalOffset, -0.1)
        XCTAssertEqual(web.graphicFrame.midX, web.size.width / 2, accuracy: 0.001)
    }

    func testInkOpenCornersStillRespectZeroAndNegativeInsetSeparation() throws {
        for text in ["WeW", "VeV", "YeY", "TeT", "I", "yey"] {
            for inset: CGFloat in [0, -5] {
                let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(),
                    numbers: .init(internalDisplay: 5, externalDisplay: 8),
                    style: .init(rightInset: inset, leftInset: inset), label: text))
                let frame = try XCTUnwrap(layout.labelFrame)
                for number in layout.numbers {
                    let gap = number.isInternal ? number.frame.minX - layout.border - layout.graphicFrame.maxX
                                                : layout.graphicFrame.minX - number.frame.maxX - layout.border
                    XCTAssertEqual(gap, -inset, accuracy: 0.001)
                    XCTAssertFalse(number.frame.insetBy(dx: -layout.border, dy: 0).intersects(frame))
                }
            }
        }
    }

    func testInkOpenCornerTucksKeepNarrowLabelsAndWideNumbersInsideTheCanvas() throws {
        for text in ["W", "V", "Y", "T", "WWW", "WeW", "I"] {
            for numbers in [StatusItemSpaceNumbers(internalDisplay: 5, externalDisplay: 8),
                            .init(internalDisplay: Int.max, externalDisplay: Int.max), .init(internalDisplay: 88)] {
                for style in [StatusItemSpaceBadgeStyle(),
                              .init(fontSize: 14, borderWidth: 3, rightInset: 64, leftInset: 64),
                              .init(fontSize: 6, borderWidth: 0, rightInset: -64, leftInset: -64)] {
                    let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(), numbers: numbers, style: style, label: text))
                    for number in layout.numbers {
                        XCTAssertGreaterThanOrEqual(number.frame.minX - layout.border, -0.001)
                        XCTAssertLessThanOrEqual(number.frame.maxX + layout.border, layout.size.width + 0.001)
                    }
                    if let left = layout.numbers.first(where: { !$0.isInternal }),
                       let right = layout.numbers.first(where: { $0.isInternal }) {
                        XCTAssertLessThanOrEqual(left.frame.maxX + layout.border, right.frame.minX - layout.border + 0.001)
                    }
                }
            }
        }
    }

    func testLetterShapeTucksRespondToEachVisibleEndIndependently() throws {
        let base = baseImage()
        let numbers = StatusItemSpaceNumbers(internalDisplay: 5, externalDisplay: 8)
        func overlaps(_ text: String) throws -> (left: CGFloat, right: CGFloat) {
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: base, numbers: numbers,
                style: .init(), label: text, labelAlignment: .letterShapes))
            let frame = try XCTUnwrap(layout.labelFrame)
            let left = try XCTUnwrap(layout.numbers.first { !$0.isInternal }).frame
            let right = try XCTUnwrap(layout.numbers.first { $0.isInternal }).frame
            return ((left.maxX - frame.minX) / left.width, (frame.maxX - right.minX) / right.width)
        }
        let leftDiagonal = try overlaps("Wbb"), leftRound = try overlaps("Obb"), leftFlat = try overlaps("Hbb")
        XCTAssertGreaterThan(leftDiagonal.left, leftRound.left)
        XCTAssertGreaterThan(leftRound.left, leftFlat.left)
        XCTAssertEqual(leftDiagonal.right, leftRound.right, accuracy: 0.001)
        XCTAssertEqual(leftRound.right, leftFlat.right, accuracy: 0.001)
        let rightDiagonal = try overlaps("abW"), rightRound = try overlaps("abO"), rightFlat = try overlaps("abH")
        XCTAssertGreaterThan(rightDiagonal.right, rightRound.right)
        XCTAssertGreaterThan(rightRound.right, rightFlat.right)
        XCTAssertEqual(rightDiagonal.left, rightRound.left, accuracy: 0.001)
        XCTAssertEqual(rightRound.left, rightFlat.left, accuracy: 0.001)

        // The heuristic must inspect the displayed prefix's last letter, not the full label's end.
        let short = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: .init(),
            label: "Web", labelAlignment: .letterShapes)
        let long = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: .init(),
            label: "WebH", labelAlignment: .letterShapes)
        XCTAssertEqual(bitmap(short, scale: 2).tiffRepresentation, bitmap(long, scale: 2).tiffRepresentation)
    }

    func testLetterShapeCenteringBalancesTheWordAndAsymmetricOuterBounds() throws {
        for numbers in [StatusItemSpaceNumbers(internalDisplay: 1, externalDisplay: 88),
                        .init(internalDisplay: 88, externalDisplay: 1),
                        .init(internalDisplay: 7), .init(externalDisplay: 7)] {
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(), numbers: numbers,
                style: .init(), label: "Web", labelAlignment: .letterShapes))
            let frame = try XCTUnwrap(layout.labelFrame)
            let extent = layout.numbers.reduce(frame) { $0.union($1.frame.insetBy(dx: -layout.border, dy: 0)) }
            let left = frame.minX - extent.minX, right = extent.maxX - frame.maxX
            let wordOffset = frame.midX - layout.size.width / 2
            XCTAssertGreaterThan(wordOffset * (left - right), 0)
            XCTAssertLessThan(abs(wordOffset), abs(left - right) / 2)
            XCTAssertLessThan(abs(extent.midX - layout.size.width / 2), abs(left - right) / 2)
            // Weighted centering needs more room than simply summing the two protrusions.
            XCTAssertGreaterThanOrEqual(extent.minX, StatusItemIconLayout.horizontalMargin - 0.001)
            XCTAssertLessThanOrEqual(extent.maxX, layout.size.width - StatusItemIconLayout.horizontalMargin + 0.001)
            if layout.size.width > StatusItemIconLayout.minimumWidth {
                XCTAssertLessThan(min(extent.minX, layout.size.width - extent.maxX), StatusItemIconLayout.horizontalMargin + 0.5)
            }
        }
    }

    func testLetterShapeInsetsStillStartOutsideTheOutlineAndAllowAGap() throws {
        for inset: CGFloat in [0, -5] {
            let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(),
                numbers: .init(internalDisplay: 5, externalDisplay: 8),
                style: .init(rightInset: inset, leftInset: inset), label: "Web", labelAlignment: .letterShapes))
            let frame = try XCTUnwrap(layout.labelFrame)
            for number in layout.numbers {
                let gap = number.isInternal ? number.frame.minX - layout.border - frame.maxX
                                            : frame.minX - number.frame.maxX - layout.border
                XCTAssertEqual(gap, -inset, accuracy: 0.001)
            }
        }
    }

    func testLetterShapeLayoutSafelyFitsNarrowLabelsWideNumbersAndExtremeInsets() throws {
        for text in ["I", "W", "Web", "WWW", "研究室", "👩🏽‍💻ab", "iii"] {
            for numbers in [StatusItemSpaceNumbers(internalDisplay: 1, externalDisplay: 88),
                            .init(internalDisplay: Int.max, externalDisplay: Int.max),
                            .init(internalDisplay: 7), .init(externalDisplay: 7), .init()] {
                for style in [StatusItemSpaceBadgeStyle(),
                              .init(fontSize: 14, borderWidth: 3, rightInset: 64, leftInset: 64, bottomInset: 64),
                              .init(fontSize: 6, borderWidth: 0, rightInset: -64, leftInset: -64, bottomInset: -64)] {
                    let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(), numbers: numbers,
                        style: style, label: text, labelAlignment: .letterShapes))
                    let frame = try XCTUnwrap(layout.labelFrame)
                    XCTAssertLessThan(layout.size.width, 250)
                    XCTAssertGreaterThanOrEqual(frame.minX, 0)
                    XCTAssertLessThanOrEqual(frame.maxX, layout.size.width)
                    for number in layout.numbers {
                        XCTAssertGreaterThanOrEqual(number.frame.minX - layout.border, -0.001)
                        XCTAssertLessThanOrEqual(number.frame.maxX + layout.border, layout.size.width + 0.001)
                        XCTAssertGreaterThanOrEqual(number.frame.minY - layout.border, -0.001)
                        XCTAssertLessThanOrEqual(number.frame.maxY + layout.border, layout.contentRect.maxY + 0.001)
                    }
                    if let left = layout.numbers.first(where: { !$0.isInternal }),
                       let right = layout.numbers.first(where: { $0.isInternal }) {
                        XCTAssertLessThanOrEqual(left.frame.maxX + layout.border, right.frame.minX - layout.border + 0.001)
                    }
                }
            }
        }
    }

    func testLetterShapeRenderingKeepsBothDigitsMonochromeAndTopPaddingAtBothScales() throws {
        for scale in [1, 2] {
            for text in ["Web", "Job", "I", "研究室"] {
                let layout = try XCTUnwrap(StatusItemSpaceBadge.layout(base: baseImage(),
                    numbers: .init(internalDisplay: 5, externalDisplay: 8), style: .init(), label: text,
                    labelAlignment: .letterShapes))
                let image = StatusItemSpaceBadge.image(base: baseImage(), numbers: .init(internalDisplay: 5, externalDisplay: 8),
                    style: .init(), label: text, labelAlignment: .letterShapes)
                let pixels = bitmap(image, scale: scale)
                XCTAssertTrue(image.isTemplate)
                var visibleDigits: Set<Bool> = []
                for y in 0..<pixels.pixelsHigh { for x in 0..<pixels.pixelsWide {
                    let color = pixels.colorAt(x: x, y: y)!
                    if y < Int(StatusItemIconLayout.topMargin) * scale {
                        XCTAssertEqual(color.alphaComponent, 0)
                    }
                    if color.alphaComponent > 0.9 {
                        XCTAssertLessThan(color.redComponent, 0.01)
                        XCTAssertLessThan(color.greenComponent, 0.01)
                        XCTAssertLessThan(color.blueComponent, 0.01)
                        let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(scale),
                                            y: layout.size.height - (CGFloat(y) + 0.5) / CGFloat(scale))
                        for number in layout.numbers where number.path.contains(point) { visibleDigits.insert(number.isInternal) }
                    }
                }}
                XCTAssertEqual(visibleDigits, [false, true])
            }
        }
    }

    func testLetterShapesWithoutALabelStillUseTheCurrentRectangleIcon() {
        let base = baseImage()
        for label in [nil, "", "   "] as [String?] {
            let numbers = StatusItemSpaceNumbers(internalDisplay: 5, externalDisplay: 8)
            let current = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: .init(), label: label)
            let experiment = StatusItemSpaceBadge.image(base: base, numbers: numbers, style: .init(), label: label,
                labelAlignment: .letterShapes)
            XCTAssertEqual(current.size, experiment.size)
            XCTAssertEqual(bitmap(current, scale: 2).tiffRepresentation, bitmap(experiment, scale: 2).tiffRepresentation)
        }
    }
}

class DisplayFocusManagerTests: XCTestCase {

    private final class TestScreen: NSScreen {
        private let testFrame: CGRect

        init(frame: CGRect) {
            testFrame = frame
            super.init()
        }

        override var frame: NSRect { testFrame }
        override func isEqual(_ object: Any?) -> Bool { (object as? TestScreen) === self }
    }

    private final class TestWindow: AccessibilityElement {
        private let testFrame: CGRect
        var testID: CGWindowID = 42
        var testPID: pid_t = 99
        var modal = false

        init(frame: CGRect) {
            testFrame = frame
            super.init(AXUIElementCreateSystemWide())
        }

        override var frame: CGRect { testFrame }
        override var windowId: CGWindowID? { testID }
        override var pid: pid_t? { testPID }
        override var isWindow: Bool? { true }
        override var isModal: Bool? { modal }
    }

    private final class TestScreenDetection: ScreenDetection {
        private(set) var cursorDetections = 0

        override func detectScreensAtCursor() -> UsableScreens? {
            cursorDetections += 1
            return nil
        }
    }

    func testNextDisplayUsesActiveWindowIncludingWraparoundAndSpanningWindows() {
        let left = TestScreen(frame: CGRect(x: -900, y: 0, width: 900, height: 600))
        let middle = TestScreen(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        let right = TestScreen(frame: CGRect(x: 900, y: 0, width: 900, height: 600))
        let detection = TestScreenDetection(screens: { [right, left, middle] }, logicalFrame: { _ in nil })
        let savedCursorDetection = Defaults.useCursorScreenDetection.toCodable()
        defer { Defaults.useCursorScreenDetection.load(from: savedCursorDetection) }

        let cases: [(CGRect, NSScreen)] = [
            (left.frame.insetBy(dx: 100, dy: 100), middle),
            (middle.frame.insetBy(dx: 100, dy: 100), right),
            (right.frame.insetBy(dx: 100, dy: 100), left),
            (CGRect(x: 700, y: 100, width: 700, height: 300), left)
        ]
        for useCursor in [false, true] {
            Defaults.useCursorScreenDetection.enabled = useCursor
            for (frame, destination) in cases {
                let window = TestWindow(frame: frame.screenFlipped)
                var cursorPositions: [CGPoint] = []
                let manager = DisplayFocusManager(screenDetection: detection, frontWindowProvider: { window },
                                                  warpCursor: { cursorPositions.append($0); return .failure },
                                                  coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                                                  mousePressed: { false })
                manager.focusNextDisplay()
                XCTAssertEqual(cursorPositions, [destination.frame.screenFlipped.centerPoint])
            }
        }
        XCTAssertEqual(detection.cursorDetections, 0)
    }

    func testNoActiveWindowDoesNotMoveCursorOrChooseItsDisplay() {
        let detection = TestScreenDetection()
        var cursorPositions: [CGPoint] = []
        let manager = DisplayFocusManager(screenDetection: detection, frontWindowProvider: { nil },
                                          warpCursor: { cursorPositions.append($0); return .failure },
                                                  coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                                                  mousePressed: { false })
        manager.focusNextDisplay()
        XCTAssertTrue(cursorPositions.isEmpty)
        XCTAssertEqual(detection.cursorDetections, 0)
    }

    func testFocusRejectsDraggingMissionControlAndAnOwnedSpaceOperation() throws {
        for scenario in 0..<3 {
            let coordinator = SpaceOperationCoordinator(environmentIsSafe: { scenario != 0 }, workspaceNotificationCenter: NotificationCenter())
            let lease = scenario == 2 ? try XCTUnwrap(coordinator.begin()) : nil
            var warps = 0
            let manager = DisplayFocusManager(frontWindowProvider: { TestWindow(frame: CGRect(x: 100, y: 100, width: 200, height: 200)) },
                                              warpCursor: { _ in warps += 1; return .success }, coordinator: coordinator,
                                              mousePressed: { scenario == 1 })
            manager.focusNextDisplay()
            XCTAssertEqual(warps, 0)
            withExtendedLifetime(lease) {}
        }
    }

    func testFocusSkipsModalWindowsAndRevalidatesCandidateAfterAXLookup() {
        for vanished in [false, true] {
            let left = TestScreen(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
            let right = TestScreen(frame: CGRect(x: 600, y: 0, width: 600, height: 400))
            let source = TestWindow(frame: left.frame.insetBy(dx: 50, dy: 50).screenFlipped)
            let modal = TestWindow(frame: right.frame.insetBy(dx: 50, dy: 50).screenFlipped)
            modal.testID = 1; modal.testPID = 10; modal.modal = true
            let candidate = TestWindow(frame: modal.frame)
            candidate.testID = 2; candidate.testPID = 20
            var windows = [WindowInfo(id: 1, level: 0, frame: modal.frame, pid: 10, processName: "Modal"),
                           WindowInfo(id: 2, level: 0, frame: candidate.frame, pid: 20, processName: "Ordinary")]
            var activated = [CGWindowID]()
            let manager = DisplayFocusManager(
                screenDetection: ScreenDetection(screens: { [left, right] }, logicalFrame: { _ in nil }), frontWindowProvider: { source },
                warpCursor: { _ in .success },
                coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                mousePressed: { false }, windowListProvider: { windows }, windowProvider: { info in
                    if info.id == 1 { return modal }
                    if vanished { windows.removeAll() }
                    return candidate
                }, activateWindow: { activated.append($0.windowId!) })
            manager.focusNextDisplay()
            XCTAssertEqual(activated, vanished ? [] : [2])
        }
    }

    func testFocusDoesNotActivateAfterDestinationDisplayDisconnects() {
        let left = TestScreen(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        let right = TestScreen(frame: CGRect(x: 600, y: 0, width: 600, height: 400))
        var screens: [NSScreen] = [left, right]
        let source = TestWindow(frame: left.frame.insetBy(dx: 50, dy: 50).screenFlipped)
        let candidate = TestWindow(frame: right.frame.insetBy(dx: 50, dy: 50).screenFlipped)
        var activated = false
        let manager = DisplayFocusManager(screenDetection: ScreenDetection(screens: { screens }, logicalFrame: { _ in nil }),
            frontWindowProvider: { source }, warpCursor: { _ in screens = [left]; return .success },
            coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
            mousePressed: { false },
            windowListProvider: { [WindowInfo(id: 42, level: 0, frame: candidate.frame, pid: 99, processName: "App")] },
            windowProvider: { _ in candidate }, activateWindow: { _ in activated = true })
        manager.focusNextDisplay()
        XCTAssertFalse(activated)
    }

    func testSingleDisplayAndOffscreenFocusDoNotWarpCursor() {
        let saved = Defaults.traverseSingleScreen.toCodable()
        defer { Defaults.traverseSingleScreen.load(from: saved) }
        Defaults.traverseSingleScreen.enabled = true
        let screen = TestScreen(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        for frame in [screen.frame, CGRect(x: 5000, y: 5000, width: 100, height: 100), .zero] {
            var warps = 0
            let manager = DisplayFocusManager(screenDetection: ScreenDetection(screens: { [screen] }, logicalFrame: { _ in nil }),
                frontWindowProvider: { TestWindow(frame: frame.screenFlipped) }, warpCursor: { _ in warps += 1; return .success },
                coordinator: SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter()),
                mousePressed: { false })
            manager.focusNextDisplay()
            XCTAssertEqual(warps, 0)
        }
    }

    func testSelectsFrontmostOrdinaryWindowCenteredOnDestinationDisplay() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let destination = screen.frame.screenFlipped
        let inside = CGRect(x: destination.midX - 40, y: destination.midY - 40, width: 80, height: 80)
        let outside = CGRect(x: destination.maxX + 10, y: destination.midY, width: 80, height: 80)
        let windows = [
            WindowInfo(id: 1, level: 20, frame: inside, pid: 1, processName: "Overlay"),
            WindowInfo(id: 2, level: 0, frame: outside, pid: 2, processName: "Other Display"),
            WindowInfo(id: 3, level: 0, frame: inside, pid: 3, processName: "Invisible", alpha: 0),
            WindowInfo(id: 6, level: 0, frame: inside, pid: ProcessInfo.processInfo.processIdentifier,
                       processName: "Rectangle"),
            WindowInfo(id: 4, level: 0, frame: inside, pid: 4, processName: "Front"),
            WindowInfo(id: 5, level: 0, frame: inside, pid: 5, processName: "Back")
        ]

        XCTAssertEqual(DisplayFocusManager.frontWindow(on: screen.frame, from: windows)?.id, 4)
        XCTAssertNil(DisplayFocusManager.frontWindow(on: screen.frame, from: Array(windows.prefix(3))))
    }
}

class SpaceOperationCoordinatorTests: XCTestCase {

    func testDisplayChangesCancelTheLeaseAndInvalidateVerifiedFastPath() throws {
        let workspace = NotificationCenter(), app = NotificationCenter()
        var now: TimeInterval = 1
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, clock: { now },
            workspaceNotificationCenter: workspace, notificationCenter: app)
        var lease: SpaceOperationCoordinator.Operation? = try XCTUnwrap(coordinator.begin())
        coordinator.verifiedSwitch(try XCTUnwrap(lease), currentState: ["A": 10])
        app.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertFalse(coordinator.canContinue)
        XCTAssertNil(coordinator.begin(continuing: lease))
        lease = nil
        XCTAssertNil(coordinator.beginSwitch(currentState: ["A": 10]))
        now += 0.16
        XCTAssertNotNil(coordinator.begin())
    }

    func testSleepAndInactiveSessionBlockCommandsUntilBothReturn() throws {
        var now: TimeInterval = 1
        let workspace = NotificationCenter()
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, clock: { now }, workspaceNotificationCenter: workspace)
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        now += 1
        XCTAssertNil(coordinator.begin())
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        now += 1
        XCTAssertNil(coordinator.begin())
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        XCTAssertNil(coordinator.begin())
        now += 0.16
        XCTAssertNotNil(coordinator.begin())
    }

    func testOnlyVerifiedSwitchesCanBypassNativeSettling() throws {
        var now: TimeInterval = 1
        let notifications = NotificationCenter()
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, clock: { now },
                                                    workspaceNotificationCenter: notifications)
        var operation: SpaceOperationCoordinator.Operation? = try XCTUnwrap(coordinator.begin())
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        coordinator.verifiedSwitch(try XCTUnwrap(operation), currentState: ["A": 57, "B": 90])
        operation = nil
        XCTAssertNil(coordinator.begin()) // Window moves keep the native quiet period.
        XCTAssertNil(coordinator.beginSwitch(currentState: ["A": 58, "B": 90]))
        var next: SpaceOperationCoordinator.Operation? = coordinator.beginSwitch(currentState: ["A": 57, "B": 90])
        XCTAssertNotNil(next)
        coordinator.verifiedSwitch(try XCTUnwrap(next), currentState: ["A": 57, "B": 90])
        next = nil
        coordinator.invalidateVerifiedSwitch()
        XCTAssertNil(coordinator.beginSwitch(currentState: ["A": 57, "B": 90]))
        now += 0.2
        XCTAssertNotNil(coordinator.beginSwitch(currentState: ["A": 57, "B": 90]))
    }
    func testOnlyTheOwningMoveCanContinueItsOperation() throws {
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        var operation = try XCTUnwrap(coordinator.begin())
        XCTAssertNil(coordinator.begin())
        XCTAssertTrue(coordinator.begin(continuing: operation) === operation)
        let other = SpaceOperationCoordinator(environmentIsSafe: { true }, workspaceNotificationCenter: NotificationCenter())
        XCTAssertNil(other.begin(continuing: operation))
        // A child retains the same lease until both move and gesture finish.
        var child: SpaceOperationCoordinator.Operation? = operation
        operation = try XCTUnwrap(other.begin())
        XCTAssertNil(coordinator.begin())
        child = nil
        XCTAssertNotNil(coordinator.begin())
        withExtendedLifetime((operation, child)) {}
    }

    func testMissionControlBlocksNewAndInheritedOperations() throws {
        var safe = true
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { safe }, workspaceNotificationCenter: NotificationCenter())
        let operation = try XCTUnwrap(coordinator.begin())
        safe = false
        XCTAssertFalse(coordinator.canContinue)
        XCTAssertNil(coordinator.begin(continuing: operation))
        XCTAssertNil(coordinator.begin())
    }

    func testMissionControlAllowanceBelongsOnlyToTheExplicitSwitchLease() throws {
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { false }, workspaceNotificationCenter: NotificationCenter())
        XCTAssertNil(coordinator.begin())
        XCTAssertNil(coordinator.beginSwitch(currentState: ["A": 10]))
        var operation: SpaceOperationCoordinator.Operation? = try XCTUnwrap(
            coordinator.beginSwitch(currentState: ["A": 10], allowingMissionControl: true))
        XCTAssertTrue(coordinator.canContinue)
        XCTAssertTrue(coordinator.begin(continuing: operation) === operation)
        XCTAssertNil(coordinator.begin())
        XCTAssertNil(coordinator.beginSwitch(currentState: ["A": 10], allowingMissionControl: true))
        operation = nil
        XCTAssertFalse(coordinator.canContinue)
        XCTAssertNil(coordinator.begin())
        XCTAssertNil(coordinator.beginSwitch(currentState: ["A": 10]))
    }

    func testMissionControlSwitchAllowanceStillHonorsSleepSessionAndDisplayInterruptions() throws {
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            let center = NotificationCenter()
            let coordinator = SpaceOperationCoordinator(environmentIsSafe: { false },
                workspaceNotificationCenter: center, notificationCenter: center)
            let operation = try XCTUnwrap(coordinator.beginSwitch(currentState: ["A": 10], allowingMissionControl: true))
            center.post(name: name, object: nil)
            XCTAssertFalse(coordinator.canContinue)
            XCTAssertNil(coordinator.begin(continuing: operation))
            XCTAssertNil(coordinator.beginSwitch(currentState: ["A": 10], allowingMissionControl: true))
        }
    }

    func testMissionControlSwitchesStillWaitForUnverifiedNativeChanges() {
        var now: TimeInterval = 1
        let center = NotificationCenter()
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { false }, clock: { now }, workspaceNotificationCenter: center)
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertNil(coordinator.beginSwitch(currentState: ["A": 10], allowingMissionControl: true))
        now += 0.16
        XCTAssertNotNil(coordinator.beginSwitch(currentState: ["A": 10], allowingMissionControl: true))
    }

    func testNativeSpaceChangesHaveASettlingPeriod() {
        var now: TimeInterval = 1
        let notifications = NotificationCenter()
        let coordinator = SpaceOperationCoordinator(environmentIsSafe: { true }, clock: { now }, workspaceNotificationCenter: notifications)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertNil(coordinator.begin())
        now += 0.2
        XCTAssertNotNil(coordinator.begin())
    }
}

class SpaceWindowOrderTests: XCTestCase {
    private func info(_ id: CGWindowID, level: CGWindowLevel = 0, alpha: CGFloat = 1) -> WindowInfo {
        WindowInfo(id: id, level: level, frame: CGRect(x: 100, y: 100, width: 400, height: 300),
                   pid: 42, processName: "TestApp", alpha: alpha)
    }

    func testDestinationOrderIgnoresFloatingWindowsAndOtherSpacesOrDisplays() {
        let windows = [info(1, level: 27), info(2), info(3, alpha: 0), info(101), info(4)]
        XCTAssertEqual(SpaceWindowOrder.isFrontmost(windowID: 101, in: windows,
                                                   onDestination: { $0 == 101 || $0 == 4 }), true)
        XCTAssertEqual(SpaceWindowOrder.isFrontmost(windowID: 4, in: windows,
                                                   onDestination: { $0 == 101 || $0 == 4 }), false)
    }

    func testMissingWindowOrUnreadableDestinationCannotConfirmOrder() {
        XCTAssertNil(SpaceWindowOrder.isFrontmost(windowID: 101, in: [info(2)], onDestination: { _ in true }))
        XCTAssertNil(SpaceWindowOrder.isFrontmost(windowID: 101, in: [info(2), info(101)],
                                                  onDestination: { $0 == 101 ? true : nil }))
    }

    func testWindowDescriptionsCannotReorderOrOmitTheDestinationStack() {
        let descriptions = [info(101), info(2)]
        XCTAssertEqual(SpaceWindowOrder.isFrontmost(windowID: 101, orderedIDs: [2, 101],
                                                   descriptions: descriptions, onDestination: { _ in true }), false)
        XCTAssertEqual(SpaceWindowOrder.isFrontmost(windowID: 101, orderedIDs: [101, 2],
                                                   descriptions: descriptions, onDestination: { _ in true }), true)
        XCTAssertNil(SpaceWindowOrder.isFrontmost(windowID: 101, orderedIDs: [3, 101, 2],
                                                 descriptions: descriptions, onDestination: { _ in true }))
    }
}

final class SpaceDisplayReliabilityTests: XCTestCase {
    private final class Screen: NSScreen {
        let rect: CGRect
        init(_ rect: CGRect) { self.rect = rect; super.init() }
        override var frame: CGRect { rect }
        override var visibleFrame: CGRect { rect }
        override var safeAreaInsets: NSEdgeInsets { NSEdgeInsetsZero }
        override func isEqual(_ object: Any?) -> Bool { (object as AnyObject?) === self }
        override var hash: Int { ObjectIdentifier(self).hashValue }
    }

    func testStaggeredDisplayOrderingIsDeterministicForEveryEnumeration() {
        let saved = Defaults.screensOrderedByX.value
        defer { Defaults.screensOrderedByX.value = saved }
        Defaults.screensOrderedByX.value = .yThenMinX
        let top = Screen(CGRect(x: 900, y: 600, width: 600, height: 600))
        let middle = Screen(CGRect(x: 300, y: 300, width: 600, height: 600))
        let bottom = Screen(CGRect(x: 0, y: 0, width: 600, height: 600))
        let permutations = [[top, middle, bottom], [top, bottom, middle], [middle, top, bottom],
                            [middle, bottom, top], [bottom, top, middle], [bottom, middle, top]]
        for screens in permutations {
            XCTAssertEqual(ScreenDetection().order(screens: screens).map(\.frame), [middle.frame, top.frame, bottom.frame])
        }
    }

    func testEmptyDisconnectedAndInvalidDisplayGeometryDoesNotSelectAnUnrelatedScreen() throws {
        let left = Screen(CGRect(x: 0, y: 0, width: 600, height: 400))
        let right = Screen(CGRect(x: 600, y: 0, width: 600, height: 400))
        var available: [NSScreen] = [left, right]
        let detection = ScreenDetection(screens: { available })
        XCTAssertNil(detection.screenContaining(CGRect(x: 9000, y: 9000, width: 100, height: 100), screens: available))
        XCTAssertNil(detection.screenContaining(.zero, screens: available))
        XCTAssertTrue(detection.isAvailable(right))
        available = [left]
        XCTAssertFalse(detection.isAvailable(right))
        available = [Screen(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100))]
        XCTAssertNil(detection.detectScreens(using: nil))
        available = []
        XCTAssertNil(detection.detectScreensAtCursor())
        XCTAssertEqual(CGRect(x: 1, y: 2, width: 3, height: 4).screenFlipped(primaryScreenMaxY: nil),
                       CGRect(x: 1, y: 2, width: 3, height: 4))
    }

    func testUnmatchedWindowUsesOrderedFallbackWithRealNeighbors() throws {
        let saved = Defaults.screensOrderedByX.value
        defer { Defaults.screensOrderedByX.value = saved }
        Defaults.screensOrderedByX.value = .minX
        let left = Screen(CGRect(x: -600, y: 0, width: 600, height: 400))
        let middle = Screen(CGRect(x: 0, y: 0, width: 600, height: 400))
        let right = Screen(CGRect(x: 600, y: 0, width: 600, height: 400))
        let screens = try XCTUnwrap(ScreenDetection(screens: { [right, middle, left] }).detectScreens(using: nil))
        XCTAssertTrue(screens.currentScreen === left)
        XCTAssertTrue(screens.adjacentScreens?.next === middle)
        XCTAssertTrue(screens.adjacentScreens?.prev === right)
    }

    private func display(current: Any = NSNumber(value: 10), spaces: [[String: Any]]? = nil) -> [String: Any] {
        ["Display Identifier": "A", "Current Space": ["id64": current],
         "Spaces": spaces ?? [["id64": 10, "type": 0], ["id64": 20, "type": 0]]]
    }

    func testMalformedTopologyCannotRedirectNumberedOrAdjacentCommands() {
        let invalid = [
            display(current: NSNumber(value: 10.5)), display(current: NSNumber(value: -1)),
            display(spaces: [["id64": 10, "type": 0], ["type": 0]]),
            display(spaces: [["id64": 10, "type": 0], ["id64": 10, "type": 0]]),
            display(spaces: [["id64": 10, "type": 0], ["id64": -20, "type": 0]]),
            display(spaces: [["id64": 10, "type": 0.5], ["id64": 20, "type": 0]]),
            display(spaces: [["id64": 10, "type": 0], ["id64": Double.infinity, "type": 0]])
        ]
        for raw in invalid {
            XCTAssertFalse(ManagedSpaceTopology.isValid([raw]))
            XCTAssertNil(ManagedSpaceTopology.desktop(number: 1, in: [raw]))
            XCTAssertNil(ManagedSpaceTopology.adjacent(to: [10], direction: .next, on: "A", in: [raw]))
        }
        XCTAssertFalse(ManagedSpaceTopology.isValid([display(), display()]))
    }

    func testDragFallbackRejectsAnInterveningFullScreenSpace() {
        let raw = [display(spaces: [["id64": 10, "type": 0], ["id64": 15, "type": 4], ["id64": 20, "type": 0]])]
        XCTAssertEqual(ManagedSpaceTopology.adjacent(to: [10], direction: .next, on: "A", in: raw)?.destinationID, 20)
        XCTAssertNil(ManagedSpaceTopology.adjacentForGesture(to: [10], direction: .next, on: "A", in: raw))
        XCTAssertEqual(ManagedSpaceTopology.adjacentForGesture(to: [10], direction: .next, on: "A", in: [display()])?.destinationID, 20)
    }

    func testInvalidSavedSpaceShortcutUsesSafeDefaults() throws {
        let name = "Rectangle.SpaceDisplayReliabilityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(-1, forKey: "nextSpaceSwitchKeyCode")
        defaults.set(100_000, forKey: "previousSpaceSwitchKeyCode")
        defaults.set(-1, forKey: "spaceSwitchModifierFlags")
        XCTAssertEqual(CoreGraphicsSpaceMoveEventPoster.systemShortcut(for: .next, defaults: defaults).0, 124)
        XCTAssertEqual(CoreGraphicsSpaceMoveEventPoster.systemShortcut(for: .previous, defaults: defaults).0, 123)
        XCTAssertEqual(CoreGraphicsSpaceMoveEventPoster.systemShortcut(for: .next, defaults: defaults).1, [.maskControl, .maskSecondaryFn])
    }

    func testSpecificDisplayPreservesAutoMaximizeLikeNextDisplay() {
        let saved = Defaults.autoMaximize.toCodable()
        defer { Defaults.autoMaximize.load(from: saved) }
        Defaults.autoMaximize.enabled = true
        let rect = CGRect(x: 10, y: 20, width: 300, height: 200)
        let bounds = CGRect(x: 600, y: -400, width: 1200, height: 900)
        let params = RectCalculationParameters(window: Window(id: nil, rect: rect), visibleFrameOfScreen: bounds,
                                               action: .displayTwo, lastAction: RectangleAction(action: .maximize, rect: rect))
        XCTAssertEqual(SpecificDisplayCalculation().calculateRect(params).rect, NextPrevDisplayCalculation().calculateRect(params).rect)
        XCTAssertEqual(SpecificDisplayCalculation().calculateRect(params).resultingAction, .maximize)
    }

    func testPreviousDisplayMoveIsNotReplayedAsACenterAction() throws {
        let settings: [(Default, CodableDefault)] = [
            (Defaults.attemptMatchOnNextPrevDisplay, CodableDefault(int: 1)),
            (Defaults.centerAcrossDisplays, CodableDefault(int: 1)),
            (Defaults.combinedDisplayMode, CodableDefault(int: 2)),
            (Defaults.stageSize, CodableDefault(float: 0)), (Defaults.todo, CodableDefault(int: 2)),
            (Defaults.screenEdgeGapLeft, CodableDefault(float: 0)), (Defaults.screenEdgeGapRight, CodableDefault(float: 0)),
            (Defaults.screenEdgeGapTop, CodableDefault(float: 0)), (Defaults.screenEdgeGapBottom, CodableDefault(float: 0))
        ]
        let saved = settings.map { ($0.0, $0.0.toCodable()) }
        defer { saved.forEach { $0.0.load(from: $0.1) } }
        settings.forEach { $0.0.load(from: $0.1) }
        let source = Screen(CGRect(x: 0, y: 0, width: 1000, height: 800))
        let destination = Screen(CGRect(x: 1000, y: 0, width: 1200, height: 900))
        let window = CGRect(x: 100, y: 100, width: 200, height: 200)
        let screens = UsableScreens(currentScreen: source, adjacentScreens: AdjacentScreens(prev: destination, next: destination),
                                    numScreens: 2, screensOrdered: [source, destination])
        for action in [WindowAction.nextDisplay, .displayTwo] {
            let params = WindowCalculationParameters(window: Window(id: nil, rect: window), usableScreens: screens,
                action: action, lastAction: RectangleAction(action: .nextDisplay, rect: window.screenFlipped), ignoreTodo: true)
            let calculation: WindowCalculation = action == .nextDisplay ? NextPrevDisplayCalculation() : SpecificDisplayCalculation()
            let result = try XCTUnwrap(calculation.calculate(params))
            XCTAssertEqual(result.rect, NextPrevDisplayCalculation.relativePositionedRect(window: window,
                source: source.adjustedVisibleFrame(true), destination: destination.adjustedVisibleFrame(true)))
            XCTAssertEqual(result.resultingAction, action)
        }
    }
}

class NumberedSpaceSwitcherTests: XCTestCase {
    private final class ActivationSpy: ManagedDisplaySpaceActivating {
        var isAvailable = true
        var current: UInt64 = 57
        var visible = true
        var submitted = true
        var hasDesktop = true
        var calls = [ManagedDisplaySpaceSwitch]()
        func desktop(number: Int) -> ManagedDisplaySpaceSwitch? {
            guard hasDesktop else { return nil }
            return ManagedDisplaySpaceSwitch(sourceID: current, destinationID: UInt64(900 + number), displayIdentifier: "B")
        }
        func currentSpace(on displayIdentifier: String) -> UInt64? { current }
        func destinationIsVisible(_ target: ManagedDisplaySpaceSwitch) -> Bool? { visible }
        func activate(_ target: ManagedDisplaySpaceSwitch) -> Bool {
            calls.append(target)
            if submitted { current = target.destinationID }
            return submitted
        }
    }
    private final class Scheduler {
        var actions = [() -> Void]()
        var now: TimeInterval = 0
        func schedule(_ delay: TimeInterval, _ action: @escaping () -> Void) {
            let time = now + delay
            actions.append { self.now = max(self.now, time); action() }
        }
        func next() { if !actions.isEmpty { actions.removeFirst()() } }
        func drain() {
            for _ in 0..<400 {
                if actions.isEmpty { return }
                next()
            }
            XCTFail("Desktop confirmation did not finish")
        }
    }
    private final class Input: SpacePhysicalInputMonitoring {
        var handler: (() -> Void)?
        func start(_ handler: @escaping () -> Void) { self.handler = handler }
        func stop() { handler = nil }
    }
    private func coordinator(_ safe: @escaping () -> Bool = { true }) -> SpaceOperationCoordinator {
        SpaceOperationCoordinator(environmentIsSafe: safe, workspaceNotificationCenter: NotificationCenter())
    }
    private func switcher(_ activation: ActivationSpy, _ scheduler: Scheduler,
                          coordinator: SpaceOperationCoordinator? = nil, input: Input = Input(),
                          authorized: Bool = true, mousePressed: Bool = false) -> NumberedSpaceSwitcher {
        NumberedSpaceSwitcher(activation: activation, coordinator: coordinator ?? self.coordinator(),
                              scheduler: scheduler.schedule, accessibilityAuthorized: { authorized },
                              mousePressed: { mousePressed }, inputMonitor: input, clock: { scheduler.now },
                              workspaceNotificationCenter: NotificationCenter())
    }
    func testNumberedCommandsHaveDistinctStableMetadataAndNoDefaultBindings() {
        for (index, action) in WindowAction.numberedSpaceSwitches.enumerated() {
            XCTAssertEqual(action.rawValue, 136 + index)
            XCTAssertEqual(action.desktopNumber, index + 1)
            XCTAssertEqual(action.displayName, "Switch to Desktop \(index + 1)")
            XCTAssertTrue(WindowAction.active.contains(action))
            XCTAssertFalse(action.resizes)
            XCTAssertFalse(action.isDragSnappable)
            XCTAssertFalse(action.positionCycles)
            XCTAssertEqual(action.gapsApplicable, .none)
            XCTAssertEqual(action.classification, .display)
            XCTAssertNil(action.spectacleDefault)
            XCTAssertNil(action.alternateDefault)
        }
        XCTAssertNil(WindowAction.switchNextSpace.desktopNumber)
        XCTAssertEqual(Set(WindowAction.numberedSpaceSwitches.map(\.name)).count, 9)
    }
    func testDesktopNumbersSpanDisplaysAndExcludeFullscreenSpaces() {
        let displays: [[String: Any]] = [
            ["Display Identifier": "A", "Current Space": ["id64": 99],
             "Spaces": [["id64": 10, "type": 0], ["id64": 99, "type": 4], ["id64": 57, "type": 0]]],
            ["Display Identifier": "B", "Current Space": ["id64": 901],
             "Spaces": [["id64": 900, "type": 0], ["id64": 901, "type": 0]]]
        ]
        XCTAssertEqual(ManagedSpaceTopology.desktop(number: 2, in: displays),
                       ManagedDisplaySpaceSwitch(sourceID: 99, destinationID: 57, displayIdentifier: "A"))
        XCTAssertEqual(ManagedSpaceTopology.desktop(number: 3, in: displays),
                       ManagedDisplaySpaceSwitch(sourceID: 901, destinationID: 900, displayIdentifier: "B"))
        XCTAssertNil(ManagedSpaceTopology.desktop(number: 0, in: displays))
        XCTAssertNil(ManagedSpaceTopology.desktop(number: 5, in: displays))
    }
    func testMalformedTopologyDoesNotRenumberRemainingDesktops() {
        let displays: [[String: Any]] = [
            ["Display Identifier": "A", "Current Space": ["id64": 10],
             "Spaces": [["id64": 10, "type": 0], ["type": 0], ["id64": 57, "type": 0]]]
        ]
        XCTAssertNil(ManagedSpaceTopology.desktop(number: 2, in: displays))
    }
    func testChangingOnlySpaceIDDoesNotReleaseTheOperationLock() {
        let activation = ActivationSpy(), scheduler = Scheduler(), coordinator = coordinator()
        activation.visible = false
        let manager = switcher(activation, scheduler, coordinator: coordinator)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        scheduler.next()
        XCTAssertTrue(manager.isSpaceActionInProgress)
        XCTAssertNil(coordinator.begin())
        activation.visible = true
        scheduler.next()
        scheduler.next()
        XCTAssertTrue(manager.isSpaceActionInProgress)
        scheduler.next()
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertNotNil(coordinator.begin())
    }
    func testOverlappingNumberedAndWindowMoveOperationsAreRejected() {
        let activation = ActivationSpy(), scheduler = Scheduler(), coordinator = coordinator()
        let manager = switcher(activation, scheduler, coordinator: coordinator)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceTwo)))
        XCTAssertEqual(activation.calls.count, 1)
        XCTAssertNil(coordinator.begin())
        scheduler.drain()
        XCTAssertNotNil(coordinator.begin())
        let otherOperation = coordinator.begin()
        XCTAssertNotNil(otherOperation)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceTwo)))
        XCTAssertEqual(activation.calls.count, 1)
    }
    func testUnsupportedUntrustedDraggingAndMissionControlDoNotSubmit() {
        for scenario in 0..<4 {
            let activation = ActivationSpy(), scheduler = Scheduler()
            if scenario == 0 { activation.isAvailable = false }
            let manager = switcher(activation, scheduler, coordinator: coordinator { scenario != 3 },
                                   authorized: scenario != 1, mousePressed: scenario == 2)
            XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
            XCTAssertTrue(activation.calls.isEmpty)
            XCTAssertFalse(manager.isSpaceActionInProgress)
        }
    }
    func testMissingDesktopAndAlreadyDisplayedDesktopDoNothing() {
        let activation = ActivationSpy(), scheduler = Scheduler()
        let manager = switcher(activation, scheduler)
        activation.hasDesktop = false
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        activation.hasDesktop = true
        activation.current = 901
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        XCTAssertTrue(activation.calls.isEmpty)
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertFalse(manager.execute(parameters: ExecutionParameters(.leftHalf)))
    }
    func testFailedSubmissionReleasesOperationAndInputMonitor() {
        let activation = ActivationSpy(), scheduler = Scheduler(), input = Input(), coordinator = coordinator()
        activation.submitted = false
        let manager = switcher(activation, scheduler, coordinator: coordinator, input: input)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertNil(input.handler)
        XCTAssertNotNil(coordinator.begin())
    }
    func testPartialSwitchRestoresVisibilityAndKeepsLockUntilRecoverySettles() {
        let activation = ActivationSpy(), scheduler = Scheduler(), coordinator = coordinator()
        activation.visible = false
        let manager = switcher(activation, scheduler, coordinator: coordinator)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        while activation.calls.count < 2 && scheduler.now < 1.52 { scheduler.next() }
        XCTAssertEqual(activation.calls.count, 2)
        XCTAssertEqual(activation.calls[1], activation.calls[0].reversed)
        XCTAssertTrue(manager.isSpaceActionInProgress)
        XCTAssertNil(coordinator.begin())
        activation.visible = true
        scheduler.drain()
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertNotNil(coordinator.begin())
    }
    func testPhysicalInputPreventsRollbackOfUsersSpaceChoice() {
        let activation = ActivationSpy(), scheduler = Scheduler(), input = Input()
        activation.visible = false
        let manager = switcher(activation, scheduler, input: input)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        input.handler?()
        scheduler.drain()
        XCTAssertEqual(activation.calls.count, 1)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }
    func testAnExternalSpaceChangeNeverGetsReversed() {
        let activation = ActivationSpy(), scheduler = Scheduler()
        let manager = switcher(activation, scheduler)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        activation.current = 888
        scheduler.drain()
        XCTAssertEqual(activation.calls.count, 1)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }
    func testStaleCallbackCannotCompleteANewerCommand() {
        let activation = ActivationSpy(), scheduler = Scheduler()
        let manager = switcher(activation, scheduler)
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceOne)))
        let stale = scheduler.actions[0]
        scheduler.drain()
        activation.visible = false
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(.switchSpaceTwo)))
        stale()
        XCTAssertTrue(manager.isSpaceActionInProgress)
        activation.visible = true
        scheduler.drain()
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }
}

class SpaceSwitchManagerTests: XCTestCase {
    private final class Scheduler {
        var now: TimeInterval = 1
        var actions = [(TimeInterval, () -> Void)]()
        func schedule(_ delay: TimeInterval, _ action: @escaping () -> Void) {
            actions.append((now + delay, action))
        }
        func next() {
            guard let index = actions.indices.min(by: { actions[$0].0 < actions[$1].0 }) else { return }
            let (time, action) = actions.remove(at: index)
            now = max(now, time)
            action()
        }
        func drain(file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<1000 {
                if actions.isEmpty { return }
                next()
            }
            XCTFail("Space switch burst did not finish", file: file, line: line)
        }
    }
    private final class Input: SpacePhysicalInputMonitoring {
        var handler: (() -> Void)?
        func start(_ handler: @escaping () -> Void) { self.handler = handler }
        func stop() { handler = nil }
    }
    private final class Fixture {
        let scheduler = Scheduler()
        let notifications = NotificationCenter()
        let input = Input(), directInput = Input(), gestureInput = Input()
        var safe = true
        var missionControl = false
        var authorized = true
        var mousePressed = false
        var selectedDisplay = "A"
        var current: [String: UInt64] = ["A": 10, "B": 90]
        var order: [(String, [(UInt64, Int)])] = [("A", [(10, 0), (20, 0), (30, 0)]), ("B", [(90, 0), (100, 0)])]
        var malformed = false
        var available = true
        var visible: Bool? = true
        var accepts = true
        var onRejection: (() -> Void)?
        var topologyReads = 0
        var screenLookups = 0
        var visibilityReads = 0
        var visibilityCost: TimeInterval = 0
        var updateImmediately = true
        var notifyOnActivation = false
        var calls = [ManagedDisplaySpaceSwitch]()
        var phases = [SpaceGesturePhase]()
        var screen: NSScreen? // Direct tests never warp the real pointer.
        lazy var coordinator = SpaceOperationCoordinator(environmentIsSafe: { [unowned self] in self.safe && !self.missionControl },
                                                          clock: { [unowned self] in self.scheduler.now },
                                                          workspaceNotificationCenter: notifications)
        lazy var activation = Activation(self)
        lazy var poster = Poster(self)
        var raw: [[String: Any]] {
            order.map { identifier, spaces in
                ["Display Identifier": identifier, "Current Space": ["id64": current[identifier] ?? 0],
                 "Spaces": spaces.map { id, type -> [String: Any] in
                     malformed && id == 20 ? ["type": type] : ["id64": id, "type": type]
                 }]
            }
        }
        func makeManager() -> SpaceSwitchManager {
            SpaceSwitchManager(activation: activation, coordinator: coordinator,
                               topologyProvider: { [unowned self] in
                                   self.topologyReads += 1
                                   return self.raw
                               },
                               displayProvider: { [unowned self] _ in self.selectedDisplay },
                               screenProvider: { [unowned self] _ in
                                   self.screenLookups += 1
                                   return self.screen
                               },
                               scheduler: scheduler.schedule, clock: { [unowned self] in self.scheduler.now },
                               accessibilityAuthorized: { [unowned self] in self.authorized },
                               mousePressed: { [unowned self] in self.mousePressed },
                               inputMonitor: input, directInputMonitor: directInput, gestureInputMonitor: gestureInput,
                               eventPoster: poster, workspaceNotificationCenter: notifications,
                               missionControlActive: { [unowned self] in self.missionControl })
        }
        func notify() { notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }
    }
    private final class Activation: ManagedDisplaySpaceActivating {
        unowned let fixture: Fixture
        init(_ fixture: Fixture) { self.fixture = fixture }
        var isAvailable: Bool { fixture.available }
        func desktop(number: Int) -> ManagedDisplaySpaceSwitch? { ManagedSpaceTopology.desktop(number: number, in: fixture.raw) }
        func currentSpace(on displayIdentifier: String) -> UInt64? { fixture.current[displayIdentifier] }
        func destinationIsVisible(_ target: ManagedDisplaySpaceSwitch) -> Bool? {
            fixture.visibilityReads += 1
            fixture.scheduler.now += fixture.visibilityCost
            return fixture.visible
        }
        func activate(_ target: ManagedDisplaySpaceSwitch) -> Bool {
            fixture.calls.append(target)
            if fixture.accepts && fixture.updateImmediately { fixture.current[target.displayIdentifier] = target.destinationID }
            if !fixture.accepts { fixture.onRejection?() }
            if fixture.notifyOnActivation { fixture.notify() }
            return fixture.accepts
        }
    }
    private final class Poster: DisplaySpaceSwitchEventPosting {
        unowned let fixture: Fixture
        var direction: SpaceDirection = .next
        init(_ fixture: Fixture) { self.fixture = fixture }
        var accessibilityAuthorized: Bool { fixture.authorized }
        let phaseDelay: TimeInterval = 0.01
        func prepare(direction: SpaceDirection) -> Bool { self.direction = direction; return true }
        func post(_ phase: SpaceGesturePhase) -> Bool {
            fixture.phases.append(phase)
            if phase == .ended, let spaces = fixture.order.first(where: { $0.0 == fixture.selectedDisplay })?.1,
               let index = spaces.firstIndex(where: { $0.0 == fixture.current[fixture.selectedDisplay] }) {
                let next = index + (direction == .next ? 1 : -1)
                if spaces.indices.contains(next) { fixture.current[fixture.selectedDisplay] = spaces[next].0 }
            }
            return true
        }
        func discardPreparedEvents() {}
    }
    private func press(_ manager: SpaceSwitchManager, _ action: WindowAction = .switchNextSpace) {
        XCTAssertTrue(manager.execute(parameters: ExecutionParameters(action)))
    }
    private func cursorScreen() throws -> NSScreen {
        let point = try XCTUnwrap(CGEvent(source: nil)?.location)
        return try XCTUnwrap(NSScreen.screens.first(where: { $0.frame.screenFlipped.contains(point) }))
    }

    func testRapidRelativePressesCoalesceToOneBoundedDestination() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        let reads = f.topologyReads
        for _ in 0..<100 { press(manager) }
        XCTAssertEqual(f.topologyReads - reads, 0)
        XCTAssertEqual(f.screenLookups, 0)
        XCTAssertEqual(f.calls.map(\.destinationID), [20])
        XCTAssertNil(f.coordinator.begin())
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 30])
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertTrue(f.phases.isEmpty)
        XCTAssertEqual(f.scheduler.now - 1, 0.04, accuracy: 0.000001)
        XCTAssertEqual(f.visibilityReads, 6)
    }

    func testVisibilityReadsCountTowardSampleSpacing() {
        let f = Fixture(), manager = f.makeManager()
        f.visibilityCost = 0.004
        press(manager, .switchSpaceTwo)
        press(manager, .switchSpaceThree)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 30])
        XCTAssertEqual(f.visibilityReads, 6)
        XCTAssertEqual(f.scheduler.now - 1, 0.048, accuracy: 0.000001)
    }

    func testBoundaryIsClampedForEachPressBeforeReversal() {
        let f = Fixture()
        f.current["A"] = 20
        let manager = f.makeManager()
        press(manager) // Commit arrival at the last desktop.
        press(manager) // Clamp here; do not retain an impossible extra step.
        press(manager, .switchPrevSpace)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [30, 20])
    }

    func testReverseBackToInFlightDestinationDoesNotSubmitExtraSwitch() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        press(manager)
        press(manager, .switchPrevSpace)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20])
    }

    func testDelayedCurrentIDsDoNotLoseOrOvershootIntent() {
        let f = Fixture()
        f.updateImmediately = false
        let manager = f.makeManager()
        press(manager)
        press(manager)
        press(manager)
        XCTAssertEqual(f.current["A"], 10)
        f.current["A"] = 20
        f.updateImmediately = true
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.sourceID), [10, 20])
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 30])
    }

    func testLatestNumberedRequestReplacesPendingDestination() {
        let f = Fixture(), manager = f.makeManager()
        press(manager, .switchSpaceTwo)
        let reads = f.topologyReads
        for _ in 0..<100 { press(manager, .switchSpaceThree) }
        press(manager, .switchSpaceOne)
        XCTAssertEqual(f.topologyReads - reads, 0)
        XCTAssertEqual(f.screenLookups, 0)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 10])
    }

    func testPendingDestinationsAreIndependentAndCaptureTheirDisplays() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        f.selectedDisplay = "B"
        press(manager)
        f.selectedDisplay = "A"
        press(manager)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.displayIdentifier), ["A", "B", "A"])
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 100, 30])
    }

    func testPressDuringSecondDisplaySwitchAdvancesFromLastVerifiedSpace() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        f.selectedDisplay = "B"
        press(manager)
        for _ in 0..<10 where f.calls.count < 2 { f.scheduler.next() }
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 100])
        f.selectedDisplay = "A"
        press(manager)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 100, 30])
    }

    func testQueuedPressCannotUseStaleLayoutAfterSilentSpaceReorder() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        f.order[0].1.swapAt(0, 2)
        press(manager, .switchSpaceThree)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20])
        XCTAssertFalse(f.coordinator.isOperationInProgress)
    }

    func testVerifiedSwitchesAndQueuedHandoffsAvoidOwnNotificationCooldown() {
        let f = Fixture()
        f.notifyOnActivation = true
        let manager = f.makeManager()
        press(manager)
        press(manager)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 30])
        XCTAssertEqual(f.scheduler.now - 1, 0.04, accuracy: 0.000001) // Notification supplies first sample.
        XCTAssertNil(f.coordinator.begin()) // Moves still observe the quiet period.
        press(manager, .switchPrevSpace) // Fresh burst within that same period.
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 30, 20])
    }

    func testNativeSpaceNotificationStillBlocksANewBurst() {
        let f = Fixture(), manager = f.makeManager()
        f.notify()
        press(manager)
        XCTAssertTrue(f.calls.isEmpty)
        f.scheduler.now += 0.16
        press(manager)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.count, 1)
    }

    func testPhysicalInputCancelsPendingIntentWithoutReversingUsersChoice() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        press(manager)
        f.input.handler?()
        XCTAssertTrue(manager.isSpaceActionInProgress)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20])
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testPhysicalInputAfterCompletionInvalidatesFastPath() {
        let f = Fixture()
        f.notifyOnActivation = true
        let manager = f.makeManager()
        press(manager)
        f.scheduler.drain()
        f.input.handler?()
        press(manager)
        XCTAssertEqual(f.calls.count, 1)
        f.scheduler.now += 0.16
        press(manager)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.count, 2)
    }

    func testExternalChangeOnAnotherDisplayCancelsPendingSwitchesAndRollback() {
        let f = Fixture()
        f.visible = false
        let manager = f.makeManager()
        press(manager)
        press(manager)
        f.current["B"] = 100
        f.notify()
        f.scheduler.drain()
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testExternalNotificationAtDeadlineCannotStartRecoveryBeforeParentObserverRuns() {
        let f = Fixture()
        f.visible = false
        let manager = f.makeManager()
        press(manager)
        press(manager)
        f.scheduler.now += 1.51
        f.current["B"] = 100
        f.notify() // Child observers were registered before the burst controller.
        f.scheduler.drain()
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testUnexpectedDestinationNeverAdvancesQueueOrGetsReversed() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        press(manager)
        f.current["A"] = 30
        f.scheduler.drain()
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testDisplayReorderingCancelsQueuedNumberedDestination() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        press(manager, .switchSpaceFive)
        f.order.reverse()
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20])
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testTopologyReorderingAndRemovalCancelTheBurst() {
        for remove in [false, true] {
            let f = Fixture(), manager = f.makeManager()
            press(manager)
            press(manager)
            if remove { f.order[0].1.removeLast() } else { f.order[0].1.swapAt(0, 2) }
            f.notify()
            f.scheduler.drain()
            XCTAssertEqual(f.calls.count, 1)
            XCTAssertFalse(manager.isSpaceActionInProgress)
        }
    }

    func testWindowMoveLeasePreventsStartingOrDeferringSwitches() throws {
        let f = Fixture(), manager = f.makeManager()
        let move = try XCTUnwrap(f.coordinator.begin())
        press(manager)
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertFalse(manager.isSpaceActionInProgress)
        withExtendedLifetime(move) {}
    }

    func testUnsafeEnvironmentDraggingAndMalformedTopologyDoNotSubmit() {
        for scenario in 0..<4 {
            let f = Fixture()
            f.safe = scenario != 0
            f.mousePressed = scenario == 1
            f.malformed = scenario == 2
            f.authorized = scenario != 3
            let manager = f.makeManager()
            press(manager)
            XCTAssertTrue(f.calls.isEmpty)
            XCTAssertFalse(manager.isSpaceActionInProgress)
        }
    }

    func testMissionControlDuringSwitchDropsPendingIntent() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        press(manager)
        f.missionControl = true
        f.scheduler.drain()
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testRelativeCommandsUseDockGesturesInMissionControlInBothDirections() throws {
        for (action, source, destination) in [(WindowAction.switchNextSpace, UInt64(10), UInt64(20)),
                                              (.switchPrevSpace, UInt64(20), UInt64(10))] {
            let f = Fixture()
            f.missionControl = true
            f.visible = false // The overview can keep windows from other desktops visible.
            f.current["A"] = source
            f.screen = try cursorScreen()
            let manager = f.makeManager()
            press(manager, action)
            XCTAssertTrue(manager.isSpaceActionInProgress)
            XCTAssertTrue(f.calls.isEmpty, "Overview navigation must not submit direct Show/Hide operations")
            f.scheduler.drain()
            XCTAssertEqual(f.phases, [.began, .changed, .ended])
            XCTAssertEqual(f.current["A"], destination)
            XCTAssertFalse(manager.isSpaceActionInProgress)
            XCTAssertNil(f.coordinator.begin(), "Window moves remain blocked after the switch")
        }
    }

    func testMissionControlRelativeBurstsCoalesceAndClampAtSpaceBoundaries() throws {
        let f = Fixture()
        f.missionControl = true
        f.screen = try cursorScreen()
        let manager = f.makeManager()
        press(manager)
        for _ in 0..<100 { press(manager) }
        f.scheduler.drain()
        XCTAssertEqual(f.current["A"], 30)
        XCTAssertEqual(f.phases, [.began, .changed, .ended, .began, .changed, .ended])
        press(manager) // Already at the last Space.
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertEqual(f.phases.count, 6)
        press(manager, .switchPrevSpace)
        f.scheduler.drain()
        XCTAssertEqual(f.current["A"], 20)
        XCTAssertEqual(f.phases.count, 9)
        XCTAssertTrue(f.calls.isEmpty)
    }

    func testMissionControlNavigationIncludesFullScreenSpaces() throws {
        let f = Fixture()
        f.missionControl = true
        f.order[0].1[1] = (20, 4)
        f.screen = try cursorScreen()
        let manager = f.makeManager()
        press(manager)
        f.scheduler.drain()
        press(manager)
        f.scheduler.drain()
        XCTAssertEqual(f.current["A"], 30)
        XCTAssertEqual(f.phases.count, 6)
        XCTAssertTrue(f.calls.isEmpty)
    }

    func testMissionControlDoesNotEnableNumberedSwitchesOrWindowMoves() {
        let f = Fixture()
        f.missionControl = true
        let manager = f.makeManager()
        press(manager, .switchSpaceTwo)
        XCTAssertFalse(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertNil(f.coordinator.begin())
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertTrue(f.phases.isEmpty)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testMissionControlNavigationStillRejectsDraggingAndMissingPermission() throws {
        for dragging in [true, false] {
            let f = Fixture()
            f.missionControl = true
            f.mousePressed = dragging
            f.authorized = dragging
            f.screen = try cursorScreen()
            let manager = f.makeManager()
            press(manager)
            XCTAssertTrue(f.calls.isEmpty)
            XCTAssertTrue(f.phases.isEmpty)
            XCTAssertFalse(manager.isSpaceActionInProgress)
        }
    }

    func testMissionControlCannotBorrowAnExistingWindowMoveLease() throws {
        let f = Fixture()
        let move = try XCTUnwrap(f.coordinator.begin())
        f.missionControl = true
        f.screen = try cursorScreen()
        let manager = f.makeManager()
        press(manager)
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertTrue(f.phases.isEmpty)
        XCTAssertFalse(manager.isSpaceActionInProgress)
        withExtendedLifetime(move) {}
    }

    func testSleepStillCancelsQueuedMissionControlNavigation() throws {
        let f = Fixture()
        f.missionControl = true
        f.screen = try cursorScreen()
        let manager = f.makeManager()
        press(manager)
        press(manager)
        f.notifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        f.scheduler.drain()
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertEqual(f.phases, [.began, .ended])
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testUnsupportedDirectAPIUsesPacedGesturesWithVerifiedHandoffs() throws {
        let f = Fixture()
        f.available = false
        f.visible = nil // Older systems can lack the visibility reader too.
        f.screen = try cursorScreen()
        let manager = f.makeManager()
        press(manager)
        press(manager)
        f.scheduler.drain()
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertEqual(f.phases, [.began, .changed, .ended, .began, .changed, .ended])
        XCTAssertEqual(f.current["A"], 30)
        XCTAssertEqual(f.scheduler.now - 1, 0.08, accuracy: 0.000001)
        XCTAssertEqual(f.visibilityReads, 6)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testRejectedRelativeSubmissionUsesVerifiedGesturesForTheRemainingDistance() throws {
        let f = Fixture()
        f.screen = try cursorScreen()
        f.order[0].1.append((40, 0))
        let manager = f.makeManager()
        press(manager)
        press(manager)
        press(manager)
        f.accepts = false // The coalesced jump from 20 to 40 cannot be submitted.
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 40])
        XCTAssertEqual(f.phases, [.began, .changed, .ended, .began, .changed, .ended])
        XCTAssertEqual(f.current["A"], 40)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testRejectedSwitchDoesNotSwipeAfterLosingTheSourceOrForNumberedCommands() throws {
        for numbered in [true, false] {
            let f = Fixture()
            f.screen = try cursorScreen()
            f.accepts = false
            if !numbered { f.onRejection = { [unowned f] in f.current["A"] = 20 } }
            let manager = f.makeManager()
            press(manager, numbered ? .switchSpaceThree : .switchNextSpace)
            f.scheduler.drain()
            XCTAssertEqual(f.calls.count, 1)
            XCTAssertTrue(f.phases.isEmpty)
            XCTAssertFalse(manager.isSpaceActionInProgress)
        }
    }

    func testRejectedRelativeSwitchDoesNotSwipeOnARemappedScreen() throws {
        let f = Fixture()
        f.screen = try cursorScreen()
        f.accepts = false
        f.onRejection = { [unowned f] in f.selectedDisplay = "B" }
        let manager = f.makeManager()
        press(manager)
        f.scheduler.drain()
        XCTAssertTrue(f.phases.isEmpty)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testAcceptedButUnconfirmedSubmissionNeverTriggersAGestureRetry() throws {
        let f = Fixture()
        f.screen = try cursorScreen()
        f.updateImmediately = false
        let manager = f.makeManager()
        press(manager)
        press(manager)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertTrue(f.phases.isEmpty)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testRelativeCommandsSwitchDirectlyIntoAndOutOfFullScreenInBothDirections() {
        let f = Fixture()
        f.order[0].1[1] = (20, 4)
        let manager = f.makeManager()
        for action in [WindowAction.switchNextSpace, .switchNextSpace, .switchPrevSpace, .switchPrevSpace] {
            press(manager, action)
            f.scheduler.drain()
        }
        XCTAssertEqual(f.calls.map(\.sourceID), [10, 20, 30, 20])
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 30, 20, 10])
        XCTAssertEqual(f.current["A"], 10)
        XCTAssertTrue(f.phases.isEmpty)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testFullScreenRelativeTransitionsUseGesturesWhenDirectAPIIsUnavailable() throws {
        let f = Fixture()
        f.available = false
        f.order[0].1[1] = (20, 4)
        f.screen = try cursorScreen()
        let manager = f.makeManager()
        press(manager)
        f.scheduler.drain()
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertEqual(f.phases, [.began, .changed, .ended])
        XCTAssertEqual(f.current["A"], 20)
        press(manager, .switchPrevSpace)
        f.scheduler.drain()
        XCTAssertEqual(f.phases, [.began, .changed, .ended, .began, .changed, .ended])
        XCTAssertEqual(f.current["A"], 10)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testNumberedSwitchFromFullScreenUsesVerifiedGestureSteps() throws {
        let f = Fixture()
        f.order[0].1[1] = (20, 4)
        f.current["A"] = 20
        f.screen = try cursorScreen()
        let manager = f.makeManager()
        press(manager, .switchSpaceOne)
        f.scheduler.drain()
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertEqual(f.phases, [.began, .changed, .ended])
        XCTAssertEqual(f.current["A"], 10)
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testNumberedUnavailableMissingAndAlreadyCurrentRequestsDoNothing() {
        let f = Fixture(), manager = f.makeManager()
        press(manager, .switchSpaceOne)
        press(manager, .switchSpaceNine)
        f.available = false
        press(manager, .switchSpaceTwo)
        XCTAssertTrue(f.calls.isEmpty)
        XCTAssertTrue(f.phases.isEmpty)
        XCTAssertFalse(manager.execute(parameters: ExecutionParameters(.nextSpace)))
        XCTAssertFalse(manager.execute(parameters: ExecutionParameters(.leftHalf)))
    }

    func testNotificationStormCannotReplaceTimeSeparatedVisibilitySamples() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        for _ in 0..<30 { f.notify() }
        XCTAssertTrue(manager.isSpaceActionInProgress)
        f.scheduler.next()
        XCTAssertTrue(manager.isSpaceActionInProgress)
        f.scheduler.drain()
        XCTAssertFalse(manager.isSpaceActionInProgress)
        XCTAssertEqual(f.visibilityReads, 3)
        XCTAssertEqual(f.scheduler.now - 1, 0.02, accuracy: 0.000001)
    }

    func testVisibilityFailureRetainsElapsedDeadlineAndRecoveryLock() {
        let f = Fixture()
        f.visible = false
        f.notifyOnActivation = true // Including a notification during recovery submission.
        let manager = f.makeManager()
        press(manager)
        press(manager)
        while f.scheduler.now < 1.4 { f.scheduler.next() }
        XCTAssertEqual(f.calls.count, 1)
        XCTAssertTrue(manager.isSpaceActionInProgress)
        while f.calls.count < 2 { f.scheduler.next() }
        XCTAssertEqual(f.calls[1], f.calls[0].reversed)
        XCTAssertNil(f.coordinator.begin())
        f.visible = true
        f.scheduler.drain()
        XCTAssertEqual(f.calls.count, 2) // Pending intent was dropped after recovery.
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testUnknownVisibilityNeitherRollsBackNorAdvancesTheQueue() {
        let f = Fixture(), manager = f.makeManager()
        f.visible = nil
        press(manager, .switchSpaceTwo)
        press(manager, .switchSpaceThree)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20])
        XCTAssertFalse(f.coordinator.isOperationInProgress)
    }

    func testLateVisibleDestinationGetsTimeToFinishVerificationBeforeHandoff() {
        let f = Fixture(), manager = f.makeManager()
        f.visible = false
        press(manager)
        press(manager)
        f.scheduler.next()
        f.scheduler.now += 1.5
        f.visible = true
        f.notify()
        XCTAssertEqual(f.calls.map(\.destinationID), [20])
        XCTAssertTrue(f.coordinator.isOperationInProgress)
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 30])
        XCTAssertFalse(f.coordinator.isOperationInProgress)
    }

    func testDelayedInputFromAPreviousBurstDoesNotCancelNewIntent() throws {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        let oldInput = try XCTUnwrap(f.input.handler)
        let oldDirectInput = try XCTUnwrap(f.directInput.handler)
        f.scheduler.drain()
        press(manager)
        press(manager, .switchPrevSpace)
        oldInput()
        oldDirectInput()
        f.scheduler.drain()
        XCTAssertEqual(f.calls.map(\.destinationID), [20, 30, 20])
    }

    func testStalePollCannotCompleteANewerBurst() {
        let f = Fixture(), manager = f.makeManager()
        press(manager)
        let stale = f.scheduler.actions[0].1
        f.scheduler.drain()
        f.visible = false
        press(manager)
        stale()
        XCTAssertTrue(manager.isSpaceActionInProgress)
        f.visible = true
        f.scheduler.drain()
        XCTAssertFalse(manager.isSpaceActionInProgress)
    }

    func testOnlyMatchingSwitchKeyDownsAreRepeatIntent() throws {
        let policy = SpaceSwitchShortcutPolicy()
        policy.shortcuts = [SpaceSwitchShortcutPolicy.Shortcut(keyCode: 124, modifiers: [.control, .option])]
        func event(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags, _ type: NSEvent.EventType = .keyDown) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                          windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                          isARepeat: true, keyCode: code))
        }
        XCTAssertTrue(policy.matches(try event(124, [.control, .option])))
        XCTAssertTrue(policy.matches(try event(124, [.control, .option, .capsLock, .numericPad, .function])))
        XCTAssertFalse(policy.matches(try event(124, [.control, .option, .shift])))
        XCTAssertFalse(policy.matches(try event(123, [.control, .option])))
        XCTAssertFalse(policy.matches(try event(124, [.control, .option], .keyUp)))
        policy.shortcuts.removeAll()
        XCTAssertFalse(policy.matches(try event(124, [.control, .option])))
    }
}
