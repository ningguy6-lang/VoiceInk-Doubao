// Adapted from Beingpax/VoiceInk v2.30, GPL-3.0. Modified 2026-12-12.
import SwiftUI

/// Line-by-line diff between two versions of a transcript, with a Removed/Added legend.
struct TranscriptChangesView: View {
    let changes: [HistoryDiffLine]
    var isFinal: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(changes) { line in
                    diffRow(line)
                }
            }
            .textSelection(.enabled)
            .padding(.top, isFinal ? 2 : 0)

            HStack(spacing: 14) {
                legend(AppTheme.Status.error, "删除")
                legend(AppTheme.Status.positive, "新增")
            }
        }
    }

    private func diffRow(_ line: HistoryDiffLine) -> some View {
        let tint: Color? = switch line.kind {
        case .removed: AppTheme.Status.error
        case .added: AppTheme.Status.positive
        case .same, .changed: nil
        }
        let marker = switch line.kind {
        case .removed: "−"
        case .added: "+"
        case .same, .changed: ""
        }
        let isBlank = line.text.characters.allSatisfy(\.isWhitespace)
        // A blank line keeps its height; a blank added or removed line shows where the break was.
        let text: AttributedString = isBlank ? AttributedString(tint == nil ? " " : "¶") : line.text

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: marker)
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .foregroundStyle(tint ?? .clear)
                .frame(width: 8)
                .accessibilityHidden(true)

            Text(text)
                .font(.body)
                .lineSpacing(isFinal ? 4 : 3)
                .foregroundStyle(
                    line.kind == .removed || isBlank || !isFinal ? AppTheme.Text.secondary : AppTheme.Text.primary
                )
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill((tint ?? .clear).opacity(0.09))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(diffAccessibilityLabel(line))
    }

    private func diffAccessibilityLabel(_ line: HistoryDiffLine) -> Text {
        let text = Text(String(line.text.characters))
        switch line.kind {
        case .removed: return Text("删除") + Text(verbatim: ": ") + text
        case .added: return Text("新增") + Text(verbatim: ": ") + text
        case .same, .changed: return text
        }
    }

    private func legend(_ color: Color, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color.opacity(0.28))
                .frame(width: 10, height: 10)
            Text(label)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(AppTheme.Text.muted)
    }
}

struct HistoryDiffLine: Identifiable, Sendable {
    enum Kind: Sendable {
        case same
        case changed
        case removed
        case added
    }

    let id: Int
    let kind: Kind
    let text: AttributedString
}

enum HistoryTextDiff {
    /// Share of a run's words that must survive for a word-by-word diff. Short runs always get one.
    private static let editedSimilarity = 0.4
    private static let alwaysEditedWordCount = 3
    /// Past these sizes the comparison gives up and shows rows whole, to stay responsive.
    private static let maximumLineComparisons = 1_000_000
    private static let maximumWordComparisons = 250_000

    private static let lineBreak = "\n"
    private static let removedBreakMark = "¶"

    private struct Row {
        let kind: HistoryDiffLine.Kind
        let text: AttributedString

        init(_ kind: HistoryDiffLine.Kind, _ text: AttributedString) {
            self.kind = kind
            self.text = text
        }
    }

    static func lines(from original: String, to revised: String) -> [HistoryDiffLine] {
        let oldLines = lines(in: original)
        let newLines = lines(in: revised)
        guard oldLines.count * newLines.count <= maximumLineComparisons,
              max(oldLines.count, newLines.count) <= 2000 else {
            return numbered([Row(.removed, AttributedString(original)), Row(.added, AttributedString(revised))])
        }

        var rows: [Row] = []
        var removed: [String] = []
        var added: [String] = []
        func flushHunk() {
            rows += hunk(removed: removed, added: added)
            removed = []
            added = []
        }

        for operation in operations(from: oldLines, to: newLines) {
            switch operation {
            case .same(let line):
                flushHunk()
                rows.append(Row(.same, AttributedString(line)))
            case .removed(let line):
                removed.append(line)
            case .added(let line):
                added.append(line)
            }
        }
        flushHunk()
        return numbered(rows)
    }

    // MARK: Hunks

    private static func hunk(removed: [String], added: [String]) -> [Row] {
        guard !removed.isEmpty || !added.isEmpty else { return [] }
        let wholeRows = removed.map { Row(.removed, AttributedString($0)) }
            + added.map { Row(.added, AttributedString($0)) }
        guard !removed.isEmpty, !added.isEmpty else { return wholeRows }

        // Limit memory even when a long recording arrives as one unpunctuated line.
        guard removed.reduce(0, { $0 + $1.utf8.count }) <= 64_000,
              added.reduce(0, { $0 + $1.utf8.count }) <= 64_000 else { return wholeRows }
        let oldTokens = tokens(in: removed)
        let newTokens = tokens(in: added)
        guard max(oldTokens.count, newTokens.count) <= 2000, oldTokens.count * newTokens.count <= maximumWordComparisons else { return wholeRows }

        let edits = operations(from: oldTokens, to: newTokens)
        let oldWordCount = oldTokens.filter { $0 != lineBreak }.count
        let newWordCount = newTokens.filter { $0 != lineBreak }.count
        let longest = max(oldWordCount, newWordCount)
        if longest > alwaysEditedWordCount {
            let kept = edits.filter { $0.isSame && $0.value != lineBreak }.count
            guard Double(kept) / Double(longest) >= editedSimilarity else { return wholeRows }
        }
        return editedRows(edits)
    }

