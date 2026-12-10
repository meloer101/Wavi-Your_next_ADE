// Which tests / lint / typecheck / build an agent's Bash call ran, and whether each passed (PRD F9 / F4 “这一轮跑过
// 哪些检查”). Port of src/shared/check-commands.ts; Tests/WaviKitTests/Vectors/check-commands.json holds its outputs.
// Pure and local: a command line and the tool result in, check runs out; no tokens, no processes.
//
// The shell is read only as far as it decides who owns the exit code: `&&` chains, `;` / `||` / `&`, pipes (a pipe hands
// the exit code to its last command unless `set -o pipefail`), `cd` (for the package.json a script lives in) and
// `sh -c '…'`. Wrappers (`npx`, `pnpm exec`, `uv run`, `python -m`, env assignments, `time`, …) are peeled off. Package
// scripts (`npm run check`) resolve through the package.json when there is one, so a script that runs typecheck + lint +
// test counts as all three; otherwise the script's name decides. When the exit code does not belong to the check (piped
// into `tail`, followed by `; echo`) or the agent gives none (Codex, PRD §6.7), the runner's own summary line decides,
// and when there is none the result is honestly unknown.
//
// JavaScript semantics: the command is read in UTF-16 units, prefixes and splits go through the `js…` helpers, and the
// regular expressions are the TS sources run by JSRegex. Words are compared with `==` and looked up in `Set<String>`
// only against ASCII keywords without `K`, `;` or `` ` ``: those three are the only ASCII characters a non-ASCII
// character is canonically equivalent to (U+212A, U+037E, U+1FEF), so Swift's canonical equality is JavaScript's `===`
// there. Script names and folders, which are not ASCII keywords, are compared by their UTF-16 units.
//
// Not ported: the TS looks tool names up in plain objects, so a word like `toString` or `constructor` finds
// Object.prototype's members there and gives runs with a nonsense kind. Here such words are unknown tools (no check).

// BashResult (the tool result of one Bash call) is HookNormalize.swift's, which reads it from the hook payload.

/// `package.json` scripts of a folder, if it has any (WaviCore's PackageScriptsReader reads and caches the file).
public typealias ScriptsLookup = (String) -> JSRecord<String>?

/// A top-level shell operator.
public enum ShellOperator: String, Hashable, Sendable {
  case and = "&&"
  case or = "||"
  case sequence = ";"
  case pipe = "|"
  case background = "&"
}

/// One simple command of a command line.
public struct ShellSegment: Hashable, Sendable {
  public var words: [String]
  /// The operator after this segment; nil for the last one.
  public var op: ShellOperator?

  public init(words: [String], op: ShellOperator?) {
    self.words = words
    self.op = op
  }
}

public enum CheckCommands {
  /// Only the end of a long output carries a runner's summary.
  static let outputTail = 16_000
  static let maxCommand = 120
  static let maxScriptDepth = 3

  // MARK: - Shell splitting

  /// Splits a command line into simple commands at top-level operators, honoring quotes and escapes.
  public static func splitShell(_ command: String) -> [ShellSegment] {
    let units = Array(command.utf16)
    var segments: [ShellSegment] = []
    var words: [String] = []
    var word: [UInt16] = []
    var inWord = false
    var quote: UInt16?
    func endWord() {
      if inWord { words.append(JSText.string(word)) }
      word = []
      inWord = false
    }
    func endSegment(_ op: ShellOperator?) {
      endWord()
      if !words.isEmpty || op != nil { segments.append(ShellSegment(words: words, op: op)) }
      words = []
    }
    var i = 0
    while i < units.count {
      defer { i += 1 }
      let c = units[i]
      let next: UInt16? = i + 1 < units.count ? units[i + 1] : nil
      if let open = quote {
        if c == open {
          quote = nil
        } else if c == Unit.backslash && open == Unit.doubleQuote, let next {
          word.append(next)
          i += 1
        } else {
          word.append(c)
        }
        continue
      }
      if c == Unit.singleQuote || c == Unit.doubleQuote {
        quote = c
        inWord = true
        continue
      }
      if c == Unit.backslash, let next {
        if next != Unit.newline {
          word.append(next)
          inWord = true
        }
        i += 1
        continue
      }
      if c == Unit.hash && !inWord {
        // A comment runs to the end of the line.
        while i + 1 < units.count && units[i + 1] != Unit.newline { i += 1 }
        continue
      }
      if c == Unit.space || c == Unit.tab {
        endWord()
        continue
      }
      if c == Unit.newline {
        endSegment(.sequence)
        continue
      }
      if c == Unit.ampersand {
        // `2>&1`, `&>file`: part of a redirection, not an operator.
        if word.last == Unit.greater || word.last == Unit.less || next == Unit.greater {
          word.append(c)
          inWord = true
          continue
        }
        if next == Unit.ampersand {
          endSegment(.and)
          i += 1
        } else {
          endSegment(.background)
        }
        continue
      }
      if c == Unit.bar {
        if next == Unit.bar {
          endSegment(.or)
          i += 1
        } else {
          endSegment(.pipe)
          if next == Unit.ampersand { i += 1 }
        }
        continue
      }
      if c == Unit.semicolon {
        endSegment(.sequence)
        continue
      }
      if Unit.grouping.contains(c) && !inWord { continue }
      word.append(c)
      inWord = true
    }
    endSegment(nil)
    // Drop empty segments left by `;;`, trailing newlines and so on, keeping the operator of the last real one.
    var out: [ShellSegment] = []
    for segment in segments {
      if segment.words.isEmpty {
        if let op = segment.op, out.last?.op == .sequence { out[out.count - 1].op = op }
        continue
      }
      out.append(segment)
    }
    if let last = out.last?.op, last == .sequence || last == .background {
      out[out.count - 1].op = last == .background ? .background : nil
    }
    return out
  }

