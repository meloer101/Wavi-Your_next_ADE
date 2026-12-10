// Agents started by hand in a Wavi terminal (PRD F11): `claude` / `codex` typed at a plain terminal's prompt get the
// same per-launch hooks and statusLine as the agents Wavi starts itself. Port of src/main/hooks/shell-agents.ts:
// - a shim directory (`<profile>/agent-shims/bin`) holds `claude` and `codex`, which run resources/hooks/agent-shim.sh;
//   it goes first on the terminal's PATH, and the shim finds the real CLI after it and adds `--settings` / `-c`;
// - zsh gets a ZDOTDIR of ours whose .zshenv puts the user's ZDOTDIR back and moves the shims first again right before
//   the first prompt; fish the same through XDG_DATA_DIRS vendor_conf.d; bash and other shells PATH at launch only.
// The file texts are the TS ones byte for byte.
import Foundation
import WaviKit

struct ShimDirs: Equatable {
  /// `claude` / `codex` shims.
  var bin: String
  /// ZDOTDIR handed to zsh.
  var zsh: String
  /// Prepended to XDG_DATA_DIRS for fish.
  var fishData: String
  /// Codex `-c` overrides, one per line (read by agent-shim.sh).
  var codexConfig: String

  init(root: String) {
    func at(_ name: String) -> String { (root as NSString).appendingPathComponent(name) }
    bin = at("bin")
    zsh = at("zsh")
    fishData = at("fish-data")
    codexConfig = at("codex-config")
  }
}

enum AgentShims {
  /// The CLIs a plain terminal gets shims for: the ones with their own adapters (`OWN_ADAPTER_AGENTS`).
  static let agents: [CliAgent] = CliAgent.allCases.filter(\.hasOwnAdapter)

  /// The executable shim for one agent: hands over to the shared script.
  static func shimFile(_ agent: CliAgent, script: String) -> String {
    "#!/bin/sh\n# Wavi agent shim, rewritten at every app start (src/main/hooks/shell-agents.ts).\n"
      + "exec /bin/sh \(AgentLaunch.shellQuote(script)) \(agent.rawValue) \"$@\"\n"
  }

  /// zsh reads `$ZDOTDIR/.zshenv` first: ours restores the user's ZDOTDIR, sources their .zshenv, and in an
  /// interactive shell moves the shim directory to the front of PATH just before the first prompt.
  static let zshEnv = """
    # Wavi shell integration (src/main/hooks/shell-agents.ts). Puts the user's ZDOTDIR back, then their own .zshenv.
    if [[ -n ${WAVI_USER_ZDOTDIR-} ]]; then
      ZDOTDIR=$WAVI_USER_ZDOTDIR
    else
      unset ZDOTDIR
    fi
    unset WAVI_USER_ZDOTDIR
    [[ -f ${ZDOTDIR:-$HOME}/.zshenv ]] && builtin source ${ZDOTDIR:-$HOME}/.zshenv
    if [[ -o interactive && -n ${WAVI_SHIM_DIR-} ]]; then
      __wavi_shims_first() {
        path=("$WAVI_SHIM_DIR" ${path:#${(b)WAVI_SHIM_DIR}})
        builtin rehash
        add-zsh-hook -d precmd __wavi_shims_first
        builtin unfunction __wavi_shims_first
      }
      builtin autoload -Uz add-zsh-hook
      add-zsh-hook precmd __wavi_shims_first
    fi

    """

  /// fish loads `<XDG_DATA_DIRS entry>/fish/vendor_conf.d/*.fish` before config.fish; the shims go first at the first
  /// prompt.
  static let fishConf = """
    # Wavi shell integration (src/main/hooks/shell-agents.ts).
    if status is-interactive; and set -q WAVI_SHIM_DIR
      function __wavi_shims_first --on-event fish_prompt
        set -l rest (string match -v -- $WAVI_SHIM_DIR $PATH)
        set -gx PATH $WAVI_SHIM_DIR $rest
        functions -e __wavi_shims_first
      end
    end

    """

  /// Writes the shims and integration files (again at every start: the app, and so the script path, may have moved).
  static func write(root: String, script: String) throws -> ShimDirs {
    let dirs = ShimDirs(root: root)
    let fm = FileManager.default
    let vendor = ((dirs.fishData as NSString).appendingPathComponent("fish") as NSString)
      .appendingPathComponent("vendor_conf.d")
    for dir in [dirs.bin, dirs.zsh, vendor] {
      try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    for agent in agents {
      let file = (dirs.bin as NSString).appendingPathComponent(agent.rawValue)
      try writeText(shimFile(agent, script: script), to: file, mode: 0o755)
    }
    try writeText(zshEnv, to: (dirs.zsh as NSString).appendingPathComponent(".zshenv"), mode: 0o644)
    try writeText(fishConf, to: (vendor as NSString).appendingPathComponent("wavi.fish"), mode: 0o644)
    return dirs
  }

  /// Codex overrides for the shim, one `key=value` per line.
  static func writeCodexOverrides(_ dirs: ShimDirs, _ overrides: [String]) throws {
    let text = overrides.filter { !$0.contains("\n") }.joined(separator: "\n") + "\n"
    try writeText(text, to: dirs.codexConfig, mode: 0o600)
  }

  /// `writeFileSync(path, text, { mode })` plus the chmod that also fixes an existing file's mode.
  static func writeText(_ text: String, to path: String, mode: Int16) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
  }

  /// The environment a plain terminal gets so a hand-started agent can be wrapped: the shim directory first on PATH,
  /// and for zsh / fish the integration that keeps it first after the user's rc files. `base` is the environment the
  /// shell would otherwise start with.
  static func shellIntegrationEnv(shell: String, base: [String: String], dirs: ShimDirs) -> [String: String] {
    let rest = (base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":", omittingEmptySubsequences: false)
      .map(String.init).filter { !$0.isEmpty && $0 != dirs.bin }
    var env = ["WAVI_SHIM_DIR": dirs.bin, "PATH": ([dirs.bin] + rest).joined(separator: ":")]
    switch (shell as NSString).lastPathComponent {
    case "zsh":
      env["ZDOTDIR"] = dirs.zsh
      if let own = base["ZDOTDIR"], !own.isEmpty { env["WAVI_USER_ZDOTDIR"] = own }
    case "fish":
      let theirs = base["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/share:/usr/share"
      env["XDG_DATA_DIRS"] = "\(dirs.fishData):\(theirs)"
    default:
      break
    }
    return env
  }
}