    private static func editedRows(_ edits: [Operation<String>]) -> [Row] {
        var rows: [Row] = []
        var current: [Operation<String>] = []

        func endRow(breakKind: OperationKind?) {
            let kinds = Set(current.map(\.kind))
            let kind: HistoryDiffLine.Kind
            if current.isEmpty {
                kind = breakKind == .added ? .added : .same
            } else if kinds == [.added] {
                kind = .added
            } else if kinds == [.removed] {
                kind = .removed
            } else if kinds == [.same] {
                kind = .same
            } else {
                kind = .changed
            }
            rows.append(Row(kind, rendered(current, marked: kind == .changed)))
            current = []
        }

        for edit in edits {
            if edit.value == lineBreak {
                if edit.kind == .removed {
                    current.append(.removed(removedBreakMark))
                } else {
                    endRow(breakKind: edit.kind)
                }
            } else {
                current.append(edit)
            }
        }
        if !current.isEmpty {
            endRow(breakKind: nil)
        }
        return rows
    }

    private static func lines(in text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0) }
    }

    private static func tokens(in lines: [String]) -> [String] {
        var tokens: [String] = []
        for (index, line) in lines.enumerated() {
            if index > 0 { tokens.append(lineBreak) }
            // Preserve spaces and grapheme boundaries. A single Chinese correction
            // should not highlight an entire sentence, or add spaces between characters.
            var word = ""
            for character in line {
                if character.isASCII && (character.isLetter || character.isNumber) {
                    word.append(character)
                } else {
                    if !word.isEmpty { tokens.append(word); word = "" }
                    tokens.append(String(character))
                }
            }
            if !word.isEmpty { tokens.append(word) }
        }
        return tokens
    }

    private static func numbered(_ rows: [Row]) -> [HistoryDiffLine] {
        rows.enumerated().map { HistoryDiffLine(id: $0.offset, kind: $0.element.kind, text: $0.element.text) }
    }

    // MARK: Words

    private static func rendered(_ edits: [Operation<String>], marked: Bool) -> AttributedString {
        var result = AttributedString()
        for edit in edits {
            var word = AttributedString(edit.value)
            if marked { style(&word, edit.kind) }
            result += word
        }
        return result
    }

    private static func style(_ run: inout AttributedString, _ kind: OperationKind) {
        switch kind {
        case .same:
            break
        case .removed:
            run.foregroundColor = AppTheme.Status.error
            run.strikethroughStyle = .single
            run.backgroundColor = AppTheme.Status.error.opacity(0.14)
        case .added:
            run.backgroundColor = AppTheme.Status.positive.opacity(0.22)
        }
    }

    // MARK: Operations

    private enum OperationKind: Hashable {
        case same
        case removed
        case added
    }

    private enum Operation<Element: Hashable> {
        case same(Element)
        case removed(Element)
        case added(Element)

        var isSame: Bool { kind == .same }

        var kind: OperationKind {
            switch self {
            case .same: .same
            case .removed: .removed
            case .added: .added
            }
        }

        var value: Element {
            switch self {
            case .same(let value), .removed(let value), .added(let value): value
            }
        }
    }

    private static func operations<Element: Hashable>(from old: [Element], to new: [Element]) -> [Operation<Element>] {
        var removedOffsets = Set<Int>()
        var insertedOffsets = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removedOffsets.insert(offset)
            case .insert(let offset, _, _): insertedOffsets.insert(offset)
            }
        }

        var result: [Operation<Element>] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < old.count || newIndex < new.count {
            if oldIndex < old.count, removedOffsets.contains(oldIndex) {
                result.append(.removed(old[oldIndex]))
                oldIndex += 1
            } else if newIndex < new.count, insertedOffsets.contains(newIndex) {
                result.append(.added(new[newIndex]))
                newIndex += 1
            } else if oldIndex < old.count, newIndex < new.count {
                result.append(.same(new[newIndex]))
                oldIndex += 1
                newIndex += 1
            } else if oldIndex < old.count {
                result.append(.removed(old[oldIndex]))
                oldIndex += 1
            } else {
                result.append(.added(new[newIndex]))
                newIndex += 1
            }
        }
        return result
    }
}
