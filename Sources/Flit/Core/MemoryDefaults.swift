import Foundation

/// Preferences of one test or of one check of the packaged app, kept in memory: nothing is
/// written to the user's Preferences folder, where a suite leaves a file behind that the
/// preferences daemon may write back after the test removed it. For a model that lives in one
/// process; a reading that has to survive a process, as after an update, still needs a real suite.
///
/// `UserDefaults` documents that a subclass overrides every accessor, since the typed ones
/// need not call the general ones.
///
/// The one `@unchecked` of these tests: a property list value is `Any`, which is not
/// `Sendable`. Every reading and writing of `values` is under `lock`, on any thread.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
  private let lock = NSLock()
  private var values: [String: Any] = [:]

  init() { super.init(suiteName: String(UUID().uuidString.prefix(8)))! }

  override func object(forKey defaultName: String) -> Any? {
    lock.lock(); defer { lock.unlock() }
    return values[defaultName]
  }
  override func set(_ value: Any?, forKey defaultName: String) {
    lock.lock(); defer { lock.unlock() }
    values[defaultName] = value
  }
  override func removeObject(forKey defaultName: String) {
    lock.lock(); defer { lock.unlock() }
    values[defaultName] = nil
  }

  override func string(forKey defaultName: String) -> String? { object(forKey: defaultName) as? String }
  override func array(forKey defaultName: String) -> [Any]? { object(forKey: defaultName) as? [Any] }
  override func dictionary(forKey defaultName: String) -> [String: Any]? {
    object(forKey: defaultName) as? [String: Any]
  }
  override func data(forKey defaultName: String) -> Data? { object(forKey: defaultName) as? Data }
  override func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
  override func integer(forKey defaultName: String) -> Int { object(forKey: defaultName) as? Int ?? 0 }
  override func float(forKey defaultName: String) -> Float { object(forKey: defaultName) as? Float ?? 0 }
  override func double(forKey defaultName: String) -> Double { object(forKey: defaultName) as? Double ?? 0 }
  override func bool(forKey defaultName: String) -> Bool { object(forKey: defaultName) as? Bool ?? false }
  override func url(forKey defaultName: String) -> URL? { object(forKey: defaultName) as? URL }
  override func set(_ url: URL?, forKey defaultName: String) { set(url as Any?, forKey: defaultName) }
  override func set(_ value: Int, forKey defaultName: String) { set(value as Any, forKey: defaultName) }
  override func set(_ value: Float, forKey defaultName: String) { set(value as Any, forKey: defaultName) }
  override func set(_ value: Double, forKey defaultName: String) { set(value as Any, forKey: defaultName) }
  override func set(_ value: Bool, forKey defaultName: String) { set(value as Any, forKey: defaultName) }
  override func dictionaryRepresentation() -> [String: Any] {
    lock.lock(); defer { lock.unlock() }
    return values
  }
  override func synchronize() -> Bool { true }
  override func removePersistentDomain(forName domainName: String) {}
}
