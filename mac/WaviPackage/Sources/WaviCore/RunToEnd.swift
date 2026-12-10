// State-changing git work runs to its end once started (PRD §6.21): Electron has no cancellation for it, and a rebase,
// reset, stash apply or worktree add stopped halfway leaves a worktree broken. The public entry points of ship, merge,
// worktree create and remove, archive / restore and the PR actions run their steps through `runToEnd`, so the caller's
// cancellation never reaches a command; their timeouts still apply. Read-only work (status, graph, polling, file
// listings) stays cancellable.

/// `operation` in a task of its own, which the calling task's cancellation does not reach; its result.
func runToEnd<T: Sendable>(_ operation: @escaping @Sendable () async -> T) async -> T {
  await Task(operation: operation).value
}

/// `operation` in a task of its own, which the calling task's cancellation does not reach; its result or its error.
func runToEnd<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
  try await Task(operation: operation).value
}
