#if canImport(AppKit)
import AppKit
import CodeEditorCommon
import CodeEditorTextModel
#else
import Foundation
#endif
import XCTest

final class TextRangeUtilitiesRegressionTests: XCTestCase {
    func testUTF16RangesHandleEmojiZWJAndComposedCharacters() throws {
        let family = "👨‍👩‍👧‍👦"
        let composed = "e\u{301}"
        let text = "a\(family) caf\(composed)\nnext 😀 word"

        let familyRange = NSRange(try XCTUnwrap(text.range(of: family)), in: text)
        let composedRange = NSRange(try XCTUnwrap(text.range(of: composed)), in: text)

        XCTAssertEqual(TextRangeUtilities.utf16Length(of: family), family.utf16.count)
        XCTAssertEqual(TextRangeUtilities.substring(inUTF16Range: familyRange, from: text), family)
        XCTAssertEqual(TextRangeUtilities.substring(inUTF16Range: composedRange, from: text), composed)
        XCTAssertTrue(TextRangeUtilities.isValid(familyRange, in: text))
        XCTAssertTrue(TextRangeUtilities.isValid(composedRange, in: text))
    }

    /// Mirrors the "Unicode Ranges" example in README.md. Keep the two in sync.
    func testReadmeUnicodeRangesExample() throws {
        let text = "a😀e\u{301}"
        let emoji = try XCTUnwrap(text.range(of: "😀"))
        let accented = try XCTUnwrap(text.range(of: "e\u{301}"))

        XCTAssertEqual(text.count, 3)
        XCTAssertEqual(TextRangeUtilities.convert(emoji, in: text), NSRange(location: 1, length: 2))
        XCTAssertEqual(TextRangeUtilities.convert(accented, in: text), NSRange(location: 3, length: 2))

        let split = NSRange(location: 2, length: 1)
        XCTAssertTrue(TextRangeUtilities.isValid(split, in: text))
        let index = text.utf16.index(text.startIndex, offsetBy: split.location)
        XCTAssertEqual(
            TextRangeUtilities.convert(text.rangeOfComposedCharacterSequence(at: index), in: text),
            NSRange(location: 1, length: 2)
        )

        let caret = NSRange(location: TextRangeUtilities.utf16Length(of: text), length: 0)
        XCTAssertEqual(caret, NSRange(location: 5, length: 0))
        XCTAssertEqual(TextRangeUtilities.substring(inUTF16Range: caret, from: text), "")
    }

    func testLineNumberCountsCRLFLineBreaks() {
        let text = "one\r\ntwo\r\nthree"

        XCTAssertEqual(TextRangeUtilities.lineNumber(for: 0, in: text), 0)
        XCTAssertEqual(TextRangeUtilities.lineNumber(for: 5, in: text), 1)
        XCTAssertEqual(TextRangeUtilities.lineNumber(for: 10, in: text), 2)
        XCTAssertEqual(TextRangeUtilities.lineNumber(for: text.utf16.count, in: text), 2)
    }

    func testLineLookupAndFullDocumentRangesUseUTF16Offsets() {
        let firstLine = "a👨‍👩‍👧‍👦 cafe\u{301}"
        let secondLine = "next 😀 word"
        let text = "\(firstLine)\n\(secondLine)"
        let secondLineOffset = TextRangeUtilities.utf16Length(of: firstLine) + 1

        XCTAssertEqual(TextRangeUtilities.fullRange(in: text), NSRange(location: 0, length: text.utf16.count))
        XCTAssertEqual(TextRangeUtilities.lineNumber(for: secondLineOffset, in: text), 1)
        XCTAssertEqual(
            TextRangeUtilities.lineRange(containing: secondLineOffset + 3, in: text),
            NSRange(location: secondLineOffset, length: TextRangeUtilities.utf16Length(of: secondLine))
        )
        XCTAssertEqual(TextRangeUtilities.startOfLine(1, in: text), secondLineOffset)
    }

    func testWordRangeUsesUTF16Offsets() throws {
        let text = "😀 alpha_beta"
        let wordRange = NSRange(try XCTUnwrap(text.range(of: "alpha_beta")), in: text)
        let offsetInsideWord = wordRange.location + 5

        XCTAssertEqual(TextRangeUtilities.wordRange(at: offsetInsideWord, in: text), wordRange)
    }

