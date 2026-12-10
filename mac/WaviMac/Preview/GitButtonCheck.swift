import Foundation

#if DEBUG
  @MainActor
  enum GitButtonCheck {
    static func scheduleIfRequested(_ store: WorkspaceStore, _ buttons: GitButtons) {}
  }
#endif
