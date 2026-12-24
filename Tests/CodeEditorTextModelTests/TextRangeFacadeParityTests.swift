@testable import CodeEditorTextModel
import Foundation
import XCTest

/// Checks that the public facade and the internal focused types agree on ranges
/// that split a character and on ranges at or past the end of the text.
final class TextRangeFacadeParityTests: XCTestCase {
    /// UTF-16 layout: `a` at 0, the emoji at 1–2, `e` at 3, the combining accent at 4.
    private let text = "a😀e\u{301}"

    /// Foundation implementations disagree on whether a range that splits a
    /// character converts, so this checks that both paths agree with each other
    /// and doesn't expect a particular conversion.
    func testRangesThatSplitACharacterAreInBoundsAndPathsAgree() throws {
        let splits = [
            NSRange(location: 1, length: 1), // High surrogate only.
            NSRange(location: 2, length: 1), // Low surrogate only.
            NSRange(location: 2, length: 0), // Caret between surrogates.
            NSRange(location: 4, length: 1) // Combining accent only.
        ]

        for split in splits {
            assertInBounds(split)
            XCTAssertEqual(
                TextRangeUtilities.convert(split, in: text),
                UTF16RangeConverter.convert(split, in: text),
                "\(split)"
            )

            let expanded = try XCTUnwrap(TextRangeUtilities.characterAlignedRange(split, in: text))
            XCTAssertEqual(expanded, UTF16RangeConverter.characterAlignedRange(split, in: text), "\(split)")
            XCTAssertLessThanOrEqual(expanded.location, split.location, "\(split)")
            XCTAssertGreaterThanOrEqual(NSMaxRange(expanded), NSMaxRange(split), "\(split)")
            XCTAssertNotNil(TextRangeUtilities.convert(expanded, in: text), "\(split)")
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
        XCTAssertNil(TextRangeUtilities.convert(NSRange(location: NSNotFound, length: 0), in: text))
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
