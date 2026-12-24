#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#else
import Foundation
#endif

// swiftlint:disable missing_docs
// Every method on the facade is a one-line delegation. The conversion and
// validation members document the caller contract here because the focused
// types are internal, so package consumers never see comments on those types.
// The line, set, and batching members are still documented only on
// `LineRangeIndex`, `RangeSetOperations`, and `RangeBatchPlanner`.

// MARK: - TextRangeUtilities (Public Facade)

/// Range conversion, validation, and arithmetic for text addressed by `NSRange`.
///
/// This facade is the supported entry point for any code outside the
/// `CodeEditorTextModel` target, including the package's other targets. Each
/// method delegates to a focused type (`UTF16RangeConverter`,
/// `RangeValidationPolicy`, `LineRangeIndex`, `RangeSetOperations`, or
/// `RangeBatchPlanner`). Those types are internal: prefer them in new code
/// inside the target, and use this facade everywhere else.
///
/// ## Units and bounds
///
/// Offsets and lengths are UTF-16 code units, matching `NSRange` and TextKit,
/// not `Character` counts. A range's end is exclusive, so an empty range at
/// `utf16Length(of:)` is in bounds and represents a caret at the end of the
/// document.
///
/// ## In bounds does not mean on a character boundary
///
/// Validation and clamping compare offsets with the text length only. A range
/// can pass them and still split a surrogate pair or a combining sequence.
/// Conversion doesn't reliably catch this: Foundation decides whether such a
/// range converts, and implementations differ. macOS 27 accepts it, while
/// swift-corelibs-foundation returns `nil`.
///
/// Prefer ranges made from `String` indices, which start on character
/// boundaries. For an offset from an untrusted source, clamp it, then use
/// Foundation's `rangeOfComposedCharacterSequence(at:)` to find the whole
/// character that contains it.
///
/// The `String` and `NSRange` operations are pure functions with no shared
/// state, so they can be called from any isolation domain. The overloads that
/// take an `NSTextContentManager` read that object and must run where the
/// caller is already allowed to use it.
public enum TextRangeUtilities {
    // MARK: - Re-exposed Public Types

    /// Outcome of checking a range against a text length with `validateRange(_:in:)`
    /// or `validateRange(_:textLength:)`.
    public enum RangeValidationResult {
        /// The range is in bounds. It may be empty, and it may still split a character.
        case valid
        /// The range is unusable and no replacement is suggested.
        case invalid(reason: ValidationFailureReason)
        /// The range is out of bounds, and `correctedRange` is a suggested replacement.
        ///
        /// The suggestion is not validated again. Clamp it with
        /// `clampRange(_:toTextLength:)` before using it to index text.
        case corrected(originalRange: NSRange, correctedRange: NSRange)

        /// Why a range was rejected. Associated values are UTF-16 offsets.
        ///
        /// `validateRange` currently rejects ranges only with `negativeLength`
        /// and `invalidLocation`. The other cases complete the vocabulary and
        /// need handling only to keep a `switch` exhaustive.
        public enum ValidationFailureReason {
            /// The location is below zero. `validateRange` reports this
            /// condition as `corrected` instead.
            case negativeLocation
            /// The length is below zero.
            case negativeLength
            /// The end is past the text. `validateRange` reports this
            /// condition as `corrected` instead.
            case exceedsTextBounds(textLength: Int)
            /// The location is past the end of the text. A location equal to
            /// `textLength` is allowed.
            case invalidLocation(location: Int, textLength: Int)
            /// The range has no length. `validateRange` treats an in-bounds
            /// empty range as `valid` instead.
            case emptyRange
        }

        init(_ underlying: RangeValidationPolicy.ValidationResult) {
            switch underlying {
            case .valid:
                self = .valid

            case let .invalid(reason):
                self = .invalid(reason: ValidationFailureReason(reason))

            case let .corrected(originalRange, correctedRange):
                self = .corrected(originalRange: originalRange, correctedRange: correctedRange)
            }
        }
    }

    /// Overlap relationship between two ranges. Backed by `RangeSetOperations.OverlapInfo`.
    public struct RangeOverlapInfo {
        public let overlapRange: NSRange?
        public let overlapLength: Int
        public let overlapType: OverlapType

        public enum OverlapType {
            case noOverlap
            case partial
            case complete
            case identical
        }

        public var hasOverlap: Bool {
            overlapType != .noOverlap
        }

        init(_ underlying: RangeSetOperations.OverlapInfo) {
            self.overlapRange = underlying.overlapRange
            self.overlapLength = underlying.overlapLength
            self.overlapType = OverlapType(underlying.overlapType)
        }
    }

