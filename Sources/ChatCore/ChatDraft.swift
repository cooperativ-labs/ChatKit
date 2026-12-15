import Foundation

public enum ChatDraft {
    /// Put returned or reused text after a blank line. A draft containing only
    /// whitespace is empty. Preserve the text of both inputs when appending.
    public static func appending(_ text: String, to draft: String) -> String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : draft + "\n\n" + text
    }
}
