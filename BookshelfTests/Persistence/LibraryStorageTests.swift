import Foundation
import SQLite3
import SwiftData
import XCTest
@testable import Bookshelf

@MainActor
final class LibraryStorageTests: XCTestCase {
  private func root() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Bookshelf-storage-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }
  private func directory(_ root: URL, _ name: String) throws -> URL {
    let url = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
  private func controller(_ root: URL, access: @escaping (URL) -> Bool = { _ in true }) -> LibraryLocationController {
    LibraryLocationController(defaultStoreURL: root.appendingPathComponent("default.store"),
      configurationURL: root.appendingPathComponent("Support/LibraryLocation.json"), recoveryRoot: root.appendingPathComponent("Support"),
      makeBookmark: { Data($0.path.utf8) }, resolveBookmark: { URL(fileURLWithPath: String(decoding: $0, as: UTF8.self)) }, startAccess: access)
  }
  private func backups(_ root: URL, directory: URL? = nil) -> AutomaticBackupController {
    let suite = "Bookshelf.StorageTests." + UUID().uuidString
    addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    return AutomaticBackupController(directory: directory ?? root.appendingPathComponent("Backups"), preferences: UserDefaults(suiteName: suite)!, appVersion: "test")
  }
  private func seed(_ context: ModelContext) throws {
    let book = Book(title: "原始书籍"), person = Person(name: "作者"), tag = Tag(name: "标签")
    let collection = BookCollection(name: "文件夹"), series = BookSeries(name: "丛书")
    let note = LibraryNote(title: "笔记", body: "完整正文"); note.parentBookID = book.id
    context.insert(book); context.insert(person); context.insert(tag); context.insert(collection); context.insert(series); context.insert(note)
    context.insert(Contribution(book: book, person: person, role: .author, displayOrder: 0))
    context.insert(BookTag(book: book, tag: tag)); context.insert(CollectionItem(collection: collection, book: book))
    context.insert(SeriesMembership(series: series, book: book))
    try context.save()
  }
  private func archive(_ context: ModelContext) throws -> Data {
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: LibraryBackupService.exportData(from: context)) as? [String: Any])
    json.removeValue(forKey: "exportedAt")
    return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
  }

  func testMigrationIncludesEditsAfterSelectionPreservesSourceAndPersistsLocation() async throws {
    let root = try root(), original = controller(root), backup = backups(root)
    let container = try await original.openLibrary(backups: backup); try seed(container.mainContext)
    let target = try directory(root, "自定义 '书库'")
    try original.requestDirectory(target)
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("default.store").path))
    let note = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<LibraryNote>()).first)
    note.body = "选择目录之后继续编辑"; try container.mainContext.save()
    let before = try archive(container.mainContext)
    let restarted = controller(root), nextBackup = backups(root)
    let migrated = try await restarted.openLibrary(backups: nextBackup)
    XCTAssertEqual(restarted.currentStoreURL, target.appendingPathComponent("default.store"))
    XCTAssertNil(restarted.pendingDirectory); XCTAssertNil(restarted.locationError)
    XCTAssertEqual(try archive(migrated.mainContext), before)
    XCTAssertEqual(try archive(container.mainContext), before)
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("default.store").path))
    XCTAssertTrue(nextBackup.entries.contains { $0.kind == .beforeMigration })
    _ = try LibraryIntegrity.checkRecords(in: migrated.mainContext)
    let another = controller(root)
    let reopened = try await another.openLibrary(backups: backups(root))
    XCTAssertEqual(another.currentStoreURL, restarted.currentStoreURL)
    XCTAssertEqual(try archive(reopened.mainContext), before)
    // Ongoing backups must use the active custom store, not the retained source.
    let updated = try XCTUnwrap(migrated.mainContext.fetch(FetchDescriptor<LibraryNote>()).first)
    updated.body = "新位置最新正文"; try migrated.mainContext.save()
    let entry = try await nextBackup.create()
    let exported = try LibraryBackupService.decode(nextBackup.store.archiveData(for: entry))
    XCTAssertEqual(exported.libraryNotes?.first?.body, "新位置最新正文")
    let snapshot = nextBackup.store.directory.appendingPathComponent(entry.directoryName + "/default.store")
    let copy = try LibraryDatabase.open(at: snapshot)
    XCTAssertEqual(try copy.mainContext.fetch(FetchDescriptor<LibraryNote>()).first?.body, "新位置最新正文")
  }

  func testManagedAttachmentsMoveWithLibraryAndRemainInVerifiedUpgradeBackup() async throws {
    let root = try root(), first = controller(root), backup = backups(root)
    let original = try await first.openLibrary(backups: backup), ctx = original.mainContext
    try seed(ctx)
    let book = try XCTUnwrap(ctx.fetch(FetchDescriptor<Book>()).first)
    let file = root.appendingPathComponent("source.pdf"), data = Data("PDF contents".utf8)
    try data.write(to: file)
    try BookAttachmentCommands(book: book, context: ctx).add([file], linked: false, rule: .init(pattern: "{title}"))
    let id = try XCTUnwrap(book.attachmentIDs?.first)
    let target = try directory(root, "migrated")
    try first.requestDirectory(target)
    let reopened = controller(root)
    let dest = try await reopened.openLibrary(backups: backup)
    XCTAssertEqual(reopened.currentStoreURL.deletingLastPathComponent().path, target.path)
    XCTAssertEqual(try BookAttachmentStore(context: dest.mainContext).portable(id).contents, data)
    XCTAssertEqual(try BookAttachmentStore(context: ctx).portable(id).contents, data)
    let snapshot = try XCTUnwrap(backup.store.entries().first { $0.kind == .beforeMigration })
    XCTAssertTrue(snapshot.files.keys.contains { $0.hasPrefix("attachments/" + id.uuidString + "/file/") })
  }

  func testExternalAttachmentMigrationPreservesLinksAndBackupRecoversOfflineFiles() async throws {
    let library = try root(), external = try root(), manager = controller(library), backup = backups(library)
    let original = try await manager.openLibrary(backups: backup)
    defer { withExtendedLifetime(original) {} }
    let context = original.mainContext
    let book = Book(title: "A Book")
    context.insert(book); try context.save()
    let prefs = AttachmentFolderPreferences(database: manager.currentStoreURL)
    try prefs.set(external)
    let file = library.appendingPathComponent("original.epub"), bytes = Data("external copy".utf8)
    try bytes.write(to: file)
    try BookAttachmentCommands(book: book, context: context).add([file], linked: false, rule: .init(pattern: "{title}"))
    let id = try XCTUnwrap(book.attachmentIDs?.first)
    let portable = try BookAttachmentStore(context: context).portable(id)
    XCTAssertEqual(portable.contents, bytes)
    let archive = try await backup.store.archiveData(for: backup.create())
    XCTAssertEqual(try LibraryBackupService.decode(archive).attachmentFiles, [portable])

    let child = try directory(external, "subfolder")
    XCTAssertThrowsError(try manager.requestDirectory(child))
    let target = try directory(library, "migrated")
    try manager.requestDirectory(target)
    let moved = controller(library), migrated = try await moved.openLibrary(backups: backup)
    XCTAssertNil(moved.locationError)
    XCTAssertEqual(moved.currentStoreURL.deletingLastPathComponent().path, target.path)
    let destinationPreference = try XCTUnwrap(AttachmentFolderPreferences(database: moved.currentStoreURL).reference())
    XCTAssertEqual(destinationPreference, try prefs.reference())
    let store = try BookAttachmentStore(context: migrated.mainContext)
    let relative = "attachments/" + id.uuidString + "/file/" + portable.name
    let link = target.appendingPathComponent(relative)
    XCTAssertEqual(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink, true)
    XCTAssertEqual(try store.item(id).kind, .externalFile)
    XCTAssertEqual(try store.portable(id), portable)
    let migration = try XCTUnwrap(backup.store.entries().first { $0.kind == .beforeMigration })
    let backupRoot = backup.store.directory.appendingPathComponent(migration.directoryName)
    let snapshotFile = backupRoot.appendingPathComponent(relative)
    XCTAssertEqual(try snapshotFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile, true)
    XCTAssertEqual(try snapshotFile.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink, false)
    XCTAssertEqual(try Data(contentsOf: snapshotFile), bytes)
    XCTAssertFalse(FileManager.default.fileExists(atPath: backupRoot.appendingPathComponent("attachments/" + id.uuidString + "/link.json").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: backupRoot.appendingPathComponent("AttachmentFolder.json").path))

    // The external disk/file can disappear after a successful backup.
    try FileManager.default.removeItem(at: external.appendingPathComponent(portable.name))
    XCTAssertThrowsError(try LibraryIntegrity.checkRecords(in: migrated.mainContext))
    func recover() throws {
      let plan = try LibraryImportPlanner.prepare(archive, context: migrated.mainContext)
      let choices = [book.id: ImportChoice(action: .fill, targetID: book.id)]
      _ = try LibraryImportPlanner.apply(plan, choices: choices, context: migrated.mainContext, undoManager: nil)
    }
    try recover()
    let restored = try XCTUnwrap(migrated.mainContext.fetch(FetchDescriptor<Book>()).first)
    let ids = try XCTUnwrap(restored.attachmentIDs)
    XCTAssertEqual(ids.count, 2)
    let recovered = try XCTUnwrap(ids.first { $0 != id })
    XCTAssertEqual(try store.item(recovered).kind, .stored)
    XCTAssertEqual(try store.portable(recovered).contents, bytes)
    try recover()
    XCTAssertEqual(restored.attachmentIDs, ids)
  }

  func testPendingMoveOnUpgradeCarriesEditedTranslatorAndRulesToEachNewLibraryDirectory() async throws {
    let root = try root(), first = controller(root)
    let original = try await first.openLibrary(backups: backups(root))
    try seed(original.mainContext)
    let legacy = try directory(root, "Support/Translators")
    let rule = TranslatorRule.example
    let ruleFile = legacy.appendingPathComponent("custom.json")
    try rule.encoded().write(to: ruleFile)
    let script = legacy.appendingPathComponent("douban-books.js")
    let factory = try String(contentsOf: XCTUnwrap(TranslatorScript.douban.file), encoding: .utf8)
    try factory.write(to: script, atomically: true, encoding: .utf8)
    let target = try directory(root, "library-A")
    try first.requestDirectory(target)
    let edit = factory + "\n// Local edit after selecting the new directory"
    try edit.write(to: script, atomically: true, encoding: .utf8)

    let moved = controller(root)
    let library = try await moved.openLibrary(backups: backups(root))
    XCTAssertEqual(try archive(library.mainContext), try archive(original.mainContext))
    XCTAssertEqual(moved.translatorDirectory.path, target.appendingPathComponent("translators").path)
    let suite = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let catalog = TranslatorStore(directory: moved.translatorDirectory, defaults: defaults, prepareDirectory: moved.migrateLegacyTranslatorsIfNeeded)
    XCTAssertTrue(catalog.diagnostics.isEmpty)
    XCTAssertEqual(catalog.rules, [rule])
    let activeScript = try XCTUnwrap(catalog.scriptFile(for: "douban-books"))
    XCTAssertEqual(try String(contentsOf: activeScript, encoding: .utf8), edit)
    XCTAssertEqual(try Data(contentsOf: activeScript), try Data(contentsOf: script))

    try catalog.remove(rule.id)
    let nextEdit = edit + "\n// Edited in library A"
    try nextEdit.write(to: activeScript, atomically: true, encoding: .utf8)
    let targetB = try directory(root, "library-B")
    try moved.requestDirectory(targetB)
    let reopened = controller(root)
    _ = try await reopened.openLibrary(backups: backups(root))
    let next = TranslatorStore(directory: reopened.translatorDirectory, defaults: defaults, prepareDirectory: reopened.migrateLegacyTranslatorsIfNeeded)
    XCTAssertEqual(next.directory.path, targetB.appendingPathComponent("translators").path)
    XCTAssertEqual(try String(contentsOf: XCTUnwrap(next.scriptFile(for: "douban-books")), encoding: .utf8), nextEdit)
    XCTAssertTrue(next.rules.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: ruleFile.path))
  }

  func testExistingLibraryTranslatorFilesWinDuringOneTimeMerge() async throws {
    let root = try root(), manager = controller(root)
    _ = try await manager.openLibrary(backups: backups(root))
    let legacy = try directory(root, "Support/Translators")
    let active = try directory(root, "translators")
    let oldNotes = try directory(legacy, "notes"), newNotes = try directory(active, "notes")
    try Data("keep mine".utf8).write(to: newNotes.appendingPathComponent("readme.txt"))
    try Data("older".utf8).write(to: oldNotes.appendingPathComponent("readme.txt"))
    try Data("extra".utf8).write(to: oldNotes.appendingPathComponent("extra.txt"))
    try manager.migrateLegacyTranslatorsIfNeeded()
    XCTAssertEqual(manager.translatorDirectory.path, active.path)
    XCTAssertEqual(try Data(contentsOf: newNotes.appendingPathComponent("readme.txt")), Data("keep mine".utf8))
    XCTAssertEqual(try Data(contentsOf: newNotes.appendingPathComponent("extra.txt")), Data("extra".utf8))
    try FileManager.default.removeItem(at: newNotes.appendingPathComponent("extra.txt"))
    let restarted = controller(root)
    _ = try await restarted.openLibrary(backups: backups(root))
    try restarted.migrateLegacyTranslatorsIfNeeded()
    XCTAssertFalse(FileManager.default.fileExists(atPath: newNotes.appendingPathComponent("extra.txt").path))
  }

  func testTranslatorCopyFailureLeavesOriginalLibraryActiveAndCanBeRetried() async throws {
    let root = try root(), manager = controller(root)
    _ = try await manager.openLibrary(backups: backups(root))
    let folder = try directory(root, "translators"), nested = try directory(folder, "nested")
    XCTAssertThrowsError(try manager.requestDirectory(nested))
    let target = try directory(root, "next")
    try manager.requestDirectory(target)
    let saved = root.appendingPathComponent("saved-translators")
    try FileManager.default.moveItem(at: folder, to: saved)
    try Data("occupied".utf8).write(to: folder)
    let failed = controller(root)
    _ = try await failed.openLibrary(backups: backups(root))
    XCTAssertEqual(failed.currentStoreURL, manager.currentStoreURL)
    XCTAssertNotNil(failed.locationError)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    try FileManager.default.removeItem(at: folder)
    try FileManager.default.moveItem(at: saved, to: folder)
    let retried = controller(root)
    _ = try await retried.openLibrary(backups: backups(root))
    XCTAssertNil(retried.locationError)
    XCTAssertEqual(retried.currentStoreURL, target.appendingPathComponent("default.store"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("translators/nested").path))
  }

  func testCancelAndOccupiedDestinationDoNotMoveOrOverwrite() async throws {
    let root = try root(), manager = controller(root)
    let container = try await manager.openLibrary(backups: backups(root)); try seed(container.mainContext)
    XCTAssertThrowsError(try manager.requestDirectory(root))
    let target = try directory(root, "target")
    let keep = target.appendingPathComponent("keep.txt"); try Data("keep".utf8).write(to: keep)
    XCTAssertThrowsError(try manager.requestDirectory(target))
    XCTAssertEqual(try Data(contentsOf: keep), Data("keep".utf8))
    let empty = try directory(root, "empty")
    try manager.requestDirectory(empty); try manager.cancelDirectoryChange()
    let reopened = controller(root)
    _ = try await reopened.openLibrary(backups: backups(root))
    XCTAssertNil(reopened.pendingDirectory)
    XCTAssertEqual(reopened.currentStoreURL, root.appendingPathComponent("default.store"))
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: empty.path).isEmpty)
  }

  func testDestinationOccupiedAfterSelectionFallsBackToOriginalWithError() async throws {
    let root = try root(), manager = controller(root)
    let container = try await manager.openLibrary(backups: backups(root)); try seed(container.mainContext)
    let target = try directory(root, "target"); try manager.requestDirectory(target)
    let sentinel = target.appendingPathComponent("default.store"); try Data("do not overwrite".utf8).write(to: sentinel)
    let reopened = controller(root)
    let original = try await reopened.openLibrary(backups: backups(root))
    XCTAssertNotNil(reopened.locationError); XCTAssertNotNil(reopened.pendingDirectory)
    XCTAssertEqual(reopened.currentStoreURL, root.appendingPathComponent("default.store"))
    XCTAssertEqual(try archive(original.mainContext), try archive(container.mainContext))
    XCTAssertEqual(try String(contentsOf: sentinel, encoding: .utf8), "do not overwrite")
  }

  func testUnavailableCustomDirectoryNeverFallsBackToDefaultOrCreatesEmptyLibrary() async throws {
    let root = try root(), manager = controller(root)
    let container = try await manager.openLibrary(backups: backups(root)); try seed(container.mainContext)
    let target = try directory(root, "target"); try manager.requestDirectory(target)
    _ = try await controller(root).openLibrary(backups: backups(root))
    await assertAsyncThrows { _ = try await controller(root, access: { _ in false }).openLibrary(backups: backups(root)) }
    try FileManager.default.moveItem(at: target, to: root.appendingPathComponent("disconnected"))
    await assertAsyncThrows { _ = try await controller(root).openLibrary(backups: backups(root)) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
  }

  func testMalformedLocationConfigurationDoesNotOpenDefaultStore() async throws {
    let root = try root()
    let support = try directory(root, "Support")
    try Data("broken".utf8).write(to: support.appendingPathComponent("LibraryLocation.json"))
    await assertAsyncThrows { _ = try await controller(root).openLibrary(backups: backups(root)) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("default.store").path))
  }

  func testPreviouslyOpenedDefaultLibraryIsNotRecreatedIfItsFileGoesMissing() async throws {
    let root = try root(), manager = controller(root)
    _ = try await manager.openLibrary(backups: backups(root))
    let source = root.appendingPathComponent("default.store")
    try FileManager.default.moveItem(at: source, to: root.appendingPathComponent("preserved.store"))
    await assertAsyncThrows { _ = try await controller(root).openLibrary(backups: backups(root)) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
  }

  func testFailedMigrationBackupKeepsSourceActiveAndDestinationEmpty() async throws {
    let root = try root(), manager = controller(root)
    let container = try await manager.openLibrary(backups: backups(root)); try seed(container.mainContext)
    let target = try directory(root, "target"); try manager.requestDirectory(target)
    let blocker = root.appendingPathComponent("blocked-backups"); try Data("blocked".utf8).write(to: blocker)
    let failedBackups = backups(root, directory: blocker)
    // Skip the separate version-opening backup to reach the relocation backup.
    failedBackups.attach(context: container.mainContext, storeURL: manager.currentStoreURL)
    let restarted = controller(root)
    let original = try await restarted.openLibrary(backups: failedBackups)
    XCTAssertEqual(restarted.currentStoreURL, root.appendingPathComponent("default.store"))
    XCTAssertNotNil(restarted.locationError)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
    XCTAssertEqual(try archive(original.mainContext), try archive(container.mainContext))
  }

  func testMissingOrEmptyCustomDatabaseIsNotReinitialized() async throws {
    let root = try root(), target = try directory(root, "custom"), support = try directory(root, "Support")
    let record = LibraryDirectoryReference(path: target.path, bookmark: Data(target.path.utf8))
    try JSONEncoder().encode(LibraryLocationConfiguration(active: record))
      .write(to: support.appendingPathComponent("LibraryLocation.json"))
    await assertAsyncThrows { _ = try await controller(root).openLibrary(backups: backups(root)) }
    let file = target.appendingPathComponent("default.store")
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    try Data().write(to: file)
    await assertAsyncThrows { _ = try await controller(root).openLibrary(backups: backups(root)) }
    XCTAssertEqual(try Data(contentsOf: file), Data())
  }

  func testSQLiteCheckIncludesWALRejectsCorruptionForeignKeysAndNonLibrary() throws {
    let root = try root(), file = root.appendingPathComponent("wal.sqlite")
    var db: OpaquePointer?
    XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
    defer { sqlite3_close(db) }
    XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE parent(id INTEGER PRIMARY KEY); CREATE TABLE child(id INTEGER REFERENCES parent(id)); INSERT INTO parent VALUES(1); INSERT INTO child VALUES(1);", nil, nil, nil), SQLITE_OK)
    XCTAssertNoThrow(try LibraryIntegrity.checkSQLite(at: file))
    XCTAssertThrowsError(try LibraryIntegrity.checkSQLite(at: file, requireLibrary: true))
    XCTAssertEqual(sqlite3_exec(db, "INSERT INTO child VALUES(2)", nil, nil, nil), SQLITE_OK)
    XCTAssertThrowsError(try LibraryIntegrity.checkSQLite(at: file))
    let corrupt = root.appendingPathComponent("corrupt.store"); try Data("not SQLite".utf8).write(to: corrupt)
    XCTAssertThrowsError(try LibraryIntegrity.checkSQLite(at: corrupt))
    let absent = root.appendingPathComponent("absent.store")
    XCTAssertThrowsError(try LibraryIntegrity.checkSQLite(at: absent))
    XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
  }

  func testIntegrityReportsOrphanNotesAndRelationshipsWithoutRepairing() async throws {
    let root = try root(), manager = controller(root)
    let container = try await manager.openLibrary(backups: backups(root)); try seed(container.mainContext)
    XCTAssertEqual(try LibraryIntegrity.checkRecords(in: container.mainContext).books, 1)
    let note = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<LibraryNote>()).first)
    note.parentBookID = UUID(); try container.mainContext.save()
    XCTAssertThrowsError(try LibraryIntegrity.checkRecords(in: container.mainContext))
    XCTAssertNotNil(note.parentBookID)
    note.parentBookID = nil
    let link = try XCTUnwrap(container.mainContext.fetch(FetchDescriptor<BookTag>()).first)
    link.tag = nil; try container.mainContext.save()
    XCTAssertThrowsError(try LibraryIntegrity.checkRecords(in: container.mainContext))
    XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<BookTag>()), 1)
  }

  func testIntegrityActionDoesNotCommitPendingEdits() async throws {
    let root = try root(), manager = controller(root)
    let container = try await manager.openLibrary(backups: backups(root)); try seed(container.mainContext)
    await manager.checkIntegrity()
    XCTAssertTrue(manager.integrityPassed); XCTAssertNotNil(manager.integrityMessage)
    container.mainContext.insert(Book(title: "尚未保存"))
    await manager.checkIntegrity()
    XCTAssertFalse(manager.integrityPassed); XCTAssertTrue(container.mainContext.hasChanges)
    container.mainContext.rollback()
    XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<Book>()), 1)
  }
}
