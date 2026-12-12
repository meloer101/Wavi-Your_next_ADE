// The right panel's 文件 view (PRD F17, Figma 138I; src/renderer/panels/files/FilesView.tsx): the session's worktree
// as a lazily loaded tree with git letters, or the read-only preview of one file in its place. The state is kept per
// worktree root (FilesStore); the shared WorktreeWatches events refresh it while the view shows the root.
import SwiftUI
import WaviKit

struct FilesView: View {
  let context: InspectorContext

  @Environment(WorktreeWatches.self) private var watches
  @State private var watch: WorktreeWatches.Token?

  private var store: FilesStore { context.preview ? .preview : .shared }

  var body: some View {
    Group {
      if let root = context.worktreePath {
        let files = store.files(root)
        VStack(alignment: .leading, spacing: 6) {
          // FilesNotice.tsx: the one line about an action that did not happen, in the tree and in the preview.
          if let notice = files.notice {
            Text(verbatim: notice)
              .font(.caption)
              .foregroundStyle(.secondary)
              .padding(.horizontal, 8)
              .accessibilityAddTraits(.updatesFrequently)
          }
          if let path = files.preview {
            FilePreviewView(
              store: store, root: root, path: path, letter: WorktreeFiles.indexStatus(files.status).letter(path),
              revision: files.previewRevision, source: files.previewSource, line: files.previewLine,
              request: files.previewRequest, session: context.sessionId)
          } else {
            FileTreeView(store: store, root: root, files: files, session: context.sessionId)
          }
        }
      } else {
        Spacer(minLength: 0)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .task(id: context.worktreePath) { open() }
    .onDisappear { watch = nil }
  }

  /// FilesView.tsx's mount effect: watch the root and (re)load what is loaded.
  private func open() {
    watch = nil
    guard let root = context.worktreePath else { return }
    if context.preview {
      store.seedPreview(root)
      return
    }
    watch = watches.subscribe(root) { [store] change in store.apply(root, change) }
    store.open(root)
  }
}

extension FilesStore {
  /// The preview's tree opens as Figma 138I draws it.
  func seedPreview(_ root: String) {
    guard files(root).children.isEmpty else { return }
    for dir in FilesPreviewData.expanded { setExpanded(root, dir, true) }
    select(root, FilesPreviewData.selected)
    open(root)
  }
}
