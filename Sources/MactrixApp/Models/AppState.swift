import AppKit
import Foundation
import MatrixIntegration
import OSLog
import Observation

/// The signed-in accounts, and the windows showing them.
///
/// Every account syncs in the background. Each window shows one account of its own choosing,
/// holding a weak reference to its client.
@MainActor @Observable
public final class AppState {
  public enum Restoration: Equatable {
    case pending
    case restored
    case failed(String)
  }

  public enum AccountError: LocalizedError {
    case alreadySignedIn(userID: String)

    public var errorDescription: String? {
      switch self {
      case .alreadySignedIn(let userID):
        String(localized: "You're already signed in as \(userID).")
      }
    }
  }

  /// Signed-in accounts in display order.
  public private(set) var accounts: [MatrixClient] = [] {
    didSet { updateNotificationLabels() }
  }
  /// The account of the most recently focused window, which new windows open on.
  public private(set) var lastFocusedAccountID: String?
  public private(set) var restoration: Restoration = .pending
  /// Open windows, most recently focused first.
  private var windows: [WeakWindowState] = []

  @ObservationIgnored private let accountStore: AccountStore
  @ObservationIgnored private var restoreTask: Task<Void, Never>?
  @ObservationIgnored private var lastAppliedDockUnreadCount: Int?
  @ObservationIgnored private var networkMonitor: NetworkMonitor?
  /// The Mac's network connection, passed on to every account.
  @ObservationIgnored private var networkConditions = NetworkConditions() {
    didSet {
      for client in accounts {
        client.networkConditions = networkConditions
      }
    }
  }

  /// Routes clicked notifications from every account.
  public let notificationRouter = NotificationRouter()

  public init() {
    // Before any account opens its stores.
    OpenFileLimit.raise()
    accountStore = AccountStore()
    observeDockBadge()
  }

  /// The account of the most recently focused window, which the Settings window shows.
  public var lastFocusedAccount: MatrixClient? {
    accounts.first { $0.storeID == lastFocusedAccountID }
  }

  /// The number of unread rooms across accounts other than `accountID`.
  public func unreadRoomCount(excludingAccountID accountID: String?) -> Int {
    accounts.reduce(0) { count, account in
      guard account.storeID != accountID, !account.authenticationFailed else { return count }
      return count + account.unreadRoomCount
    }
  }

  /// Restores stored accounts and starts syncing them. Multiple windows share the same attempt.
  public func restoreAccounts() async {
    if let restoreTask {
      await restoreTask.value
      return
    }
    guard restoration == .pending else { return }
    let task = Task {
      await performRestore()
      restoreTask = nil
    }
    restoreTask = task
    await task.value
  }

  func retryAccountRestore() async {
    guard case .failed = restoration else { return }
    restoration = .pending
    await restoreAccounts()
  }

  private func performRestore() async {
    let result = await MatrixClient.restoreAll(
      accountStore: accountStore, excluding: Set(accounts.map(\.storeID)))
    let order = result.storeOrder
    accounts = (accounts + result.clients).sorted {
      (order.firstIndex(of: $0.storeID) ?? order.count)
        < (order.firstIndex(of: $1.storeID) ?? order.count)
    }
    let message = Self.restoreErrorMessage(result)
    restoration = message.map(Restoration.failed) ?? .restored
    setLastFocusedAccount(accountStore.lastFocusedStoreID, persist: message == nil)
    for window in openWindows {
      attach(window)
    }
    for client in result.clients {
      startSync(client)
    }
    if networkMonitor == nil {
      networkMonitor = NetworkMonitor(
        onConditionsChange: { [weak self] conditions in
          self?.networkConditions = conditions
        },
        onReconnect: { [weak self] in self?.reconnectAccounts() })
    }
  }

  private static func restoreErrorMessage(_ result: MatrixClient.RestoreResult) -> String? {
    if let error = result.inventoryError {
      return String(localized: "Could not list saved accounts: \(error.localizedDescription)")
    }
    if let error = result.migrationError {
      return String(localized: "Could not restore a legacy account: \(error.localizedDescription)")
    }
    if let error = result.storeOrder.lazy.compactMap({ result.accountErrors[$0] }).first {
      return error.localizedDescription
    }
    return nil
  }

