import Foundation
import Testing
@testable import ChatCore

private let chartJSON = #"{"type":"bar","title":"Weight (kg)","y_label":"kg","data":[{"x":"Basenji","y":10,"highlight":true},{"x":"Husky","y":23}]}"#

@Test func splitsCompleteWidgets() {
    let text = """
    Sizes:

    ```chart
    \(chartJSON)
    ```
    A quiz:
    ```html
    <p>Hi</p>
    ```
    ```document
    title: Cheat sheet

    - one
    ```
    Done.
    """
    let segments = ReplySegment.split(text)
    #expect(segments.count == 6)
    #expect(segments[0] == .markdown("Sizes:\n"))
    guard case .chart(let spec) = segments[1] else { Issue.record("no chart"); return }
    #expect(spec.title == "Weight (kg)" && spec.data.count == 2)
    #expect(segments[2] == .markdown("A quiz:"))
    #expect(segments[3] == .html("<p>Hi</p>"))
    #expect(segments[4] == .document(title: "Cheat sheet", body: "- one"))
    #expect(segments[5] == .markdown("Done."))
}

@Test func openFenceMidStreamIsPending() {
    let text = "Here's a chart:\n```chart\n{\"type\":\"bar\",\"da"
    #expect(ReplySegment.split(text, streaming: true) == [.markdown("Here's a chart:"), .pending(.chart)])
    // Cut off for good (e.g. stopped): show the source instead.
    #expect(ReplySegment.split(text) == [.markdown("Here's a chart:"), .markdown("```chart\n{\"type\":\"bar\",\"da\n```")])
}

@Test func holdsBackHalfTypedFence() {
    #expect(ReplySegment.split("Look:\n```cha", streaming: true) == [.markdown("Look:")])
    #expect(ReplySegment.split("Look:\n```chart", streaming: true) == [.markdown("Look:")])
    #expect(ReplySegment.split("Look:\n```chart\n", streaming: true) == [.markdown("Look:"), .pending(.chart)])
}

@Test func malformedChartFallsBackToCode() {
    let text = "```chart\n{\"type\":\"bar\", oops}\n```"
    #expect(ReplySegment.split(text) == [.markdown("```chart\n{\"type\":\"bar\", oops}\n```")])
    let unknownType = "```chart\n{\"type\":\"radar\",\"title\":\"t\",\"data\":[{\"x\":1,\"y\":2}]}\n```"
    guard case .markdown = ReplySegment.split(unknownType).first else { Issue.record("expected code"); return }
}

@Test func widgetFencesInsideOtherCodeAreIgnored() {
    let text = "````markdown\n```chart\n{}\n```\n````\nAfter"
    #expect(ReplySegment.split(text) == [.markdown(text)])
}

