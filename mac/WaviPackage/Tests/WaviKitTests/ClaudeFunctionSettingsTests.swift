import Testing

@testable import WaviKit

private func probed(_ body: String) -> String {
  "rc says hi\n__WAVI_CLAUDE_FUNCTION__\n\(body)\n__WAVI_CLAUDE_FUNCTION_END__\nbye\n"
}

@Test func theFunctionsSettingsAndWhereTheyComeAreFound() {
  // zsh's `functions`, bash's `declare -f`, fish's `functions` (an alias there is a function).
  #expect(
    ClaudeFunctionSettings.find(probeOutput: probed("claude () {\n\tcommand claude \"$@\" --settings ~/my.json\n}"))
      == ClaudeFunctionSettings(value: "~/my.json", afterArguments: true))
  #expect(
    ClaudeFunctionSettings.find(
      probeOutput: probed("claude () \n{ \n    command claude --settings='/a b/s.json' \"$@\"\n}"))
      == ClaudeFunctionSettings(value: "/a b/s.json", afterArguments: false))
  #expect(
    ClaudeFunctionSettings.find(
      probeOutput: probed(
        "# Defined via `source`\nfunction claude --wraps='claude --settings x' --description 'alias claude=claude --settings x'\n  command claude --settings x $argv\nend"
      )) == ClaudeFunctionSettings(value: "x", afterArguments: false))
  #expect(
    ClaudeFunctionSettings.find(
      probeOutput: probed(#"claude() { command claude "$@" --settings "{\"model\":\"opus\"}"; }"#))
      == ClaudeFunctionSettings(value: #"{"model":"opus"}"#, afterArguments: true))
  // No function, or one without the flag.
  #expect(ClaudeFunctionSettings.find(probeOutput: probed("")) == nil)
  #expect(ClaudeFunctionSettings.find(probeOutput: probed("claude () {\n\tcommand claude --verbose \"$@\"\n}")) == nil)
  #expect(ClaudeFunctionSettings.find(probeOutput: "claude () { claude --settings x }") == nil)
}

@Test func theValueNamesAFileOrInlineJSON() {
  func source(_ value: String) -> ClaudeFunctionSettings.Source? {
    ClaudeFunctionSettings(value: value, afterArguments: false).source(home: "/Users/u", cwd: "/work")
  }
  #expect(source(#" {"a":1}"#) == .inline(#"{"a":1}"#))
  #expect(source("~/s.json") == .file("/Users/u/s.json"))
  #expect(source("$HOME/s.json") == .file("/Users/u/s.json"))
  #expect(source("${HOME}/s.json") == .file("/Users/u/s.json"))
  #expect(source(".claude/s.json") == .file("/work/.claude/s.json"))
  #expect(source("/etc/s.json") == .file("/etc/s.json"))
  #expect(source("$DIR/s.json") == nil)
  #expect(source("~other/s.json") == nil)
}

@Test func theMergeKeepsTheirsAndAddsOurs() throws {
  guard
    case .object(let user)? = OrderedJSON.parse(
      #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"theirs"}]}]},"permissions":{"allow":["Read","Bash(wavi:*)"],"deny":["Bash(rm:*)"]},"statusLine":{"type":"command","command":"line"}}"#
    ),
    case .object(let ours)? = OrderedJSON.parse(
      #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"ours"}]}],"SessionStart":[1]},"statusLine":{"type":"command","command":"relay"},"crossSessionInbound":"accept","permissions":{"allow":["Bash(wavi:*)"]}}"#
    )
  else {
    Issue.record("fixtures")
    return
  }
  let merged = OrderedJSON.object(ClaudeFunctionSettings.merge(user: user, ours: ours)).stringify()
  #expect(
    merged
      == #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"theirs"}]},{"hooks":[{"type":"command","command":"ours"}]}],"SessionStart":[1]},"permissions":{"allow":["Read","Bash(wavi:*)"],"deny":["Bash(rm:*)"]},"statusLine":{"type":"command","command":"relay"},"crossSessionInbound":"accept"}"#
  )
  #expect(ClaudeFunctionSettings.statusLine(user) == "line")
}
