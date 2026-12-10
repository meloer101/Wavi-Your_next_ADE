// AI 写 (PRD F16 v1.68; src/main/pr-writer.ts, PRD §6.21): gathers the git material for a commit message or a PR title
// / body and runs the user's own Claude / Codex headlessly over it (WaviKit's PrWriterRules has the prompt, argv and
// parsing). One run per worktree and kind: asking again cancels the earlier one. Nothing is committed or sent here — the
// text goes back to the sheet's fields. The settings and whether the app is quitting are the app's (`settings`,
// `isQuitting`); where the agents are looked for is `searchPath` (the login shell's PATH with Homebrew's and the
// system's folders after it, as in the TS).
import Darwin
import Foundation
import WaviKit

public actor PrWriter {
  private let prs: PullRequestService
  private let settings: @Sendable () -> AppSettings.Pr
  private let isQuitting: @Sendable () -> Bool
  private let searchPath: @Sendable () async -> String
  /// Each agent binary about to run (tests check it is one of theirs).
  private let willRun: @Sendable (String) -> Void
  /// The run of each `<worktree>\0<kind>`, with the number that tells a later run on the same key from it.
  private var running: [String: (id: Int, task: Task<Ran, Never>)] = [:]
  private var nextId = 0

  /// The agent's stdout is read up to this much before it is stopped (the TS keeps reading it to the end, keeping only
  /// the first maxStdout).
  static let stdoutCap = 4 * PrWriterRules.maxStdout

  public init(
    prs: PullRequestService, settings: @escaping @Sendable () -> AppSettings.Pr,
    isQuitting: @escaping @Sendable () -> Bool, searchPath: (@Sendable () async -> String)? = nil
  ) {
    self.init(prs: prs, settings: settings, isQuitting: isQuitting, searchPath: searchPath, willRun: { _ in })
  }

  init(
    prs: PullRequestService, settings: @escaping @Sendable () -> AppSettings.Pr,
    isQuitting: @escaping @Sendable () -> Bool, searchPath: (@Sendable () async -> String)?,
    willRun: @escaping @Sendable (String) -> Void
  ) {
    self.prs = prs
    self.settings = settings
    self.isQuitting = isQuitting
    let gh = prs.gh
    self.searchPath = searchPath ?? { await gh.searchPath() }
    self.willRun = willRun
  }

  private var runner: GitRunner { prs.runner }

  /// The caller falls back to its own text; why the writer gave none goes to the log.
  private func failed(_ why: String) -> WriteResult {
    FileHandle.standardError.write(Data("[pr-writer] \(why)\n".utf8))
    return .failed
  }

  // MARK: material

  /// `git diff HEAD` of the ticked tracked files plus the start of each ticked untracked file.
  private func uncommittedDiff(_ cwd: String, _ paths: [String], lang: Lang) async -> String {
    let wanted = Set(paths)
    let files = await prs.uncommittedFiles(cwd).filter { wanted.contains($0.path) }
    let tracked = files.filter { !$0.untracked }.flatMap { f in f.oldPath.map { [$0, f.path] } ?? [f.path] }
    var parts: [String] = []
    if !tracked.isEmpty {
      let ran = await runner.git(
        cwd, ["diff", "--no-color", "--no-ext-diff", "-M", "HEAD", "--"] + tracked,
        env: ["GIT_LITERAL_PATHSPECS": "1"])
      if ran.code == 0 { parts.append(ran.stdout) }
    }
    for file in files.filter(\.untracked).prefix(PrWriterRules.maxUntrackedFiles) {
      guard let content = try? FileSystem.read(NodePath.join(cwd, file.path), size: PrWriterRules.maxUntrackedBytes)
      else { continue }
      parts.append(
        content.contains(0)
          ? "\(PrWriterRules.binaryFile(file.path, lang: lang))\n"
          : PrWriterRules.untrackedFileDiff(path: file.path, content: String(decoding: content, as: UTF8.self)))
    }
    return parts.joined(separator: "\n")
  }

  private func conventions(_ cwd: String) -> String {
    let texts = PrWriterRules.conventionFiles.map { name in
      ((try? FileSystem.readText(NodePath.join(cwd, name))) ?? "").jsSlice(0, PrWriterRules.maxConventionText)
    }
    return PrWriterRules.commitConventions(texts.joined(separator: "\n"))
  }

  private func lines(_ out: String) -> [String] { out.jsSplit("\n").filter { !$0.isEmpty } }

  private func material(
    _ request: WriteRequest, cwd: String, branch: String, base: String, remote: String?, lang: Lang
  ) async -> WriterMaterial {
    let recent = lines(await runner.gitOut(cwd, ["log", "--no-merges", "--max-count=10", "--format=%s"]))
    let rules = conventions(cwd)
    let pending = request.paths.isEmpty ? "" : await uncommittedDiff(cwd, request.paths, lang: lang)
    if request.kind == .commit { return WriterMaterial(diff: pending, recentSubjects: recent, conventions: rules) }
    let remoteBase = remote.map { "refs/remotes/\($0)/\(base)" }
    let baseRef: String
    if let remoteBase, await runner.refExists(cwd, remoteBase) {
      baseRef = remoteBase
    } else {
      baseRef = "refs/heads/\(base)"
    }
    let range = "\(baseRef)...refs/heads/\(branch)"
    async let subjectsOut = runner.gitOut(
      cwd, ["log", "--reverse", "--max-count=100", "--format=%s", "\(baseRef)..refs/heads/\(branch)", "--"])
    async let diffstat = runner.gitOut(cwd, ["diff", "--no-color", "--stat=120", range, "--"])
    async let committed = runner.gitOut(cwd, ["diff", "--no-color", "--no-ext-diff", "-M", range, "--"])
    let template = await prs.prTemplate(cwd)
    let subjects = lines(await subjectsOut)
    let subject = request.pendingMessage.map(PullRequests.commitSubject) ?? ""
    // The branch's own diff first (cut to the budget), then the commit about to be made.
    let diff = [(await committed).jsSlice(0, PrWriterRules.diffChars), pending].filter { !$0.isEmpty }
      .joined(separator: "\n")
    return WriterMaterial(
      diff: diff, recentSubjects: recent, subjects: subject.isEmpty ? subjects : subjects + [subject],
      diffstat: await diffstat, template: template, conventions: rules)
  }

  // MARK: the run

  /// The agent's stdout, its first maxStdout only ("" when it timed out or could not start); `cancelled` when a later
  /// run on the same key, a cancel or quitting stopped it.
  private func run(
    _ key: String, _ binary: String, _ args: [String], prompt: String, cwd: String, env: [String: String]
  )
    async -> (stdout: String, cancelled: Bool)
  {
    // A write asked for just before ⌘Q reaches here after quitting stopped the runs: start nothing that would outlive
    // the app.
    if isQuitting() { return ("", true) }
    running[key]?.task.cancel()
    nextId += 1
    let id = nextId
    // The agent is its own process group: a timeout or a cancel stops all of it.
    let task = Task.detached {
      await ProcessRunner.run(
        binary, args,
        RunOptions(
          cwd: cwd, env: env, timeoutMs: PrWriterRules.runTimeoutMs, maxStdout: Self.stdoutCap, input: prompt,
          lang: .en))
    }
    running[key] = (id, task)
    let ran = await task.value
    guard running[key]?.id == id else { return ("", true) }
    running[key] = nil
    // -1: timed out (the commit is waiting; file names stand in), could not start, or printed more than stdoutCap —
    // only the last is answered with what it printed, as the TS answers with what it kept.
    let capped = ran.stderr.contains(GitRun.tooMuchOutput(mib: Self.stdoutCap / 1024 / 1024, lang: .en))
    if ran.code == -1 && !capped { return ("", false) }
    return (ran.stdout.jsSlice(0, PrWriterRules.maxStdout), false)
  }

  /// Writes a commit message or a PR title / body for the sheet.
  public func write(_ raw: JSONValue?) async -> WriteResult {
    guard let request = PrWriterRules.parseWriteRequest(raw), prs.isProjectRoot(request.root) else {
      return failed("invalid request")
    }
    guard let info = await prs.branchInfo(PrTarget(root: request.root, worktree: request.worktree)) else {
      return failed("not a worktree of the project")
    }
    guard let branch = info.branch, !branch.isEmpty else { return failed("detached HEAD") }
    // A commit message describes only the ticked files: it is written on the base too (提交 in the main checkout).
    if request.kind == .pr && (info.base?.isEmpty ?? true || info.base == branch) {
      return failed("no base other than the branch itself")
    }
    let base = info.base ?? branch

    let path = await searchPath()
    let order = [request.agent] + CliAgent.allCases.filter { $0.isHeadless && $0 != request.agent }
    guard let agent = order.first(where: { AgentsInstalled.executableOnPath(path, $0.rawValue) != nil }),
      let binary = AgentsInstalled.executableOnPath(path, agent.rawValue)
    else { return failed("neither claude nor codex is on PATH") }
    willRun(binary)
    let settings = settings()
    let model = agent == .claude ? settings.writerClaudeModel : settings.writerCodexModel
    let lang = await prs.lang

    // The base as exit A and 创建 PR read it: on its own remote, not the one the branch was published to (a fork).
    let remote = await GitRemote(runner: runner).baseRemoteFor(info.cwd, branch: branch, base: base)
    let facts = await material(request, cwd: info.cwd, branch: branch, base: base, remote: remote, lang: lang)
    if facts.diff.jsTrimmed.isEmpty { return failed("no changes to describe") }

    guard let dir = Self.makeTempDirectory(runner.environment, "wavi-writer-") else {
      return failed("could not make a temp folder")
    }
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let schemaPath = NodePath.join(dir, "schema.json")
    let outputPath = NodePath.join(dir, "out.json")
    if agent == .codex {
      guard (try? Data(PrWriterRules.schema(request.kind).utf8).write(to: URL(fileURLWithPath: schemaPath))) != nil
      else { return failed("could not write the schema") }
    }
    let argv = PrWriterRules.writerArgv(
      agent: agent, kind: request.kind, model: model, schemaPath: schemaPath, outputPath: outputPath)
    let ran = await run(
      "\(request.worktree)\0\(request.kind.rawValue)", binary, Array(argv.dropFirst()),
      prompt: PrWriterRules.writerPrompt(request.kind, facts, lang: lang), cwd: info.cwd,
      env: buildPtyEnv(prs.gh.environment, ["PATH": path]))
    if ran.cancelled { return .failed }
    let output = agent == .codex ? ((try? FileSystem.readText(outputPath)) ?? "") : ran.stdout
    let text = output.isEmpty ? ran.stdout : output
    let parsed = PrWriterRules.parseWriterOutput(request.kind, text)
    if parsed == .failed {
      return failed(
        "\(agent.rawValue) gave no usable text (\(text.utf16.count) chars; timed out or failed when empty)")
    }
    return parsed
  }

  /// Stops the worktree's runs, if any (the sheet closed).
  public func cancel(worktree: JSONValue?) {
    guard let worktree = worktree?.string else { return }
    for kind in [WriterKind.commit, .pr] {
      running.removeValue(forKey: "\(worktree)\0\(kind.rawValue)")?.task.cancel()
    }
  }

  /// Stops every run: the agent is its own process group, so it would outlive the app and keep spending.
  public func cancelAll() {
    for (_, run) in running { run.task.cancel() }
    running = [:]
  }

  /// A new folder `<temp>/<prefix>XXXXXX` under the temp folder Node's `os.tmpdir()` reads from `environment`.
  static func makeTempDirectory(_ environment: [String: String], _ prefix: String) -> String? {
    var temp =
      [environment["TMPDIR"], environment["TMP"], environment["TEMP"]].compactMap { $0 }.first {
        !$0.isEmpty
      } ?? "/tmp"
    if temp.utf16.count > 1 && temp.hasSuffix("/") { temp = temp.jsSlice(0, temp.utf16.count - 1) }
    var template = Array(NodePath.join(temp, "\(prefix)XXXXXX").utf8CString)
    return template.withUnsafeMutableBufferPointer { buffer -> String? in
      guard let made = mkdtemp(buffer.baseAddress!) else { return nil }
      return String(cString: made)
    }
  }
}
