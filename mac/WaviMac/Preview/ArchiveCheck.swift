import Foundation

#if DEBUG
  @MainActor
  enum ArchiveCheck {
    static func scheduleIfRequested(_ store: WorkspaceStore, _ buttons: GitButtons, _ overlays: Overlays) {}
  }
#endif
