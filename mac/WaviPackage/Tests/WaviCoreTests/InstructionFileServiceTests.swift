// InstructionFileService and AgentDetection (src/main/instruction-files.test.ts, agents-installed.test.ts) on real
// files: each test has its own temp folder as the home folder, never the user's ~/.claude or ~/.codex.
import Foundation
import Synchronization
import Testing

@testable import WaviCore
@testable import WaviKit

private final class Home: Sendable {
  let path: String

  init() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("tr-instructions-\(UUID().uuidString)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    path = try FileSystem.realPath(dir.path)
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }

  func at(_ relative: String) -> String { NodePath.join(path, relative) }

  func put(_ relative: String, _ text: String) throws {
    try FileManager.default.createDirectory(
      atPath: NodePath.dirname(at(relative)), withIntermediateDirectories: true)
    try text.write(toFile: at(relative), atomically: false, encoding: .utf8)
  }

  func text(_ relative: String) -> String? { try? String(contentsOfFile: at(relative), encoding: .utf8) }

  func mode(_ relative: String) throws -> mode_t { try FileSystem.stat(at(relative)).st_mode & 0o777 }

  func service() -> InstructionFileService {
    let path = path
    return InstructionFileService(
      home: { path },
      detect: { AgentAvailability(agents: [.claude: true, .codex: true, .cursor: true], adapters: [:]) })
  }
}

private func message(_ body: () async throws -> Void) async -> String? {
  do {
    try await body()
    return nil
  } catch let error as InstructionFileError {
    return error.message
  } catch {
    return "\(error)"
  }
}

@Suite struct InstructionFileServiceTests {
  @Test func refusesAnythingButAnAgentThatHasAFile() async throws {
    let home = try Home()
    let files = home.service()
    for bad in ["nobody", "cursor", "shell", "../../etc/passwd"] {
      #expect(await message { _ = try await files.read(owner: "1", agent: bad) } == "unknown agent")
      #expect(await message { _ = try await files.write(owner: "1", agent: bad, text: "x") } == "unknown agent")
      #expect(await message { try await files.watch(owner: "1", agent: bad) { _ in } } == "unknown agent")
    }
    let tooLong = String(repeating: "x", count: InstructionFileService.maxBytes + 1)
    #expect(await message { _ = try await files.write(owner: "1", agent: "claude", text: tooLong) } == "invalid text")
  }

