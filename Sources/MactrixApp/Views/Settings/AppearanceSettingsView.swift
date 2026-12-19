import SwiftUI

struct AppearanceSettingsView: View {
  @AppStorage("fontSize") var fontSize: Int = 13
  @AppStorage(ImageAnimationPolicy.defaultsKey) private var imageAnimationPolicy:
    ImageAnimationPolicy = .always
  @AppStorage(SidebarLayout.mergeDirectsAndRoomsKey) private var mergeDirectsAndRooms: Bool = false
  @AppStorage(SidebarLayout.showMessagePreviewsKey) private var showMessagePreviews: Bool = false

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
      LabeledContent("Merge directs and rooms") {
        Toggle("Merge directs and rooms", isOn: $mergeDirectsAndRooms)
          .labelsHidden()
      }
      LabeledContent("Show message previews") {
        Toggle("Show message previews", isOn: $showMessagePreviews)
          .labelsHidden()
      }
    }
  }
}

enum SidebarLayout {
  static let mergeDirectsAndRoomsKey = "sidebarMergeDirectsAndRooms"
  static let showMessagePreviewsKey = "sidebarShowMessagePreviews"
}
