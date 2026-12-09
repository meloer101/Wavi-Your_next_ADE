// Reads a vector file written by a TS `*.vectors.test.ts` (WAVI_WRITE_VECTORS=1; PRD §6.21 行为标准).
import Foundation

enum Vectors {
  static func load<T: Decodable>(_ name: String, as type: T.Type) -> T {
    guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Vectors"),
      let data = try? Data(contentsOf: url)
    else { fatalError("Vectors/\(name).json is missing from the test bundle") }
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      fatalError("Vectors/\(name).json: \(error)")
    }
  }
}
