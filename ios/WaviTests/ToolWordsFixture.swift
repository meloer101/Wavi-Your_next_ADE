// The tool words table (Shared.json `toolWords`, PRD v1.261 ⑦) as the tests have it: the desktop writes the bundled one,
// so the tests do not depend on it.
import Foundation
@testable import Wavi

let toolWordsJSON = #"""
{
  "icons": {
    "Read": "file-text", "Edit": "pencil", "Write": "file-plus", "Bash": "terminal", "Grep": "search", "Glob": "folder-search",
    "WebSearch": "globe", "WebFetch": "globe", "Skill": "sparkles", "TodoWrite": "list-todo", "Think": "brain"
  },
  "kinds": {
    "Read": { "kind": "read", "distinct": true }, "Edit": { "kind": "edit", "distinct": true },
    "Write": { "kind": "write", "distinct": true }, "Bash": { "kind": "run" }, "Grep": { "kind": "search" },
    "Glob": { "kind": "search" }, "WebSearch": { "kind": "web-search" }, "WebFetch": { "kind": "fetch", "distinct": true },
    "TodoWrite": { "kind": "todo" }, "Skill": { "kind": "skill", "distinct": true }
  },
  "zh": {
    "verbs": {
      "Read": "读取", "Edit": "编辑", "Write": "写入", "Bash": "运行", "Grep": "搜索", "Glob": "搜索", "WebSearch": "搜索",
      "WebFetch": "读取", "Skill": "Skill", "TodoWrite": "任务"
    },
    "group": {
      "run": "运行了 {n} 条命令", "read": "读取了 {n} 个文件", "edit": "编辑了 {n} 个文件", "write": "写入了 {n} 个文件",
      "search": "搜索了 {n} 次", "web-search": "搜索了 {n} 次网页", "fetch": "读取了 {n} 个网页", "todo": "更新了任务",
      "skill": "用了 {n} 个 Skill"
    },
    "groupOne": {},
    "skillOne": "用了 Skill {arg}", "otherTool": "用了 {name} {n} 次", "otherToolOne": "用了 {name} {n} 次", "separator": "，", "thought": "思考了",
    "thoughtFor": "思考了 {time}", "failed": "{n} 个失败"
  },
  "en": {
    "verbs": {
      "Read": "Read", "Edit": "Edit", "Write": "Write", "Bash": "Run", "Grep": "Search", "Glob": "Find files",
      "WebSearch": "Search web", "WebFetch": "Fetch", "Skill": "Skill", "TodoWrite": "Tasks"
    },
    "group": {
      "run": "Ran {n} commands", "read": "Read {n} files", "edit": "Edited {n} files", "write": "Wrote {n} files",
      "search": "Searched {n} times", "web-search": "Searched the web {n} times", "fetch": "Fetched {n} pages",
      "todo": "Updated tasks", "skill": "Used {n} skills"
    },
    "groupOne": {
      "run": "Ran {n} command", "read": "Read {n} file", "edit": "Edited {n} file", "write": "Wrote {n} file",
      "search": "Searched once", "web-search": "Searched the web once", "fetch": "Read {n} web page", "skill": "Used {n} Skill"
    },
    "skillOne": "Used Skill {arg}", "otherTool": "Used {name} {n} times", "otherToolOne": "Used {name} once", "separator": ", ", "thought": "Thought",
    "thoughtFor": "Thought for {time}", "failed": "{n} failed"
  }
}
"""#

let toolWordsFixture = try! JSONDecoder().decode(Shared.ToolWords.self, from: Data(toolWordsJSON.utf8))
let zhWords = ToolText(words: toolWordsFixture, language: .zh)
let enWords = ToolText(words: toolWordsFixture, language: .en)