  @Test func listsTheInstalledAgentsThatHaveAFile() async throws {
    let home = try Home()
    try home.put(".claude/CLAUDE.md", "hi")
    let rows = await home.service().list()
    #expect(
      rows == [
        InstructionFileRow(path: "~/.claude/CLAUDE.md", exists: true, agents: [.claude]),
        InstructionFileRow(path: "~/.codex/AGENTS.md", exists: false, agents: [.codex]),
      ])
  }

  @Test func prefersTheCodexOverrideWhenItExists() async throws {
    let home = try Home()
    let files = home.service()
    try home.put(".codex/AGENTS.md", "base")
    #expect(
      try await files.read(owner: "1", agent: "codex")
        == InstructionFileRead(text: "base", exists: true, path: "~/.codex/AGENTS.md"))
    try home.put(".codex/AGENTS.override.md", "override")
    #expect(
      try await files.read(owner: "1", agent: "codex")
        == InstructionFileRead(text: "override", exists: true, path: "~/.codex/AGENTS.override.md"))
    #expect(try await files.write(owner: "1", agent: "codex", text: "new") == .written(exists: true))
    #expect(home.text(".codex/AGENTS.override.md") == "new")
    #expect(home.text(".codex/AGENTS.md") == "base")
  }

  @Test func writesToTheFileThatWasReadAlthoughAnOverrideAppearedSince() async throws {
    let home = try Home()
    let files = home.service()
    try home.put(".codex/AGENTS.md", "base")
    _ = try await files.read(owner: "1", agent: "codex")
    try home.put(".codex/AGENTS.override.md", "override")
    _ = try await files.write(owner: "1", agent: "codex", text: "edited")
    #expect(home.text(".codex/AGENTS.md") == "edited")
    #expect(home.text(".codex/AGENTS.override.md") == "override")
  }

  @Test func createsTheParentFoldersButNotForAnEmptyFirstWrite() async throws {
    let home = try Home()
    let files = home.service()
    #expect(
      try await files.read(owner: "1", agent: "opencode")
        == InstructionFileRead(text: "", exists: false, path: "~/.config/opencode/AGENTS.md"))
    #expect(try await files.write(owner: "1", agent: "opencode", text: "") == .written(exists: false))
    #expect(!FileManager.default.fileExists(atPath: home.at(".config")))
    #expect(try await files.write(owner: "1", agent: "opencode", text: "中文") == .written(exists: true))
    #expect(home.text(".config/opencode/AGENTS.md") == "中文")
    // Emptying an existing file is a real edit.
    _ = try await files.write(owner: "1", agent: "opencode", text: "")
    #expect(home.text(".config/opencode/AGENTS.md") == "")
  }

  @Test func writesThroughASymlinkToItsTargetKeepingTheLinkAndTheMode() async throws {
    let home = try Home()
    let files = home.service()
    try home.put("dotfiles/claude.md", "old")
    chmod(home.at("dotfiles/claude.md"), 0o600)
    try FileManager.default.createDirectory(atPath: home.at(".claude"), withIntermediateDirectories: false)
    try FileSystem.symlink("../dotfiles/claude.md", home.at(".claude/CLAUDE.md"))
    #expect(try await files.read(owner: "1", agent: "claude").text == "old")
    #expect(try await files.write(owner: "1", agent: "claude", text: "new") == .written(exists: true))
    #expect(FileSystem.isSymlink(try FileSystem.lstat(home.at(".claude/CLAUDE.md"))))
    #expect(home.text("dotfiles/claude.md") == "new")
    #expect(try home.mode("dotfiles/claude.md") == 0o600)
  }

  @Test func createsTheTargetOfALinkThatPointsNowhereYet() async throws {
    let home = try Home()
    try FileManager.default.createDirectory(atPath: home.at(".claude"), withIntermediateDirectories: false)
    try FileSystem.symlink(home.at("dotfiles/claude.md"), home.at(".claude/CLAUDE.md"))
    #expect(try await home.service().write(owner: "1", agent: "claude", text: "new") == .written(exists: true))
    #expect(home.text("dotfiles/claude.md") == "new")
    #expect(FileSystem.isSymlink(try FileSystem.lstat(home.at(".claude/CLAUDE.md"))))
  }

  @Test func neverWritesThroughALinkLeftAtTheTemporaryName() async throws {
    let home = try Home()
    try home.put(".claude/CLAUDE.md", "old")
    chmod(home.at(".claude/CLAUDE.md"), 0o600)
    try home.put("victim", "untouched")
    try FileSystem.symlink(home.at("victim"), home.at(".claude/CLAUDE.md.wavi-tmp"))
    #expect(try await home.service().write(owner: "1", agent: "claude", text: "new") == .written(exists: true))
    #expect(home.text("victim") == "untouched")
    #expect(home.text(".claude/CLAUDE.md") == "new")
    #expect(try home.mode(".claude/CLAUDE.md") == 0o600)
    #expect((try? FileSystem.lstat(home.at(".claude/CLAUDE.md.wavi-tmp"))) == nil)
  }

  @Test func keepsAGroupWritableModeTheUmaskWouldNarrow() async throws {
    let home = try Home()
    try home.put(".claude/CLAUDE.md", "old")
    chmod(home.at(".claude/CLAUDE.md"), 0o664)
    #expect(try await home.service().write(owner: "1", agent: "claude", text: "new") == .written(exists: true))
    #expect(try home.mode(".claude/CLAUDE.md") == 0o664)
  }

  @Test func reportsAFailedWriteAndLeavesAReadOnlyFileAlone() async throws {
    let home = try Home()
    try home.put(".claude/CLAUDE.md", "old")
    chmod(home.at(".claude/CLAUDE.md"), 0o400)
    #expect(try await home.service().write(owner: "1", agent: "claude", text: "new") == .failed)
    #expect(home.text(".claude/CLAUDE.md") == "old")
  }

  @Test func refusesToReadWhatItCouldNotWriteBackUnchanged() async throws {
    let home = try Home()
    try FileManager.default.createDirectory(atPath: home.at(".claude"), withIntermediateDirectories: false)
    try Data([0xFF, 0xFE, 0x00]).write(to: URL(fileURLWithPath: home.at(".claude/CLAUDE.md")))
    #expect(await message { _ = try await home.service().read(owner: "1", agent: "claude") } != nil)
    // A BOM is kept, as `ignoreBOM: true` does.
    try Data([0xEF, 0xBB, 0xBF, 0x61]).write(to: URL(fileURLWithPath: home.at(".claude/CLAUDE.md")))
    #expect(try await home.service().read(owner: "1", agent: "claude").text == "\u{FEFF}a")
  }

  @Test func reportsAnotherWritersContentNotItsOwnAlsoForAFileNotCreatedYet() async throws {
    let home = try Home()
    let files = home.service()
    let changes = Mutex<[InstructionFileChange]>([])
    try await files.watch(owner: "1", agent: "claude") { change in changes.withLock { $0.append(change) } }
    _ = try await files.read(owner: "1", agent: "claude")
    _ = try await files.write(owner: "1", agent: "claude", text: "mine")
    try await Task.sleep(for: .milliseconds(1200))
    #expect(changes.withLock { $0 } == [])
    try home.put(".claude/CLAUDE.md", "theirs")
    try await waitFor {
      changes.withLock { $0 } == [InstructionFileChange(agent: .claude, text: "theirs", exists: true)]
    }
    try FileManager.default.removeItem(atPath: home.at(".claude/CLAUDE.md"))
    try await waitFor {
      changes.withLock { $0.last } == InstructionFileChange(agent: .claude, text: "", exists: false)
    }
    // Another window's watch is its own; unwatching ends it.
    await files.unwatch(owner: "1")
    let count = changes.withLock { $0.count }
    try home.put(".claude/CLAUDE.md", "later")
    try await Task.sleep(for: .milliseconds(1200))
    #expect(changes.withLock { $0.count } == count)
  }
}

