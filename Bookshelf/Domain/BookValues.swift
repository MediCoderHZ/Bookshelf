import Foundation

/// Book-focused categories. A missing value on legacy/imported records is not a fourth type.
enum BookType: String, Codable, CaseIterable, Identifiable {
  case chineseOriginal, englishOriginal, chineseTranslation
  var id: String { rawValue }
  var title: String {
    switch self {
    case .chineseOriginal: L10n.tr("中文原版书")
    case .englishOriginal: L10n.tr("英文原版书")
    case .chineseTranslation: L10n.tr("中文译本")
    }
  }
  /// Names written by the retired preset installer; stable across interface languages.
  var legacyPresetName: String {
    switch self {
    case .chineseOriginal: "中文原版书"
    case .englishOriginal: "英文原版书"
    case .chineseTranslation: "中文译本"
    }
  }
  var isTranslation: Bool { self == .chineseTranslation }
  var defaultLanguageCode: String? {
    switch self {
    case .chineseOriginal: "zh"
    case .englishOriginal: "en"
    case .chineseTranslation: nil
    }
  }
}

enum BookMetadataLayout {
  static let informationFields: [BookField] = [
    .title, .subtitle, .originalTitle, .originalLanguage, .authors, .translators,
    .publisher, .publicationDate, .isbn, .edition, .pageCount, .language
  ]

  static func allows(_ field: BookField, type: BookType?) -> Bool {
    if field == .originalTitle || field == .originalLanguage { return type == .chineseTranslation }
    if field == .translators { return type == nil || type?.isTranslation == true }
    return true
  }
  static func requiresVisible(_ field: BookField, type: BookType?) -> Bool {
    [.title, .subtitle, .authors, .publisher, .publicationDate, .isbn].contains(field)
      || (field == .translators && type?.isTranslation == true)
  }
}

enum ContributorRole: String, Codable, CaseIterable {
  case author
  case translator
  case editor
  case illustrator
  case other

  var title: String {
    switch self {
    case .author: L10n.tr("作者")
    case .translator: L10n.tr("译者")
    case .editor: L10n.tr("编者")
    case .illustrator: L10n.tr("绘者")
    case .other: L10n.tr("其他")
    }
  }
}

/// Catalogs can supply just a year, a month, or a complete date. Only reduce
/// precision when the year and month can be identified unambiguously.
enum PublicationDate {
  private static let locale = Locale(identifier: "en_US_POSIX")
  private static let formats: [NSRegularExpression] = [
    #"(?<year>[0-9]{4})\s*[-/.]\s*(?<month>[0-9]{1,2})(?:\s*[-/.]\s*(?<day>[0-9]{1,2})(?:T[0-9]{2}:[0-9]{2}(?::[0-9]{2}(?:\.[0-9]+)?)?(?:Z|[+-][0-9]{2}:?[0-9]{2})?)?)?"#,
    #"(?<year>[0-9]{4})\s*年\s*(?<month>[0-9]{1,2})\s*月(?:\s*(?<day>[0-9]{1,2})\s*[日号])?"#,
    #"(?<month>[A-Za-z]+)\.?(?:\s+(?<day>[0-9]{1,2}))?,?\s+(?<year>[0-9]{4})"#,
    #"(?<day>[0-9]{1,2})\s+(?<month>[A-Za-z]+)\.?,?\s+(?<year>[0-9]{4})"#
  ].map { try! NSRegularExpression(pattern: #"\A"# + $0 + #"\z"#) }

  private static let monthNumbers: [String: Int] = {
    let months = ["January", "February", "March", "April", "May", "June", "July", "August",
      "September", "October", "November", "December"]
    var names = ["sept": 9]
    for (index, month) in months.enumerated() {
      names[month.lowercased()] = index + 1
      names[month.prefix(3).lowercased()] = index + 1
    }
    return names
  }()

  static func yearMonth(_ raw: String?) -> String? {
    guard let text = raw?.nilIfBlank else { return nil }
    return parsedYearMonth(text) ?? text
  }

  static func parsedYearMonth(_ text: String) -> String? {
    let input = text.folding(options: .widthInsensitive, locale: locale)
    if let year = input.wholeMatch(of: /([0-9]{4})(?:\s*年)?/) { return String(year.1) }
    let range = NSRange(input.startIndex..., in: input)
    for format in formats {
      guard let match = format.firstMatch(in: input, range: range),
            let year = Range(match.range(withName: "year"), in: input),
            let month = Range(match.range(withName: "month"), in: input) else { continue }
      let token = input[month]
      guard let number = Int(token) ?? monthNumbers[token.lowercased()], (1...12).contains(number) else { break }
      if let day = Range(match.range(withName: "day"), in: input) {
        let date = DateComponents(year: Int(input[year]), month: number, day: Int(input[day]))
        guard date.isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
      }
      return "\(input[year])-\(number < 10 ? "0" : "")\(number)"
    }
    return nil
  }
}

enum ISBN {
  static let separators = "-‐‑‒–—−"

  static func stripped(_ value: String) -> String {
    value.folding(options: .widthInsensitive, locale: .current).uppercased()
      .filter { !$0.isWhitespace && !separators.contains($0) }
  }

  /// A checked edition key.
  static func identity(_ value: String?) -> String? {
    guard let value = normalized(value), value.allSatisfy({ $0.isASCII }) else { return nil }
    let digits = value.compactMap(\.wholeNumberValue)
    if value.count == 13, digits.count == 13,
      digits.enumerated().reduce(0, { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) }) % 10 == 0 {
      return value
    }
    guard value.count == 10 else { return nil }
    let numbers = value.enumerated().compactMap { index, character -> Int? in
      character == "X" && index == 9 ? 10 : character.wholeNumberValue
    }
    guard numbers.count == 10, numbers.enumerated().reduce(0, { $0 + $1.element * (10 - $1.offset) }) % 11 == 0 else { return nil }
    let prefix = "978" + value.prefix(9)
    let sum = prefix.compactMap(\.wholeNumberValue).enumerated().reduce(0) {
      $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3)
    }
    return prefix + String((10 - sum % 10) % 10)
  }

