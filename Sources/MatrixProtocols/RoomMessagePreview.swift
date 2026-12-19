import Foundation

public struct RoomMessagePreview: Equatable, Sendable {
  public let senderName: String
  public let isOwn: Bool
  public let isFailed: Bool
  public let text: String
  public let date: Date

  public init(senderName: String, isOwn: Bool, isFailed: Bool = false, text: String, date: Date) {
    self.senderName = senderName
    self.isOwn = isOwn
    self.isFailed = isFailed
    self.text = text
    self.date = date
  }
}
