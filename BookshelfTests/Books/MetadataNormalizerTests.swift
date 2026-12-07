import XCTest
import SwiftData

@testable import Bookshelf

final class MetadataNormalizerTests: XCTestCase {
  func testAuthorLintStripsCatalogLabelsAndPreservesNamePunctuation() {
    let examples = [
      "[中] 王文革": "王文革",
      "［美］【编著】 Gerlach, Peter A.": "Gerlach, Peter A.",
      "Ursula [笔名] K. Le Guin": "Ursula K. Le Guin",
      "王[注[旧版]]文革": "王文革",
      "王文革[著]": "王文革",
      "王文革 (笔名)": "王文革",
      "（英）亚历山大": "亚历山大",
      "(英) 亚历山大": "亚历山大",
      "[著]（ 英国 ） 亚历山大 (L. G. Alexander)": "亚历山大 L. G. Alexander",
      "（法）(美) 玛格丽特": "玛格丽特",
      "王文革（中国）": "王文革",
      "（筆名）王文革": "王文革",
      "(英": "",
      "（英）": "",
      "王[未闭合": "王 未闭合",
      "[中] 王[未闭合": "王 未闭合",
      "[佚名]": "佚名",
      "【英国】 J. K. Rowling": "J. K. Rowling",
      "(爱尔兰) O’Connor": "O’Connor",
      "（英籍）艾伦·麦克法兰": "艾伦·麦克法兰",
      "英国：亚历山大": "亚历山大",
      "英国，亚历山大": "亚历山大",
      "国籍：英国：亚历山大": "亚历山大",
      "（国籍：英／美） J. K. Rowling": "J. K. Rowling",
      "王 英": "王 英",
      "【美】 Jean-Luc Picard ★": "Jean-Luc Picard",
      "英国研究中心": "英国研究中心",
      " ": ""
    ]
    for (input, expected) in examples {
      XCTAssertEqual(MetadataNormalizer.lintAuthorName(input), expected, input)
      XCTAssertEqual(MetadataNormalizer.lintAuthorName(expected), expected, input)
    }
  }

  func testPublicationMonthFormatsAndPartialDates() {
    for text in ["2026-06", "2026-6", "2026-6-1", "2026/06/30", "2026.6", "2026年6月",
                 "２０２６年６月１日", "2026-06-01T23:59:59-08:00", "June 2026", "Jun 1, 2026", "1 Jun. 2026"] {
      XCTAssertEqual(PublicationDate.yearMonth(text), "2026-06", text)
    }
    for text in ["2026", "2026年"] { XCTAssertEqual(PublicationDate.yearMonth(text), "2026") }
    for text in ["约 2026 年", "2026-13", "2025-2026", "2026-06 至 2026-08"] {
      XCTAssertEqual(PublicationDate.yearMonth(text), text)
    }
    XCTAssertNil(PublicationDate.yearMonth("  "))
    XCTAssertNil(PublicationDate.yearMonth(nil))
  }

  func testPublicationLintRequiresARecognizableDateOrBlank() throws {
    for invalid in ["2026-13", "约 2026 年", "2025-02-29", "31 Jun 2026", "时间未知"] {
      XCTAssertThrowsError(try BookMetadataLint.publicationMonth(invalid), invalid)
    }
    XCTAssertEqual(try BookMetadataLint.publicationMonth("2024-02-29"), "2024-02")
    XCTAssertEqual(try BookMetadataLint.publicationMonth("２０２６年"), "2026")
    XCTAssertNil(try BookMetadataLint.publicationMonth(" "))
  }

