import ChatCore
import Foundation
import Testing
@testable import Reglance

@Test func sidebarGroupsByLocalDayAndKeepsPinnedChatsSeparate() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    // Yesterday was only 23 hours long.
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12)))
    let midnight = calendar.startOfDay(for: now)
    let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: midnight))
    var pinned = Chat(firstMessage: "Travel", model: .sonnet)
    pinned.isPinned = true
    pinned.updatedAt = now
    var recent = Chat(firstMessage: "Travel plans", model: .sonnet)
    recent.updatedAt = midnight
    var previous = Chat(firstMessage: "Notes", model: .sonnet)
    previous.updatedAt = yesterday
    var older = Chat(firstMessage: "Packing", model: .sonnet)
    older.updatedAt = yesterday.addingTimeInterval(-1)
    let chats = [pinned, recent, previous, older]
    let groups = SidebarSection.groups(chats, search: " ", now: now, calendar: calendar)
    #expect(groups == [.pinned: [pinned], .today: [recent], .yesterday: [previous], .earlier: [older]])
    let filtered = SidebarSection.groups(chats, search: " TRAVEL ", now: now, calendar: calendar)
    #expect(filtered == [.pinned: [pinned], .today: [recent]])
}