  /// Restarts every account's sync, so accounts that went offline reconnect now that the network
  /// is back instead of at their next scheduled check. Accounts already online are unaffected.
  private func reconnectAccounts() {
    for client in accounts {
      startSync(client)
    }
  }

  /// Adds a newly signed-in account and shows it in `windowState`.
  ///
  /// Signing in to an account that is already listed is rejected: the new session is signed out
  /// again so it doesn't linger as an extra device. If the listed account was signed out by the
  /// server, the new session replaces it, in every window showing it.
  public func add(_ client: MatrixClient, in windowState: WindowState) async throws {
    if let existing = accounts.first(where: { $0.userID == client.userID }) {
      if existing.authenticationFailed {
        let index = accounts.firstIndex { $0 === existing }!
        let replacedWindows = openWindows.filter { $0.accountID == existing.storeID }
        await discard(existing)
        accounts.insert(client, at: min(index, accounts.count))
        if restoration == .restored {
          accountStore.setOrder(accounts.map(\.storeID))
        }
        for window in replacedWindows {
          show(client, in: window)
        }
      } else {
        Logger.matrixClient.info("Rejecting duplicate sign-in for store \(client.storeID)")
        await discard(client)
        show(existing, in: windowState)
        throw AccountError.alreadySignedIn(userID: client.userID)
      }
    } else {
      accounts.append(client)
    }
    show(client, in: windowState)
    startSync(client)
  }

  /// Shows `account` in `windowState`.
  public func show(_ account: MatrixClient, in windowState: WindowState) {
    windowState.showAccount(account, knownAccountIDs: knownAccountIDs)
    if windowState === openWindows.first {
      setLastFocusedAccount(account.storeID)
    }
  }

  /// Signs out of `client` and removes it, switching the windows that showed it to another account.
  public func remove(_ client: MatrixClient) async {
    accounts.removeAll { $0 === client }
    // Switch before signing out, which waits for the server.
    if lastFocusedAccountID == client.storeID {
      setLastFocusedAccount(nil)
    }
    for window in openWindows where window.accountID == client.storeID {
      attach(window)
    }
    await discard(client)
  }

  /// Signs out of the account the Settings window shows.
  public func reset() async throws {
    guard let lastFocusedAccount else { return }
    await remove(lastFocusedAccount)
  }

  // MARK: Windows

  /// Records that `windowState` is open, and shows an account in it once accounts are restored.
  public func register(_ windowState: WindowState) {
    windows.removeAll { $0.value == nil || $0.value === windowState }
    windows.append(WeakWindowState(windowState))
    if restoration != .pending {
      attach(windowState)
    }
  }

  /// Records that `windowState`'s window closed, so nothing is routed to it.
  public func unregister(_ windowState: WindowState) {
    windows.removeAll { $0.value == nil || $0.value === windowState }
  }

  /// Records that `windowState` is the focused window.
  public func focus(_ windowState: WindowState) {
    windows.removeAll { $0.value == nil || $0.value === windowState }
    windows.insert(WeakWindowState(windowState), at: 0)
    if let account = windowState.matrixClient, accounts.contains(where: { $0 === account }) {
      setLastFocusedAccount(account.storeID)
    }
  }

  /// Open windows, most recently focused first.
  var openWindows: [WindowState] {
    windows.compactMap(\.value)
  }

  /// Connects `windowState` to its account's client, or to a fallback if its account is gone.
  ///
  /// A window keeps its own account if it still exists. Otherwise it shows the last focused
  /// window's account, then the first account.
  func attach(_ windowState: WindowState) {
    let account = Self.accountToShow(
      windowAccountID: windowState.accountID, lastFocusedAccountID: lastFocusedAccountID,
      accountIDs: accounts.map(\.storeID)
    ).flatMap { id in accounts.first { $0.storeID == id } }
    guard account !== windowState.matrixClient || account?.storeID != windowState.accountID else {
      return
    }
    windowState.showAccount(account, knownAccountIDs: knownAccountIDs)
  }

