import Combine
import Foundation
import SwiftData

/// Serializes backup publication, verification, restoration reads and pruning.
private actor BackupWorker {
  let store: AutomaticBackupStore
  init(store: AutomaticBackupStore) { self.store = store }
  func perform<T: Sendable>(_ operation: @Sendable (AutomaticBackupStore) throws -> T) rethrows -> T {
    try autoreleasepool { try operation(store) }
  }
}

@MainActor
final class AutomaticBackupController: ObservableObject {
  @Published var isEnabled: Bool { didSet { preferences.set(isEnabled, forKey: "automaticBackup.enabled"); if isEnabled { Task { await checkIfDue() } } } }
  @Published var intervalHours: Int { didSet { preferences.set(intervalHours, forKey: "automaticBackup.hours"); Task { await checkIfDue() } } }
  @Published var retentionCount: Int { didSet { preferences.set(retentionCount, forKey: "automaticBackup.retention") } }
  @Published private(set) var entries: [AutomaticBackupManifest] = []
  @Published private(set) var lastError: String?
  @Published private(set) var cleanupWarning: String?
  @Published private(set) var activeBackups = 0
  private var checkingSchedule = false
  private var loadedHistory = false
  private let worker: BackupWorker
  private var attachmentRevision = 0
  private var attachmentObserver: AnyCancellable?
  var upgradePending = false
  let store: AutomaticBackupStore
  private let preferences: UserDefaults
  private let appVersion: String
  private let recoveryRoot: URL?
  private var context: ModelContext?
  private var storeURL: URL?
  private var timer: Task<Void, Never>?
  private var lastRegularBackup: Date? { entries.first { !$0.kind.isUpgrade }?.date }
  var lastBackup: Date? { entries.first?.date }
  var nextBackup: Date? { isEnabled ? (lastRegularBackup?.addingTimeInterval(Double(intervalHours) * 3600) ?? Date()) : nil }

  init(directory: URL = AutomaticBackupStore.defaultDirectory, preferences: UserDefaults = .standard,
    appVersion: String, recoveryRoot: URL? = nil) {
    store = AutomaticBackupStore(directory: directory)
    worker = BackupWorker(store: store)
    self.preferences = preferences; self.appVersion = appVersion; self.recoveryRoot = recoveryRoot
    isEnabled = preferences.object(forKey: "automaticBackup.enabled") as? Bool ?? true
    let hours = preferences.integer(forKey: "automaticBackup.hours")
    intervalHours = [1, 6, 24].contains(hours) ? hours : 1
    let count = preferences.integer(forKey: "automaticBackup.retention")
    retentionCount = [7, 30, 90].contains(count) ? count : 30
    attachmentObserver = NotificationCenter.default.publisher(for: .bookAttachmentFilesDidChange)
      .sink { [weak self] _ in self?.attachmentRevision += 1 }
  }

  /// This runs BEFORE ModelContainer can migrate an existing store. Failure
  /// propagates to the non-destructive storage error screen, never an empty store.
  func prepareToOpenStore(at url: URL) async throws {
    guard FileManager.default.fileExists(atPath: url.path),
      preferences.string(forKey: "automaticBackup.lastOpenedVersion") != appVersion else { return }
    do {
      try await createMigrationSnapshot(at: url)
    } catch {
      lastError = L10n.tr("数据库升级前备份失败，已停止打开书库：") + error.localizedDescription
      throw error
    }
  }

  func createMigrationSnapshot(at url: URL) async throws {
    let entry = try await worker.perform { [recoveryRoot, appVersion] store in
      try store.create(kind: .beforeMigration, data: nil, storeURL: url, recoveryRoot: recoveryRoot, appVersion: appVersion)
    }
    entries.insert(entry, at: 0)
  }

  func attach(context: ModelContext, storeURL: URL?) {
    self.context = context; self.storeURL = storeURL
    preferences.set(appVersion, forKey: "automaticBackup.lastOpenedVersion")
  }
  func start() {
    guard timer == nil else { return }
    timer = Task { @MainActor [weak self] in
      await self?.refresh()
      while !Task.isCancelled {
        await self?.checkIfDue()
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
      }
    }
  }
  func stop() { timer?.cancel(); timer = nil }

  func checkIfDue(now: Date = Date()) async {
    guard isEnabled, context != nil, !checkingSchedule else { return }
    checkingSchedule = true
    defer { checkingSchedule = false }
    if !loadedHistory { await refresh() }
    guard loadedHistory, isEnabled, !Task.isCancelled else { return }
    // Persisted UNIX timestamps may round by a fraction of a microsecond. Use
    // whole seconds so an exactly due backup is not skipped after relaunch.
    if let last = lastRegularBackup, now >= last,
      floor(now.timeIntervalSince1970) < floor(last.timeIntervalSince1970) + Double(intervalHours) * 3600 { return }
    do { _ = try await create(kind: .scheduled, now: now) } catch { /* Persistent UI explains the failure; retry next minute. */ }
  }

  @discardableResult
  func create(kind: AutomaticBackupKind = .manual, now: Date = Date()) async throws -> AutomaticBackupManifest {
    activeBackups += 1
    defer { activeBackups -= 1 }
    do {
      guard let context else { throw AutomaticBackupError.unavailable }
      guard !context.hasChanges else { throw AutomaticBackupError.pendingChanges }
      // Disk libraries export from the committed SQLite and attachment copies on the worker.
      // In-memory contexts have no SQLite file and remain on their owning actor.
      let data = try storeURL == nil ? LibraryBackupService.exportData(from: context) : nil
      let result = try await worker.perform { [storeURL, recoveryRoot, appVersion] store in
        try store.create(kind: kind, data: data, storeURL: storeURL, recoveryRoot: recoveryRoot,
          appVersion: appVersion, now: now, exportSnapshot: storeURL != nil)
      }
      lastError = nil; cleanupWarning = nil
      do {
        entries = try await worker.perform { [retentionCount] in try $0.prune(regularLimit: retentionCount) }
        loadedHistory = true
      } catch {
        cleanupWarning = L10n.tr("新备份已保存，但旧版本清理未完成：") + error.localizedDescription
        await refresh()
      }
      return result
    } catch {
      lastError = error.localizedDescription
      throw error
    }
  }

  func prepareForUpdate() async throws {
    do {
      guard let context else { throw AutomaticBackupError.unavailable }
      let notifier = LibraryNotifier.forContext(context)
      let revision = notifier.revision, files = attachmentRevision
      _ = try await create(kind: .beforeUpdate)
      guard !context.hasChanges, revision == notifier.revision, files == attachmentRevision else {
        throw AutomaticBackupError.pendingChanges
      }
    } catch {
      let message = L10n.tr("升级前备份失败，已暂停升级。请检查可用空间和备份目录后重试。\n") + error.localizedDescription
      lastError = message
      throw NSError(domain: "Bookshelf.Backup", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
  }

  func prepareForTermination() async throws {
    if upgradePending { try await prepareForUpdate() }
  }

  func refresh() async {
    do {
      entries = try await worker.perform { try $0.entries() }
      loadedHistory = true
    } catch { lastError = L10n.tr("无法读取备份目录：") + error.localizedDescription }
  }

  func archiveData(for entry: AutomaticBackupManifest) async throws -> Data {
    try await worker.perform { try $0.archiveData(for: entry) }
  }
}