    /// Batch range descriptor. Backed by `RangeBatchPlanner.BatchRange`.
    public struct BatchRange {
        public let range: NSRange
        public let batchIndex: Int
        public let isLastBatch: Bool
        public let estimatedProcessingTime: TimeInterval

        init(_ underlying: RangeBatchPlanner.BatchRange) {
            self.range = underlying.range
            self.batchIndex = underlying.batchIndex
            self.isLastBatch = underlying.isLastBatch
            self.estimatedProcessingTime = underlying.estimatedProcessingTime
        }
    }

    // MARK: - Conversion (→ UTF16RangeConverter)

    /// Converts a UTF-16 range, measured from the start of the document, to a TextKit 2 range.
    ///
    /// - Returns: `nil` if the location or length is negative, or if the content
    ///   manager can't resolve either end.
    public static func convert(_ nsRange: NSRange, in textContentManager: NSTextContentManager) -> NSTextRange? {
        UTF16RangeConverter.convert(nsRange, in: textContentManager)
    }

    /// Converts a TextKit 2 range to a UTF-16 range measured from the start of the document.
    ///
    /// Pass the content manager that produced `textRange`.
    ///
    /// - Returns: `nil` if the content manager reports `NSNotFound` for either offset.
    public static func convert(_ textRange: NSTextRange, in textContentManager: NSTextContentManager) -> NSRange? {
        UTF16RangeConverter.convert(textRange, in: textContentManager)
    }

    /// Converts a Swift string range to a UTF-16 range.
    ///
    /// - Precondition: The indices in `range` are valid for `string`. Indices from
    ///   a different string, or from before a mutation, are a programmer error.
    public static func convert(_ range: Range<String.Index>, in string: String) -> NSRange {
        UTF16RangeConverter.convert(range, in: string)
    }

    /// Converts a UTF-16 range to a Swift string range without clamping it.
    ///
    /// - Precondition: The location and length are not negative. Clamp a range
    ///   from an untrusted source first.
    /// - Returns: `nil` if the range extends past the end of `string` or has the
    ///   location `NSNotFound`. An empty range at the end of the text converts to
    ///   `endIndex..<endIndex`. For a range that starts or ends inside a
    ///   `Character`, the result depends on the Foundation implementation, so
    ///   don't use this method to detect one.
    public static func convert(_ nsRange: NSRange, in string: String) -> Range<String.Index>? {
        UTF16RangeConverter.convert(nsRange, in: string)
    }

    /// The length of `text` in UTF-16 code units, which is also its end-of-document offset.
    public static func utf16Length(of text: String) -> Int {
        UTF16RangeConverter.utf16Length(of: text)
    }

    /// The UTF-16 range that covers all of `text`, or `{0, 0}` for an empty string.
    public static func fullRange(in text: String) -> NSRange {
        UTF16RangeConverter.fullRange(in: text)
    }

    /// Copies the text in a UTF-16 range.
    ///
    /// This has the same precondition and failure conditions as converting the
    /// range with `convert(_:in:)`. An in-bounds empty range on a character
    /// boundary returns an empty string, not `nil`.
    public static func substring(inUTF16Range range: NSRange, from text: String) -> String? {
        UTF16RangeConverter.substring(inUTF16Range: range, from: text)
    }

    /// Copies the text before a UTF-16 offset.
    ///
    /// - Parameter offset: An offset on a `Character` boundary. Values outside
    ///   the text are clamped to it. The result for an offset inside a
    ///   character depends on the Foundation implementation.
    public static func substring(upToUTF16Offset offset: Int, in text: String) -> String {
        UTF16RangeConverter.substring(upToUTF16Offset: offset, in: text)
    }

    /// The whole character that ends at a UTF-16 offset, or `nil` at the start of the text.
    ///
    /// - Parameter offset: An offset on a `Character` boundary, clamped to the
    ///   text in the same way as `substring(upToUTF16Offset:in:)`.
    public static func characterBeforeUTF16Offset(_ offset: Int, in text: String) -> Character? {
        UTF16RangeConverter.characterBeforeUTF16Offset(offset, in: text)
    }

    /// Clamps a UTF-16 range to `text`, then expands it until `convert(_:in:)` accepts it.
    ///
    /// Use this to get a range that converts. It does not guarantee whole
    /// characters: where Foundation converts a range that splits a character,
    /// as on macOS 27, the clamped range is returned without expanding. When you
    /// need the whole character, use Foundation's
    /// `rangeOfComposedCharacterSequence(at:)`.
    ///
    /// - Returns: A convertible range that contains the clamped range, or `nil`
    ///   if there is none.
    public static func characterAlignedRange(_ range: NSRange, in text: String) -> NSRange? {
        UTF16RangeConverter.characterAlignedRange(range, in: text)
    }

    // MARK: - Validation (→ RangeValidationPolicy)

