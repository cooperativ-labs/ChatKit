import Foundation

/// How a text view moves from the text it shows to the next one without
/// disturbing what did not change.
///
/// A growing reply mostly appends: the list gains an item, the fence a line,
/// the paragraph a word. Replacing only what follows the unchanged prefix
/// leaves a selection inside that prefix where it is. A selection that
/// reaches into the changed part is cleared rather than left over different
/// characters.
enum ChatTextEdit {
    /// What to do to the shown text.
    struct Plan: Equatable {
        /// UTF-16 units at the start that are identical, characters and
        /// attributes, in both texts.
        let unchanged: Int
        /// Whether a selection of this range is still over the same text.
        func keeps(_ selection: NSRange) -> Bool {
            selection.location != NSNotFound && NSMaxRange(selection) <= unchanged
        }
    }

    static func plan(from old: NSAttributedString?, to new: NSAttributedString) -> Plan {
        guard let old else { return Plan(unchanged: 0) }
        return Plan(unchanged: commonPrefix(old, new))
    }

    /// UTF-16 length of the longest prefix whose characters and attributes
    /// are equal in both strings.
    static func commonPrefix(_ a: NSAttributedString, _ b: NSAttributedString) -> Int {
        let limit = commonCharacters(a.string as NSString, b.string as NSString)
        var location = 0
        while location < limit {
            var first = NSRange(), second = NSRange()
            let lhs = a.attributes(at: location, effectiveRange: &first)
            let rhs = b.attributes(at: location, effectiveRange: &second)
            guard (lhs as NSDictionary).isEqual(to: rhs) else { return location }
            location = min(NSMaxRange(first), NSMaxRange(second))
        }
        return limit
    }

    /// UTF-16 units the two strings share from the start, ending on a
    /// boundary between composed characters in both.
    static func commonCharacters(_ a: NSString, _ b: NSString) -> Int {
        let limit = min(a.length, b.length)
        let chunk = 4096
        var left = [unichar](repeating: 0, count: chunk)
        var right = [unichar](repeating: 0, count: chunk)
        var location = 0
        while location < limit {
            let length = min(chunk, limit - location)
            let range = NSRange(location: location, length: length)
            a.getCharacters(&left, range: range)
            b.getCharacters(&right, range: range)
            var index = 0
            while index < length, left[index] == right[index] { index += 1 }
            if index < length {
                location += index
                break
            }
            location += length
        }
        // A mark or the second half of a pair appended to the last shared
        // character changes that character: it is not unchanged.
        for text in [a, b] where location > 0 && location < text.length {
            location = min(location, text.rangeOfComposedCharacterSequence(at: location).location)
        }
        return location
    }
}
