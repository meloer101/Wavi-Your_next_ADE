// Debug builds only: `-WaviTerminalLayoutCheck <out.json>` (with `-WaviProfile <dir>`) checks that a terminal keeps its
// screen when it moves into a new container, as a session's view does on a session switch or a pane move
// (TerminalSurface `Container`), then quits (0 when every check passed). The new container is laid out at zero size
// first: the terminal must keep its size through it, or a full-screen program's rows are lost (the PTY's size comes
// back unchanged, so the program never redraws them).
#if DEBUG
  import AppKit

  @MainActor
  enum TerminalLayoutCheck {
    private struct Result: Encodable {
      let check: String
      let pass: Bool
      let detail: String
    }

    static func scheduleIfRequested(_ defaults: UserDefaults = .standard) {
      guard let path = defaults.string(forKey: "WaviTerminalLayoutCheck") else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        Task { @MainActor in
          var results: [Result] = []
          for alternate in [true, false] {
            let trip = terminalLayoutRoundTrip(alternate: alternate)
            let filled = trip.before.filter { !$0.isEmpty }.count
            let kept = zip(trip.before, trip.after).filter { $0.0 == $0.1 && !$0.0.isEmpty }.count
            results.append(
              Result(
                check: "\(alternate ? "alternate" : "main") screen survives a new container's zero layout",
                pass: filled > 0 && kept == filled,
                detail: "kept \(kept) of \(filled) rows, now \(trip.size)"))
          }
          results.append(Result(check: "the check ran to its end", pass: true, detail: ""))
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
          try? encoder.encode(results).write(to: URL(fileURLWithPath: path))
          await CheckExit.quit(results.allSatisfy(\.pass) ? 0 : 1)
        }
      }
    }
  }
#endif