    /// Checks a range against the UTF-16 length of `text` and explains any failure.
    ///
    /// This follows the same rules as `validateRange(_:textLength:)`. It does not
    /// check character boundaries.
    public static func validateRange(_ range: NSRange, in text: String) -> RangeValidationResult {
        RangeValidationResult(RangeValidationPolicy.validateRange(range, in: text))
    }

    /// Checks a range against a UTF-16 text length and explains any failure.
    ///
    /// Use this when you need the reason or a suggested replacement. Use
    /// `isValid(_:in:)` for a yes-or-no answer, or `clampRange(_:toTextLength:)`
    /// when any in-bounds range will do.
    ///
    /// - Parameter textLength: The text length in UTF-16 code units, not `String.count`.
    public static func validateRange(_ range: NSRange, textLength: Int) -> RangeValidationResult {
        RangeValidationResult(RangeValidationPolicy.validateRange(range, textLength: textLength))
    }

    /// Whether a range has a nonnegative location and length and ends within `string`.
    ///
    /// An empty range at the end of the text is valid. `true` does not mean the
    /// range is on character boundaries.
    public static func isValid(_ range: NSRange, in string: String) -> Bool {
        RangeValidationPolicy.isValid(range, in: string)
    }

    /// Moves a range's location into `bounds`, then shortens its length to fit.
    ///
    /// This is not an intersection. A range that starts before `bounds` keeps as
    /// much of its length as fits: `{0, 3}` clamped to `{2, 5}` is `{2, 3}`. Use
    /// `intersect(_:_:)` for the overlap. A negative length becomes zero.
    public static func clampRange(_ range: NSRange, to bounds: NSRange) -> NSRange {
        RangeValidationPolicy.clampRange(range, to: bounds)
    }

    /// Clamps a range to `0..<textLength`, in UTF-16 code units.
    ///
    /// A location past the end becomes an empty range at the end of the text.
    /// The result is in bounds but may still split a character.
    public static func clampRange(_ range: NSRange, toTextLength textLength: Int) -> NSRange {
        RangeValidationPolicy.clamp(range, toTextLength: textLength)
    }

    /// Clamps a range to the UTF-16 bounds of `string`.
    ///
    /// This follows the same rules as `clampRange(_:toTextLength:)`.
    public static func clamp(_ range: NSRange, to string: String) -> NSRange {
        RangeValidationPolicy.clamp(range, to: string)
    }

    /// Clamps a range to a UTF-16 text length.
    ///
    /// This gives the same result as `clampRange(_:toTextLength:)` for any
    /// nonnegative `textLength`. Prefer that method in new code.
    public static func normalizeRange(_ range: NSRange, textLength: Int) -> NSRange {
        RangeValidationPolicy.normalizeRange(range, textLength: textLength)
    }

    // MARK: - Line / Word / Identifier (→ LineRangeIndex)

    public static func lineRange(containingUTF16Offset offset: Int, in text: String) -> NSRange {
        LineRangeIndex.lineRange(containingUTF16Offset: offset, in: text)
    }

    public static func lineText(containingUTF16Offset offset: Int, in text: String) -> String {
        LineRangeIndex.lineText(containingUTF16Offset: offset, in: text)
    }

    public static func lineRanges(in string: String) -> [NSRange] {
        LineRangeIndex.lineRanges(in: string)
    }

    public static func lineNumber(for offset: Int, in string: String) -> Int {
        LineRangeIndex.lineNumber(for: offset, in: string)
    }

    public static func startOfLine(_ lineNumber: Int, in string: String) -> Int? {
        LineRangeIndex.startOfLine(lineNumber, in: string)
    }

    public static func lineRange(containing offset: Int, in string: String) -> NSRange {
        LineRangeIndex.lineRange(containingUTF16Offset: offset, in: string)
    }

    public static func wordRange(at offset: Int, in string: String) -> NSRange? {
        LineRangeIndex.wordRange(at: offset, in: string)
    }

    public static func locationForLine(_ lineIndex: Int, in lines: [String]) -> Int {
        LineRangeIndex.locationForLine(lineIndex, in: lines)
    }

    public static func identifierPrefix(endingAtUTF16Offset offset: Int, in text: String) -> String {
        LineRangeIndex.identifierPrefix(endingAtUTF16Offset: offset, in: text)
    }

    public static func identifierRange(endingAtUTF16Offset offset: Int, in text: String) -> NSRange? {
        LineRangeIndex.identifierRange(endingAtUTF16Offset: offset, in: text)
    }

    public static func isIdentifierCharacter(_ character: Character) -> Bool {
        LineRangeIndex.isIdentifierCharacter(character)
    }

    // MARK: - Set Operations (→ RangeSetOperations)

