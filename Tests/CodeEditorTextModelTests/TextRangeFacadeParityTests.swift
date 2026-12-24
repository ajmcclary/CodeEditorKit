@testable import CodeEditorTextModel
import Foundation
import XCTest

/// Checks that the public facade and the internal focused types agree where
/// being in bounds and being convertible to a Swift string range differ.
final class TextRangeFacadeParityTests: XCTestCase {
    /// UTF-16 layout: `a` at 0, the emoji at 1–2, `e` at 3, the combining accent at 4.
    private let text = "a😀e\u{301}"

    func testRangesThatSplitACharacterAreInBoundsButNotConvertible() {
        let emoji = NSRange(location: 1, length: 2)
        let accented = NSRange(location: 3, length: 2)
        let cases: [(split: NSRange, aligned: NSRange)] = [
            (NSRange(location: 1, length: 1), emoji), // High surrogate only.
            (NSRange(location: 2, length: 1), emoji), // Low surrogate only.
            (NSRange(location: 2, length: 0), emoji), // Caret between surrogates.
            (NSRange(location: 4, length: 1), accented) // Combining accent only.
        ]

        for (split, aligned) in cases {
            assertInBounds(split)

            XCTAssertNil(TextRangeUtilities.convert(split, in: text), "\(split)")
            XCTAssertNil(UTF16RangeConverter.convert(split, in: text), "\(split)")

            XCTAssertEqual(TextRangeUtilities.characterAlignedRange(split, in: text), aligned, "\(split)")
            XCTAssertEqual(UTF16RangeConverter.characterAlignedRange(split, in: text), aligned, "\(split)")
        }
    }

    func testEmptyEndOfDocumentRangeIsInBoundsAndConvertible() {
        let caret = NSRange(location: 5, length: 0)
        let end = text.endIndex..<text.endIndex

        assertInBounds(caret)
        XCTAssertEqual(TextRangeUtilities.convert(caret, in: text), end)
        XCTAssertEqual(UTF16RangeConverter.convert(caret, in: text), end)
        XCTAssertEqual(TextRangeUtilities.characterAlignedRange(caret, in: text), caret)
        XCTAssertEqual(UTF16RangeConverter.characterAlignedRange(caret, in: text), caret)
    }

    func testRangePastEndOfDocumentIsRejectedAndClampsToTheEnd() {
        let pastEnd = NSRange(location: 6, length: 0)
        let caret = NSRange(location: 5, length: 0)

        XCTAssertFalse(TextRangeUtilities.isValid(pastEnd, in: text))
        XCTAssertFalse(RangeValidationPolicy.isValid(pastEnd, in: text))
        XCTAssertNil(TextRangeUtilities.convert(pastEnd, in: text))
        XCTAssertNil(UTF16RangeConverter.convert(pastEnd, in: text))
        XCTAssertEqual(TextRangeUtilities.clamp(pastEnd, to: text), caret)
        XCTAssertEqual(RangeValidationPolicy.clamp(pastEnd, to: text), caret)

        guard case .invalid(reason: .invalidLocation(location: 6, textLength: 5)) =
            TextRangeUtilities.validateRange(pastEnd, in: text)
        else {
            XCTFail("Facade should report an invalid location")
            return
        }
        guard case .invalid(reason: .invalidLocation(location: 6, textLength: 5)) =
            RangeValidationPolicy.validateRange(pastEnd, in: text)
        else {
            XCTFail("Focused policy should report an invalid location")
            return
        }
    }

    private func assertInBounds(_ range: NSRange, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TextRangeUtilities.isValid(range, in: text), "\(range)", file: file, line: line)
        XCTAssertTrue(RangeValidationPolicy.isValid(range, in: text), "\(range)", file: file, line: line)
        XCTAssertEqual(TextRangeUtilities.clamp(range, to: text), range, file: file, line: line)
        XCTAssertEqual(RangeValidationPolicy.clamp(range, to: text), range, file: file, line: line)

        guard case .valid = TextRangeUtilities.validateRange(range, in: text) else {
            XCTFail("Facade should accept \(range)", file: file, line: line)
            return
        }
        guard case .valid = RangeValidationPolicy.validateRange(range, in: text) else {
            XCTFail("Focused policy should accept \(range)", file: file, line: line)
            return
        }
    }
}
