import AppKit
import ApplicationServices
import Foundation

// Marks a chat read or unread, and turns Hide Alerts on or off, by driving Messages.
// There is no public API for either, and the Messages daemon refuses clients without
// Apple's entitlements. Writing is_read to the database or the Hide Alerts list to
// Messages' preferences is not an option: the change would not sync, and Messages would
// not see it.
//
// A link opens the chat, and a command in the Conversation menu changes its state. See
// docs/READSTATE.md and docs/ALERTS.md for what was observed.
private let messagesBundleID = "com.apple.MobileSMS"
// Launching Messages takes a few seconds; a running one selects a chat in under one.
private let selectionLimit = Duration.seconds(15)
private let activationLimit = Duration.seconds(10)
// Messages is in front slightly before it treats an opened chat as seen.
private let activationSettle = Duration.milliseconds(500)
private let changeLimit = Duration.seconds(5)
private let pollInterval = Duration.milliseconds(200)
// The Conversation menu's Hide Alerts command, which toggles; as seen on macOS 26.7.
private let hideAlertsCommands = ["toggleHideAlerts:"]

// The changes a client may make to a chat.
struct ChatPatch: Decodable, Sendable {
  let unread, muted: InputField<Bool>
  enum CodingKeys: String, CodingKey, CaseIterable { case unread, muted }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    unread = try c.field(.unread)
    muted = try c.field(.muted)
  }
}

// Changes run one at a time: each selects its chat and then acts on the selection.
private actor ReadStateQueue {
  private var last: Task<ChatRecord, Error>?
  func run(_ change: @escaping @Sendable () async throws -> ChatRecord) async throws -> ChatRecord {
    let previous = last
    let task = Task {
      _ = await previous?.result
      return try await change()
    }
    last = task
    return try await task.value
  }
}
private let queue = ReadStateQueue()

// Applies the patch and returns the chat as the database then has it.
func updateChat(id: String, patch: ChatPatch) async throws -> ChatRecord {
  let fields = [("unread", patch.unread), ("muted", patch.muted)]
  if let (name, _) = fields.first(where: { if case .null = $0.1 { true } else { false } }) {
    throw ServerError.invalidArgument("\(name) must be true or false")
  }
  let unread = patch.unread.value
  let muted = patch.muted.value
  guard unread != nil || muted != nil else {
    throw ServerError.invalidArgument("patch must set unread or muted to true or false")
  }
  // Alerts first: opening the chat for them can mark it read, which a requested unread
  // then undoes.
  return try await queue.run {
    var chat: ChatRecord?
    if let muted { chat = try await setMuted(muted, chat: id) }
    if let unread { chat = try await setUnread(unread, chat: id) }
    return chat!
  }
}

private func currentChat(_ id: String) async throws -> ChatRecord {
  guard let chat = try await readChats(ids: [id]).first else {
    throw ServerError.notFound("No such chat")
  }
  return chat
}

private func setUnread(_ unread: Bool, chat id: String) async throws -> ChatRecord {
  let chat = try await currentChat(id)
  func isDone(_ chat: ChatRecord) -> Bool { (chat.unreadCount > 0) == unread }
  if isDone(chat) { return chat }
  let state = unread ? "unread" : "read"
  // Opening a chat can only mark it read, so without the menu there is no way to unread.
  let canUseMenu = hasMessagesControl()
  if unread && !canUseMenu { throw accessibilityRequired("Marking a chat unread") }

  try await open(chat)
  let selected = try await poll(for: selectionLimit) { isSelected(id) ? true : nil } != nil
  guard selected else {
    throw ServerError.writeFailed("Messages did not open the chat; nothing was changed")
  }
  // Opening a chat marks it read only while someone is using the Mac, and not when it was
  // selected already; the command always does. It appears a moment after Messages comes to
  // the front.
  let changed = try await poll(for: changeLimit) { () -> ChatRecord? in
    let chat = try await currentChat(id)
    if isDone(chat) { return chat }
    // Checked again right before the press, in case the user selected another chat.
    if canUseMenu && isSelected(id) {
      pressMenuItem([unread ? "mark_as_unread" : "mark_as_read"])
    }
    return nil
  }
  if let changed { return changed }
  if !canUseMenu {
    throw accessibilityRequired(
      "Messages opened the chat but left it unread, as it does when nobody is using the Mac. Marking it read"
    )
  }
  throw ServerError.writeFailed("Messages opened the chat but did not mark it \(state)")
}

private func setMuted(_ muted: Bool, chat id: String) async throws -> ChatRecord {
  let chat = try await currentChat(id)
  if chat.muted == muted { return chat }
  let action = muted ? "Hiding alerts" : "Showing alerts"
  guard hasMessagesControl() else { throw accessibilityRequired(action) }

  try await open(chat)
  let selected = try await poll(for: selectionLimit) { isSelected(id) ? true : nil } != nil
  guard selected else {
    throw ServerError.writeFailed("Messages did not open the chat; nothing was changed")
  }
  // The command toggles, so it is pressed once: a second press would undo the first. It
  // is enabled a moment after Messages comes to the front.
  let pressed = try await poll(for: changeLimit) { () -> Bool? in
    if try await currentChat(id).muted == muted { return true }
    // Checked again right before the press, in case the user selected another chat.
    return isSelected(id) && pressMenuItem(hideAlertsCommands) ? true : nil
  }
  guard pressed != nil else {
    throw ServerError.writeFailed(
      "Messages did not offer Hide Alerts for the chat; nothing was changed")
  }
  let changed = try await poll(for: changeLimit) { () -> ChatRecord? in
    let chat = try await currentChat(id)
    return chat.muted == muted ? chat : nil
  }
  if let changed { return changed }
  throw ServerError.writeFailed("\(action) was requested, but Messages did not save the change")
}

