import MatrixProtocols
import MatrixRustSDK
import Testing

@testable import MatrixIntegration

struct RoomNotificationModeTests {
  typealias SDKMode = MatrixRustSDK.RoomNotificationMode
  typealias Mode = MatrixProtocols.RoomNotificationMode

  @Test(arguments: [
    (SDKMode.allMessages, Mode.allMessages),
    (.mentionsAndKeywordsOnly, .mentionsAndKeywordsOnly),
    (.mute, .mute),
  ])
  func mapsSDKModeToModel(
    sdk: MatrixRustSDK.RoomNotificationMode, model: MatrixProtocols.RoomNotificationMode
  ) {
    #expect(sdk.asModel == model)
    #expect(model.asSDK == sdk)
  }
}

struct RoomNotificationChoiceTests {
  @Test func noOverrideSelectsDefault() {
    #expect(RoomNotificationChoice(userDefinedMode: nil) == .useDefault)
  }

  @Test(arguments: MatrixProtocols.RoomNotificationMode.allCases)
  func overrideSelectsItsMode(mode: MatrixProtocols.RoomNotificationMode) {
    #expect(RoomNotificationChoice(userDefinedMode: mode) == .mode(mode))
  }

  @Test func listsDefaultFirstThenEveryMode() {
    #expect(
      RoomNotificationChoice.allCases == [
        .useDefault, .mode(.allMessages), .mode(.mentionsAndKeywordsOnly), .mode(.mute),
      ])
  }

  @Test(arguments: RoomNotificationChoice.allCases)
  func choosingTheSelectedItemDoesNothing(choice: RoomNotificationChoice) {
    #expect(choice.action(from: choice) == nil)
  }

  @Test func choosingDefaultRestoresIt() {
    #expect(RoomNotificationChoice.useDefault.action(from: .mode(.mute)) == .restoreDefault)
  }

  @Test func choosingAModeSetsIt() {
    #expect(RoomNotificationChoice.mode(.mute).action(from: .useDefault) == .set(.mute))
    #expect(
      RoomNotificationChoice.mode(.allMessages).action(from: .mode(.mute)) == .set(.allMessages))
  }
}
