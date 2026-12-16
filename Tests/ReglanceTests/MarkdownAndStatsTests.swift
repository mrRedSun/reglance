import Foundation
import Testing
@testable import Reglance

struct MarkdownAndStatsTests {
    @Test func shorterFencesAndInfoStringsStayInsideCode() {
        let text = "````markdown\n```bash\necho hello\n```\n```` trailing\n````\nAfter"
        #expect(MarkdownBlock.parse(text) == [
            .code("```bash\necho hello\n```\n```` trailing"), .paragraph("After")
        ])
    }

    @Test func longerClosingFencesEndCode() {
        #expect(MarkdownBlock.parse("```swift\nlet x = 1\n````\nAfter") == [
            .code("let x = 1"), .paragraph("After")
        ])
    }

    @Test func chatLinksAllowWebMailAndLocalFiles() {
        for target in ["https://example.com", "http://example.com", "mailto:user@example.com",
                       "file:///tmp/example.jpg", "file://localhost/tmp/example.jpg"] {
            let text = MarkdownText.inline("[Link](\(target))")
            #expect(text.runs.contains { $0.link != nil }, "Expected link for \(target)")
        }
        for target in ["file://evil.example/tmp/a", "reglance-test:example", "javascript:alert", "data:text/plain,hello", "relative/path"] {
            let text = MarkdownText.inline("[Link](\(target))")
            #expect(String(text.characters) == "Link")
            #expect(text.runs.allSatisfy { $0.link == nil }, "Expected no link for \(target)")
        }
    }

    @Test func remoteImagesRemainClickableLinks() {
        let named = MarkdownText.inline("![Swift logo](https://swift.org/logo.png)")
        #expect(String(named.characters) == "Swift logo")
        #expect(named.runs.compactMap(\.link) == [URL(string: "https://swift.org/logo.png")!])

        let untitled = MarkdownText.inline("![](https://swift.org/logo.png)")
        #expect(!String(untitled.characters).isEmpty)
        #expect(untitled.runs.compactMap(\.link) == [URL(string: "https://swift.org/logo.png")!])

        let unsafe = MarkdownText.inline("![Bad](javascript:alert)")
        #expect(unsafe.runs.allSatisfy { $0.link == nil })

        let inCode = MarkdownText.inline("`![](https://swift.org/logo.png)`")
        #expect(String(inCode.characters) == "![](https://swift.org/logo.png)")
        #expect(inCode.runs.allSatisfy { $0.link == nil })
    }

    @Test func roundedMillionCountsUseMillions() {
        #expect(NerdStatsView.count(999_499) == "999k")
        #expect(NerdStatsView.count(999_500) == "1M")
        #expect(NerdStatsView.count(999_999) == "1M")
        #expect(NerdStatsView.count(1_000_000) == "1M")
    }
}
