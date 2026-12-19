import Foundation
import MatrixRustSDK
import Testing

@testable import MatrixIntegration

struct LatestEventPreviewTests {
  private let timestamp: Timestamp = 1_800_000_000_000
  private let sender = "@alice:example.org"

  private func ready(_ name: String?, ambiguous: Bool = false) -> ProfileDetails {
    .ready(
      displayName: name, displayNameAmbiguous: ambiguous, avatarUrl: nil, status: nil, call: nil)
  }

  private func remote(profile: ProfileDetails, isOwn: Bool = false) -> LatestEventValue {
    .remote(
      timestamp: timestamp, sender: sender, isOwn: isOwn, profile: profile, content: .callInvite)
  }

  private func local(state: LatestEventValueLocalState) -> LatestEventValue {
    .local(
      timestamp: timestamp, sender: sender, profile: ready("Alice"), content: .callInvite,
      state: state)
  }

  @Test func noEventOrInviteHasNoPreview() {
    #expect(LatestEventValue.none.messagePreview == nil)
    #expect(
      LatestEventValue.remoteInvite(inviter: sender, inviterProfile: ready("Alice"))
        .messagePreview == nil)
  }

  @Test func remoteEventMapsItsFields() throws {
    let preview = try #require(remote(profile: ready("Alice")).messagePreview)
    #expect(preview.senderName == "Alice")
    #expect(!preview.isOwn)
    #expect(!preview.isFailed)
    #expect(preview.text == TimelineItemContent.callInvite.userInterfaceText)
    #expect(preview.date == Date(timeIntervalSince1970: 1_800_000_000))
  }

  @Test func remoteEventKeepsIsOwn() {
    #expect(remote(profile: ready("Alice"), isOwn: true).messagePreview?.isOwn == true)
  }

  @Test(arguments: [
    ProfileDetails.ready(
      displayName: nil, displayNameAmbiguous: false, avatarUrl: nil, status: nil, call: nil),
    .pending, .unavailable, .error(message: "boom"),
  ])
  func missingDisplayNameFallsBackToTheUserID(profile: ProfileDetails) {
    #expect(remote(profile: profile).messagePreview?.senderName == sender)
  }

  @Test func ambiguousDisplayNameAddsTheUserID() {
    #expect(
      remote(profile: ready("Alice", ambiguous: true)).messagePreview?.senderName
        == "Alice (\(sender))")
  }

  @Test(arguments: [LatestEventValueLocalState.isSending, .hasBeenSent])
  func localEventIsOwnAndNotFailed(state: LatestEventValueLocalState) throws {
    let preview = try #require(local(state: state).messagePreview)
    #expect(preview.isOwn)
    #expect(!preview.isFailed)
  }

  @Test func unsendableLocalEventIsFailed() {
    #expect(local(state: .cannotBeSent).messagePreview?.isFailed == true)
  }
}