  /// The window that handles `accountID`'s verification requests: the most recently focused
  /// window showing that account.
  func verificationWindow(forAccountID accountID: String?) -> WindowState? {
    guard let accountID else { return nil }
    return openWindows.first { $0.accountID == accountID }
  }

  /// Accounts with a verification request that no window shows, which the frontmost window's
  /// switcher flags.
  var accountsWithUnseenVerificationRequests: [MatrixClient] {
    accounts.filter { account in
      account.sessionVerificationRequest != nil
        && !openWindows.contains { $0.accountID == account.storeID }
    }
  }

  /// Which account a window shows, given the account it showed before.
  static func accountToShow(
    windowAccountID: String?, lastFocusedAccountID: String?, accountIDs: [String]
  ) -> String? {
    [windowAccountID, lastFocusedAccountID].lazy.compactMap { $0 }
      .first { accountIDs.contains($0) } ?? accountIDs.first
  }

  private var knownAccountIDs: Set<String>? {
    restoration == .restored ? Set(accounts.map(\.storeID)) : nil
  }

  private func setLastFocusedAccount(_ storeID: String?, persist: Bool = true) {
    let storeID =
      storeID.flatMap { id in accounts.contains { $0.storeID == id } ? id : nil }
      ?? accounts.first?.storeID
    lastFocusedAccountID = storeID
    if persist {
      accountStore.lastFocusedStoreID = storeID
    }
    // Banners for the focused window's account would duplicate what is on screen.
    notificationRouter.activeAccountID = storeID
  }

  private func discard(_ client: MatrixClient) async {
    accounts.removeAll { $0 === client }
    do {
      try await client.reset()
    } catch {
      Logger.viewCycle.error("Failed to reset matrix client: \(error)")
    }
  }

  /// Opens the room of a clicked notification.
  ///
  /// The room opens in the most recently focused window already showing its account, brought to
  /// the front. If no window shows the account, the frontmost window switches to it.
  public func showNotificationTarget() {
    // A click that launched the app arrives before accounts are restored or a window opens;
    // handle it afterwards.
    guard restoration != .pending, let target = notificationRouter.pendingTarget,
      let windowState = Self.window(forAccountID: target.accountID, in: openWindows)
    else { return }
    if let accountID = target.accountID {
      guard let account = accounts.first(where: { $0.storeID == accountID }) else {
        if restoration == .restored {
          notificationRouter.pendingTarget = nil
          Logger.viewCycle.info("Ignoring notification from a removed account")
        }
        return
      }
      // Switch the window now so the room below isn't treated as the previous account's.
      show(account, in: windowState)
    }
    notificationRouter.pendingTarget = nil
    windowState.selectedRoomId = target.roomId
    windowState.bringToFront()
  }

  /// The window to show something of `accountID` in: the most recently focused window showing
  /// that account, or else the frontmost window. `windows` is ordered most recently focused first.
  static func window(forAccountID accountID: String?, in windows: [WindowState]) -> WindowState? {
    windows.first { accountID != nil && $0.accountID == accountID } ?? windows.first
  }

  /// Names the receiving account in notifications once more than one account is signed in.
  private func updateNotificationLabels() {
    let showsLabels = accounts.count > 1
    for account in accounts {
      account.notifications.accountLabel = showsLabels ? account.userID : nil
    }
  }

  /// Shows the number of unread rooms across all accounts on the Dock icon.
  private func observeDockBadge() {
    let count = withObservationTracking {
      accounts.reduce(0) { $0 + $1.unreadRoomCount }
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observeDockBadge()
      }
    }

    guard count != lastAppliedDockUnreadCount else { return }
    NSApp?.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    lastAppliedDockUnreadCount = count
  }

  private func startSync(_ client: MatrixClient) {
    client.networkConditions = networkConditions
    Task { await client.startSync() }
  }
}

private struct WeakWindowState {
  weak var value: WindowState?

  init(_ value: WindowState) {
    self.value = value
  }
}
