// Vector files read with their property order (OrderedJSON), for ports whose output order is part of the contract:
// the phone protocol's JSON (PRD F22) is compared as text, the way JSON.stringify writes it.
import Foundation
import Testing

@testable import WaviKit

struct OrderedCase: Sendable, CustomTestStringConvertible {
  let name: String
  let value: OrderedJSON
  var testDescription: String { name }

  subscript(_ key: String) -> OrderedJSON? { value.object?[key] }

  /// Every case of `section` in Vectors/`file`.json, runs expanded.
  static func list(_ file: String, _ section: String) -> [OrderedCase] {
    let items = OrderedVectors.load(file).object?[section]?.array ?? []
    return items.enumerated().map { i, item in
      OrderedCase(name: "\(section) #\(i)", value: item.expandingRuns)
    }
  }
}

enum OrderedVectors {
  static func load(_ name: String) -> OrderedJSON {
    guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Vectors"),
      let data = try? Data(contentsOf: url), let json = OrderedJSON.parse(String(decoding: data, as: UTF8.self))
    else { fatalError("Vectors/\(name).json is missing from the test bundle or is not JSON") }
    return json
  }
}

extension OrderedJSON {
  /// The vector files store runs of 1000 or more of one UTF-16 unit as `⟦<count>×<unit>⟧`.
  var expandingRuns: OrderedJSON {
    switch self {
    case .string(let s): .string(JSONValue.expand(s))
    case .array(let a): .array(a.map(\.expandingRuns))
    case .object(let o): .object(JSONObject(o.entries.map { (JSONValue.expand($0.key), $0.value.expandingRuns) }))
    default: self
    }
  }

  /// `JSON.stringify` of an optional value as the vectors hold it (`undefined` and `null` both read `null`).
  static func text(_ value: OrderedJSON?) -> String { (value ?? .null).stringify() }
}
