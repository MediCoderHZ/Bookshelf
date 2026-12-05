import AppKit
import SwiftData
import SwiftUI

struct BookEditorView: View {
  @Environment(\.libraryDisplay) private var display
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var modelContext
  @Environment(\.libraryUndoManager) private var undoManager
  @Query(sort: \Book.addedAt, order: .reverse) private var allBooks: [Book]
  @Query(sort: \BookCollection.name) private var storedCollections: [BookCollection]

  let book: Book?
  let initialCollectionID: UUID?
  let startWithSearch: Bool

  @State private var form: BookMetadataFormDraft
  @State private var hasLoaded = false
  @State private var isShowingMetadataSearch = false
  @State private var sourceLinks: [MetadataSourceLink] = []
  @State private var draftID = UUID()
  @State private var sourceBaseline: BookArchive?
  @State private var editingBaseline: BookArchive?
  @State private var errorMessage: String?
  @State private var duplicateMessage: String?

  init(book: Book?, initialCollectionID: UUID? = nil, startWithSearch: Bool = false,
       initialBookType: BookType? = nil) {
    self.book = book
    self.initialCollectionID = initialCollectionID
    self.startWithSearch = startWithSearch
    let type = book != nil ? book?.bookType : initialBookType ?? (startWithSearch ? nil : .chineseOriginal)
    _form = State(initialValue: BookMetadataFormDraft(bookType: type))
  }

  private var canSave: Bool {
    form.title.nilIfBlank != nil && (book != nil || form.bookType != nil)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          Button {
            isShowingMetadataSearch = true
          } label: {
            Label(L10n.tr("按书名或 ISBN 搜索元信息…"), systemImage: "magnifyingglass")
          }

          BookMetadataFormFields(draft: $form)
        }
        .font(display.font)
        .textFieldStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .navigationTitle(book == nil ? L10n.tr("添加书籍") : L10n.tr("编辑书籍"))
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.tr("取消")) { dismiss() }
        }

        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.tr("保存")) { attemptSave() }
            .disabled(!canSave)
            .keyboardShortcut(.defaultAction)
        }
      }
    }

    .sheet(isPresented: $isShowingMetadataSearch) {
      BookMetadataSearchView(initialQuery: form.isbn.nilIfBlank ?? form.title, bookType: form.bookType, onSelect: applyMetadata)
    }
    .alert(
      L10n.tr("书籍信息"),
      isPresented: Binding(
        get: { errorMessage != nil },
        set: { if !$0 { errorMessage = nil } }
      )
    ) {
      Button(L10n.tr("好"), role: .cancel) {}
    } message: {
      Text(errorMessage ?? L10n.tr("发生未知错误"))
    }
    .confirmationDialog(
      L10n.tr("可能已经存在这本书"),
      isPresented: Binding(
        get: { duplicateMessage != nil },
        set: { if !$0 { duplicateMessage = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button(L10n.tr("仍然保存")) {
        duplicateMessage = nil
        save()
      }
      Button(L10n.tr("返回修改"), role: .cancel) {
        duplicateMessage = nil
      }
    } message: {
      Text(duplicateMessage ?? "")
    }
    .onAppear(perform: loadBook)
  }

  private func loadBook() {
    guard !hasLoaded else { return }
    hasLoaded = true
    defer { sourceBaseline = draftRecord() }
    isShowingMetadataSearch = startWithSearch
    guard let book else { return }
    let record = BookArchive(book: book)
    editingBaseline = record
    form.fill(from: record)
  }

  private func draftRecord() -> BookArchive {
    // Organization and notes are not edited in this form; retain their exact
    // baseline values, including tag names containing punctuation.
    var record = form.writing(to: sourceBaseline ?? editingBaseline ?? BookArchive(book: Book(title: form.title)))
    if book == nil, let collection = storedCollections.first(where: { $0.id == initialCollectionID && !$0.isSmart }) {
      record.collections = [collection.name]
    }
    record.id = book?.id ?? draftID
    if let baseline = sourceBaseline {
      record = BookRecordMerge.markingManualChanges(record, comparedTo: baseline)
    }
    return record
  }

  private func applyMetadata(_ incoming: BookArchive) {
    if let link = incoming.metadataSourceLink, !sourceLinks.contains(where: { $0.url == link.url }) {
      sourceLinks.append(link)
    }
    let fields = incoming.suppliedMetadataFields
    guard !fields.isEmpty else { return }
    let record = BookRecordMerge.applyingMetadata(incoming, to: draftRecord(), fields: fields)
    if fields.contains(.bookType) { form.selectBookType(record.bookType) }
    form.fill(from: record, fields: fields.subtracting([.bookType]))
    sourceBaseline = record
  }

  private func attemptSave() {
    NSApp.keyWindow?.makeFirstResponder(nil)
    do { try form.validate() }
    catch { errorMessage = error.localizedDescription; return }
    let authorNames = form.authors.names
    if let match = DuplicateDetector.firstMatch(
      title: form.title,
      isbn: form.isbn,
      authorNames: authorNames,
      excluding: book?.id,
      in: allBooks
    ) {
      duplicateMessage = L10n.tr("\(match.reason)。你可以返回修改，或确认仍然保存为另一条记录。")
      return
    }

    save()
  }

  private func save() {
    do {
      try form.validate()
      let record = draftRecord()
      try LibraryCommands(context: modelContext, undoManager: undoManager)
        .save(record, expected: editingBaseline, sourceLinks: sourceLinks)
      dismiss()
    } catch { errorMessage = error.localizedDescription }
  }

}
