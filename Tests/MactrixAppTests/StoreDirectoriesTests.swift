import Foundation
import Testing

@testable import MatrixIntegration

struct StoreDirectoriesTests {
  @Test func removesOnlyTheRequestedStoresAndToleratesMissingDirectories() throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory.appending(
      component: "StoreDirectoriesTests-\(UUID())")
    try fileManager.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fileManager.removeItem(at: root) }

    let data = root.appending(component: "data")
    let caches = root.appending(component: "caches")
    let other = root.appending(component: "other")
    for directory in [data, caches, other] {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    try StoreDirectories.remove(data: data, caches: caches)
    try StoreDirectories.remove(data: data, caches: caches)

    #expect(!fileManager.fileExists(atPath: data.path))
    #expect(!fileManager.fileExists(atPath: caches.path))
    #expect(fileManager.fileExists(atPath: other.path))
  }
}