/// Polls `condition` for up to five seconds.
private func waitFor(_ condition: @Sendable () -> Bool) async throws {
  for _ in 0..<50 {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(100))
  }
  #expect(condition())
}

@Suite struct AgentDetectionTests {
  @Test func findsEachAgentOnTheLoginPathAndKeepsTheAnswerForTenSeconds() async throws {
    let home = try Home()
    let bin = home.at("bin")
    try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
    for name in ["claude", "cursor-agent", "amp-acp"] {
      try home.put("bin/\(name)", "#!/bin/sh\n")
      chmod(home.at("bin/\(name)"), 0o755)
    }
    // Not executable: not installed.
    try home.put("bin/codex", "")
    let asked = Mutex(0)
    let clock = Mutex(0.0)
    let detection = AgentDetection(
      environment: ["HOME": home.path, "PATH": "/nowhere"],
      loginPath: {
        asked.withLock { $0 += 1 }
        return "relative:\(bin)"
      }, now: { clock.withLock { $0 } })
    let first = await detection.detect()
    #expect(first[.claude] && first[.cursor] && !first[.codex])
    #expect(first.adapters["amp-acp"] == true)
    clock.withLock { $0 = 9_999 }
    _ = await detection.detect()
    #expect(asked.withLock { $0 } == 1)
    clock.withLock { $0 = 10_000 }
    _ = await detection.detect()
    #expect(asked.withLock { $0 } == 2)
  }

  @Test func fallsBackToThePathWithoutALoginShell() async throws {
    let home = try Home()
    try home.put("bin/gemini", "#!/bin/sh\n")
    chmod(home.at("bin/gemini"), 0o755)
    let detection = AgentDetection(
      environment: ["HOME": home.path, "PATH": home.at("bin")], loginPath: { nil }, now: { 0 })
    #expect(await detection.detect()[.gemini])
  }
}
