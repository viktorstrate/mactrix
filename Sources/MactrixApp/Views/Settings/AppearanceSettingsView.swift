import SwiftUI

struct AppearanceSettingsView: View {
  @AppStorage("fontSize") var fontSize: Int = 13
  @AppStorage(ImageAnimationPolicy.defaultsKey) private var imageAnimationPolicy:
    ImageAnimationPolicy = .always
  @AppStorage(SidebarLayout.mergeDirectsAndRoomsKey) private var mergeDirectsAndRooms: Bool = false
  @AppStorage(TimelineTypography.compactMessagesKey) private var compactMessages: Bool = false

  var body: some View {
    Form {
      Picker("Image animation", selection: $imageAnimationPolicy) {
        ForEach(ImageAnimationPolicy.allCases, id: \.self) { policy in
          Text(policy.title).tag(policy)
        }
      }
      Picker("Font size", selection: $fontSize) {
        ForEach(8..<25) {
          Text(verbatim: "\($0)")
            .tag($0)
        }
      }
      LabeledContent("Compact messages") {
        Toggle("Compact messages", isOn: $compactMessages)
          .labelsHidden()
      }
      LabeledContent("Merge directs and rooms") {
        Toggle("Merge directs and rooms", isOn: $mergeDirectsAndRooms)
          .labelsHidden()
      }
    }
  }
}

enum SidebarLayout {
  static let mergeDirectsAndRoomsKey = "sidebarMergeDirectsAndRooms"
}
