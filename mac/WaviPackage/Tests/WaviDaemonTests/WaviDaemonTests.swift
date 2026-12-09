import Foundation
import Testing

// The daemon executable builds and runs to completion (it has no work until N1).
@Test func daemonRunsAndExits() throws {
  let products = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent()
  let daemon = Process()
  daemon.executableURL = products.appending(path: "WaviDaemon")
  try daemon.run()
  daemon.waitUntilExit()
  #expect(daemon.terminationStatus == 0)
}

private final class Marker {}
