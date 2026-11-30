import Foundation

struct BookMetadataSearchResult: Identifiable, Sendable, Decodable {
  let id: String
  let title: String
  let subtitle: String?
  let authors: [String]
  let publisher: String?
  let publicationDate: String?
  let isbn10: String?
  let isbn13: String?
  let pageCount: Int?
  let languageCode: String?
  var sourceName: String
  var translators: [String] = []
  var originalTitle: String? = nil
  var bookDescription: String? = nil
  var sourceURL: URL? = nil

  var preferredISBN: String? {
    isbn13 ?? isbn10
  }
}

enum BookMetadataQuery: Equatable, Sendable {
  case isbn(String)
  case title(String)

  var text: String {
    switch self { case .isbn(let value), .title(let value): value }
  }

  var scriptValue: [String: String] {
    switch self {
    case .isbn(let value): ["kind": "isbn", "text": value]
    case .title(let value): ["kind": "title", "text": value]
    }
  }

  init?(_ rawValue: String) {
    let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return nil }

    if let normalizedISBN = ISBN.normalized(value),
      normalizedISBN.count == 10 || normalizedISBN.count == 13
    {
      self = .isbn(normalizedISBN)
    } else {
      self = .title(value)
    }
  }
}

protocol BookMetadataProvider: Sendable {
  func search(_ query: BookMetadataQuery, script: TranslatorScript) async throws -> [BookMetadataSearchResult]
}

struct JSONBookMetadataProvider: BookMetadataProvider {
  private let session: URLSession
  private let googleBooksKey: @Sendable () throws -> String?

  init(session: URLSession? = nil, googleBooksKey: @escaping @Sendable () throws -> String? = { try ServiceCredential.googleBooks.read() }) {
    self.googleBooksKey = googleBooksKey
    if let session {
      self.session = session
    } else {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = 15
      configuration.timeoutIntervalForResource = 25
      configuration.waitsForConnectivity = false
      configuration.httpShouldSetCookies = false
      configuration.httpCookieStorage = nil
      configuration.urlCache = URLCache(memoryCapacity: 4 * 1_024 * 1_024, diskCapacity: 0)
      configuration.httpAdditionalHeaders = [
        "Accept": "application/json",
        "User-Agent": AppReleaseInfo.metadataUserAgent,
      ]
      self.session = URLSession(configuration: configuration)
    }
  }

  func search(_ query: BookMetadataQuery, script: TranslatorScript) async throws -> [BookMetadataSearchResult] {
    let value: String = try script.call("requestURL", [query.scriptValue])
    guard let url = URL(string: value), WebURLPolicy.normalized(url) == url
    else { throw BookMetadataError.invalidURL }
    var request = URLRequest(url: url)
    switch script.id {
    case TranslatorScript.googleBooks.id:
      guard url.host == "www.googleapis.com", url.path(percentEncoded: true) == "/books/v1/volumes"
      else { throw BookMetadataError.invalidURL }
      request.setValue(try googleBooksKey(), forHTTPHeaderField: "X-Goog-Api-Key")
    case TranslatorScript.openLibrary.id:
      guard url.host == "openlibrary.org" else { throw BookMetadataError.invalidURL }
    default: throw BookMetadataError.invalidURL
    }
    let (data, response) = try await session.data(for: request, delegate: NoWebRedirects())
    guard let http = response as? HTTPURLResponse else { throw BookMetadataError.invalidResponse }
    if script.id == TranslatorScript.googleBooks.id {
      if http.statusCode == 429 { throw BookMetadataError.googleBooksQuota }
      if [400, 401, 403].contains(http.statusCode) { throw BookMetadataError.googleBooksAccess }
    }
    guard (200...299).contains(http.statusCode) else { throw BookMetadataError.httpStatus(http.statusCode) }
    return try Self.decode(data, query: query, script: script)
  }

  static func decode(_ data: Data, query: BookMetadataQuery, script: TranslatorScript) throws -> [BookMetadataSearchResult] {
    guard let json = String(data: data, encoding: .utf8) else { throw BookMetadataError.invalidResponse }
    var books: [BookMetadataSearchResult] = try script.call("doSearch", [query.scriptValue, json])
    for index in books.indices { books[index].sourceName = script.descriptor.name }
    return books
  }

}

enum BookMetadataError: LocalizedError {
  case invalidURL
  case invalidResponse
  case googleBooksQuota, googleBooksAccess
  case httpStatus(Int)

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      L10n.tr("无法创建检索地址。")
    case .invalidResponse:
      L10n.tr("书籍数据服务返回了无效响应。")
    case .googleBooksQuota:
      L10n.tr("Google Books 搜索配额已用完。请稍后重试，或在「元信息解析器」中设置自己的 Google Books API 密钥。")
    case .googleBooksAccess:
      L10n.tr("Google Books 拒绝了此次请求。请在「元信息解析器」中检查 API 密钥，并确认已为该密钥启用 Books API。")
    case .httpStatus(let statusCode):
      statusCode == 429 ? L10n.tr("搜索过于频繁，请稍后再试。你仍可手动添加书籍。") : L10n.tr("书籍数据服务暂时不可用（HTTP \(statusCode)）。")
    }
  }
}
