import Foundation
import SwiftData

/// Application command boundary. Views pass drafts or intent, never commit models.
@MainActor
struct LibraryCommands {
  let context: ModelContext
  let undoManager: UndoManager?

  func save(_ draft: BookArchive, expected: BookArchive?, sourceLinks: [MetadataSourceLink] = []) throws {
    var record = draft
    record.title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !record.title.isEmpty, record.deletedAt == nil else { throw LibraryOperationError.invalidSelection }
    if let expected {
      guard expected.id == record.id, expected.deletedAt == nil else { throw LibraryOperationError.invalidSelection }
    }
    try BookMetadataLint.formatForSave(&record)
    record.updatedAt = Date()
    record.contributors.sort { ($0.roleRaw, $0.displayOrder, $0.name) < ($1.roleRaw, $1.displayOrder, $1.name) }
    try commit(expected == nil ? L10n.tr("添加书籍") : L10n.tr("编辑书籍"), ids: [record.id],
      expected: expected.map { [$0.id: $0] } ?? [:]) {
      try BookAttachmentStore.withSourceLinks(sourceLinks, for: record, context: context) { book in
        try LibraryRepository.apply([book], into: context)
      }
    }
  }

  func update(_ books: [Book], name: String = L10n.tr("整理书籍"), change: (inout BookArchive) throws -> Void) throws {
    guard books.allSatisfy({ $0.deletedAt == nil && $0.modelContext === context }) else {
      throw LibraryOperationError.invalidSelection
    }
    let before = LibraryHistory.snapshots(books)
    var records: [BookArchive] = []
    for original in before.values {
      var record = original
      try change(&record)
      guard record.id == original.id else { throw LibraryOperationError.invalidSelection }
      if record != original { record.updatedAt = Date(); records.append(record) }
    }
    guard !records.isEmpty else { return }
    let ids = Set(records.map(\.id))
    try commit(name, ids: ids, expected: before.filter { ids.contains($0.key) }) {
      try LibraryRepository.apply(records, into: context)
    }
  }

  func setMembership(_ books: [Book], collection: BookCollection, included: Bool) throws {
    guard !collection.isSmart, collection.modelContext === context else { throw LibraryOperationError.invalidSelection }
    try update(books, name: included ? L10n.tr("加入文件夹") : L10n.tr("从文件夹移除")) { record in
      record.collections.removeAll { $0 == collection.name }
      if included { record.collections.append(collection.name) }
      record.collections.sort()
    }
  }

  func setTag(_ name: String, included: Bool, book: Book) throws {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    let key = MetadataNormalizer.normalizedName(name)
    try update([book]) { record in
      let exists = record.tags.contains { MetadataNormalizer.normalizedName($0) == key }
      if included && !exists { record.tags.append(name) }
      if !included { record.tags.removeAll { MetadataNormalizer.normalizedName($0) == key } }
      record.tags.sort()
    }
  }

  func saveNote(_ text: String, expected: BookArchive) throws {
    guard expected.deletedAt == nil else { throw LibraryOperationError.invalidSelection }
    var record = expected; record.notes = text.isEmpty ? nil : text
    guard record != expected else { return }
    record.updatedAt = Date()
    try commit(L10n.tr("编辑笔记"), ids: [record.id], expected: [expected.id: expected]) {
      try LibraryRepository.apply([record], into: context)
    }
  }

  private func commit(_ name: String, ids: Set<UUID>, expected: [UUID: BookArchive], write: () throws -> Void) throws {
    let actual = try LibraryRepository.snapshots(in: context, ids: ids)
    guard actual == expected else { throw LibraryOperationError.changedSincePreview }
    try write()
    LibraryServices.forContext(context).history.register(name, before: expected,
      after: try LibraryRepository.snapshots(in: context, ids: ids), context: context, undoManager: undoManager)
  }
}
