import AppKit
import Combine
import Sparkle
import SwiftUI

/// Reject incomplete release settings before Sparkle can make any network requests.
struct AppUpdateConfiguration {
  enum ConfigurationError: Error, Equatable {
    case disabled, invalidFeed, invalidPublicKey
  }

  let feedURL: URL
  let publicKey: String

  init(info: [String: Any]) throws {
    guard (info["BookshelfUpdatesEnabled"] as? String)?.uppercased() == "YES" else {
      throw ConfigurationError.disabled
    }
    guard let feed = info["SUFeedURL"] as? String,
      !feed.contains("$("), !feed.contains("REPLACE"),
      let url = URL(string: feed), url.scheme == "https",
      let host = url.host, !host.isEmpty, host != "example.com",
      url.user == nil, url.password == nil, url.fragment == nil
    else { throw ConfigurationError.invalidFeed }
    guard let key = info["SUPublicEDKey"] as? String,
      let bytes = Data(base64Encoded: key), bytes.count == 32,
      bytes.base64EncodedString() == key
    else { throw ConfigurationError.invalidPublicKey }
    feedURL = url
    publicKey = key
  }
}

@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
  @Published private(set) var canCheckForUpdates = true
  @Published private(set) var isAvailable = false
  @Published private(set) var automaticallyChecksForUpdates = false
  @Published private(set) var automaticallyDownloadsUpdates = false
  @Published private(set) var installationPaused = false
  private let backups: AutomaticBackupController?
  @Published private(set) var preparingBackup = false
  private var approvedVersion: String?
  private var deferredVersion: String?
  // Sparkle silently ends a check for SUInstallationCanceledError. A distinct domain
  // identifies our deferral when that session finishes, independently of real cancellations.
  private static let deferralDomain = "Bookshelf.UpdateBackupDeferred"
  private var controller: SPUStandardUpdaterController?
  private var startupError: String?
  private var unavailableMessage: String {
    if let startupError {
      return L10n.tr("暂时无法启用在线更新，请前往项目发布页面获取新版。\n\(startupError)")
    }
    return L10n.tr("此版本尚未启用在线更新。你可以前往项目发布页面获取新版。")
  }

  init(bundle: Bundle = .main, backups: AutomaticBackupController? = nil) {
    self.backups = backups
    super.init()
    // SwiftPM test executables are not application bundles and must not start an updater.
    guard bundle.bundleURL.pathExtension == "app",
      (try? AppUpdateConfiguration(info: bundle.infoDictionary ?? [:])) != nil
    else { return }

    let candidate = SPUStandardUpdaterController(
      startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    do {
      try candidate.updater.start()
      controller = candidate
      isAvailable = true
      candidate.updater.publisher(for: \.canCheckForUpdates)
        .assign(to: &$canCheckForUpdates)
      candidate.updater.publisher(for: \.automaticallyChecksForUpdates)
        .assign(to: &$automaticallyChecksForUpdates)
      candidate.updater.publisher(for: \.automaticallyDownloadsUpdates)
        .assign(to: &$automaticallyDownloadsUpdates)
    } catch {
      startupError = error.localizedDescription
    }
  }

  func checkForUpdates() {
    guard !preparingBackup else { return }
    if let controller {
      guard canCheckForUpdates else { return }
      controller.checkForUpdates(nil)
    } else {
      let alert = NSAlert()
      alert.messageText = L10n.tr("软件更新")
      alert.informativeText = unavailableMessage
      alert.addButton(withTitle: L10n.tr("好"))
      alert.runModal()
    }
  }

  func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
    controller?.updater.automaticallyChecksForUpdates = enabled
  }

  func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
    controller?.updater.automaticallyDownloadsUpdates = enabled
  }

  func prepareUpdateBackup() async throws {
    guard let backups else { throw AutomaticBackupError.unavailable }
    try await backups.prepareForUpdate()
  }

  func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem,
    updateCheck: SPUUpdateCheck) throws {
    guard updateCheck != .updateInformation else { return }
    try requireBackup(for: updateItem.versionString)
  }

  func requireBackup(for version: String) throws {
    if approvedVersion == version {
      approvedVersion = nil
      backups?.upgradePending = true
      return
    }
    deferredVersion = version
    throw NSError(domain: Self.deferralDomain, code: Int(SUError.installationCanceledError.rawValue))
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
    guard (error as NSError?)?.domain == Self.deferralDomain, let version = deferredVersion else { return }
    Task {
      await resumeAfterBackup(for: version) {
        if updateCheck == .updatesInBackground { updater.checkForUpdatesInBackground() }
        else { updater.checkForUpdates() }
      }
    }
  }

  /// Sparkle's discovery veto is synchronous. Resume the same kind of check only
  /// after its previous session ends and a verified backup exists for this version.
  func resumeAfterBackup(for version: String, resume: () -> Void) async {
    guard deferredVersion == version, !preparingBackup else { return }
    preparingBackup = true
    defer { preparingBackup = false }
    do {
      try await prepareUpdateBackup()
      guard deferredVersion == version else { return }
      deferredVersion = nil
      approvedVersion = version
      installationPaused = false
      resume()
    } catch {
      installationPaused = true
    }
  }

  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
    immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
    backups?.upgradePending = true
    return false // The application termination delegate performs the final backup.
  }

  func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
    backups?.upgradePending = true
  }

  func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
    forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
    if choice == .skip || (choice == .dismiss && state.stage != .installing) { cancelPendingUpdate() }
  }

  func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
    if (error as NSError).domain != Self.deferralDomain { cancelPendingUpdate() }
  }

  func cancelPendingUpdate() {
    approvedVersion = nil
    deferredVersion = nil
    installationPaused = false
    backups?.upgradePending = false
  }
}

struct AppUpdateCommands: Commands {
  @ObservedObject var updater: AppUpdater

  var body: some Commands {
    CommandGroup(after: .appInfo) {
      Button(L10n.tr("检查更新…"), action: updater.checkForUpdates)
        .disabled(!updater.canCheckForUpdates || updater.preparingBackup)
    }
  }
}
