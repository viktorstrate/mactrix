import Foundation
import MactrixUI
import MatrixProtocols
import Testing

struct RoomRowPreviewTextTests {
  private let date = Date(timeIntervalSince1970: 1_800_000_000)

  private func preview(_ text: String, sender: String = "Alice", isOwn: Bool = false)
    -> RoomMessagePreview
  {
    RoomMessagePreview(senderName: sender, isOwn: isOwn, text: text, date: date)
  }

  @Test func groupRoomsPrefixTheSenderName() {
    #expect(RoomRow.previewText(for: preview("Hello"), isDirect: false) == "Alice: Hello")
  }

  @Test func directChatsShowOnlyTheText() {
    #expect(RoomRow.previewText(for: preview("Hi"), isDirect: true) == "Hi")
  }

  @Test func ownMessagesUseYou() {
    let own = preview("Hi", sender: "Me", isOwn: true)
    #expect(RoomRow.previewText(for: own, isDirect: true) == "You: Hi")
    #expect(RoomRow.previewText(for: own, isDirect: false) == "You: Hi")
  }

  @Test(arguments: ["Hello\nthere", "Hello\r\nthere", "Hello\n\n\nthere", "  Hello \n there  "])
  func flattensLinesIntoOne(text: String) {
    #expect(RoomRow.previewText(for: preview(text), isDirect: true) == "Hello there")
  }

  @Test(arguments: ["", "   ", "\n \n"])
  func blankTextDropsTheColon(text: String) {
    #expect(RoomRow.previewText(for: preview(text), isDirect: false) == "Alice")
    #expect(RoomRow.previewText(for: preview(text), isDirect: true) == "")
    #expect(RoomRow.previewText(for: preview(text, isOwn: true), isDirect: false) == "You")
  }
}

struct RoomRowPreviewDateTests {
  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()
  // 2027-01-15 12:00 UTC, mid-day so nearby times stay on the same calendar day.
  private let now = Date(timeIntervalSince1970: 1_800_014_400)

  private func text(for date: Date) -> String {
    RoomRow.previewDateText(for: date, now: now, calendar: calendar)
  }

  private func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
  private func weekday(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated)) }
  private func numeric(_ date: Date) -> String { date.formatted(date: .numeric, time: .omitted) }

  @Test func todayShowsTheTime() {
    let earlierToday = now.addingTimeInterval(-3600)
    #expect(text(for: earlierToday) == time(earlierToday))
  }

  @Test func futureDatesShowTheirTime() {
    let tomorrow = now.addingTimeInterval(86_400)
    #expect(text(for: tomorrow) == time(tomorrow))
  }

  @Test func lastSixDaysShowTheWeekday() throws {
    let threeDaysAgo = try #require(calendar.date(byAdding: .day, value: -3, to: now))
    let oldestWeekday = try #require(
      calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)))
    #expect(text(for: threeDaysAgo) == weekday(threeDaysAgo))
    #expect(text(for: oldestWeekday) == weekday(oldestWeekday))
  }

  @Test func olderDatesShowTheNumericDate() throws {
    let justTooOld = try #require(
      calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))
    ).addingTimeInterval(-1)
    let monthAgo = try #require(calendar.date(byAdding: .month, value: -1, to: now))
    #expect(text(for: justTooOld) == numeric(justTooOld))
    #expect(text(for: monthAgo) == numeric(monthAgo))
  }
}
