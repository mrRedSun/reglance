import AppKit
import ChatCore
import SwiftUI

enum SidebarSection: String, CaseIterable {
    case pinned = "Pinned"
    case today = "Today"
    case yesterday = "Yesterday"
    case earlier = "Earlier"

    static func groups(_ chats: [Chat], search: String, now: Date, calendar: Calendar) -> [Self: [Chat]] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        return Dictionary(grouping: chats.lazy.filter {
            query.isEmpty || $0.title.localizedStandardContains(query)
        }) { chat in
            if chat.isPinned { return .pinned }
            if chat.updatedAt >= today { return .today }
            if chat.updatedAt >= yesterday { return .yesterday }
            return .earlier
        }
    }
}

/// The chats window's content: the library sidebar and the conversation beside it.
struct MainView: View {
    let chats: ChatController
    @Bindable var window: MainWindowModel
    @State private var search = ""
    @State private var renamingChat: Chat?
    @State private var deletingChat: Chat?
    @State private var deletionError: String?

    @Environment(\.calendar) private var calendar
    @State private var now = Date.now

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                Picker("Library", selection: Binding(get: { window.showsArchive }, set: window.showArchive)) {
                    Text("Chats").tag(false)
                    Text("Archive").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                let groups = SidebarSection.groups(window.showsArchive ? chats.archivedChats : chats.activeChats,
                                                   search: search, now: now, calendar: calendar)
                List(selection: $window.selection) {
                    ForEach(SidebarSection.allCases, id: \.self) { section in
                        if let items = groups[section] {
                            Section(section.rawValue) {
                                rows(items)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .overlay {
                    if groups.isEmpty {
                        Text(search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? (window.showsArchive ? "No archived chats" : "No chats yet")
                             : "No matching chats")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = .now }
            .searchable(text: $search, placement: .sidebar, prompt: "Search chat titles")
            .toolbar(removing: .sidebarToggle)
            .alert("Couldn't Delete Chat", isPresented: Binding(
                get: { deletionError != nil },
                set: { if !$0 { deletionError = nil } }
            )) {
                Button("OK", role: .cancel) { deletionError = nil }
            } message: {
                Text(deletionError ?? "")
            }
        } detail: {
            ConversationView(chats: chats, window: window)
                // Each conversation starts its own scroll position. The draft lives in the
                // composer session, so turning agent mode on keeps it.
                .id(window.selection ?? window.conversationID)
        }
        // These are window actions, not sidebar items. Trailing placement is
        // independent of the moving split divider, so both controls stay put.
        .toolbar {
            // The title lives in a native accessory; keep flexible space before the actions.
            ToolbarItem(placement: .automatic) { Spacer() }
            ToolbarItem(id: "newChat", placement: .primaryAction) {
                Button("New Chat", systemImage: "square.and.pencil") { window.newChat() }
                    .help("New Chat")
            }
        }
        .frame(minWidth: 900, minHeight: 620)
        .sheet(item: $renamingChat) { chat in
            RenameChatSheet(title: chat.title) { title in
                chats.rename(chat.id, to: title)
            }
        }
        .alert("Delete Chat?", isPresented: Binding(
            get: { deletingChat != nil },
            set: { if !$0 { deletingChat = nil } }
        ), presenting: deletingChat) { chat in
            Button("Delete", role: .destructive) {
                do {
                    try chats.delete(chat.id)
                    if window.selection == chat.id { window.selection = nil }
                } catch {
                    deletionError = error.localizedDescription
                }
                deletingChat = nil
            }
            Button("Cancel", role: .cancel) { deletingChat = nil }
        } message: { chat in
            Text("Delete \"\(chat.title)\" and its attachment copies from ReGlance? This cannot be undone. Claude CLI session history is not deleted.")
        }
        .onChange(of: chats.chat(window.selection)?.isArchived) {
            if let selected = chats.chat(window.selection), selected.isArchived != window.showsArchive {
                window.selection = nil
            }
        }
        .onChange(of: chats.chat(window.selection)?.id) {
            if window.selection != nil, chats.chat(window.selection) == nil { window.selection = nil }
        }
    }

    private func rows(_ items: [Chat]) -> some View {
        ForEach(items) { chat in
            SidebarRow(chat: chat, isReplying: chats.isStreaming(chat.id), now: now)
            .tag(chat.id)
            .contextMenu {
                Button("Rename…", systemImage: "pencil") { renamingChat = chat }
                Button(chat.isPinned ? "Unpin" : "Pin", systemImage: chat.isPinned ? "pin.slash" : "pin") {
                    chats.setPinned(!chat.isPinned, for: chat.id)
                }
                Button(chat.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox") {
                    chats.setArchived(!chat.isArchived, for: chat.id)
                    if window.selection == chat.id { window.selection = nil }
                }
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { deletingChat = chat }
            }
        }
    }
}

private struct SidebarRow: View {
    let chat: Chat
    let isReplying: Bool
    let now: Date
    @Environment(\.calendar) private var calendar

    private var timestamp: Date.FormatStyle {
        if calendar.isDate(chat.updatedAt, inSameDayAs: now) {
            return .dateTime.hour().minute()
        }
        let date = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return calendar.isDate(chat.updatedAt, equalTo: now, toGranularity: .year) ? date : date.year()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(chat.title)
                    .lineLimit(2)
                    .fontWeight(.medium)
                if chat.isAgent {
                    AgentModeBadge(permissions: chat.agentPermissions, compact: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isReplying {
                ProgressView().controlSize(.small).accessibilityLabel("Replying")
            } else {
                Text(chat.updatedAt, format: timestamp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .help(chat.title)
    }
}

private struct RenameChatSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var title: String
    let onSave: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Rename Chat").font(.headline)
            TextField("Chat title", text: $title)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 400)
    }

    private func save() {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onSave(title)
        dismiss()
    }
}
