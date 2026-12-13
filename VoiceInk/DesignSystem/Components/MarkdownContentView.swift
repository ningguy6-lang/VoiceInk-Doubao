import MarkdownUI
import SwiftUI

struct MarkdownContentView: View {
    let text: String
    var fontSize: CGFloat
    var foregroundColor: Color
    var alignment: Alignment

    init(
        _ text: String,
        fontSize: CGFloat,
        foregroundColor: Color,
        alignment: Alignment = .leading
    ) {
        self.text = text
        self.fontSize = fontSize
        self.foregroundColor = foregroundColor
        self.alignment = alignment
    }

    var body: some View {
        Markdown(text)
            .markdownTheme(.basic)
            .markdownImageProvider(PrivateMarkdownImages())
            .markdownInlineImageProvider(PrivateMarkdownImages())
            .markdownTextStyle {
                FontSize(fontSize)
                ForegroundColor(foregroundColor)
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: alignment)
    }
}

/// Transcripts and AI responses can contain arbitrary URLs. Showing history or
/// opening a result must not trigger a request to a server chosen by that text.
private struct PrivateMarkdownImages: MarkdownUI.ImageProvider, MarkdownUI.InlineImageProvider {
    func makeImage(url: URL?) -> some View {
        Label("未加载外部图片", systemImage: "photo")
            .font(.caption).foregroundStyle(.secondary)
    }

    func image(with url: URL, label: String) async throws -> Image {
        Image(systemName: "photo")
    }
}