// Whether the user lets this process use Messages' menus. From macOS 27.3 that can be
// allowed for Messages alone; before, only for every app.
func hasMessagesControl(prompt: Bool = false) -> Bool {
  // The header's kAXTrustedCheckOptionPrompt is a global variable, which Swift's
  // concurrency checks reject; this is its value.
  var options: [String: Any] = ["AXTrustedCheckOptionPrompt": prompt]
  if let target = targetBundleOption { options[target] = messagesBundleID }
  return AXIsProcessTrustedWithOptions(options as CFDictionary)
}

// kAXTrustedCheckOptionTargetBundleIdentifier, which macOS 27.3 added. Looked up by name so
// that older SDKs, which do not declare it, can build the server; nil on an older macOS.
private let targetBundleOption: String? = {
  let anyImage = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
  guard let symbol = dlsym(anyImage, "kAXTrustedCheckOptionTargetBundleIdentifier") else {
    return nil
  }
  return symbol.load(as: CFString.self) as String
}()

private func accessibilityRequired(_ action: String) -> ServerError {
  // Asks macOS. Before 27.3 it shows a dialog; since then the request is at most listed in
  // System Settings, so the message has to say where to go.
  _ = hasMessagesControl(prompt: true)
  let setting =
    if #available(macOS 27.3, *) { "System & App Protection Override, for Messages" } else {
      "Accessibility"
    }
  return .notAuthorized(
    "\(action) needs the server to be allowed in System Settings > Privacy & Security > \(setting)"
  )
}

// Repeats the check until it gives a value; nil when the time runs out.
private func poll<T>(for limit: Duration, _ check: () async throws -> T?) async throws -> T? {
  let end = ContinuousClock.now + limit
  repeat {
    if let value = try await check() { return value }
    try await Task.sleep(for: pollInterval)
  } while ContinuousClock.now < end
  return try await check()
}

// Selects the chat in Messages and brings it to the front, launching it if needed. In the
// background Messages marks nothing read and leaves its menus disabled. The link takes
// the identifier of any chat, direct ones included.
private func open(_ chat: ChatRecord) async throws {
  guard
    let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: messagesBundleID),
    let identifier = chat.identifier.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
    let link = URL(string: "sms://open?groupid=\(identifier)")
  else { throw ServerError.writeFailed("Messages could not be opened; nothing was changed") }
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = true
  do {
    // First to the front, then the link: a chat selected before Messages is active stays
    // unread.
    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    _ = try await poll(for: activationLimit) { isInFront() ? true : nil }
    try await Task.sleep(for: activationSettle)
    _ = try await NSWorkspace.shared.open(
      [link], withApplicationAt: app, configuration: configuration)
  } catch {
    let native = error as NSError
    throw ServerError.writeFailed(
      "Messages could not be opened (\(native.domain) code \(native.code)); nothing was changed")
  }
}

private func isInFront() -> Bool {
  NSWorkspace.shared.frontmostApplication?.bundleIdentifier == messagesBundleID
}

// Messages keeps the selected chat in its preferences, as a section name, "-", and the
// chat's GUID. Nothing in its window identifies the chat.
private func isSelected(_ id: String) -> Bool {
  let domain = messagesBundleID as CFString
  CFPreferencesAppSynchronize(domain)
  let selected =
    CFPreferencesCopyAppValue("CKLastSelectedItemIdentifier" as CFString, domain) as? String
  return selected?.hasSuffix("-" + id) == true
}

// Presses a command of the menu bar by the first of its identifiers that Messages has;
// they differ between macOS versions. Messages has the command only while it applies to
// the selected chat, so a missing one is not an error. Returns whether it pressed one.
@discardableResult
private func pressMenuItem(_ identifiers: [String]) -> Bool {
  guard
    let app = NSRunningApplication.runningApplications(withBundleIdentifier: messagesBundleID)
      .first
  else { return false }
  let element = AXUIElementCreateApplication(app.processIdentifier)
  AXUIElementSetMessagingTimeout(element, 5)
  func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value
  }
  func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
  }
  guard let bar = attribute(element, kAXMenuBarAttribute),
    CFGetTypeID(bar) == AXUIElementGetTypeID()
  else { return false }
  // Menu bar, its menus, and their items.
  let items = children(bar as! AXUIElement).flatMap(children).flatMap(children)
  guard
    let item = items.first(where: {
      (attribute($0, "AXIdentifier") as? String).map(identifiers.contains) == true
    }),
    attribute(item, kAXEnabledAttribute) as? Bool == true
  else { return false }
  return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
}