    func testCharacterAlignedRangeExpandsSplitCharacters() {
        let family = "👨‍👩‍👧‍👦"
        let familyLength = family.utf16.count
        let cases: [(name: String, text: String, range: NSRange, expected: NSRange)] = [
            ("high surrogate", "a😀b", NSRange(location: 1, length: 1), NSRange(location: 1, length: 2)),
            ("low surrogate", "a😀b", NSRange(location: 2, length: 1), NSRange(location: 1, length: 2)),
            ("caret between surrogates", "a😀b", NSRange(location: 2, length: 0), NSRange(location: 1, length: 2)),
            ("base without its mark", "ae\u{301}b", NSRange(location: 1, length: 1), NSRange(location: 1, length: 2)),
            ("mark without its base", "ae\u{301}b", NSRange(location: 2, length: 1), NSRange(location: 1, length: 2)),
            ("first scalar of a ZWJ emoji", "a\(family)b", NSRange(location: 1, length: 2), NSRange(location: 1, length: familyLength)),
            ("middle of a ZWJ emoji", "a\(family)b", NSRange(location: 4, length: 2), NSRange(location: 1, length: familyLength)),
            ("second half of a flag", "a🇺🇸b", NSRange(location: 3, length: 2), NSRange(location: 1, length: 4)),
            ("both ends split", "😀a😀", NSRange(location: 1, length: 3), NSRange(location: 0, length: 5))
        ]

        for (name, text, range, expected) in cases {
            XCTAssertEqual(TextRangeUtilities.characterAlignedRange(range, in: text), expected, name)
        }
    }

    func testCharacterAlignedRangeKeepsAlignedRangesAndClampsToTheText() {
        let text = "a😀e\u{301}"
        let unchanged = [
            NSRange(location: 0, length: 0),
            NSRange(location: 1, length: 0),
            NSRange(location: 1, length: 2),
            NSRange(location: 3, length: 2),
            NSRange(location: 0, length: 5),
            NSRange(location: 5, length: 0)
        ]

        for range in unchanged {
            XCTAssertEqual(TextRangeUtilities.characterAlignedRange(range, in: text), range, "\(range)")
        }

        let end = NSRange(location: 5, length: 0)
        XCTAssertEqual(TextRangeUtilities.characterAlignedRange(NSRange(location: 9, length: 1), in: text), end)
        XCTAssertEqual(
            TextRangeUtilities.characterAlignedRange(NSRange(location: 4, length: 9), in: text),
            NSRange(location: 3, length: 2)
        )
        XCTAssertEqual(
            TextRangeUtilities.characterAlignedRange(NSRange(location: 0, length: 0), in: ""),
            NSRange(location: 0, length: 0)
        )
    }

    func testRangeMutationPoliciesForInsertionsAndDeletions() {
        let range = NSRange(location: 10, length: 10)
        let insertion = RangeMutation(range: NSRange(location: 15, length: 0), delta: 3)
        let deletion = RangeMutation(range: NSRange(location: 15, length: 4), delta: -4)

        XCTAssertEqual(
            RangeMutationEngine.transform(range, applying: insertion, policy: .invalidateOnOverlap),
            []
        )
        XCTAssertEqual(
            RangeMutationEngine.transform(range, applying: insertion, policy: .preserveSurvivingSegments),
            [NSRange(location: 10, length: 5), NSRange(location: 18, length: 5)]
        )
        XCTAssertEqual(
            RangeMutationEngine.transform(range, applying: insertion, policy: .expandForInsertions),
            [NSRange(location: 10, length: 13)]
        )

        XCTAssertEqual(
            RangeMutationEngine.transform(range, applying: deletion, policy: .invalidateOnOverlap),
            []
        )
        XCTAssertEqual(
            RangeMutationEngine.transform(range, applying: deletion, policy: .preserveSurvivingSegments),
            [NSRange(location: 10, length: 5), NSRange(location: 15, length: 1)]
        )
    }

    func testRangeMutationShiftsRangesAroundEdits() {
        let range = NSRange(location: 10, length: 5)

        XCTAssertEqual(
            RangeMutationEngine.transformSingle(
                range,
                applying: RangeMutation(range: NSRange(location: 2, length: 0), delta: 3),
                policy: .preserveSurvivingSegments
            ),
            NSRange(location: 13, length: 5)
        )
        XCTAssertEqual(
            RangeMutationEngine.transformSingle(
                range,
                applying: RangeMutation(range: NSRange(location: 2, length: 3), delta: -3),
                policy: .preserveSurvivingSegments
            ),
            NSRange(location: 7, length: 5)
        )
    }

    #if canImport(AppKit)
    func testTextKitRangeConversionRoundTripsUTF16Offsets() throws {
        let text = "a😀e\u{301} z"
        let contentStorage = NSTextContentStorage()
        contentStorage.textStorage = NSTextStorage(string: text)
        let layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)

        let utf16Range = NSRange(try XCTUnwrap(text.range(of: "😀e\u{301}")), in: text)
        let textRange = try XCTUnwrap(TextRangeUtilities.convert(utf16Range, in: contentStorage))

        XCTAssertEqual(TextRangeUtilities.convert(textRange, in: contentStorage), utf16Range)
    }
    #endif
}
