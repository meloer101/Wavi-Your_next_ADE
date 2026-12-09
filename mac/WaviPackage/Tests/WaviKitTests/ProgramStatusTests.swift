import Testing

@testable import WaviKit

private struct ProgramStatusVectors: Decodable, Sendable {
  struct Status: Decodable, Sendable {
    let state: String
    let kind: String?
    let message: String?

    var value: ProgramStatus {
      ProgramStatus(
        state: ProgramState(rawValue: state)!, kind: kind.map { ProgramStatus.Kind(rawValue: $0)! },
        message: message)
    }
  }
  struct Event: Decodable, Sendable {
    let type: String
    let status: Status?

    var value: ProgramStatusEvent { type == "query" ? .query : .report(status!.value) }
  }
  struct Parse: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let payload: String
    let out: Status?
    var testDescription: String { name }
  }
  struct Scan: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let chunks: [String]
    let out: [[Event]]
    var testDescription: String { name }
  }
  let query: String
  let reply: String
  let parse: [Parse]
  let scan: [Scan]
}

private let vectors = Vectors.load("program-status", as: ProgramStatusVectors.self)

@Test func constants() {
  #expect(ProgramStatus.query == vectors.query)
  #expect(ProgramStatus.reply == vectors.reply)
}

@Test(arguments: vectors.parse)
private func parse(_ vector: ProgramStatusVectors.Parse) {
  #expect(ProgramStatus.parse(vector.payload) == vector.out?.value)
}

@Test(arguments: vectors.scan)
private func scan(_ vector: ProgramStatusVectors.Scan) {
  var scanner = ProgramStatusScanner()
  #expect(vector.chunks.map { scanner.feed($0) } == vector.out.map { $0.map(\.value) })
}
