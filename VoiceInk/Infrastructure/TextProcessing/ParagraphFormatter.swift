import Foundation
import NaturalLanguage

struct ParagraphFormatter {
    static func format(_ text: String) -> String {
        let TARGET_WORD_COUNT = 50
        let MAX_SENTENCES_PER_CHUNK = 4
        let MIN_WORDS_FOR_SIGNIFICANT_SENTENCE = 4

        var finalFormattedText = ""

        // Attempt to detect the language of the input text
        let detectedLanguage = NLLanguageRecognizer.dominantLanguage(for: text)
        let tokenizerLanguage = detectedLanguage ?? .english  // Fallback to English if detection fails

        let sentenceTokenizer = NLTokenizer(unit: .sentence)
        sentenceTokenizer.string = text
        sentenceTokenizer.setLanguage(tokenizerLanguage)

        var allSentencesFromInput = [String]()
        sentenceTokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { sentenceRange, _ in
            let rawSentence = String(text[sentenceRange])
            allSentencesFromInput.append(rawSentence.trimmingCharacters(in: .whitespacesAndNewlines))
            return true
        }

        guard !allSentencesFromInput.isEmpty else {
            return ""
        }

        // Reuse a single NLTokenizer across all sentences and cache word counts once.
        let wordTokenizer = NLTokenizer(unit: .word)
        let sentenceWordCounts: [Int] = allSentencesFromInput.map { sentence in
            wordTokenizer.string = sentence
            wordTokenizer.setLanguage(tokenizerLanguage)
            var count = 0
            wordTokenizer.enumerateTokens(in: sentence.startIndex..<sentence.endIndex) { _, _ in
                count += 1
                return true
            }
            return count
        }

        var processedSentenceGlobalIndex = 0

        while processedSentenceGlobalIndex < allSentencesFromInput.count {
            var currentChunkTentativeIndices = [Int]()
            var currentChunkWordCount = 0
            var currentChunkSignificantSentenceCount = 0

            // Build a tentative chunk based on TARGET_WORD_COUNT
            for i in processedSentenceGlobalIndex..<allSentencesFromInput.count {
                let wordsInSentence = sentenceWordCounts[i]

                currentChunkTentativeIndices.append(i)
                currentChunkWordCount += wordsInSentence

                if wordsInSentence >= MIN_WORDS_FOR_SIGNIFICANT_SENTENCE {
                    currentChunkSignificantSentenceCount += 1
                }

                if currentChunkWordCount >= TARGET_WORD_COUNT {
                    break  // Word target met for this tentative chunk
                }
            }

            // Now, apply MAX_SENTENCES_PER_CHUNK rule based on significant sentences
            var sentencesForThisFinalChunk = [String]()
            if currentChunkSignificantSentenceCount > MAX_SENTENCES_PER_CHUNK {
                var significantSentencesCountedInTrim = 0
                for sentenceIndex in currentChunkTentativeIndices {
                    sentencesForThisFinalChunk.append(allSentencesFromInput[sentenceIndex])

                    if sentenceWordCounts[sentenceIndex] >= MIN_WORDS_FOR_SIGNIFICANT_SENTENCE {
                        significantSentencesCountedInTrim += 1
                        if significantSentencesCountedInTrim >= MAX_SENTENCES_PER_CHUNK {
                            break  // Reached the cap of significant sentences for this chunk
                        }
                    }
                }
            } else {
                sentencesForThisFinalChunk = currentChunkTentativeIndices.map { allSentencesFromInput[$0] }
            }

            if !sentencesForThisFinalChunk.isEmpty {
                let segmentStringToAppend = sentencesForThisFinalChunk.joined(separator: " ")

                if !finalFormattedText.isEmpty {
                    finalFormattedText += "\n\n"
                }
                finalFormattedText += segmentStringToAppend

                processedSentenceGlobalIndex += sentencesForThisFinalChunk.count
            } else {
                if processedSentenceGlobalIndex >= allSentencesFromInput.count && currentChunkTentativeIndices.isEmpty {
                    break
                } else if !currentChunkTentativeIndices.isEmpty {
                    processedSentenceGlobalIndex += currentChunkTentativeIndices.count
                } else {
                    processedSentenceGlobalIndex = allSentencesFromInput.count
                    break
                }
            }
        }

        return finalFormattedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
