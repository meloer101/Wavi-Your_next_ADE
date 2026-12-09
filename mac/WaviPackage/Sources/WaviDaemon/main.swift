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

do {
  let daemon = try Daemon(dir: dir, socketPath: socketPath)
  try daemon.start()
  withExtendedLifetime(daemon) { dispatchMain() }
} catch {
  log("could not start: \(error)")
  exit(1)
}
