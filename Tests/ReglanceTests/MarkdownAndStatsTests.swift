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

    @Test func chatLinksOnlyOpenWebAndMail() {
        for scheme in ["https", "http", "mailto"] {
            let text = MarkdownText.inline("[Link](\(scheme):example.com)")
            #expect(text.runs.contains { $0.link != nil })
        }
        for target in ["file:///tmp/example", "reglance-test:example", "javascript:alert", "data:text/plain,hello", "relative/path"] {
            let text = MarkdownText.inline("[Link](\(target))")
            #expect(String(text.characters) == "Link")
            #expect(text.runs.allSatisfy { $0.link == nil })
        }
    }

    @Test func roundedMillionCountsUseMillions() {
        #expect(NerdStatsView.count(999_499) == "999k")
        #expect(NerdStatsView.count(999_500) == "1M")
        #expect(NerdStatsView.count(999_999) == "1M")
        #expect(NerdStatsView.count(1_000_000) == "1M")
    }
}
