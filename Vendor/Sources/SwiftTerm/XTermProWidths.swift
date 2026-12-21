// XTerm Pro adapter. Log line editing uses the same width table as the terminal.
public enum TerminalColumns {
    public static func width(of character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        return min(2, max(1, UnicodeUtil.columnWidth(rune: scalar)))
    }
}
