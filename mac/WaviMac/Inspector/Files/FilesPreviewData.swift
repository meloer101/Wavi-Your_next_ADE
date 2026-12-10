// The 文件 view's drawn data for `-WaviPreview` (Figma 138I's tree: acme-web with server/auth open, refresh.ts
// selected and changed). Never shown with a workspace.
import WaviKit

enum FilesPreviewData {
  static let children: [String: [DirEntry]] = [
    "": [
      DirEntry(name: "server", dir: true), DirEntry(name: "src", dir: true), DirEntry(name: "public", dir: true),
      DirEntry(name: "package.json", dir: false), DirEntry(name: "README.md", dir: false),
      DirEntry(name: "tsconfig.json", dir: false),
    ],
    "server": [DirEntry(name: "auth", dir: true), DirEntry(name: "db", dir: true)],
    "server/auth": [
      DirEntry(name: "__tests__", dir: true), DirEntry(name: "login.ts", dir: false),
      DirEntry(name: "refresh.ts", dir: false), DirEntry(name: "session.ts", dir: false),
    ],
  ]

  /// Every drawn file, for the filter.
  static let allFiles: [String] = {
    var out: [String] = []
    func walk(_ dir: String) {
      for entry in children[dir] ?? [] {
        let path = dir.isEmpty ? entry.name : "\(dir)/\(entry.name)"
        if entry.dir { walk(path) } else { out.append(path) }
      }
    }
    walk("")
    return out
  }()

  static let expanded: Set<String> = ["server", "server/auth"]
  static let selected = "server/auth/refresh.ts"

  static let status: GitStatusSnapshot? = GitStatusSnapshot(
    changes: ["server/auth/refresh.ts": .modified, "server/auth/session.ts": .added], ignored: [])

  private static let refresh = """
    import { sign, verify } from './tokens'
    import { readSession, writeSession } from './session'

    /** Swaps a refresh token for a new pair; the old refresh token stops working. */
    export async function refresh(token: string) {
      const claims = verify(token, 'refresh')
      const session = await readSession(claims.sid)
      if (!session || session.revoked) throw new Error('session ended')
      const next = { access: sign(claims, '15m'), refresh: sign(claims, '30d') }
      await writeSession({ ...session, refresh: next.refresh })
      return next
    }

    """

  static func preview(_ path: String) -> FilePreview {
    path == selected ? .text(refresh) : .text("")
  }

  static func marks(_ path: String) -> [LineMarkRange] {
    // Line 8 changed, line 10 added, as `git diff -U0` would print them.
    path == selected ? WorktreeFiles.parseLineMarks("@@ -8 +8 @@\n@@ -9,0 +10 @@\n") : []
  }
}
