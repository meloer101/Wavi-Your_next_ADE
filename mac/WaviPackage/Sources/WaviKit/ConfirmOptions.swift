// A confirmation sheet (quit, close session, remove project; src/main/confirm.ts, confirm-spec.ts; PRD §6.21): its
// texts, the limits the renderer's requests are held to, and the button layout. Showing it is the app's (an injected
// `Confirm`, as PullRequestService and RepoScriptsService take theirs).
import Foundation

public struct ConfirmOptions: Hashable, Sendable {
  public var message: String
  public var detail: String?
  public var confirmLabel: String
  public var cancelLabel: String?
  /// Marks the confirm action as destructive: the safe choice is the default button.
  public var destructive: Bool?

  public init(
    message: String, detail: String? = nil, confirmLabel: String, cancelLabel: String? = nil, destructive: Bool? = nil
  ) {
    self.message = message
    self.detail = detail
    self.confirmLabel = confirmLabel
    self.cancelLabel = cancelLabel
    self.destructive = destructive
  }
}

/// Shows the confirmation; true when the user confirmed.
public typealias Confirm = @Sendable (ConfirmOptions) async -> Bool

public struct ConfirmOptionsError: Error, Hashable, Sendable, CustomStringConvertible {
  public let description: String
}

extension ConfirmOptions {
  static let maxText = 500
  static let maxLabel = 40

  /// `parseConfirmOptions`: a request as JSON, held to the limits of confirm-spec.ts; throws with the TS's message.
  public static func parse(_ raw: OrderedJSON?) throws -> ConfirmOptions {
    let o: JSONObject
    switch raw {
    case .object(let object)?: o = object
    // An array is a JavaScript object without these properties.
    case .array?: o = JSONObject()
    default: throw ConfirmOptionsError(description: "invalid confirm options")
    }
    func text(_ value: OrderedJSON?, _ max: Int, _ name: String) throws -> String {
      guard let s = value?.string, !s.isEmpty, s.utf16.count <= max, !s.utf16.contains(0) else {
        throw ConfirmOptionsError(description: "invalid confirm \(name)")
      }
      return s
    }
    var result = ConfirmOptions(
      message: try text(o["message"], maxText, "message"), confirmLabel: try text(o["confirmLabel"], maxLabel, "label"))
    if let detail = o["detail"] { result.detail = try text(detail, maxText, "detail") }
    if let cancel = o["cancelLabel"] { result.cancelLabel = try text(cancel, maxLabel, "label") }
    if let destructive = o["destructive"] {
      guard let flag = destructive.bool else { throw ConfirmOptionsError(description: "invalid confirm options") }
      result.destructive = flag
    }
    return result
  }

  /// The sheet's buttons: confirm first, then cancel (取消 when none is given).
  public func buttons(_ lang: Lang) -> [String] { [confirmLabel, cancelLabel ?? localized("取消", lang)] }

  /// The button Return presses: cancel for a destructive action, so Return does not discard work.
  public var defaultButton: Int { destructive == true ? 1 : 0 }

  /// The button Escape presses.
  public static let cancelButton = 1
}