  private enum Unit {
    static let tab: UInt16 = 0x09
    static let newline: UInt16 = 0x0A
    static let space: UInt16 = 0x20
    static let doubleQuote: UInt16 = 0x22
    static let hash: UInt16 = 0x23
    static let ampersand: UInt16 = 0x26
    static let singleQuote: UInt16 = 0x27
    static let semicolon: UInt16 = 0x3B
    static let less: UInt16 = 0x3C
    static let greater: UInt16 = 0x3E
    static let backslash: UInt16 = 0x5C
    static let bar: UInt16 = 0x7C
    /// `(` `)` `{` `}`.
    static let grouping: Set<UInt16> = [0x28, 0x29, 0x7B, 0x7D]
  }

  private static let redirect = JSRegex(#"^\d*(>>?|<|&>>?|>&|<&)"#)
  private static let assignment = JSRegex(#"^[A-Za-z_][A-Za-z0-9_]*="#)

  /// Words without env assignments in front and without redirections.
  static func cleanWords(_ words: [String]) -> [String] {
    var out: [String] = []
    var start = true
    var i = 0
    while i < words.count {
      defer { i += 1 }
      let w = words[i]
      if start && assignment.test(w) { continue }
      start = false
      let units = Array(w.utf16)
      if let match = redirect.firstMatch(units, from: 0) {
        // `> file`: the target is the next word.
        if match.upperBound == units.count && !w.jsEnds(with: "&") { i += 1 }
        continue
      }
      out.append(w)
    }
    return out
  }

  private static func base(_ word: String) -> String {
    let units = word.utf16
    guard let slash = units.lastIndex(of: 0x2F) else { return word }
    return JSText.string(units[units.index(after: slash)...])
  }

  // MARK: - Wrappers

  private static let plainWrappers: Set<String> = [
    "time", "command", "exec", "nice", "nohup", "caffeinate", "xvfb-run", "stdbuf", "unbuffer", "dotenv", "npx", "pnpx",
    "bunx", "with-env",
  ]
  private static let python = JSRegex(#"^python(\d(\.\d+)?)?$"#)

  /// Strips `npx`, `pnpm exec`, `uv run`, `python -m`, `env A=b`, `timeout 60`, … off the front.
  private static func peel(_ words: [String]) -> [String] {
    var w = words
    for _ in 0..<8 {
      guard let first = w.first else { break }
      let head = base(first)
      let rest = Array(w.dropFirst())
      if plainWrappers.contains(head) {
        w = dropFlags(rest)
        continue
      }
      if head == "env" {
        w = Array(rest.drop { $0.jsStarts(with: "-") || assignment.test($0) })
        continue
      }
      if head == "timeout" || head == "gtimeout" {
        w = Array(dropFlags(rest).dropFirst())
        continue
      }
      if head == "dotenvx" && rest.first == "run" {
        if let dash = rest.firstIndex(of: "--") { w = Array(rest[(dash + 1)...]) } else { w = Array(rest.dropFirst()) }
        continue
      }
      if (head == "pnpm" || head == "yarn" || head == "bun")
        && (rest.first == "exec" || rest.first == "dlx" || rest.first == "x")
      {
        w = dropFlags(Array(rest.dropFirst()))
        continue
      }
      if head == "npm" && (rest.first == "exec" || rest.first == "x") {
        let r = dropFlags(Array(rest.dropFirst()))
        w = r.first == "--" ? Array(r.dropFirst()) : r
        continue
      }
      if ["uv", "poetry", "pipenv", "hatch", "pdm", "rye"].contains(head) && rest.first == "run" {
        w = dropFlags(Array(rest.dropFirst()))
        continue
      }
      if head == "bundle" && rest.first == "exec" {
        w = Array(rest.dropFirst())
        continue
      }
      if python.test(head) && rest.first == "-m" {
        w = Array(rest.dropFirst())
        continue
      }
      break
    }
    return w
  }

  /// Leading flags (no values: wrappers here take none we need).
  private static func dropFlags(_ words: [String]) -> [String] {
    Array(words.drop { $0.jsStarts(with: "-") && $0 != "--" })
  }

  // MARK: - Classification

  struct Hit: Hashable, Sendable {
    let kind: CheckKind
    /// No filter or path narrowed the run (only tracked for tests and lint, where reruns of one file are common).
    let full: Bool
  }

  /// Flags whose next word is a value, not a path (keeps `vitest run --reporter dot` a full run).
  private static let valueFlags: Set<String> = [
    "--reporter", "-c", "--config", "--project", "--dir", "--root", "--workers", "--maxWorkers", "-n", "--pool",
    "--environment", "--env", "--format", "-f", "--ext", "--cache-location", "--max-warnings", "--output-file", "-o",
    "--timeout", "-p", "--testTimeout", "--shard", "--retries", "--color", "--output-format", "--target", "-j",
    "--jobs",
    "--features", "--package", "--manifest-path", "-r", "--require", "--outputFile", "--coverage.reporter", "--tb",
    "--maxfail", "-x",
  ]
  private static let filterFlags: Set<String> = [
    "-t", "--testNamePattern", "-k", "--grep", "-g", "-run", "--run", "--filter", "--only", "--testPathPattern", "--lf",
    "--last-failed", "--changed", "--onlyChanged", "-o", "--findRelatedTests", "--related",
  ]

  /// Whether the arguments after a check narrow it to some files or tests.
  private static func isFull(_ args: [String]) -> Bool {
    var i = 0
    while i < args.count {
      defer { i += 1 }
      let a = args[i]
      if a == "--" { continue }
      if filterFlags.contains(a.jsSplit("=")[0]) { return false }
      if a.jsStarts(with: "-") {
        if !a.jsIncludes("=") && valueFlags.contains(a) { i += 1 }
        continue
      }
      if a == "." || a == "./" { continue }
      return false
    }
    return true
  }

  private static func hit(_ kind: CheckKind, _ args: [String] = []) -> [Hit] {
    [Hit(kind: kind, full: kind == .test || kind == .lint ? isFull(args) : true)]
  }

  private static let typecheckName = JSRegex(
    #"(^|[:_-])(typecheck|type-check|typecheck|types|tsc|check-types|check:types|typing|mypy|pyright)([:_-]|$)"#)
  private static let typecheckStart = JSRegex(#"^type[-_]?check"#)
  private static let lintName = JSRegex(
    #"(^|[:_-])(lint|lints|eslint|stylelint|biome|clippy|ruff|flake8|pylint|format:check|fmt:check|check:format|check:lint|prettier:check|fmt-check|format-check)([:_-]|$)"#
  )
  private static let lintStart = JSRegex(#"^lint"#)
  private static let testName = JSRegex(
    #"(^|[:_-])(test|tests|spec|specs|e2e|unit|integration|vitest|jest|playwright|cypress|pytest|coverage)([:_-]|$)"#)
  private static let testStart = JSRegex(#"^test"#)
  private static let buildName = JSRegex(#"^(build|compile|bundle|dist)([:_-]|$)"#)

  /// A package script, task or make target by its name alone (`test:unit`, `lint`, `typecheck`, `build:web`).
  public static func kindOfName(_ name: String) -> CheckKind? {
    let n = Array(jsLowercased(name).utf16)
    if typecheckName.test(n) || typecheckStart.test(n) { return .typecheck }
    if lintName.test(n) || lintStart.test(n) { return .lint }
    if testName.test(n) || testStart.test(n) { return .test }
    if buildName.test(n) { return .build }
    return nil
  }

  /// `toLowerCase()`: each scalar's full lowercase mapping. JavaScript's one context rule (a final Σ becomes ς, not σ)
  /// changes only non-ASCII text, which no name pattern reads.
  private static func jsLowercased(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in text.unicodeScalars { scalars.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars) }
    return String(scalars)
  }

  private static let checkedTask = JSRegex(#"^(test|lint|build|check|type)"#)

  /// `make test`, `just lint`, `turbo run build`: each named target counts by its name.
  private static func namedTargets(_ names: [String]) -> [Hit] {
    var out: [Hit] = []
    for name in names {
      if name.jsStarts(with: "-") || name.jsIncludes("=") { continue }
      let task = name.jsIncludes(":") && !checkedTask.test(name) ? name.jsSplit(":").last! : name
      if let kind = kindOfName(task), !out.contains(where: { $0.kind == kind }) {
        out.append(Hit(kind: kind, full: true))
      }
    }
    return out
  }

  /// Subcommand → kind for tools whose first argument decides (`cargo test`, `go vet`, `ruff check`).
  private static let subcommands: [String: [String: CheckKind]] = [
    "cargo": [
      "test": .test, "nextest": .test, "clippy": .lint, "check": .typecheck, "build": .build, "b": .build, "t": .test,
      "c": .typecheck,
    ],
    "go": ["test": .test, "vet": .lint, "build": .build],
    "swift": ["test": .test, "build": .build],
    "deno": ["test": .test, "lint": .lint, "check": .typecheck],
    "dotnet": ["test": .test, "build": .build],
    "mix": ["test": .test, "credo": .lint, "dialyzer": .typecheck, "compile": .build],
    "rake": ["test": .test, "spec": .test],
    "bazel": ["test": .test, "build": .build],
    "bazelisk": ["test": .test, "build": .build],
    "zig": ["test": .test],
    "mvn": ["test": .test, "verify": .test, "compile": .build, "package": .build, "install": .build],
    "mvnw": ["test": .test, "verify": .test, "compile": .build, "package": .build, "install": .build],
    "gradle": ["test": .test, "check": .test, "build": .build, "assemble": .build],
    "gradlew": ["test": .test, "check": .test, "build": .build, "assemble": .build],
    "ruff": ["check": .lint],
    "biome": ["lint": .lint, "check": .lint, "ci": .lint],
    "playwright": ["test": .test],
    "cypress": ["run": .test],
    "vite": ["build": .build],
    "vitest": ["typecheck": .typecheck],
    "next": ["build": .build, "lint": .lint],
    "nuxt": ["build": .build, "typecheck": .typecheck],
    "nuxi": ["build": .build, "typecheck": .typecheck],
    "astro": ["build": .build, "check": .typecheck],
    "electron-vite": ["build": .build],
    "parcel": ["build": .build],
    "flutter": ["test": .test, "analyze": .lint, "build": .build],
    "dart": ["test": .test, "analyze": .lint],
    "srb": ["tc": .typecheck],
    "steep": ["check": .typecheck],
    "flow": ["check": .typecheck],
    "tox": [:],
    "xcodebuild": [:],
  ]

  /// Tools that are one kind of check whatever their arguments.
  private static let direct: [String: CheckKind] = [
    "vitest": .test, "jest": .test, "mocha": .test, "ava": .test, "tap": .test, "jasmine": .test, "karma": .test,
    "pytest": .test, "py.test": .test, "tox": .test, "nox": .test, "unittest": .test, "nose2": .test, "rspec": .test,
    "phpunit": .test, "pest": .test, "ctest": .test, "web-test-runner": .test, "wtr": .test, "uvu": .test,
    "tsd": .typecheck,
    "eslint": .lint, "oxlint": .lint, "stylelint": .lint, "flake8": .lint, "pylint": .lint, "pyflakes": .lint,
    "pycodestyle": .lint, "rubocop": .lint, "standardrb": .lint, "golangci-lint": .lint, "staticcheck": .lint,
    "swiftlint": .lint, "shellcheck": .lint, "markdownlint": .lint, "markdownlint-cli2": .lint, "ktlint": .lint,
    "detekt": .lint, "hadolint": .lint, "actionlint": .lint, "xo": .lint, "standard": .lint, "clippy": .lint,
    "tsc": .typecheck, "tsgo": .typecheck, "vue-tsc": .typecheck, "svelte-check": .typecheck, "mypy": .typecheck,
    "dmypy": .typecheck, "pyright": .typecheck, "basedpyright": .typecheck, "pytype": .typecheck, "ty": .typecheck,
    "webpack": .build, "rollup": .build, "tsup": .build, "unbuild": .build, "electron-builder": .build, "ninja": .build,
    "rspack": .build, "rsbuild": .build,
  ]

  /// Arguments that only print help or a version: not a check.
  private static let notARun: Set<String> = [
    "--version", "-v", "-V", "--help", "-h", "--init", "--watch", "init", "help", "version",
  ]

  /// Package-manager subcommands that are not a script name (`pnpm install`, `yarn add`, …).
  private static let pmBuiltins: Set<String> = [
    "install", "i", "ci", "add", "remove", "rm", "uninstall", "un", "update", "up", "upgrade", "why", "list", "ls",
    "outdated", "publish", "pack", "store", "create", "init", "link", "unlink", "rebuild", "prune", "audit", "config",
    "env", "import", "fetch", "patch", "deploy", "setup", "root", "bin", "licenses", "server", "info", "view", "show",
    "cache", "version", "login", "logout", "whoami", "help", "start", "dedupe", "exec", "dlx", "x", "node", "set",
    "plugin", "workspaces", "pm", "doctor", "explain", "search", "owner", "access", "team", "token", "profile", "star",
    "docs", "repo", "bugs", "edit", "explore", "fund", "hook", "query", "sbom", "shrinkwrap", "stop", "restart",
    "completion", "prefix", "global",
  ]
  private static let pmValueFlags: Set<String> = [
    "--prefix", "-C", "--dir", "--cwd", "-w", "--workspace", "--filter", "-F",
  ]
  private static let packageManagers: Set<String> = ["npm", "pnpm", "yarn", "bun"]

  struct Context {
    var dir: String
    var scripts: ScriptsLookup?
    var depth: Int
    /// package.json scripts being expanded, against cycles (`<dir>#<script>` in UTF-16 units).
    var seen: Set<[UInt16]>
  }

  private struct PackageScript {
    let script: String
    let dir: String
    let args: [String]
  }

  /// A package-manager call: which script it runs, in which folder, with which extra arguments.
  private static func packageScript(_ words: [String], _ dir: String) -> PackageScript? {
    let pm = base(words[0])
    guard packageManagers.contains(pm) else { return nil }
    var i = 1
    var place = dir
    while i < words.count && words[i].jsStarts(with: "-") {
      // `split('=', 2)`: the name and the piece after the first `=` (up to a second one).
      let parts = words[i].jsSplit("=")
      let name = parts[0]
      let value: String? = parts.count > 1 ? parts[1] : nil
      if pmValueFlags.contains(name) {
        let v = value ?? (i + 1 < words.count ? words[i + 1] : nil)
        if ["--prefix", "-C", "--dir", "--cwd"].contains(name), let v, !v.isEmpty { place = joinDir(dir, v) }
        if value == nil { i += 1 }
      }
      i += 1
    }
    guard i < words.count else { return nil }
    var sub = words[i]
    if pm == "yarn" && sub == "workspace" {
      i += 2
      guard i < words.count else { return nil }
      sub = words[i]
    }
    if sub == "test" || sub == "t" || sub == "tst" {
      return PackageScript(script: "test", dir: place, args: Array(words[(i + 1)...]))
    }
    if sub == "run" || sub == "run-script" || sub == "rum" || sub == "urn" {
      var j = i + 1
      while j < words.count && words[j].jsStarts(with: "-") { j += 1 }
      guard j < words.count else { return nil }
      return PackageScript(script: words[j], dir: place, args: Array(words[(j + 1)...]))
    }
    if pm == "npm" || pmBuiltins.contains(sub) { return nil }
    // `pnpm lint`, `yarn typecheck`, `bun build`: shorthands for run (bun's own test / build are handled as tools).
    return PackageScript(script: sub, dir: place, args: Array(words[(i + 1)...]))
  }

  static func joinDir(_ dir: String, _ path: String) -> String {
    if path.jsStarts(with: "/") {
      let units = Array(path.utf16)
      let end = (units.lastIndex { $0 != 0x2F } ?? -1) + 1
      return end == 0 ? "/" : JSText.string(units[..<end])
    }
    if path.jsStarts(with: "~") { return path }
    var parts = dir.jsSplit("/").filter { !$0.isEmpty }
    for part in path.jsSplit("/") {
      if part.isEmpty || part == "." { continue }
      if part == ".." {
        _ = parts.popLast()
      } else {
        parts.append(part)
      }
    }
    return "/" + parts.joined(separator: "/")
  }

  private static let xcodeAction = JSRegex(#"^[a-z-]+$"#)

  /// What one simple command (already split, cleaned) checks.
  static func classifyWords(_ raw: [String], _ ctx: Context) -> [Hit] {
    let words = peel(raw)
    guard let head = words.first else { return [] }
    let name = base(head)
    let rest = Array(words.dropFirst())
    let first = rest.first
    if rest.contains(where: notARun.contains) && !packageManagers.contains(name) { return [] }

    // `sh -c 'npm test'`
    if ["sh", "bash", "zsh"].contains(name), let flag = first, ["-c", "-lc", "-ic", "-ec"].contains(flag),
      rest.count > 1, !rest[1].isEmpty
    {
      guard ctx.depth < maxScriptDepth else { return [] }
      var inner = ctx
      inner.depth += 1
      return hitsOf(rest[1], inner)
    }

    // bun's own runner and bundler.
    if name == "bun" && first == "test" { return hit(.test, Array(rest.dropFirst())) }
    if name == "bun" && first == "build" { return hit(.build) }

    if let script = packageScript(words, ctx.dir) {
      let key = Array("\(script.dir)#\(script.script)".utf16)
      if let body = ctx.scripts?(script.dir)?[script.script], ctx.depth < maxScriptDepth, !ctx.seen.contains(key) {
        var inner = ctx
        inner.dir = script.dir
        inner.depth += 1
        inner.seen.insert(key)
        let hits = hitsOf(body, inner)
        if !hits.isEmpty {
          let full = isFull(script.args)
          return hits.map { Hit(kind: $0.kind, full: $0.full && full) }
        }
      }
      guard let kind = kindOfName(script.script) else { return [] }
      return hit(kind, script.args)
    }

    if ["make", "gmake", "just", "task", "mise"].contains(name) {
      let listed = name == "mise" ? (first == "run" || first == "r" ? Array(rest.dropFirst()) : []) : rest
      let targets = listed.filter { !$0.jsStarts(with: "-") }
      if targets.isEmpty { return name == "make" || name == "gmake" ? hit(.build) : [] }
      return namedTargets(targets.map { $0 == "check" ? "test" : $0 == "all" ? "build" : $0 })
    }
    if ["turbo", "lerna", "nx", "moon"].contains(name) {
      let r = first == "run" || first == "run-many" ? Array(rest.dropFirst()) : rest
      var tasks: [String] = []
      var i = 0
      while i < r.count {
        let a = r[i]
        if a == "-t" || a == "--target" || a == "--targets" {
          tasks.append(contentsOf: (i + 1 < r.count ? r[i + 1] : "").jsSplit(","))
          i += 1
        } else if !a.jsStarts(with: "-") {
          tasks.append(a)
        }
        i += 1
      }
      return namedTargets(tasks)
    }
    if name == "xcodebuild" {
      let actions = rest.filter { xcodeAction.test($0) }
      if actions.contains("test") || actions.contains("test-without-building") { return hit(.test) }
      if actions.contains("analyze") { return hit(.lint) }
      if rest.contains("-showsdks") || rest.contains("-list") || rest.contains("-version") { return [] }
      return hit(.build)
    }
    if name == "prettier" {
      return rest.contains { ["--check", "-c", "--list-different", "-l"].contains($0) } ? hit(.lint, rest) : []
    }
    if name == "black" || name == "isort" {
      return rest.contains { ["--check", "--check-only", "-c"].contains($0) } ? hit(.lint, rest) : []
    }
    if name == "gofmt" { return rest.contains("-l") || rest.contains("-d") ? hit(.lint, rest) : [] }
    if name == "swiftformat" { return rest.contains("--lint") ? hit(.lint, rest) : [] }
    if name == "cargo" && first == "fmt" { return rest.contains("--check") ? hit(.lint) : [] }
    if name == "ruff" && first == "format" {
      return rest.contains("--check") ? hit(.lint, Array(rest.dropFirst())) : []
    }
    if name == "deno" && first == "fmt" { return rest.contains("--check") ? hit(.lint) : [] }
    if name == "mix" && first == "format" { return rest.contains("--check-formatted") ? hit(.lint) : [] }
    if name == "esbuild" { return rest.contains("--bundle") ? hit(.build) : [] }
    if name == "cmake" { return rest.contains("--build") ? hit(.build) : [] }
    if (name == "zig" || name == "bazel" || name == "bazelisk") && first == "build" {
      if name == "zig" && rest.count > 1 && rest[1] == "test" { return hit(.test) }
      return hit(.build)
    }
    if name == "flow" && rest.isEmpty { return hit(.typecheck) }

    if let first, let kind = subcommands[name]?[first] { return hit(kind, Array(rest.dropFirst())) }
    if name == "vitest" {
      if first == "bench" || first == "list" { return [] }
      return hit(.test, first == "run" || first == "watch" ? Array(rest.dropFirst()) : rest)
    }
    if name == "jest" || name == "mocha" { return hit(.test, rest) }
    if let kind = direct[name] { return hit(kind, rest) }
    // `./gradlew test`, `./mvnw verify`
    if (name == "gradlew" || name == "mvnw") && first != nil { return namedTargets(rest) }
    return []
  }

  /// The checks a whole command line runs (no outcome), in order.
  static func hitsOf(_ command: String, _ ctx: Context) -> [Hit] {
    var out: [Hit] = []
    var dir = ctx.dir
    for segment in splitShell(command) {
      let words = cleanWords(segment.words)
      if words.first == "cd", words.count > 1, !words[1].isEmpty {
        if segment.op == .and || segment.op == .sequence || segment.op == nil { dir = joinDir(dir, words[1]) }
        continue
      }
      var inner = ctx
      inner.dir = dir
      for hit in classifyWords(words, inner) where !out.contains(where: { $0.kind == hit.kind }) { out.append(hit) }
    }
    return out
  }

  // MARK: - Outcome

  /// How close a failure marker before a success marker must be to belong to the same summary (playwright lists
  /// failures first).
  private static let sameSummary = 2_000

  /// The index of the last match of a global walk over the text (-1 when none).
  private static func lastIndex(_ text: [UInt16], _ pattern: JSRegex) -> Int {
    pattern.matches(text).last?.lowerBound ?? -1
  }

  /// A failure in the last summary fails it; a success marker well after the last failure is a rerun that passed.
  private static func verdictFrom(_ text: [UInt16], _ fail: [JSRegex], _ pass: [JSRegex]) -> CheckOutcome? {
    let f = fail.map { lastIndex(text, $0) }.max()!
    let p = pass.map { lastIndex(text, $0) }.max()!
    if f < 0 && p < 0 { return nil }
    return f >= 0 && (f > p || p - f < sameSummary) ? .fail : .pass
  }

  private static func patterns(_ sources: [(String, String)]) -> [JSRegex] {
    sources.map { JSRegex($0.0, flags: $0.1) }
  }

  private static let testFail = patterns([
    (#"^\s*Tests?\s+(\d+\s+)?failed\b|^\s*(Test Files|Tests)\s+\d+ failed"#, "m"),  // vitest
    (#"^Tests:\s+.*\b[1-9]\d* failed"#, "m"),  // jest
    (#"^=+ .*\b[1-9]\d* (failed|errors?)\b.* in [\d.]+s"#, "m"),  // pytest
    (#"^FAIL\b"#, "m"),  // go test, jest file lines
    (#"test result: FAILED"#, ""),  // cargo
    (#"^\s*[1-9]\d* failed\b"#, "m"),  // playwright
    (#"^FAILED \("#, "m"),  // unittest
    (#"^\s*[1-9]\d* (failing|examples?, [1-9]\d* failures?)"#, "m"),  // mocha, rspec
    (#"\b[1-9]\d* examples?, [1-9]\d* failures?"#, ""),
    // A script runner gave up.
    (#"Command failed with exit code [1-9]|npm ERR! (code ELIFECYCLE|Test failed)|ELIFECYCLE"#, ""),
  ])
  private static let testPass = patterns([
    (#"^\s*Tests\s+\d+ passed(?! .*failed)"#, "m"),  // vitest (no failed on the line)
    (#"^Tests:\s+(?!.*failed).*\d+ passed"#, "m"),  // jest
    (#"^=+ (?!.*(failed|error)).*\b\d+ passed\b.* in [\d.]+s"#, "m"),  // pytest
    (#"^ok\s+\S+\s+[\d.]+s"#, "m"),  // go test
    (#"test result: ok\."#, ""),  // cargo
    (#"^\s*\d+ passed \("#, "m"),  // playwright
    (#"^OK( \(|$)"#, "m"),  // unittest
    (#"^\s*\d+ passing\b(?![\s\S]*\d+ failing)"#, "m"),  // mocha
    (#"\b\d+ examples?, 0 failures"#, ""),  // rspec
  ])
  private static let typeFail = patterns([
    (#"error TS\d+:"#, ""), (#"^Found [1-9]\d* errors?\b"#, "m"), (#"^Found [1-9]\d* errors? in \d+ files?"#, "m"),
    (#"\b[1-9]\d* errors?, \d+ warnings?"#, ""), (#"svelte-check found [1-9]\d* errors?"#, ""),
    (#"^error(\[E\d+\])?:"#, "m"),
  ])
  private static let typePass = patterns([
    (#"^Success: no issues found"#, "m"), (#"\b0 errors?, \d+ warnings?"#, ""), (#"svelte-check found 0 errors"#, ""),
    (#"^Found 0 errors"#, "m"), (#"^\s*Finished .* target\(s\) in"#, "m"),
  ])
  private static let lintFail = patterns([
    (#"✖ [1-9]\d* problems? \([1-9]\d* errors?"#, ""), (#"^Found [1-9]\d* errors?\b"#, "m"),
    (#"^error(\[\w+\])?:"#, "m"), (#"Code style issues found"#, ""), (#"^[1-9]\d* issues?:"#, "m"),
    (#"would reformat|Would reformat"#, ""), (#"^\S+:\d+:\d+: [A-Z]+\d+ "#, "m"),
  ])
  private static let lintPass = patterns([
    (#"All checks passed!"#, ""), (#"All matched files use Prettier code style!"#, ""), (#"^\s*0 issues\.?$"#, "m"),
    (#"^\s*Finished .* target\(s\) in"#, "m"), (#"^Checked \d+ files? in .*\. No fixes applied\."#, "m"),
  ])
  private static let buildFail = patterns([
    (#"error during build"#, "i"), (#"Failed to compile"#, ""), (#"compiled with [1-9]\d* errors?"#, ""),
    (#"^error(\[E\d+\])?:"#, "m"), (#"Build failed"#, "i"), (#"\*\* BUILD FAILED \*\*"#, ""), (#"error TS\d+:"#, ""),
  ])
  private static let buildPass = patterns([
    (#"✓ built in "#, ""), (#"Compiled successfully"#, ""), (#"compiled successfully"#, ""),
    (#"^\s*Finished .* target\(s\) in"#, "m"), (#"\*\* BUILD SUCCEEDED \*\*"#, ""), (#"Build succeeded"#, "i"),
  ])
  private static let ansi = JSRegex(#"\x1b\[[0-9;?]*[A-Za-z]"#, flags: "g")

  /// What a runner's own summary says about a kind of check, if anything: `.pass`, `.fail` or nil (never `.unknown`).
  public static func outputVerdict(_ kind: CheckKind, _ output: String) -> CheckOutcome? {
    let text = ansi.removingMatches(Array(output.utf16.suffix(outputTail)))
    switch kind {
    case .test: return verdictFrom(text, testFail, testPass)
    case .typecheck: return verdictFrom(text, typeFail, typePass)
    case .lint: return verdictFrom(text, lintFail, lintPass)
    case .build: return verdictFrom(text, buildFail, buildPass)
    }
  }

  private static let needsQuotes = JSRegex(#"[\s"'$`\\]"#)

  /// One simple command as shown and as the identity of a check: one line, no env or redirections, at most 120 units.
  private static func commandText(_ words: [String]) -> String {
    let text = words.map { needsQuotes.test($0) ? "'\($0)'" : $0 }.joined(separator: " ")
    let units = Array(text.utf16)
    return units.count > maxCommand ? JSText.string(units.prefix(maxCommand - 1)) + "…" : text
  }

  /// `env A=b cmd` shows as `cmd`.
  private static func peelEnv(_ words: [String]) -> [String] {
    guard words.first == "env" else { return words }
    return Array(words.dropFirst().drop { $0.jsStarts(with: "-") || assignment.test($0) })
  }

  private static let pipefail = JSRegex(#"\bpipefail\b"#)

  /// The checks one Bash call ran and how each came out. `dir` is the agent's working folder (the hook payload's `cwd`).
  /// The exit code belongs to a check when the check ends its pipeline (or pipefail is on) and only `&&` follows that
  /// pipeline: a failing link stops an `&&` chain, so 0 means every check in it passed. A non-zero code fails a lone
  /// check and, with several, each one whose own summary does not say it passed (the shell does not say which link
  /// stopped the chain). A check the code does not belong to (`npm test | tail`, `npm test; echo done`) or a call
  /// without a code (Codex) is read from the runner's summary, and is unknown when there is none.
  public static func checkRunsOf(
    _ command: String, _ result: BashResult, at: Double, dir: String = "/", scripts: ScriptsLookup? = nil
  ) -> [CheckRun] {
    let segments = splitShell(command)
    let pipefail = pipefail.test(command)
    // Pipelines: runs of segments joined by `|`, each with the operator after it.
    var pipelines: [(segments: [ShellSegment], op: ShellOperator?)] = []
    var current: [ShellSegment] = []
    for segment in segments {
      current.append(segment)
      if segment.op != .pipe {
        pipelines.append((current, segment.op))
        current = []
      }
    }
    if !current.isEmpty { pipelines.append((current, nil)) }

    var found: [(hit: Hit, command: String, owns: Bool)] = []
    var cwd = dir
    for (p, pipeline) in pipelines.enumerated() {
      let chained =
        pipeline.op != .background
        && pipelines[p...].enumerated().allSatisfy { k, q in k == pipelines.count - p - 1 || q.op == .and }
      for (s, segment) in pipeline.segments.enumerated() {
        let words = cleanWords(segment.words)
        if words.first == "cd", words.count > 1, !words[1].isEmpty {
          cwd = joinDir(cwd, words[1])
          continue
        }
        let hits = classifyWords(words, Context(dir: cwd, scripts: scripts, depth: 0, seen: []))
        let owns = chained && (s == pipeline.segments.count - 1 || pipefail)
        for hit in hits { found.append((hit, commandText(peelEnv(words)), owns)) }
      }
    }
    if found.isEmpty { return [] }
    let owners = found.filter(\.owns).count
    var verdicts: [CheckKind: CheckOutcome?] = [:]
    return found.map { item in
      func run(_ outcome: CheckOutcome, _ basis: CheckBasis) -> CheckRun {
        CheckRun(
          kind: item.hit.kind, command: item.command, outcome: outcome, basis: basis, full: item.hit.full, at: at)
      }
      if result.interrupted { return run(.unknown, .none) }
      let verdict: CheckOutcome?
      if let known = verdicts[item.hit.kind] {
        verdict = known
      } else {
        verdict = outputVerdict(item.hit.kind, result.output)
        verdicts[item.hit.kind] = verdict
      }
      if item.owns, let code = result.exitCode {
        if code == 0 { return run(.pass, .exit) }
        return owners > 1 && verdict == .pass ? run(.pass, .output) : run(.fail, .exit)
      }
      if let verdict { return run(verdict, .output) }
      return run(.unknown, .none)
    }
  }
}