@Test func decodesChartSpec() throws {
    let spec = try ChartSpec.decode(chartJSON)
    #expect(spec.type == .bar && spec.yLabel == "kg" && spec.xLabel == nil)
    #expect(spec.data[0] == .init(x: .text("Basenji"), y: 10, series: nil, highlight: true))
    #expect(!spec.hasNumericX && spec.seriesNames.isEmpty)

    let line = try ChartSpec.decode(#"{"type":"line","title":"t","data":[{"x":2020,"y":1.5,"series":"A"},{"x":2021,"y":2,"series":"B"}]}"#)
    #expect(line.hasNumericX && line.seriesNames == ["A", "B"])
    #expect(line.data[0].x == .number(2020) && line.data[0].x.label == "2020")

    let many = (0..<80).map { #"{"x":\#($0),"y":1}"# }.joined(separator: ",")
    #expect(try ChartSpec.decode(#"{"type":"scatter","title":"t","data":[\#(many)]}"#).data.count == 50)
    #expect(throws: (any Error).self) { try ChartSpec.decode(#"{"type":"pie","title":"t","data":[]}"#) }
}

@Test func documentWithoutTitleLine() {
    #expect(ReplySegment.split("```document\n# Notes\n```") == [.document(title: "Document", body: "# Notes")])
}

// MARK: - Local markdown images

@Test func splitsLocalMarkdownImages() {
    let text = """
    Here is the edited image:

    ![Blue square with yellow star](/Users/alice/.gemini/antigravity-cli/brain/s/blue_square.jpg)

    Saved to:
    - [blue_square.jpg](file:///tmp/x/blue_square.jpg) (workspace copy)
    """
    #expect(ReplySegment.split(text) == [
        .markdown("Here is the edited image:\n"),
        .image(alt: "Blue square with yellow star",
               url: URL(filePath: "/Users/alice/.gemini/antigravity-cli/brain/s/blue_square.jpg")),
        .markdown("\nSaved to:\n- [blue_square.jpg](file:///tmp/x/blue_square.jpg) (workspace copy)"),
    ])

    // file:// URLs (percent-encoded and localhost), spaces/parentheses, angle brackets, optional titles, all supported formats.
    #expect(ReplySegment.split("![Dog](file:///Users/alice/My%20Photos/dog.heic)") == [
        .image(alt: "Dog", url: URL(filePath: "/Users/alice/My Photos/dog.heic")),
    ])
    #expect(ReplySegment.split("![Cat](file://localhost/tmp/cat.webp)") == [
        .image(alt: "Cat", url: URL(filePath: "/tmp/cat.webp")),
    ])
    #expect(ReplySegment.split("![Dog](/tmp/My Photos/dog (1).PNG)") == [
        .image(alt: "Dog", url: URL(filePath: "/tmp/My Photos/dog (1).PNG")),
    ])
    #expect(ReplySegment.split("![Dog](</tmp/My Photos/dog.tiff>)") == [
        .image(alt: "Dog", url: URL(filePath: "/tmp/My Photos/dog.tiff")),
    ])
    #expect(ReplySegment.split(#"![Dog](/tmp/dog.gif "Animated")"#) == [
        .image(alt: "Dog", url: URL(filePath: "/tmp/dog.gif")),
    ])
    #expect(ReplySegment.split("![Dog](/tmp/dog.jpeg)") == [
        .image(alt: "Dog", url: URL(filePath: "/tmp/dog.jpeg")),
    ])
}

@Test func splitsImagesInsideNormalParagraphs() {
    let inline = "Here is your dog: ![Happy dog](/tmp/dog.jpg) Hope you like it!"
    #expect(ReplySegment.split(inline) == [
        .markdown("Here is your dog:"),
        .image(alt: "Happy dog", url: URL(filePath: "/tmp/dog.jpg")),
        .markdown("Hope you like it!"),
    ])

    let linked = "[![Happy dog](/tmp/dog.jpg)](file:///tmp/dog.jpg)"
    #expect(ReplySegment.split(linked) == [
        .image(alt: "Happy dog", url: URL(filePath: "/tmp/dog.jpg")),
    ])
}

@Test func keepsRemoteNonImageAndCodeImagesInMarkdown() {
    for markdown in [
        "![Logo](https://example.com/logo.png)",
        "![Logo](http://example.com/logo.jpg)",
        "![Relative](images/dog.png)",
        "![Notes](/tmp/notes.md)",
        "![RemoteFile](file://evil.example/tmp/dog.png)",
        "Use `![Alt](/tmp/a.png)` in markdown.",
        "```markdown\n![Alt](/tmp/a.png)\n```",
        #"\![Escaped](/tmp/a.png)"#,
    ] {
        #expect(ReplySegment.split(markdown) == [.markdown(markdown)], "Should stay markdown: \(markdown)")
    }
}

@Test func holdsBackUnclosedMarkdownImageWhileStreaming() {
    #expect(ReplySegment.split("Look:\n\n![Happy", streaming: true) == [.markdown("Look:\n")])
    #expect(ReplySegment.split("Look:\n\n![Happy dog]", streaming: true) == [.markdown("Look:\n")])
    #expect(ReplySegment.split("Look:\n\n![Happy dog](/Users/alice/dog", streaming: true) == [.markdown("Look:\n")])
    #expect(ReplySegment.split("Look:\n\n![Happy dog](/Users/alice/dog (1", streaming: true) == [.markdown("Look:\n")])
    #expect(ReplySegment.split("Look: ![Happy dog](/tmp/a", streaming: true) == [.markdown("Look:")])

    // Once streaming ends, unfinished syntax falls through as plain markdown.
    let unfinished = "Look:\n\n![Happy dog](/Users/alice/dog"
    #expect(ReplySegment.split(unfinished) == [.markdown(unfinished)])

    // Inline code on the last line is never held back as an image.
    let code = "Use `![Happy"
    #expect(ReplySegment.split(code, streaming: true) == [.markdown(code)])
}
