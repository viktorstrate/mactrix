import Foundation
import OSLog

/// Moves accounts once; later sign-ins in a Legacy Keychain build are not imported.
enum DataProtectionKeychainMigration {
  private static let completionKey = "accounts.dataProtectionKeychainMigrationCompleted"

  static func runIfNeeded() throws {
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: completionKey) else { return }

    let legacy = AppKeychain(useDataProtectionKeychain: false)
    let destination = AppKeychain(useDataProtectionKeychain: true)
    try AccountStore(keychain: legacy, defaults: defaults)
      .migrateLegacyIfNeeded(requiringLegacyDeletion: true)

    let decoder = JSONDecoder()
    for key in try legacy.keys(withPrefix: AccountStore.sessionKeyPrefix) {
      guard let data = try legacy.load(forKey: key) else {
        throw AccountStoreError.sessionDisappeared
      }
      let source = try decoder.decode(UserSession.self, from: data)
      guard AccountStore.sessionKey(for: source.storeID) == key else {
        throw AccountStoreError.migrationVerificationFailed
      }

      if let existingData = try destination.load(forKey: key) {
        // A retry must not overwrite an existing session, whose tokens may have been refreshed.
        let existing = try decoder.decode(UserSession.self, from: existingData)
        guard
          existing.storeID == source.storeID, existing.storePassphrase == source.storePassphrase,
          existing.userID == source.userID, existing.deviceID == source.deviceID,
          existing.homeserverURL == source.homeserverURL
        else { throw AccountStoreError.migrationVerificationFailed }
      } else {
        try destination.save(data, forKey: key)
        guard try destination.load(forKey: key) == data else {
          throw AccountStoreError.migrationVerificationFailed
        }
      }
      try legacy.delete(forKey: key)
    }

    defaults.set(true, forKey: completionKey)
    Logger.matrixClient.info("Data Protection Keychain migration completed")
  }
}
