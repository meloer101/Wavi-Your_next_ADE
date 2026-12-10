// 手机远程's read answers (PRD F22): the JSON the phone reads for 新建会话's project info, 看板 · GitHub's list and
// detail, a worktree's changes and a file — NewSessionInfo, BoardProject, BoardDetailResult, GitChanges and FilePreview
// as the TS's
// `JSON.stringify` writes them (undefined left out, null kept, keys in the order main builds them). WaviCore's
// RemoteService takes these as RemoteReads' encoders. Replayed against Vectors/remote-reads.json
// (src/shared/remote-reads.vectors.test.ts).

extension NewSessionBranch {
  public var wireJSON: OrderedJSON {
    .fields([
      ("name", .string(name)), ("remote", .bool(remote)),
      ("worktreePath", worktreePath.map(OrderedJSON.string) ?? .null),
      ("inMainCheckout", .bool(inMainCheckout)),
    ])
  }
}

extension NewSessionInfo {
  public var wireJSON: OrderedJSON {
    .fields([
      ("repo", .bool(repo)), ("currentBranch", currentBranch.map(OrderedJSON.string) ?? .null),
      ("defaultBranch", defaultBranch.map(OrderedJSON.string) ?? .null), ("branches", .array(branches.map(\.wireJSON))),
      ("prefix", .string(prefix)), ("worktreesDir", .string(worktreesDir)), ("takenFolders", .strings(takenFolders)),
      ("includeFiles", .strings(includeFiles)), ("includeCount", .number(Double(includeCount))),
      ("hasSetup", .bool(hasSetup)),
    ])
  }
}

extension GitHubRepo {
  public var wireJSON: OrderedJSON {
    .fields([("host", .string(host)), ("owner", .string(owner)), ("name", .string(name))])
  }
}

extension ChecksSummary {
  public var wireJSON: OrderedJSON {
    .fields([
      ("state", .string(state.rawValue)), ("total", .number(Double(total))), ("passed", .number(Double(passed))),
      ("pending", .number(Double(pending))),
      ("failing", .array(failing.map { .fields([("name", .string($0.name))]) })),
    ])
  }
}

extension CheckEntry {
  public var wireJSON: OrderedJSON {
    .fields([
      ("name", .string(name)), ("verdict", .string(verdict.rawValue)),
      ("startedAt", startedAt.map(OrderedJSON.number) ?? .null),
      ("completedAt", completedAt.map(OrderedJSON.number) ?? .null),
    ])
  }
}

extension BoardItem {
  var wireFields: [(String, OrderedJSON?)] {
    [
      ("kind", .string(kind.rawValue)), ("number", .number(Double(number))), ("title", .string(title)),
      ("url", .string(url)), ("author", .string(author)), ("labels", .strings(labels)),
      ("comments", .number(Double(comments))), ("updatedAt", .number(updatedAt)),
    ]
  }
}

extension BoardPr {
  /// The item's fields, then the PR's (`{ ...item, kind: 'pr', draft, … }`).
  var wireJSON: OrderedJSON {
    .fields(
      item.wireFields + [
        ("draft", .bool(draft)), ("review", review.map { .string($0.rawValue) } ?? .null),
        ("reviewRequestedFromMe", .bool(reviewRequestedFromMe)), ("checks", checks.wireJSON),
      ])
  }
}

extension BoardProject {
  public var wireJSON: OrderedJSON {
    switch self {
    case .ok(let repo, let issues, let prs):
      .fields([
        ("state", .string("ok")), ("repo", repo.wireJSON), ("issues", .array(issues.map { .fields($0.wireFields) })),
        ("prs", .array(prs.map(\.wireJSON))),
      ])
    case .notGitHub: .fields([("state", .string("not-github"))])
    case .error(let message): .fields([("state", .string("error")), ("message", .string(message))])
    }
  }
}

extension BoardDetail {
  public var wireJSON: OrderedJSON {
    .fields([
      ("kind", .string(kind.rawValue)), ("repo", repo.wireJSON), ("number", .number(Double(number))),
      ("title", .string(title)), ("url", .string(url)), ("state", .string(state.rawValue)),
      ("author", .string(author)), ("createdAt", .number(createdAt)), ("labels", .strings(labels)),
      ("assignees", .strings(assignees)), ("body", .string(body)),
      (
        "comments",
        .array(
          comments.map {
            .fields([("author", .string($0.author)), ("createdAt", .number($0.createdAt)), ("body", .string($0.body))])
          })
      ),
      ("commentCount", .number(Double(commentCount))),
      (
        "pr",
        pr.map { p in
          .fields([
            ("draft", .bool(p.draft)), ("headRef", .string(p.headRef)), ("baseRef", .string(p.baseRef)),
            ("crossRepo", .bool(p.crossRepo)), ("additions", .number(Double(p.additions))),
            ("deletions", .number(Double(p.deletions))), ("changedFiles", .number(Double(p.changedFiles))),
            ("review", p.review.map { .string($0.rawValue) } ?? .null), ("checks", .array(p.checks.map(\.wireJSON))),
          ])
        }
      ),
    ])
  }
}

extension BoardDetailResult {
  public var wireJSON: OrderedJSON {
    switch self {
    case .ok(let detail): .fields([("ok", .bool(true)), ("detail", detail.wireJSON)])
    case .failed(let message): .fields([("ok", .bool(false)), ("message", .string(message))])
    }
  }
}

extension GitFileChange {
  public var wireJSON: OrderedJSON {
    .fields([
      ("path", .string(path)), ("oldPath", oldPath.map(OrderedJSON.string)), ("status", .string(status.rawValue)),
      ("added", added.map { .number(Double($0)) } ?? .null), ("removed", removed.map { .number(Double($0)) } ?? .null),
      ("untracked", untracked.map(OrderedJSON.bool)), ("nested", nested.map(OrderedJSON.bool)),
      ("tooLarge", tooLarge.map(OrderedJSON.bool)),
    ])
  }
}

extension GitChanges {
  /// `head` is always written (null without a commit): this app's main reads it.
  public var wireJSON: OrderedJSON {
    .fields([
      ("branch", branch.map(OrderedJSON.string) ?? .null), ("base", base.map(OrderedJSON.string) ?? .null),
      ("baseRef", baseRef.map(OrderedJSON.string) ?? .null), ("ahead", .number(Double(ahead))),
      ("behind", .number(Double(behind))), ("uncommitted", .array(uncommitted.map(\.wireJSON))),
      ("untrackedOmitted", .number(Double(untrackedOmitted))), ("committed", .array(committed.map(\.wireJSON))),
      ("head", head.map(OrderedJSON.string) ?? .null),
    ])
  }
}

extension FilePreview {
  public var wireJSON: OrderedJSON {
    switch self {
    case .text(let text): .fields([("kind", .string(kind)), ("text", .string(text))])
    default: .fields([("kind", .string(kind))])
    }
  }
}
