import ChatCore
import Testing
@testable import Reglance

/// The status row's wording for a step while it runs and in the expanded step list.
struct ToolStepLabelTests {
    @Test func aSearchShowsItsQuery() {
        let step = ToolStep(name: "WebSearch", detail: "latest Swift release")
        #expect(step.liveLabel == "Searching \u{201C}latest Swift release\u{201D}")
        #expect(step.label == "latest Swift release")
    }

    /// Codex reports a search's query only once it's done.
    @Test func aSearchWithoutItsQueryYetSaysSo() {
        let step = ToolStep(name: "WebSearch", detail: "")
        #expect(step.liveLabel == "Searching the web")
        #expect(step.label == "Searched the web")
    }

    @Test func aFetchShowsItsHost() {
        let step = ToolStep(name: "WebFetch", detail: "https://www.swift.org/blog/")
        #expect(step.liveLabel == "Reading swift.org")
        #expect(step.label == "swift.org")
    }

    @Test func imageAndAgentStepsHaveClearLabelsAndSymbols() {
        let codexImage = ToolStep(name: "Image", detail: "")
        #expect(codexImage.liveLabel == "Generating image")
        #expect(codexImage.label == "Generated image")
        #expect(codexImage.symbol == "photo")

        let agyImage = ToolStep(name: "Image", detail: "Editing image")
        #expect(agyImage.liveLabel == "Editing image")
        #expect(agyImage.label == "Editing image")
        #expect(agyImage.symbol == "photo")

        let agent = ToolStep(name: "Agent", detail: "Researcher")
        #expect(agent.liveLabel == "Agent Researcher")
        #expect(agent.label == "Agent Researcher")
        #expect(agent.symbol == "person.2")
    }
}
