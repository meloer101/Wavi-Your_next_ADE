// `wavi` (PRD F21 接口; src/main/dispatch/cli.ts): the command an agent runs inside Wavi to hand work to other
// sessions. Shipped inside the app (Contents/MacOS/WaviCli) and run through the `<userData>/bin/wavi` wrapper Wavi puts
// first on every agent's PATH, so it needs neither Node nor a source checkout. Stateless: it checks the command, writes
// it to this session's WAVI_DIR as `req/<id>.json` and prints the answer the app writes to `res/<id>.json`. Never hangs:
// with no answer in 5 s (30 s for `wavi browser`) it takes its request back and says Wavi is not answering. Output is
// for the agent, in English.
import Darwin
import Foundation
import WaviKit

/// Prints the result and exits: 0 when it is ok, 1 when not.
func finish(_ result: WaviResult, json: Bool) -> Never {
  let text = json ? result.json.stringify() : result.output
  FileHandle.standardOutput.write(Data((text + "\n").utf8))
  exit(result.isOk ? 0 : 1)
}

/// The answer file's result, or nil while there is none yet.
func readAnswer(_ path: String) -> WaviResult? {
  guard let data = FileManager.default.contents(atPath: path) else { return nil }
  unlink(path)
  return Dispatch.parseWaviResult(OrderedJSON.parse(String(decoding: data, as: UTF8.self)))
    ?? .fail(.failed, "Wavi gave an answer wavi could not read.")
}

func randomId() -> String {
  var bytes = [UInt8](repeating: 0, count: 8)
  arc4random_buf(&bytes, bytes.count)
  return bytes.map { String(format: "%02x", $0) }.joined()
}

let raw: OrderedJSON
let json: Bool
switch WaviArgv.parse(Array(CommandLine.arguments.dropFirst())) {
case .skill:
  FileHandle.standardOutput.write(Data((WaviArgv.skillText + "\n").utf8))
  exit(0)
case .help:
  FileHandle.standardOutput.write(Data((WaviArgv.helpText + "\n").utf8))
  exit(0)
case .error(let message):
  FileHandle.standardError.write(Data("wavi: \(message)\n".utf8))
  exit(2)
case .command(let command, let asJSON):
  raw = command
  json = asJSON
case .commandStdin(let command, let field, let asJSON):
  let input = FileHandle.standardInput.readDataToEndOfFile()
  raw = WaviArgv.withStdin(command, field: field, text: String(decoding: input, as: UTF8.self))
  json = asJSON
}

let command: WaviCommand
switch Dispatch.parseWaviCommand(raw) {
case .error(let message): finish(.fail(.invalidRequest, message), json: json)
case .ok(let parsed): command = parsed
}

let env = ProcessInfo.processInfo.environment
var isDir: ObjCBool = false
guard let dir = env["WAVI_DIR"], let token = env["WAVI_TOKEN"], !dir.isEmpty, !token.isEmpty,
  FileManager.default.fileExists(atPath: dir + "/req", isDirectory: &isDir), isDir.boolValue
else {
  finish(
    .fail(
      .waviUnavailable,
      "This shell is not in a Wavi session, so wavi has no one to ask. It works in sessions Wavi starts."),
    json: json)
}

// Claude's cross-session inbox, so reports reach this session without typing (§6.14).
var body: [(String, OrderedJSON)] = [("v", .number(1)), ("token", .string(token)), ("command", command.json)]
if let socket = env["CLAUDE_CODE_MESSAGING_SOCKET"], let inboxToken = env["CLAUDE_CODE_MESSAGING_TOKEN"],
  !socket.isEmpty, !inboxToken.isEmpty
{
  body.append(("inbox", ClaudeInbox(socket: socket, token: inboxToken).json))
}
let id = randomId()
let request = "\(dir)/req/\(id).json"
let response = "\(dir)/res/\(id).json"
/// Writes the request as `<name>.tmp` (mode 0600) and renames it in, so the app never reads half a request.
func writeRequest(_ text: String, to path: String) -> Bool {
  let staging = path + ".tmp"
  let fd = open(staging, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
  guard fd >= 0 else { return false }
  let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  guard (try? handle.write(contentsOf: Data(text.utf8))) != nil, (try? handle.close()) != nil else {
    unlink(staging)
    return false
  }
  return rename(staging, path) == 0
}
guard writeRequest(OrderedJSON.object(JSONObject(body)).stringify(), to: request) else {
  finish(.fail(.waviUnavailable, "wavi could not write its request: \(String(cString: strerror(errno)))."), json: json)
}

let deadline = Date().addingTimeInterval(Double(command.responseMs) / 1000)
while Date() < deadline {
  usleep(50_000)
  if let result = readAnswer(response) { finish(result, json: json) }
}
// Take the request back, so Wavi does not act on it after we said it did not answer.
if unlink(request) != 0 {
  // Wavi picked it up just now and may still answer: give it a moment more.
  sleep(1)
  if let result = readAnswer(response) { finish(result, json: json) }
}
finish(
  .fail(
    .waviUnavailable,
    "Wavi is not answering right now (the app may be closed or busy). Try again later, or ask the user."),
  json: json)
