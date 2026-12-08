import Foundation
import Security

public protocol FastCatSessionStore: AnyObject {
  func read(_ key: String) throws -> Data?
  func write(_ data: Data, key: String) throws
  func remove(_ key: String) throws
}
public final class FastCatKeychainStore: FastCatSessionStore {
  private let service: String
  public init(service: String = "FastCatSupport") { self.service = service }
  private func query(_ key: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: key,
    ]
  }
  public func read(_ key: String) throws -> Data? {
    var q = query(key)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw FastCatError.secureStorage(status) }
    return result as? Data
  }
  public func write(_ data: Data, key: String) throws {
    let q = query(key)
    let update = [kSecValueData as String: data]
    let result = SecItemUpdate(q as CFDictionary, update as CFDictionary)
    if result == errSecItemNotFound {
      var item = q
      item[kSecValueData as String] = data
      item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      let status = SecItemAdd(item as CFDictionary, nil)
      guard status == errSecSuccess else { throw FastCatError.secureStorage(status) }
    } else if result != errSecSuccess {
      throw FastCatError.secureStorage(result)
    }
  }
  public func remove(_ key: String) throws {
    let status = SecItemDelete(query(key) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw FastCatError.secureStorage(status)
    }
  }
}
