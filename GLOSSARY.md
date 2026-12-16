# Glossary

The words this project uses for its own concepts. Use them in code, issues and docs.

**ReGlance / Reglance.** ReGlance is the product name: window titles, the menu bar, the README. Reglance, with a lower-case g, is the code name: the Swift module and executable, the data folder `~/Library/Application Support/Reglance`, the `app.reglance` bundle id and the Homebrew formula. *Not to be confused with* each other in prose: user-facing text says ReGlance.

**Backend.** One of the CLIs a chat runs on: Claude Code (`claude -p`), Codex (`codex app-server`), OpenCode (`opencode serve`) or Antigravity (`agy acp`). The `Backend` enum. A chat never moves to another backend.

**Chat.** One conversation, saved as a JSON file with its messages, model, effort and session id (`Chat`). *Not to be confused with* the chats window, which lists them.

**Turn.** One message sent and the reply it gets back. Each turn starts or resumes a backend session. Messages steered into a turn join it, each with a reply of its own.

**Steering.** Sending a message while a reply streams: Return or the send button adds it to the running turn instead of waiting for the next one (`Steering`; Claude Code's stdin, Codex's `turn/steer`, an OpenCode prompt to the busy session; Antigravity doesn't support steering yet, so messages wait for the next turn). The reply splits where the CLI takes the message, which can be after the current model call ends. A message the turn ends without taking, finished or stopped, is sent as the next turn. The send button turns into Stop only while the composer is empty.

**Reply.** The assistant message a turn produces: streamed text, thinking, tool steps and usage. Shown by `MessageView`.

**Session.** The backend's own record of a conversation, kept by the CLI, not by ReGlance. A chat stores the latest session id; each reply stores the session right after it. Each turn *forks* the previous reply's session rather than resuming it in place, so earlier ids stay unchanged and regenerate can go back one reply.

**Agent mode.** A chat that runs its backend's CLI with the person's full environment in a chosen folder, approved by auto mode (each CLI's own safeguard: Claude Code's auto mode, Codex's sandbox with auto-review, OpenCode's permission settings with any question declined, Antigravity's auto mode with any approval prompt declined) or with permissions bypassed. Fixed when the chat starts; works on every backend. Turned on with the Agent button, ⌘⇧A, or "/" typed into the empty composer of a new chat (the slash isn't kept); Delete in the empty composer turns it off before the chat starts. *Not to be confused with* an ordinary chat, which is locked to web search.

**Lockdown.** What keeps an ordinary chat to web search: ReGlance's system prompt, no skills, MCP, plugins or shell, and a check that ends the turn if any other tool appears (`CodexLockdown`, `CodexClient.allowedItemTypes`, `OpenCodeStreamParser.allowedTools`, `AntigravityLockdown`).

**Guard.** The small shell (`ParentGuard`, shown as `reglance-guard`) between ReGlance and a long-lived CLI server, so the server stops however ReGlance ends, crashes included. *Not to be confused with* the lockdown.

**Composer.** The text field with the agent toggle, model pill and send button (`PromptBarView`). There is one composer view, used by both windows. Each window has its own composer session (`ComposerSession`): the draft, attachments, model, effort and agent folder, and the actions both windows share.

**Floating bar.** The non-activating panel opened with ⌥Space (`FloatingPanel`). It grows upward into a reply panel once a chat starts. Dragging its empty glass moves it anywhere on screen; the glass stops at the menu bar and the bottom of the screen. Dragging the reply panel's top edge, sides or top corners resizes it; the bar shares the width, and the size is kept until the next resize (`FloatingPanelSize`).

**Chats window.** The main window: a sidebar of chats and archive, and the open conversation with its own composer (`MainWindow`).

**Picker.** The card that grows out of the model pill, listing each backend's models and efforts (`ModelPickerView`). Names and efforts come from each CLI's model list, cached in `Models.json`.

**Model lock.** Keeps the composer's model on the open chat's backend, so a chat never moves to another provider (`ComposerSession.applyModelLock`).

**Widget.** A fenced block in a reply that renders as a card: ```` ```chart ````, ```` ```html ```` or ```` ```document ```` (`ReplyContent`, `ReplyBody`, `HTMLWidget`).

**Demo mode / demo scene.** Demo mode swaps real chats and CLIs for made-up content (`DemoMode`, `DemoContent`). A demo scene is one scripted shot of it that `scripts/capture-readme.sh` records for `docs/images/` (`DemoScene`).

**Dictation.** Speech typed into the composer as you talk, on-device with Apple's dictation model (`Dictation`, `SpeechRecognizer`). The mic button or ⌘⇧D starts and stops it, and the composer glows orange like the menu bar mic indicator while it listens; holding Return starts it too (hold to talk): the mic comes on after 200 ms, so a tap still just sends, and letting go after 2 s sends the speech, while letting go sooner throws it away. *Not to be confused with* sending audio: the models only ever get text.

**Update.** A newer release a Homebrew install finds in the formula on GitHub and installs with `brew upgrade`, then runs after Restart to Update (`Updater`). Only Homebrew installs update; ReGlance never restarts on its own.

**Nerd stats.** The token, cache, speed, cost and context figures shown under replies while ⌥ is held on its own (`TokenUsage`, `NerdStatsView`, `OptionKey`).