  @MainActor
  func testBackupRoundTripAndRepeatedImportPreserveRelationships() async throws {
    let source = try ModelContainer(for: Book.self, LibraryNote.self, BookCollection.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = source.mainContext
    let book = Book(title: "备份验收")
    book.notes = "个人笔记"
    book.pageCount = 321
    book.metadataSourceName = "豆瓣图书"
    book.metadataSourceURL = "https://book.douban.com/subject/123456/"
    book.metadataRetrievedAt = Date(timeIntervalSince1970: 1_700_000_000)
    context.insert(book)
    let author = Person(name: "测试作者")
    let tag = Tag(name: "技术")
    context.insert(author)
    context.insert(tag)
    context.insert(Contribution(book: book, person: author, role: .author, displayOrder: 0))
    context.insert(BookTag(book: book, tag: tag))
    for name in ["文件夹一", "文件夹二"] {
      let collection = BookCollection(name: name)
      context.insert(collection)
      context.insert(CollectionItem(collection: collection, book: book))
    }
    try context.save()
    let backup = try LibraryBackupService.exportData(from: context)
    let target = try ModelContainer(for: Book.self, LibraryNote.self, BookCollection.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let first = try LibraryBackupService.importData(backup, into: target.mainContext)
    let second = try LibraryBackupService.importData(backup, into: target.mainContext)
    XCTAssertEqual(first.createdCount, 1)
    XCTAssertEqual(second.updatedCount, 1)
    let savedBooks = try target.mainContext.fetch(FetchDescriptor<Book>())
    XCTAssertEqual(savedBooks.count, 1)
    let saved = try XCTUnwrap(savedBooks.first)
    XCTAssertEqual(saved.notes, "个人笔记")
    XCTAssertEqual(saved.pageCount, 321)
    XCTAssertEqual(saved.metadataSourceName, book.metadataSourceName)
    XCTAssertEqual(saved.metadataSourceURL, book.metadataSourceURL)
    XCTAssertEqual(saved.metadataRetrievedAt, book.metadataRetrievedAt)
    XCTAssertEqual(saved.authorDisplayName, "测试作者")
    XCTAssertEqual(saved.tagDisplayName, "技术")
    XCTAssertEqual(Set(saved.collectionItems.compactMap(\.collection?.name)), ["文件夹一", "文件夹二"])
  }

  @MainActor
  func testBackupFromBeforeTranslatorFeatureStillImports() async throws {
    let source = try ModelContainer(for: Book.self, LibraryNote.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    source.mainContext.insert(Book(title: "旧版书库"))
    try source.mainContext.save()
    let backup = try LibraryBackupService.exportData(from: source.mainContext)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
    var records = try XCTUnwrap(object["books"] as? [[String: Any]])
    for key in ["metadataSourceName", "metadataSourceURL", "metadataRetrievedAt"] {
      records[0].removeValue(forKey: key)
    }
    object["books"] = records
    let target = try ModelContainer(for: Book.self, LibraryNote.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let summary = try LibraryBackupService.importData(try JSONSerialization.data(withJSONObject: object), into: target.mainContext)
    XCTAssertEqual(summary.createdCount, 1)
    let imported = try XCTUnwrap(target.mainContext.fetch(FetchDescriptor<Book>()).first)
    XCTAssertEqual(imported.title, "旧版书库")
    XCTAssertNil(imported.metadataSourceURL)
  }

  @MainActor
  func testFailedImportPreservesExistingLibrary() async throws {
    let container = try LibraryDatabase.open(inMemory: true), context = container.mainContext
    let book = Book(title: "保留原书籍")
    context.insert(book)
    try context.save()
    let backup = try LibraryBackupService.exportData(from: context)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
    let records = try XCTUnwrap(object["books"] as? [[String: Any]])
    var changed = try XCTUnwrap(records.first)
    changed["title"] = "不应提交的修改"
    var invalid = changed
    invalid["id"] = "invalid-uuid"
    object["books"] = [changed, invalid]
    XCTAssertThrowsError(try LibraryBackupService.importData(JSONSerialization.data(withJSONObject: object), into: context))
    XCTAssertEqual(try LibraryBackupService.decode(LibraryBackupService.exportData(from: context)).books,
      try LibraryBackupService.decode(backup).books)
  }

  @MainActor
  func testCollectionMembershipIsIdempotentAndPreservesOtherCollections() async throws {
    let container = try ModelContainer(for: Book.self, LibraryNote.self, BookCollection.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let book = Book(title: "测试多文件夹")
    let first = BookCollection(name: "文学")
    let second = BookCollection(name: "今年阅读")
    context.insert(book)
    context.insert(first)
    context.insert(second)
    LibraryOrganization.setMembership(of: book, in: first, included: true, context: context)
    LibraryOrganization.setMembership(of: book, in: second, included: true, context: context)
    LibraryOrganization.setMembership(of: book, in: second, included: true, context: context)
    try context.save()
    XCTAssertEqual(book.collectionItems.count, 2)

    LibraryOrganization.setMembership(of: book, in: first, included: false, context: context)
    try context.save()
    let freshContext = ModelContext(container)
    let saved = try XCTUnwrap(freshContext.fetch(FetchDescriptor<Book>()).first)
    XCTAssertEqual(saved.collectionItems.compactMap(\.collection?.name), ["今年阅读"])
    XCTAssertEqual(try freshContext.fetch(FetchDescriptor<Book>()).count, 1)
    XCTAssertEqual(try freshContext.fetch(FetchDescriptor<CollectionItem>()).count, 1)
  }

  @MainActor
  func testFiltersCombineCollectionTagsAndNormalizedISBN() async throws {
    let container = try ModelContainer(for: Book.self, LibraryNote.self, BookCollection.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    let context = container.mainContext
    let book = Book(title: "Designing Books")
    book.isbn13 = "9787572605543"
    let collection = BookCollection(name: "设计")
    let first = Tag(name: "排版")
    let second = Tag(name: "参考")
    context.insert(book)
    context.insert(collection)
    context.insert(first)
    context.insert(second)
    context.insert(BookTag(book: book, tag: first))
    LibraryOrganization.setMembership(of: book, in: collection, included: true, context: context)
    try context.save()
    XCTAssertTrue(LibraryFilter.matches(book, selection: .collection(collection.id),
      tagIDs: [first.id], query: "978-7-5726-0554-3"))
    XCTAssertFalse(LibraryFilter.matches(book, selection: .all,
      tagIDs: [first.id, second.id], query: "Designing"))
    XCTAssertFalse(LibraryFilter.matches(book, selection: .unfiled, tagIDs: [], query: ""))
    context.insert(BookTag(book: book, tag: second))
    try context.save()
    XCTAssertTrue(LibraryFilter.matches(book, selection: .all,
      tagIDs: [first.id, second.id], query: "designing"))
    XCTAssertFalse(LibraryFilter.matches(book, selection: .collection(UUID()), tagIDs: [], query: ""))
  }

  func testISBNNormalization() {
    XCTAssertEqual(ISBN.normalized("978-7-5726-0554-3"), "9787572605543")
    XCTAssertEqual(ISBN.normalized("0-306-40615-X"), "030640615X")
    XCTAssertNil(ISBN.normalized("  "))
    let minus = "978\u{2212}0\u{2212}7432\u{2212}7356\u{2212}5"
    XCTAssertEqual(ISBN.validatedInput(minus), "9780743273565")
    XCTAssertEqual(LibrarySearchTerms.isbnNumber(minus), "9780743273565")
    XCTAssertNil(ISBN.identity("0743273568"))
    XCTAssertEqual(ISBN.identity("0743273567"), "9780743273565")
  }

  func testContributorParsing() {
    XCTAssertEqual(
      MetadataNormalizer.contributorNames(from: "张三、李四, 王五"),
      ["张三", "李四", "王五"]
    )
  }

  func testNameNormalization() {
    XCTAssertEqual(MetadataNormalizer.normalizedName("  Vibe Coding  "), "vibecoding")
  }

  func testTitleNormalization() {
    XCTAssertEqual(MetadataNormalizer.normalizedTitle("《底层：逻辑》"), "底层逻辑")
  }

  func testMetadataQueryRecognizesISBNAndTitle() {
    XCTAssertEqual(BookMetadataQuery("978-7-5726-0554-3"), .isbn("9787572605543"))
    XCTAssertEqual(BookMetadataQuery("底层逻辑"), .title("底层逻辑"))
    XCTAssertNil(BookMetadataQuery("   "))
  }

  func testOpenLibrarySearchResponseDecoding() throws {
    let data = Data(
      """
      {
        "docs": [
          {
            "key": "/works/OL123W",
            "title": "测试书籍",
            "subtitle": "一个副标题",
            "author_name": ["张三"],
            "publisher": ["测试出版社"],
            "publish_date": ["2025-03"],
            "isbn": ["9787572605543"],
            "number_of_pages_median": 320,
            "language": ["chi"],
            "cover_i": 123
          }
        ]
      }
      """.utf8
    )

    let result = try XCTUnwrap(
      JSONBookMetadataProvider.decode(data, query: .title("测试"), script: .openLibrary).first
    )
    XCTAssertEqual(result.title, "测试书籍")
    XCTAssertEqual(result.authors, ["张三"])
    XCTAssertEqual(result.publisher, "测试出版社")
    XCTAssertEqual(result.publicationDate, "2025-03")
    XCTAssertEqual(result.isbn13, "9787572605543")
    XCTAssertEqual(result.pageCount, 320)
    XCTAssertEqual(result.languageCode, "zh-Hans")
  }

  func testDuplicateISBNDetection() {
    let existing = Book(title: "测试书籍")
    existing.isbn13 = "978-7-5726-0554-3"

    let result = DuplicateDetector.firstMatch(
      title: "另一本书",
      isbn: "9787572605543",
      authorNames: [],
      excluding: nil,
      in: [existing]
    )

    XCTAssertEqual(result?.book.id, existing.id)
  }
}