    public static func applyMutations(_ mutations: [RangeMutation], to range: NSRange) -> NSRange? {
        RangeSetOperations.applyMutations(mutations, to: range)
    }

    public static func merge(_ ranges: [NSRange]) -> [NSRange] {
        RangeSetOperations.merge(ranges)
    }

    public static func mergeOverlappingRanges(_ ranges: [NSRange]) -> [NSRange] {
        RangeSetOperations.merge(ranges)
    }

    public static func findRangeGaps(in ranges: [NSRange], totalLength: Int) -> [NSRange] {
        RangeSetOperations.gaps(in: ranges, totalLength: totalLength)
    }

    public static func calculateRangeOverlap(_ range1: NSRange, _ range2: NSRange) -> RangeOverlapInfo {
        RangeOverlapInfo(RangeSetOperations.overlap(range1, range2))
    }

    public static func range(_ container: NSRange, contains contained: NSRange) -> Bool {
        RangeSetOperations.contains(container, contained)
    }

    public static func contains(_ container: NSRange, _ contained: NSRange) -> Bool {
        RangeSetOperations.contains(container, contained)
    }

    public static func range(_ range1: NSRange, intersects range2: NSRange) -> Bool {
        RangeSetOperations.overlaps(range1, range2)
    }

    public static func overlaps(_ range1: NSRange, _ range2: NSRange) -> Bool {
        RangeSetOperations.overlaps(range1, range2)
    }

    public static func intersect(_ range1: NSRange, _ range2: NSRange) -> NSRange? {
        RangeSetOperations.intersect(range1, range2)
    }

    public static func subtract(_ rangeToRemove: NSRange, from sourceRange: NSRange) -> [NSRange] {
        RangeSetOperations.subtract(rangeToRemove, from: sourceRange)
    }

    public static func adjustRangesForInsertion(
        _ ranges: [NSRange],
        insertionPoint: Int,
        insertionLength: Int
    ) -> [NSRange] {
        RangeSetOperations.adjustForInsertion(ranges, insertionPoint: insertionPoint, insertionLength: insertionLength)
    }

    public static func adjustRangesForDeletion(_ ranges: [NSRange], deletionRange: NSRange) -> [NSRange] {
        RangeSetOperations.adjustForDeletion(ranges, deletionRange: deletionRange)
    }

    public static func distanceBetween(_ range1: NSRange, and range2: NSRange) -> Int {
        RangeSetOperations.distance(between: range1, and: range2)
    }

    public static func expandRange(_ range: NSRange, by amount: Int, maxLength: Int) -> NSRange {
        RangeSetOperations.expand(range, by: amount, maxLength: maxLength)
    }

    public static func contractRange(_ range: NSRange, by amount: Int) -> NSRange {
        RangeSetOperations.contract(range, by: amount)
    }

    // MARK: - Batching (→ RangeBatchPlanner)

    public static func findOptimalBatchRanges(
        totalLength: Int,
        batchSize: Int,
        preferLineBoundaries: Bool = true,
        text: String? = nil
    ) -> [BatchRange] {
        let plan = RangeBatchPlanner.plan(
            totalLength: totalLength,
            batchSize: batchSize,
            preferLineBoundaries: preferLineBoundaries,
            text: text
        )
        return plan.map(BatchRange.init)
    }

    public static func batchProcess<T>(
        ranges: [NSRange],
        in string: String,
        operation: (NSRange, String) -> T
    ) -> [T] {
        RangeBatchPlanner.batchProcess(ranges: ranges, in: string, operation: operation)
    }

    public static func visibleRanges(
        in viewport: CGRect,
        lineHeight: CGFloat,
        totalLines: Int,
        string: String
    ) -> [NSRange] {
        RangeBatchPlanner.visibleRanges(in: viewport, lineHeight: lineHeight, totalLines: totalLines, string: string)
    }
}

// MARK: - Result Bridge Helpers

extension TextRangeUtilities.RangeValidationResult.ValidationFailureReason {
    init(_ underlying: RangeValidationPolicy.ValidationResult.FailureReason) {
        switch underlying {
        case .negativeLocation:
            self = .negativeLocation

        case .negativeLength:
            self = .negativeLength

        case let .exceedsTextBounds(length):
            self = .exceedsTextBounds(textLength: length)

        case let .invalidLocation(location, length):
            self = .invalidLocation(location: location, textLength: length)

        case .emptyRange:
            self = .emptyRange
        }
    }
}

extension TextRangeUtilities.RangeOverlapInfo.OverlapType {
    init(_ underlying: RangeSetOperations.OverlapInfo.OverlapKind) {
        switch underlying {
        case .noOverlap:
            self = .noOverlap

        case .partial:
            self = .partial

        case .complete:
            self = .complete

        case .identical:
            self = .identical
        }
    }
}

// swiftlint:enable missing_docs