  static func validatedInput(_ text: String) -> String? {
    let number = stripped(text)
    guard number.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "X") }),
          identity(number) != nil else { return nil }
    return number
  }

  static func normalized(_ value: String?) -> String? {
    guard let value else { return nil }
    let result = value.uppercased().filter { $0.isNumber || $0 == "X" }
    return result.isEmpty ? nil : result
  }
}

enum MetadataNormalizer {
  // Common country labels used in Chinese book credits, including historical names.
  private static let authorRegionLabels: Set<String> = Set([
    "中", "中国", "中國", "英", "英国", "英國", "美", "美国", "美國", "法", "法国", "法國",
    "德", "德国", "德國", "日", "日本", "韩", "韓", "韩国", "韓國", "俄", "俄国", "俄國",
    "俄罗斯", "俄羅斯", "苏", "蘇", "苏联", "蘇聯", "意", "意大利", "義大利", "西", "西班牙",
    "加", "加拿大", "澳", "澳大利亚", "澳大利亞", "澳洲", "奥", "奧", "奥地利", "奧地利",
    "荷", "荷兰", "荷蘭", "丹", "丹麦", "丹麥", "挪", "挪威", "芬", "芬兰", "芬蘭",
    "瑞", "瑞典", "瑞士", "比", "比利时", "比利時", "波", "波兰", "波蘭", "匈", "匈牙利",
    "捷", "捷克", "葡", "葡萄牙", "印", "印度", "巴", "巴西", "以", "以色列"
  ]).union(["zh_Hans", "zh_Hant"].flatMap { identifier in
    let locale = Locale(identifier: identifier)
    return Locale.Region.isoRegions.compactMap { locale.localizedString(forRegionCode: $0.identifier) }
  })

  private static func isRegionLabel(_ text: String) -> Bool {
    if authorRegionLabels.contains(text) { return true }
    for suffix in ["籍", "人", "作家"] where text.hasSuffix(suffix) {
      return authorRegionLabels.contains(String(text.dropLast(suffix.count)))
    }
    return false
  }

  private static func isCreditAnnotation(_ text: String) -> Bool {
    if ["笔名", "筆名", "著", "编著", "編著"].contains(text) { return true }
    let label = text.replacing(/^[国國]籍\s*[：:]?\s*/, with: "")
    let regions = label.split(whereSeparator: { "/／、，,".contains($0) })
    return !regions.isEmpty && regions.allSatisfy { isRegionLabel($0.trimmingCharacters(in: .whitespaces)) }
  }

