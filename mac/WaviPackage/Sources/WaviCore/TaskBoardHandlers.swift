// 任务看板's entry point (PRD F9 v1.249 · F21 `wavi task`), the port of src/main/tasks/index.ts: the one TaskBoard of
// `<userData>/tasks.json`, and the operations its IPC handlers expose. The window reaches the board only through these;
// `wavi task` (dispatch) goes through the window to the same ones. Each takes the payload as it arrived (untrusted
// JSON) and validates it with WaviKit's TaskPayload before the board sees it. Checking that a call comes from the main
// window (the TS `isMainPage`) is the app's job.
import Foundation
import WaviKit

/// A payload a handler refuses by failing (the TS throws): a card id that is not one.
public struct TaskIdError: Error, Equatable, Sendable {
  public init() {}
}

extension TaskBoard {
  /// The board of `<userData>/tasks.json`, its cards' files under `<userData>/task-attachments/` (registerTaskHandlers).
  /// `changed` gets the whole list after every change (the TS sends it to the main window as `task:changed`).
  public static func open(userData: String, changed: @escaping @Sendable ([TaskCard]) -> Void) -> TaskBoard {
    TaskBoard(
      file: TasksFile(path: (userData as NSString).appendingPathComponent("tasks.json")), changed: changed,
      attachments: TaskAttachments(root: TaskAttachmentPaths.root(userData: userData)))
  }

  /// `task:create`: the new card, or nil when the draft is not one or the board refuses it.
  public func handleCreate(_ raw: OrderedJSON?) async -> TaskCard? {
    guard let draft = TaskPayload.draft(raw) else { return nil }
    return await create(draft)
  }

  /// `task:update`: the changed card, or nil when the patch is not one or the board refuses it. Throws for a bad id
  /// (checked only once the patch is taken, as the TS does).
  public func handleUpdate(id: OrderedJSON?, _ raw: OrderedJSON?) throws(TaskIdError) -> TaskCard? {
    guard let patch = TaskPayload.patch(raw) else { return nil }
    guard let id = TaskPayload.taskId(id) else { throw TaskIdError() }
    return update(id, patch)
  }

  /// `task:remove`: the cards removed. Throws for a bad id.
  public func handleRemove(id: OrderedJSON?) throws(TaskIdError) -> [TaskCard] {
    guard let id = TaskPayload.taskId(id) else { throw TaskIdError() }
    return remove(id)
  }

  /// `task:restore`: whether the cards are back; false when the payload is not whole cards or the board refuses them.
  public func handleRestore(_ raw: OrderedJSON?) -> Bool {
    guard let cards = TaskPayload.snapshot(raw) else { return false }
    return restore(cards)
  }
}
