// The process runner every git and gh call goes through (src/main/git/run.test.ts): what callers read when a command
// fails, stops or floods, and git's environment. Real processes and real git in temp folders; nothing outside them.
import Foundation
import Testing
import WaviKit

@testable import WaviCore

private let environment = ProcessInfo.processInfo.environment

private func shell(
  _ script: String, timeoutMs: Int = 5_000, tail: Int? = nil, maxStdout: Int? = nil, input: String? = nil
)
  async -> Ran
{
  await ProcessRunner.run(
    "/bin/sh", ["-c", script],
    RunOptions(
      cwd: "/", env: environment, timeoutMs: timeoutMs, tail: tail, maxStdout: maxStdout, input: input, lang: .zh))
}

/// A fresh folder under the temp dir, symlinks resolved; removed by the caller.
private func tempDir() throws -> String {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("tr-run-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url.resolvingSymlinksInPath().path
}

/// git for setting up a test repo, with the identity and file transport it needs.
@discardableResult
private func sh(_ cwd: String, _ args: String...) async throws -> String {
  let fixed = [
    "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "protocol.file.allow=always",
  ]
  let ran = await GitRunner(lang: .en).runGit(cwd, fixed + args, timeoutMs: 30_000)
  guard ran.code == 0 else { throw GitCommandError(message: "git \(args.joined(separator: " ")): \(ran.stderr)") }
  return ran.stdout
}

@Suite struct ProcessRunnerTests {
  @Test func returnsTheExitCodeAndBothOutputsFeedingStdin() async {
    #expect(await shell("cat; echo err >&2; exit 3", input: "hello") == Ran(code: 3, stdout: "hello", stderr: "err\n"))
  }

  @Test func stopsACommandThatRunsTooLongOrPrintsTooMuchAndSaysWhy() async {
    let slow = await shell("sleep 5", timeoutMs: 200)
    #expect(slow.code == -1)
    #expect(slow.stderr.contains("秒没有结束，已停止"))
    let loud = await shell("yes", maxStdout: 1024 * 1024)
    #expect(loud.code == -1)
    #expect(loud.stderr.contains("输出超过 1 MiB，已停止"))
  }

  @Test func neverThrowsWhenTheProgramIsNotThere() async {
    let options = RunOptions(cwd: "/", env: environment, timeoutMs: 1_000, lang: .zh)
    let missing = await ProcessRunner.run("/no/such/program", [], options)
    #expect(missing.code == -1)
    #expect(missing.stderr.contains("ENOENT"))
    let bare = await ProcessRunner.run("no-such-program-wavi", [], options)
    #expect(bare.code == -1)
    #expect(bare.stderr.contains("ENOENT"))
    let noFolder = await ProcessRunner.run(
      "/bin/echo", [], RunOptions(cwd: "/no/such/dir", env: environment, timeoutMs: 1_000, lang: .zh))
    #expect(noFolder.code == -1)
  }

  @Test func findsABareNameOnTheChildsPath() async {
    let ran = await ProcessRunner.run(
      "echo", ["hi"], RunOptions(cwd: "/", env: ["PATH": "/nowhere:/bin"], timeoutMs: 5_000, lang: .zh))
    #expect(ran == Ran(code: 0, stdout: "hi\n", stderr: ""))
  }

  @Test func keepsOnlyTheTailOfALongOutput() async {
    let ran = await shell("seq 1 100000", tail: 100)
    #expect(ran.code == 0)
    #expect(ran.stdout.utf16.count <= 200)
    #expect(ran.stdout.hasSuffix("99999\n100000\n"))
  }

  @Test func keepsTheHeadAndTailOfALongStderr() async {
    let ran = await shell(
      "echo first >&2; i=0; while [ $i -lt 3000 ]; do echo 'error line' >&2; i=$((i+1)); done; echo end >&2")
    let head = GitRun.stderrHead("first\n" + String(repeating: "error line\n", count: 3000))
    #expect(ran.stderr.hasPrefix("first\nerror line\n"))
    #expect(ran.stderr.hasPrefix(head + "…\n"))
    #expect(ran.stderr.utf16.count == head.utf16.count + 2 + maxStderrUnits)
    #expect(ran.stderr.hasSuffix("error line\nend\n"))
  }

  @Test func keepsAShortStderrWhole() async {
    // Past the tail's size but within head and tail together: nothing is cut.
    let ran = await shell("i=0; while [ $i -lt 850 ]; do echo 'error line' >&2; i=$((i+1)); done")
    #expect(ran.stderr == String(repeating: "error line\n", count: 850))
  }

  /// GitHub's push protection lists every secret it found: past 8 KiB the line naming the rule used to be cut, and
  /// the rejection that is left read as a protected base (改为创建 PR).
  @Test func aLongPushProtectionListStillClassifiesAsPushProtection() async {
    let script = """
      echo 'remote: error: GH013: Repository rule violations found for refs/heads/main.' >&2
      echo 'remote: - GITHUB PUSH PROTECTION' >&2
      echo 'remote:     - Push cannot contain secrets' >&2
      i=0; while [ $i -lt 400 ]; do echo "remote:       commit: 0123456789abcdef path: config/key$i.txt:1" >&2; i=$((i+1)); done
      echo ' ! [remote rejected] main -> main (push declined due to repository rule violations)' >&2
      echo "error: failed to push some refs to 'github.com:o/r.git'" >&2
      exit 1
      """
    let ran = await shell(script)
    #expect(ran.stderr.utf16.count > maxStderrUnits)
    let failure = GitFailures.classify(.push, ran.stderr, base: "main", lang: .zh)
    #expect(failure.kind == .protectedBranch)
    #expect(failure.message == "main 被推送保护拒绝：提交里有密钥")
    #expect(failure.next == nil)
  }

  @Test func decodesUTF8CutBetweenReads() async {
    // 中 is e4 b8 ad: the first byte arrives alone, the rest a moment later.
    let ran = await shell("printf '\\344'; sleep 0.2; printf '\\270\\255\\n'; printf '\\377\\n'")
    #expect(ran.stdout == "中\n\u{FFFD}\n")
  }

  @Test func aSignalIsCodeMinusOneAndAnExitCodeIsKept() async {
    #expect(await shell("kill -9 $$").code == -1)
    #expect(await shell("exit 128").code == 128)
  }

  @Test func aCancelledTaskStopsTheProgram() async {
    let started = ContinuousClock.now
    let task = Task { await shell("sleep 20", timeoutMs: 60_000) }
    try? await Task.sleep(for: .milliseconds(200))
    task.cancel()
    let ran = await task.value
    #expect(ran.code == -1)
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test func aTimeoutStopsTheWholeProcessGroupEvenWhenAGrandchildHoldsTheOutput() async {
    let started = ContinuousClock.now
    let ran = await shell("sleep 30 & sleep 30", timeoutMs: 300)
    #expect(ran.code == -1)
    #expect(ContinuousClock.now - started < .milliseconds(300) + .seconds(3))
  }

  @Test func aProgramIgnoringSigtermIsKilledAfterTheGrace() async {
    let started = ContinuousClock.now
    let ran = await shell("trap '' TERM; sleep 30 & sleep 30", timeoutMs: 300)
    #expect(ran.code == -1)
    let took = ContinuousClock.now - started
    #expect(took >= .seconds(2))
    #expect(took < .milliseconds(300) + .seconds(3))
  }

  @Test func aBackgroundJobLeftHoldingTheOutputEndsTheRunShortlyAfterTheExit() async {
    let started = ContinuousClock.now
    let ran = await shell("echo out; sleep 4 & exit 0", timeoutMs: 20_000)
    #expect(ran == Ran(code: 0, stdout: "out\n", stderr: ""))
    #expect(ContinuousClock.now - started < .seconds(3))
  }

  @Test func aDescendantIgnoringSigtermIsKilledAfterTheLeaderExited() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let pidFile = dir + "/pid"
    // The leader dies of the SIGTERM; its background job ignores it and holds the output open.
    let ran = await shell("sh -c 'trap \"\" TERM; exec sleep 30' & echo $! > \(pidFile); sleep 30", timeoutMs: 300)
    #expect(ran.code == -1)
    let pid = try #require(
      pid_t(
        try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(
          in: .whitespacesAndNewlines)))
    let deadline = ContinuousClock.now + .seconds(5)
    while kill(pid, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
    #expect(kill(pid, 0) != 0)
  }

  @Test func relativePathEntriesAndProgramPathsAreTakenFromTheChildsFolder() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try FileManager.default.createDirectory(atPath: dir + "/bin", withIntermediateDirectories: true)
    for path in [dir + "/tool", dir + "/bin/other"] {
      try "#!/bin/sh\necho ran\n".write(toFile: path, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }
    for (program, path) in [("tool", ":/bin"), ("tool", ".:/bin"), ("other", "bin:/bin"), ("./tool", "/bin")] {
      let ran = await ProcessRunner.run(
        program, [], RunOptions(cwd: dir, env: ["PATH": path], timeoutMs: 5_000, lang: .en))
      #expect(ran == Ran(code: 0, stdout: "ran\n", stderr: ""), "\(program) on \(path)")
    }
  }

  @Test func aProgramThatIgnoresStdinDoesNotTakeTheAppDown() async {
    let ran = await shell("exit 0", input: String(repeating: "x", count: 1 << 20))
    #expect(ran.code == 0)
  }

  @Test func decoderHoldsBackOnlyAnUnfinishedSequence() {
    #expect(UTF8Chunks.incompleteTail([]) == 0)
    #expect(UTF8Chunks.incompleteTail([0x61]) == 0)
    #expect(UTF8Chunks.incompleteTail([0x61, 0xE4]) == 1)
    #expect(UTF8Chunks.incompleteTail([0xE4, 0xB8]) == 2)
    #expect(UTF8Chunks.incompleteTail([0xE4, 0xB8, 0xAD]) == 0)
    #expect(UTF8Chunks.incompleteTail([0xF0, 0x9F, 0x98]) == 3)
    #expect(UTF8Chunks.incompleteTail([0xF0, 0x9F, 0x98, 0x80]) == 0)
  }
}

@Suite struct GitRunnerTests {
  @Test func runsGitWithoutAPromptAndGitTextThrowsItsLastLinesUnlessTheCodeIsAllowed() async throws {
    let runner = GitRunner(lang: .en)
    #expect((await runner.runGit("/", ["--version"])).stdout.hasPrefix("git version"))
    await #expect {
      try await runner.gitText("/", ["rev-parse", "--git-dir"])
    } throws: { ($0 as? GitCommandError)?.message.contains("not a git repository") == true }
    #expect(try await runner.gitText("/", ["rev-parse", "--git-dir"], ok: [128]) == "")
    await #expect(throws: GitCommandError(message: "custom")) {
      try await runner.gitText("/", ["rev-parse", "--git-dir"], message: { _ in "custom" })
    }
  }

  @Test func givesEveryGitProcessAnEnglishLocaleNoCallerCanOverride() async {
    let zh = environment.merging(["LANG": "zh_CN.UTF-8", "LC_ALL": "zh_CN.UTF-8", "LANGUAGE": "zh_CN"]) { _, new in new
    }
    let runner = GitRunner(lang: .zh, environment: zh)
    let ran = await runner.git(
      "/", ["-c", "alias.e=!env", "e"], env: ["LANG": "de_DE.UTF-8", "LC_ALL": "de_DE.UTF-8", "GIT_EDITOR": "true"])
    let lines = Set(ran.stdout.split(separator: "\n").map(String.init))
    for line in [
      "LC_ALL=en_US.UTF-8", "LANG=en_US.UTF-8", "LANGUAGE=en", "GIT_EDITOR=true", "GIT_OPTIONAL_LOCKS=0",
      "GIT_TERMINAL_PROMPT=0",
    ] {
      #expect(lines.contains(line), "\(line)")
    }
  }

  @Test func refExistsAndPushEnvReadTheRepo() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    try await sh(dir, "init", "-q", "-b", "main")
    let runner = GitRunner(lang: .en, environment: environment.filter { !$0.key.hasPrefix("GIT_SSH") })
    #expect(await runner.refExists(dir, "main") == false)
    try await sh(dir, "commit", "-q", "--allow-empty", "-m", "one")
    #expect(await runner.refExists(dir, "main"))
    #expect(await runner.refExists(dir, "--help") == false)
    #expect(await runner.pushEnv(dir) == ["GIT_SSH_COMMAND": "ssh -o BatchMode=yes"])
    try await sh(dir, "config", "core.sshCommand", "ssh -i key ")
    #expect(await runner.pushEnv(dir) == ["GIT_SSH_COMMAND": "ssh -i key -o BatchMode=yes"])
    #expect(await runner.gitOut(dir, ["rev-parse", "--verify", "nope"]) == "")
  }

  @Test func pinnedPushKeepsTheUsersSubmoduleCheck() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    for name in ["sub.git", "top.git"] { try await sh(dir, "init", "-q", "--bare", "-b", "main", name) }
    try await sh(dir, "clone", "-q", dir + "/sub.git", "sub")
    try await sh(dir + "/sub", "commit", "-q", "--allow-empty", "-m", "sub one")
    try await sh(dir + "/sub", "push", "-q", "origin", "main")
    try await sh(dir, "clone", "-q", dir + "/top.git", "top")
    let top = dir + "/top"
    try await sh(top, "submodule", "add", "-q", dir + "/sub.git", "sm")
    try await sh(top, "commit", "-q", "-m", "add sm")
    try await sh(top, "push", "-q", "origin", "main")
    try await sh(top + "/sm", "commit", "-q", "--allow-empty", "-m", "sub two, not pushed")
    try await sh(top, "commit", "-q", "-am", "bump sm")
    try await sh(top, "config", "push.recurseSubmodules", "check")
    let ran = await GitRunner(lang: .en).runGit(
      top, PinnedGit.push("--quiet", "--", "origin", "refs/heads/main:refs/heads/main"))
    #expect(ran.code != 0)
    #expect(ran.stderr.lowercased().contains("submodule"))
    #expect(try await sh(top, "rev-parse", "origin/main") == (try await sh(top, "rev-parse", "HEAD~1")))
  }
}

@Suite struct LoginPathTests {
  @Test func readsTheLastPathLineOfEnvOutput() {
    #expect(LoginPath.pathFromEnvOutput("motd\nPATH=/a:/b\nHOME=/h\nPATH= /c:/d \n") == "/c:/d")
    #expect(LoginPath.pathFromEnvOutput("HOME=/h\nMYPATH=/x\n") == nil)
    #expect(LoginPath.pathFromEnvOutput("PATH=\n") == nil)
  }

  @Test func readsTheLoginShellsPathOnce() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let shell = dir + "/fake-shell"
    try "#!/bin/sh\necho x >> \"\(dir)/calls\"\necho PATH=/from/login\n".write(
      toFile: shell, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell)
    let env = ["SHELL": shell, "HOME": dir, "PATH": "/usr/bin:/bin"]
    #expect(await LoginPath.read(env) == "/from/login")
    #expect(try String(contentsOfFile: dir + "/calls", encoding: .utf8) == "x\n")
  }
}