  /// Drop catalog annotations while retaining punctuation used in personal names.
  static func lintAuthorName(_ name: String) -> String {
    let pairs: [Character: Character] = ["[": "]", "［": "］", "【": "】"]
    var closingBrackets: [Character] = []
    var start = name.startIndex
    var result = ""
    for index in name.indices {
      let character = name[index]
      if let closing = pairs[character] {
        if closingBrackets.isEmpty { start = index }
        closingBrackets.append(closing)
      } else if character == closingBrackets.last {
        closingBrackets.removeLast()
      } else if closingBrackets.isEmpty {
        result.append(character)
      }
    }
    if !closingBrackets.isEmpty { result.append(contentsOf: name[start...]) }
    // A single bracketed credit may itself be the entire name, e.g. [佚名].
    if result.nilIfBlank == nil,
       let match = name.trimmingCharacters(in: .whitespacesAndNewlines)
        .wholeMatch(of: /[\[［【]([^\[\]［］【】]+)[\]］】]/),
       !isCreditAnnotation(String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)) {
      result = String(match.1)
    }
    result = result.replacing(/[(（]([^()（）]*)[)）]/) { match in
      let content = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
      return isCreditAnnotation(content) ? " " : " " + content + " "
    }

    // Separate stray delimiters without joining words or damaging accents and initials.
    let punctuation = ".'’ʼʻ-‐‑–·・‧,，、;；&"
    if let prefix = result.prefixMatch(of: /^\s*(?:[国國]籍\s*[：:]?\s*)?([\p{Han}]+)\s*[：:，,]\s*/),
       isRegionLabel(String(prefix.1)) {
      result.removeSubrange(prefix.range)
    }
    let words = result.split { !($0.isLetter || $0.isNumber || punctuation.contains($0)) }
    var parts = words[...]
    // Only strip detached country labels. A name such as 英子 must stay intact.
    while let first = parts.first, isRegionLabel(String(first)) {
      if first.count == 1 && (parts.count > 1 || name.nilIfBlank == String(first)) { break }
      parts = parts.dropFirst()
    }
    while parts.count > 1, let last = parts.last, last.count > 1, isRegionLabel(String(last)) {
      parts = parts.dropLast()
    }
    let cleaned = parts.joined(separator: " ")
    return cleaned.contains(where: { $0.isLetter || $0.isNumber }) ? cleaned : ""
  }

  static func normalizedName(_ value: String) -> String {
    value
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(
        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current
      )
      .replacingOccurrences(of: " ", with: "")
      .localizedLowercase
  }

  static func normalizedTitle(_ value: String) -> String {
    normalizedName(value).filter { $0.isLetter || $0.isNumber }
  }

  static func contributorNames(from value: String) -> [String] {
    value
      .components(separatedBy: CharacterSet(charactersIn: "、,，;/；\n"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }
}

struct TagSuggestion: Identifiable, Equatable {
  let name: String
  let isAssigned: Bool
  var id: String { MetadataNormalizer.normalizedName(name) }
}

enum TagSuggestions {
  static func matches(_ query: String, names: [String], assignedNames: [String]) -> [TagSuggestion] {
    let key = MetadataNormalizer.normalizedName(query)
    guard !key.isEmpty else { return [] }
    let assigned = Set(assignedNames.map(MetadataNormalizer.normalizedName))
    var seen = Set<String>()
    return names.compactMap { name -> TagSuggestion? in
      let normalized = MetadataNormalizer.normalizedName(name)
      guard normalized.contains(key), seen.insert(normalized).inserted else { return nil }
      return TagSuggestion(name: name, isAssigned: assigned.contains(normalized))
    }.sorted { lhs, rhs in
      func rank(_ item: TagSuggestion) -> Int { item.id == key ? 0 : item.id.hasPrefix(key) ? 1 : 2 }
      let leftRank = rank(lhs), rightRank = rank(rhs)
      if leftRank != rightRank { return leftRank < rightRank }
      let order = lhs.name.localizedStandardCompare(rhs.name)
      return order == .orderedSame ? lhs.name < rhs.name : order == .orderedAscending
    }
  }
}

extension String {
  var nilIfBlank: String? {
    let value = trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }
}
