// A `Record<string, T>` as JavaScript keeps it: one value per key, in JavaScript's property order (array-index keys
// ascending first, then insertion order), so writing it back gives the TS app's bytes.

public struct JSRecord<Value: Hashable & Sendable>: Hashable, Sendable {
  public struct Entry: Hashable, Sendable {
    public let key: String
    public var value: Value
  }

  public private(set) var entries: [Entry] = []

  public init() {}

  public var isEmpty: Bool { entries.isEmpty }
  public var count: Int { entries.count }
  public var keys: [String] { entries.map(\.key) }

  public subscript(key: String) -> Value? {
    get { entries.first { $0.key.utf16.elementsEqual(key.utf16) }?.value }
    set {
      let at = entries.firstIndex { $0.key.utf16.elementsEqual(key.utf16) }
      switch (at, newValue) {
      case (let at?, let value?): entries[at].value = value
      case (let at?, nil): entries.remove(at: at)
      case (nil, let value?): insert(Entry(key: key, value: value))
      case (nil, nil): break
      }
    }
  }

  private mutating func insert(_ entry: Entry) {
    guard let index = JSONObject.arrayIndex(entry.key) else {
      entries.append(entry)
      return
    }
    let at =
      entries.firstIndex { other in JSONObject.arrayIndex(other.key).map { $0 > index } ?? true } ?? entries.count
    entries.insert(entry, at: at)
  }

  func json(_ value: (Value) -> OrderedJSON) -> OrderedJSON {
    .object(JSONObject(entries.map { ($0.key, value($0.value)) }))
  }
}
