// Replays Vectors/task-attachments.json, written by src/main/tasks/attachments.vectors.test.ts from
// src/main/tasks/attachments.ts (a card's files, PRD F9 v1.275; PRD §6.21 行为标准): the root, a card's folder, which
// paths a card owns, and the names its copies get.
import Testing

@testable import WaviKit

private struct TaskAttachmentVectors: Decodable, Sendable {
  struct Root: Decodable, Sendable {
    let userData: String
    let out: String
  }
  struct CardFolder: Decodable, Sendable {
    let userData: String
    let dir: String
    let out: Bool
  }
  struct Owns: Decodable, Sendable {
    let root: String
    let taskId: String
    let path: String
    let out: Bool
  }
  struct Names: Decodable, Sendable {
    let names: [String]
    let out: [String]
  }
  let root: [Root]
  let isCardFolder: [CardFolder]
  let owns: [Owns]
  let names: [Names]
}

private let vectors = Vectors.load("task-attachments", as: TaskAttachmentVectors.self)

@Suite struct TaskAttachmentPathTests {
  @Test(arguments: vectors.root.map { ($0.userData, $0.out) })
  func root(userData: String, out: String) {
    #expect(TaskAttachmentPaths.root(userData: userData) == out)
  }

  @Test(arguments: vectors.isCardFolder.map { ($0.userData, $0.dir, $0.out) })
  func isCardFolder(userData: String, dir: String, out: Bool) {
    #expect(TaskAttachmentPaths.isCardFolder(userData: userData, dir) == out)
  }

  @Test(arguments: vectors.owns.map { ($0.root, $0.taskId, $0.path, $0.out) })
  func owns(root: String, taskId: String, path: String, out: Bool) {
    #expect(TaskAttachmentPaths.owns(root: root, taskId: taskId, path: path) == out)
  }

  @Test(arguments: vectors.names.map { ($0.names, $0.out) })
  func names(names: [String], out: [String]) {
    var taken: Set<[UInt16]> = []
    #expect(names.map { TaskAttachmentPaths.freeName($0, taken: &taken) } == out)
  }

  @Test func basename() {
    let cases = [("/a/b.png", "b.png"), ("/a/b/", "b"), ("/", ""), ("b", "b"), ("//a//", "a")]
    for (path, out) in cases { #expect(TaskAttachmentPaths.basename(path) == out, "\(path)") }
  }
}
