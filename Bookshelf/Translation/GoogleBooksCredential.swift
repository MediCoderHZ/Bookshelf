import Foundation
import Security

enum GoogleBooksCredential {
  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "io.github.medicoderhz.bookshelf.google-books",
      kSecAttrAccount as String: "Books API"
    ]
  }

  static func read() throws -> String? {
    var request = query
    request[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    try check(status)
    return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
  }

  static func save(_ key: String) throws {
    let request = query
    let data = Data(key.utf8)
    let status = SecItemUpdate(request as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var item = request
      item[kSecValueData as String] = data
      try check(SecItemAdd(item as CFDictionary, nil))
    } else { try check(status) }
  }

  static func remove() throws {
    let status = SecItemDelete(query as CFDictionary)
    if status != errSecItemNotFound { try check(status) }
  }

  private static func check(_ status: OSStatus) throws {
    if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
  }
}
