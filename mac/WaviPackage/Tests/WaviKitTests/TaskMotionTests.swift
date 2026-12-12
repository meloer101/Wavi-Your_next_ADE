// The cases of src/renderer/tasks/motion.test.ts (a card that begins waiting moves nothing here: the TS lists it
// only for the dot field's ripple).
import Testing
import WaviKit

private func snap(_ cards: [(String, TaskActivity.Seen)]) -> TaskActivity.Snapshot { cards.map { ($0.0, $0.1) } }

private func c(
  _ seq: Double, state: TaskState = .idle, parent: String? = nil, session: String? = nil
) -> TaskActivity.Seen {
  TaskActivity.Seen(seq: seq, title: "c\(Int(seq))", parentId: parent, state: state, sessionId: session)
}

@Suite struct TaskMotionTests {
  @Test func nothingOnTheFirstLook() {
    #expect(TaskMotion.diff(nil, snap([("a", c(1))])).isEmpty)
  }

  @Test func nothingWhenNothingChanged() {
    let s = snap([("a", c(1)), ("b", c(2, state: .working, parent: "a", session: "s"))])
    #expect(TaskMotion.diff(s, s).isEmpty)
  }

  @Test func landsARootAndSlidesChildrenInCreationOrder() {
    let out = TaskMotion.diff(
      snap([("a", c(1))]), snap([("a", c(1)), ("r", c(5)), ("k2", c(3, parent: "a")), ("k1", c(2, parent: "a"))]))
    #expect(out.land == ["r"])
    #expect(out.slide == [TaskMotion.Slide(id: "k1", order: 0), TaskMotion.Slide(id: "k2", order: 1)])
  }

  @Test func dropsThePinOnceWhenACardGetsItsSession() {
    let prev = snap([("a", c(1))])
    let next = snap([("a", c(1, session: "s1"))])
    #expect(TaskMotion.diff(prev, next).pin == ["a"])
    #expect(TaskMotion.diff(next, next).pin.isEmpty)
  }

  @Test func dropsThePinOfACardMadeWithItsSession() {
    let out = TaskMotion.diff(
      snap([("a", c(1))]), snap([("a", c(1)), ("r", c(2, session: "s1")), ("k", c(3, parent: "a", session: "s2"))]))
    #expect(out.land == ["r"])
    #expect(out.slide == [TaskMotion.Slide(id: "k", order: 0)])
    #expect(out.pin.sorted() == ["k", "r"])
  }

  @Test func namesFinishedAndCanceledButNotWaiting() {
    let prev = snap([("a", c(1, state: .working)), ("b", c(2, state: .working)), ("d", c(3))])
    let out = TaskMotion.diff(
      prev, snap([("a", c(1, state: .attention)), ("b", c(2, state: .done)), ("d", c(3, state: .canceled))]))
    #expect(out.done == ["b"])
    #expect(out.cancel == ["d"])
    #expect(out.pin.isEmpty && out.land.isEmpty && out.slide.isEmpty && out.removed.isEmpty)
  }

  @Test func listsTheCardsThatAreGone() {
    #expect(TaskMotion.diff(snap([("a", c(1)), ("b", c(2, parent: "a"))]), snap([])).removed.sorted() == ["a", "b"])
  }
}
