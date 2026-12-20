// The PTY daemon (PRD §6.8, §6.21 N1): `WaviDaemon --dir <userData>/daemon --socket <path>`, the same arguments the
// TS daemon takes; the app starts it when WAVI_DAEMON_BIN names this executable (src/main/pty/daemon-client.ts).
// Everything runs on the main queue.
import Foundation

func argument(_ name: String) -> String? {
  let args = CommandLine.arguments
  guard let index = args.firstIndex(of: name), index + 1 < args.count, !args[index + 1].isEmpty else { return nil }
  return args[index + 1]
}

guard let dir = argument("--dir"), let socketPath = argument("--socket") else {
  FileHandle.standardError.write(Data("usage: WaviDaemon --dir <dir> --socket <path>\n".utf8))
  exit(2)
}

/// Kept for the life of the process: the daemon's sources hold it unowned, so this reference is its only owner.
// periphery:ignore
var running: Daemon?

// Created and started in the main queue's first block, not on this thread before `dispatchMain()`: after it, worker
// threads drain the main queue, and Thread Sanitizer cannot see that this thread's work came first, so every timer and
// connection access read as a race (ROADMAP R0). The order is the same: nothing on the main queue ran before either.
DispatchQueue.main.async {
  MainActor.assumeIsolated {
    do {
      let daemon = try Daemon(dir: dir, socketPath: socketPath)
      Task { @MainActor in
        do {
          try await daemon.start()
          running = daemon
        } catch {
          log("could not start: \(error)")
          exit(1)
        }
      }
    } catch {
      log("could not start: \(error)")
      exit(1)
    }
  }
}
dispatchMain()
