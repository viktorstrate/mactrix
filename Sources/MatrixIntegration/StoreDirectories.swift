import Foundation

/// Locations of the per-account SQLite stores, which are named by `storeID`.
enum StoreDirectories {
  static let appDirectoryName = "dk.qpqp.mactrix"

  static var dataRoot: URL {
    URL.applicationSupportDirectory.appending(component: appDirectoryName)
  }

  static var cachesRoot: URL {
    URL.cachesDirectory.appending(component: appDirectoryName)
  }

  static func data(for storeID: String) -> URL {
    dataRoot.appending(component: storeID)
  }

  static func caches(for storeID: String) -> URL {
    cachesRoot.appending(component: storeID)
  }

  /// Attempts to remove both stores on sign-out, even if one deletion fails.
  static func remove(data: URL, caches: URL) throws {
    var firstError: (any Error)?
    for directory in [data, caches] {
      do {
        try FileManager.default.removeItem(at: directory)
      } catch let error as CocoaError where error.code == .fileNoSuchFile {
        continue
      } catch {
        firstError = firstError ?? error
      }
    }
    if let firstError { throw firstError }
  }
}
