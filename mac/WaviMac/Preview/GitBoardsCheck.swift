#if DEBUG
  import Foundation

  /// What the P11 paths did, for GitBoardsCheck to read.
  @MainActor
  enum GitBoardsProbe {
    /// 交给 agent: the sheet's requests and the sessions they made.
    static var handed: [(NewSessionRequest, String)] = []
  }
#endif
