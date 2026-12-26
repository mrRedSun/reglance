# Contributing to ReGlance

Thanks for helping. This file covers building, testing and how the code fits together. The [README](README.md) is the user-facing page. [AGENTS.md](AGENTS.md) has the product and design rules every change follows. Read its Product and Design sections before proposing a feature.

Bugs and ideas go in [GitHub issues](https://github.com/mrRedSun/reglance/issues).

## Requirements

- macOS 26 or later (Liquid Glass), Apple Silicon
- Swift 6.2+ toolchain (Xcode 26 or later)
- Claude Code installed and logged in
- ffmpeg, only for regenerating the README images (`brew install ffmpeg`)

## Build and run

```sh
scripts/build-app.sh          # builds build/ReGlance.app (release, ad-hoc signed)
scripts/build-app.sh --open   # builds and launches it
```

The app opens its chats window at launch. You can copy `build/ReGlance.app` to `/Applications`.

For development:

```sh
swift build
swift test
swift run Reglance     # runs the app unbundled
```

Write a failing test before fixing a bug. AppKit tests have a few traps (no key window, SwiftUI probing sizes); AGENTS.md lists them.

## Demo mode

Demo mode runs the app on made-up chats with canned replies. Use it to show ReGlance off, record it, or take screenshots without exposing real conversations:

```sh
REGLANCE_DEMO=1 build/ReGlance.app/Contents/MacOS/Reglance
```

- `REGLANCE_DEMO=1` (or the `--demo` argument) uses a fresh temporary data folder each launch. `REGLANCE_DEMO=/some/folder` uses that folder and keeps it between launches.
- Replies come from `DemoClient` in-process. Nothing is sent to Claude.
- Agent mode settings go to a separate `app.reglance.demo` defaults domain, and the chats window doesn't save its frame.
- The chats and replies live in `Sources/ChatCore/DemoContent.swift`.

## README images

`scripts/capture-readme.sh` regenerates every screenshot and GIF in `docs/images/`, in light and dark. Each scene launches the app in demo mode with `REGLANCE_DEMO_SCENE`, which stages one shot over a gradient backdrop (`Sources/Reglance/DemoScene.swift`). The script then captures the region the app reports.

```sh
scripts/capture-readme.sh               # every scene, about two minutes
scripts/capture-readme.sh hero picker   # only these
```

Your terminal needs Screen Recording permission. Leave the mouse alone while it runs and turn on Do Not Disturb. To add a scene, add a case to `DemoScene.Name`, stage it in `play`, add it to the script's default list, and reference `docs/images/<scene>-light|dark` in the README.

## How it talks to the backends

Each chat runs on one CLI backend, chosen by the model it starts with: Claude Code, Codex, OpenCode or Antigravity. `BackendRouter` sends every turn and title request to the chat's own backend, so a conversation never reaches another provider. Agent mode runs on every backend, in the chat's folder with the CLI's own environment (see each backend below). Codex, OpenCode and Antigravity can be switched off in Settings.

The picker's models come from each CLI and are cached in `Models.json`; opening the bar or the chats window refreshes them at most hourly, and Check Again in Settings refreshes them at once:

- Claude Code answers the stream-json `initialize` control request with its model list (the one its `/model` picker shows, including a gateway's models) and exits without contacting a model.
- Codex answers `model/list`, OpenCode `/api/model` and `/api/provider`, and Antigravity `agy models`.

The picker offers the newest Claude and OpenAI model of each family (`ModelFamily`).

### Claude Code

Each message goes to `claude -p --input-format stream-json` as one JSON user message on stdin: images as base64 image blocks, PDFs as document blocks, text files inlined. The system prompt is in `Sources/ChatCore/SystemPrompt.swift`. It fills in today's date and the user's region, units and currency from macOS settings. In ordinary chats, the only tools enabled are WebSearch and WebFetch.

Each follow-up runs `claude -p … --resume <session> --fork-session`. Every reply therefore has its own session id, and regenerate resumes the session from before the last turn. The CLI keeps those sessions in its own store (`~/.claude/projects/`).

The app looks for `claude` in the usual install locations (`~/.local/bin`, Homebrew, npm, bun). If it isn't there, it asks the login shell, because apps launched from Finder don't get the shell `PATH`.

### Codex

Install Codex (`brew install --cask codex`) and run `codex` once to sign in; Settings checks both. Each turn starts its own `codex app-server` (JSON-RPC over stdio, ready in well under a second) in `CodexWorkdir/`, with Reglance's system prompt as the thread's base instructions, so replies stream token by token. A follow-up forks the previous reply's thread (`thread/fork`), so every reply has its own id, like Claude's `--fork-session`. Stop sends `turn/interrupt` and ends the process. The picker's models come from `model/list`.

Codex reads your own `~/.codex`, where its sign-in lives; Reglance never copies credentials. To keep a chat to web search, it disables every MCP server named in your `config.toml` and the features that add tools or run code (the shell, hooks, apps, plugins, skills, sub-agents, goals, image tools, the browser, computer use and memories), and runs each thread read-only with approvals off. If Codex still starts an MCP server or anything but a web search, the reply stops with an error. Your global `~/.codex/AGENTS.md` is still loaded, because Codex has no setting to skip it, and Codex chats appear in your Codex history. PDFs aren't supported.

An agent chat runs `codex app-server` without the lockdown, in the agent folder, so your config, MCP servers, skills and the folder's AGENTS.md apply. Codex keeps its own system prompt, and Reglance's widget instructions go in as developer instructions. Auto mode is the `workspace-write` sandbox with approvals on request, reviewed by Codex's `auto_review` subagent; bypassing is `danger-full-access` with approvals off. Any request Codex still sends to Reglance (an approval, an MCP elicitation, a question) is refused in the shape its method expects (`CodexServer.refuse`), because Reglance can't ask mid-turn. Commands, file changes and tool calls show as steps under Claude Code's tool names.

### OpenCode

Install OpenCode 2 (`brew install opencode`) and sign in to a provider with `opencode auth login`; Settings checks the version and the signed-in providers. OpenCode lists every model of every signed-in provider, so Settings has a list where you turn on the ones the picker shows.

Reglance runs its own `opencode serve` (the v2 API) on 127.0.0.1, on a free port, behind a random password per launch. It runs under a small shell holding a pipe from Reglance (`ParentGuard`), so it stops however Reglance ends, crashes and force quits included. It starts on the first OpenCode request and restarts when the system prompt changes (the date or your preferences), never during a reply. The server reads a private config folder (`OpenCodeWorkdir/Config`), so your OpenCode MCP servers, plugins and instructions stay out while your sign-ins still work. That config defines one agent, `reglance`, with Reglance's system prompt and permissions that deny everything except web fetch and search; anything else that starts stops the reply. Each reply is its own session, forked from the previous reply's, and Stop interrupts it. Images and PDFs work when the model accepts them.

Agent chats use a second server (`OpenCodeServer.agent`) with your own OpenCode environment: your config, agents, MCP servers and plugins, and each folder's AGENTS.md. Reglance adds one config layer through `OPENCODE_CONFIG_CONTENT`, an `instructions` entry pointing at `OpenCodeWorkdir/AgentInstructions.md` with the widget instructions. Each agent session runs your default agent in the agent folder (`location.directory`). Auto mode adds no rules, so your permission settings decide; bypassing adds an allow-everything rule, set again after each fork. The agent server rejects every permission request and cancels every question form, subagents' included (`declineQuestions`), so a turn never waits for an answer.

### Antigravity

Install Antigravity (`brew install --cask antigravity-cli`) and run `agy login` to sign in; Settings checks `--version` and `login --status`. Each turn runs its own `agy acp` subprocess (Agent Client Protocol, JSON-RPC 2.0 over stdio via `RPCProcess`). Follow-ups fork the previous reply's session (`session/fork`), so earlier ids stay unchanged for regenerate. Stop sends `session/cancel` and ends the process. Models come from `agy models`, with effort variants (`(Low)`, `(Medium)`, `(High)`, `(XHigh)`) grouped under their base model id. PDFs and mid-turn steering aren't supported.

To keep an ordinary chat to web search, Reglance writes `.agents/agents/reglance.md` in `AntigravityWorkdir/` (`excludeDefaultComponents: true`, empty MCP servers and skills, `search_web` and `read_url_content` only, Reglance's system prompt as the body) and launches `agy acp --agent reglance`. Global hooks in `~/.gemini/config/hooks.json` can't be disabled this way; any tool call outside the allowlist stops the reply with a violation, and every permission request is refused. Titles use a separate tool-less workspace agent (`reglance-title.md`).

An agent chat runs `agy acp` without `--agent` in the chosen folder, appending Reglance's widget instructions through `_meta.antigravity.systemPrompt.append` on `session/new` and `session/fork`. Auto mode sets `session/set_mode` to `auto` and declines any `session/request_permission` prompt; bypassing launches with `--dangerously-skip-permissions`. Tool calls show as steps under Claude Code's tool names.

Rich replies (charts, HTML widgets, documents) are fenced code blocks with a custom language tag. `design/widgets.md` has the format. A reply's Markdown between widgets is one attributed string in one read-only `NSTextView` (`MarkdownText`), so a selection runs across paragraphs, lists, code and tables.

## Updates

A Homebrew install updates itself (`Updater`). Once a day it reads `Formula/reglance.rb` on `main` from GitHub; when the formula's version is newer than the running app, it runs `brew update` and `brew upgrade mrredsun/reglance/reglance` (unless Settings › General turns automatic installs off), then offers Restart to Update in the menu bar menu, the app menu and Settings. It never restarts on its own. A local build, a `--HEAD` install and demo mode don't check. Because the updater reads the formula rather than the tags, installed copies see a release once `scripts/release.sh` has pushed the checksum commit.

## Where things live

Everything is stored under `~/Library/Application Support/Reglance/`:

- `Chats/<id>.json`: one file per chat (title, timestamps, model, effort, pin/archive state, agent folder, Claude session id, messages).
- `Chats/<id>/`: copies of that chat's attachments.
- `ClaudeWorkdir/`, `CodexWorkdir/`, `OpenCodeWorkdir/`, `AntigravityWorkdir/`: the empty folders each CLI runs in for ordinary chats, so no project files or instructions get picked up. Agent chats run in their chosen folder. `OpenCodeWorkdir/Config` is the OpenCode chat server's private config, `OpenCodeWorkdir/AgentInstructions.md` the agent server's widget instructions, and `AntigravityWorkdir/.agents/agents/` Antigravity's lockdown and title agents.
- `Models.json`: each backend's model list, as its CLI last gave it.

## Code layout

- `Sources/ChatCore`: no UI.
  - Shared: `ChatStreaming` (`ChatEvent`, `ContentBlock`, `ChatError`, `ChatStreamingClient`, and `TurnState`, the text and outcome every parser shares), `Backend` (the saved enum, `BackendDescriptor` and `BackendRouter`), `Models` (`ChatModel`, `ModelOption`, `ModelFamily`, `ModelIcon`), `Subprocess` (pipes, PATH, `CLILocator`, `RPCProcess`), `ChatTitle`, `SystemPrompt`.
  - One pair of files per backend: `ClaudeBackend`/`ClaudeClient` (model list, locator, stream-json parsing), `CodexBackend`/`CodexClient` (app-server and lockdown), `OpenCodeBackend`/`OpenCodeClient` (server, `ParentGuard`, SSE), `AntigravityBackend`/`AntigravityClient` (`agy acp`, lockdown agent, parser). A new backend adds a pair and one `Backend` case. `ClaudeDoctor` checks Claude's install.
  - Chats: `Chat`/`Message`, `TokenUsage` (a reply's tokens, context and cost), `Attachment`, `ReplyContent` (splits replies into markdown and widget blocks), `ChatStore` (JSON persistence), `ChatController` (shared observable state).
  - Demo and tests: `DemoMode`, `DemoContent`, `ScriptedClient` (plays back events and records requests, for both test targets).
- `Sources/Reglance`: the app.
  - Windows: `AppDelegate` (menus, status item, hotkey wiring), `FloatingPanel` (non-activating panel and its shortcuts), `MainWindow` (controller and title accessory), `Sidebar` (library list, rows, rename), `ConversationView`, `SettingsWindow` (toolbar tabs: login item, shortcut recorder and personal preferences; agent permissions; providers with their switches and doctor checks, which live in `ChatCore`), `WindowPresentation`, `WindowDragRegion`, `PanelResize` (the floating bar's saved size and the reply panel's resize edges).
  - Composer: `ComposerSession` (one per window: draft, attachments, model, effort, agent folder, picker and model lock, with send, new chat and agent-mode actions), `PromptBarView` (the one composer view both windows use), `PromptEditor` (native text, screenshot paste, Return that sends on release or talks while held), `Dictation` (on-device speech to text with `SpeechAnalyzer`, merged into the draft), `Attachments`, `ModelPickerView`, `ModelIconView`, `ModelLibrary` (the cached model lists and provider switches), `AgentMode` (confirmations, permissions, folder picker, badge), `PlayfulPrompts`.
  - Replies: `ReplyView` (expanded panel and `MessageView`, which renders every message in both windows), `ReplyBody` (markdown, chart and document cards), `HTMLWidget` (sandboxed web view), `MarkdownText` (the Markdown parser and the one text view a reply's text is selected in), `NerdStats` (the stats under replies while ⌥ is held, and `OptionKey`, which tracks it), `Controls` (shared small buttons).
  - Shared: `Preferences` (the app's defaults domain, `LastModelChoice`, `NewChatAfter`), `WindowMotion` (`BloomMotion`, `ComposerMotion` and sidebar layout), `HotKey` (Carbon global hotkey, no Accessibility permission needed, and the saved shortcut), `OpenCodeSettings`, `DemoScene` (README shots), `Updates` (the Homebrew updater), `SingleInstance` (quits or yields to other running copies at launch).
- `Tests`: each target has a `TestSupport.swift`. `ChatCoreTests` has temporary stores; `ReglanceTests` has the shared helpers (`makeChats`, `makeComposer`, `findView`, throwaway folders and preferences) and `HeadlessWindows.swift` the `.headlessWindows` trait.
- `Formula/reglance.rb`: the Homebrew formula. `scripts/build-app.sh` does the same build locally.
- `scripts/make-icon.swift`: draws the app icon and writes `Resources/AppIcon.icns`. Rerun it after changing the drawing.
- `scripts/capture-readme.sh`: regenerates `docs/images/`.
- `scripts/release.sh <version> [summary]`: bumps the version, tags, pushes and sets the formula checksum. `--dry-run` prints the steps.
- `.github/workflows/ci.yml`: builds with warnings as errors and runs `swift test` on macOS 26.
- `design/`: HTML mockups the UI follows.

## Releases

Homebrew builds from source: `Formula/reglance.rb` points at a tagged tarball and its sha256. To release, tag the commit, push the tag, then update the formula's URL and checksum.
