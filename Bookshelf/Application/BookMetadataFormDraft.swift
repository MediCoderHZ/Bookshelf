import Foundation
import Observation

struct BookMetadataFormDraft {
  private(set) var bookType: BookType?
  var originalLanguageCode = ""
  var title = ""
  var subtitle = ""
  var originalTitle = ""
  var authors = ContributorListDraft()
  var translators = ContributorListDraft()
  var isbn = ""
  var publisher = ""
  var publicationDate = ""
  var edition = ""
  var pageCount = ""
  private var explicitLanguageCode: String?
  var languageCode: String {
    get { explicitLanguageCode ?? bookType?.defaultLanguageCode ?? "" }
    set { explicitLanguageCode = newValue }
  }

  init(bookType: BookType? = nil) {
    self.bookType = bookType
  }

  mutating func selectBookType(_ type: BookType?) {
    guard type != bookType else { return }
    bookType = type
    if explicitLanguageCode?.nilIfBlank == nil { explicitLanguageCode = nil }
  }

  mutating func fill(from record: BookArchive, fields: Set<BookField> = Set(BookField.metadataUpdateFields)) {
    for field in fields {
      switch field {
      case .bookType: bookType = record.bookType
      case .originalLanguage: originalLanguageCode = record.originalLanguageCode ?? ""
      case .title: title = record.title
      case .subtitle: subtitle = record.subtitle ?? ""
      case .originalTitle: originalTitle = record.originalTitle ?? ""
      case .authors: authors = ContributorListDraft(people: record.contributors.filter { $0.roleRaw == "author" })
      case .translators: translators = ContributorListDraft(people: record.contributors.filter { $0.roleRaw == "translator" })
      case .publisher: publisher = record.publisher ?? ""
      case .publicationDate: publicationDate = field.value(in: record)
      case .edition: edition = record.edition ?? ""
      case .isbn: isbn = record.isbn13 ?? record.isbn10 ?? ""
      case .pageCount: pageCount = record.pageCount.map(String.init) ?? ""
      case .language: languageCode = record.languageCode ?? ""
      case .description: break
      }
    }
  }

  private var parsedPageCount: Int? {
    pageCount.nilIfBlank.flatMap { Int($0.folding(options: .widthInsensitive, locale: .current)) }
  }

  func validate() throws {
    try authors.validate()
    try translators.validate()
    if pageCount.nilIfBlank != nil, (parsedPageCount ?? 0) <= 0 {
      throw BookMetadataEditError.invalidPageCount
    }
  }

  func writing(to baseline: BookArchive, includeLanguageDefault: Bool = true) -> BookArchive {
    var record = baseline
    record.title = title
    record.bookTypeRaw = bookType?.rawValue
    record.originalLanguageCode = originalLanguageCode.nilIfBlank
    record.subtitle = subtitle.nilIfBlank
    record.originalTitle = originalTitle.nilIfBlank
    record.publisher = publisher.nilIfBlank
    let month = PublicationDate.yearMonth(publicationDate)
    if month != PublicationDate.yearMonth(baseline.publicationDate) {
      record.publicationDate = month
    }
    record.edition = edition.nilIfBlank
    record.pageCount = parsedPageCount
    record.languageCode = (includeLanguageDefault ? languageCode : explicitLanguageCode)?.nilIfBlank
    let number = ISBN.normalized(isbn.folding(options: .widthInsensitive, locale: .current))
    if let number {
      if number != ISBN.normalized(record.isbn13), number != ISBN.normalized(record.isbn10) {
        record.isbn10 = number.count == 10 ? number : nil
        record.isbn13 = number.count == 13 ? number : ISBN.identity(number)
      }
    } else {
      record.isbn10 = nil
      record.isbn13 = nil
    }
    record.contributors.removeAll { ["author", "translator"].contains($0.roleRaw) }
    record.contributors += authors.contributors(role: "author")
    record.contributors += translators.contributors(role: "translator")
    return record
  }
}

@Observable
final class MetadataSearchDraft {
  let source: BookMetadataSearchResult
  private let original: BookArchive
  let suppliedFields: Set<BookField>
  private let inheritedType: BookType?
  var form = BookMetadataFormDraft()

  init(source: BookMetadataSearchResult, bookType: BookType?) {
    self.source = source
    original = BookArchive(metadata: source)
    suppliedFields = original.suppliedMetadataFields
    inheritedType = bookType
    form.fill(from: original)
    form.selectBookType(bookType)
  }

  func confirmed() throws -> BookArchive {
    try form.validate()
    guard form.title.nilIfBlank != nil else { throw BookMetadataEditError.emptyTitle }
    if let input = form.isbn.nilIfBlank, input != source.preferredISBN, ISBN.validatedInput(input) == nil {
      throw BookMetadataEditError.invalidISBN
    }
    // The editor supplies its own default after merging confirmed search fields.
    var result = form.writing(to: original, includeLanguageDefault: false)
    if form.bookType == inheritedType { result.bookTypeRaw = original.bookTypeRaw }
    result = BookRecordMerge.markingManualChanges(result, comparedTo: original)
    try BookMetadataLint.formatForSave(&result)
    return result
  }
}
