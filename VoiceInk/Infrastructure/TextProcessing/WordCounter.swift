import NaturalLanguage

struct WordCounter {
    static func count(in text: String) -> Int {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).count
    }

    static func hasAtMost(_ limit: Int, in text: String) -> Bool {
        guard limit >= 0 else { return false }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var count = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { _, _ in
            count += 1
            return count <= limit
        }
        return count <= limit
    }
}
