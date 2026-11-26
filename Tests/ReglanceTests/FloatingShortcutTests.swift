import AppKit
import ChatCore
import Testing
@testable import Reglance

/// The floating bar handles its own shortcuts, and they must match the way menus do: by the
/// letter ⌘ types. Dvorak - QWERTY ⌘ types "b" on the N key and Ukrainian "т"; only with ⌘
/// held do they type "n". Caps Lock adds a modifier and capitalises the letter.
@MainActor
@Suite(.headlessWindows)
struct FloatingShortcutTests {
    private struct Layout: CustomTestStringConvertible, Sendable {
        let name: String
        /// What the key types with ⌘ held, and with no modifiers.
        let characters: String
        let ignoringModifiers: String
        var modifiers: NSEvent.ModifierFlags = .command
        var testDescription: String { name }
    }

    nonisolated private static let layouts = [
        Layout(name: "Dvorak - QWERTY ⌘", characters: "n", ignoringModifiers: "b"),
        Layout(name: "Ukrainian", characters: "n", ignoringModifiers: "т"),
        Layout(name: "Caps Lock", characters: "N", ignoringModifiers: "N", modifiers: [.command, .capsLock]),
    ]

    private func key(_ characters: String, ignoringModifiers: String, keyCode: UInt16,
                     _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: ignoringModifiers,
                         isARepeat: false, keyCode: keyCode)!
    }

    private func openChat() async -> (FloatingPanelController, UUID, opened: () -> UUID?) {
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let id = chats.send("Hi", model: .sonnet, to: nil)
        await chats.waitForReply(id)
        var opened: UUID?
        let controller = FloatingPanelController(chats: chats, composer: makeComposer(chats: chats),
                                                 openInWindow: { opened = $0 })
        controller.composer.open(id)
        return (controller, id, { opened })
    }

    @Test(arguments: layouts)
    private func commandNStartsANewChat(in layout: Layout) async {
        let (controller, id, _) = await openChat()
        #expect(controller.composer.chatID == id)
        #expect(controller.handleShortcut(key(layout.characters, ignoringModifiers: layout.ignoringModifiers,
                                              keyCode: 45, layout.modifiers)))
        #expect(controller.composer.chatID == nil)
    }

    @Test func commandOOpensTheChatInDvorak() async {
        let (controller, id, opened) = await openChat()
        #expect(controller.handleShortcut(key("o", ignoringModifiers: "r", keyCode: 31, .command)))
        #expect(opened() == id)
    }

    @Test func lettersWithoutCommandAreTyped() async {
        let (controller, id, _) = await openChat()
        #expect(!controller.handleShortcut(key("n", ignoringModifiers: "n", keyCode: 45, [])))
        #expect(!controller.handleShortcut(key("N", ignoringModifiers: "N", keyCode: 45, .capsLock)))
        #expect(controller.composer.chatID == id)
    }
}
