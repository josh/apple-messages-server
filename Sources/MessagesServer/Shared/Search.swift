import Foundation

// One filter for GraphQL and MCP searches, compiled to SQL with bound parameters.
enum SortDirection: String, CaseIterable, Decodable, Sendable {
  case ascending = "ASC"
  case descending = "DESC"
}
enum ChatSortField: String, CaseIterable, Decodable, Sendable {
  case lastMessageDate = "LAST_MESSAGE_DATE"
  case unreadCount = "UNREAD_COUNT"
}
enum MessageSortField: String, CaseIterable, Decodable, Sendable {
  case date = "DATE"
}

// What counts as a message, for the row aliased m: something a person wrote or sent.
// Other item types are group events such as renames. Associated types from 2000 up are
// tapbacks and poll votes, which belong to the message they point at.
let isMessage = "m.item_type = 0 AND m.associated_message_type < 2000"
// Messages' own index for unread messages covers exactly these conditions. Tapbacks are
// included, as in Messages: marking a chat unread clears is_read on its last received
// row, which can be one.
let isUnread =
  "m.is_read = 0 AND m.is_from_me = 0 AND m.item_type = 0 AND m.is_finished = 1 AND m.is_system_message = 0"

// Conditions that must all hold, and the values they bind in order.
struct Conditions {
  private(set) var clauses: [String] = []
  private(set) var values: [SQLValue] = []
  mutating func add(_ clause: String, _ values: SQLValue...) {
    clauses.append("(\(clause))")
    self.values += values
  }
  mutating func add(_ clause: String, from: Date?, before: Date?) {
    if let from { add("\(clause) >= ?", databaseTime(from)) }
    if let before { add("\(clause) < ?", databaseTime(before)) }
  }
  var sql: String { clauses.isEmpty ? "1" : clauses.joined(separator: " AND ") }
}

// A window with an inclusive start and an exclusive end; either may be open.
private func window(from: String?, before: String?, names: (String, String)) throws
  -> (from: Date?, before: Date?)
{
  let window = (from: try from.map(parseBound), before: try before.map(parseBound))
  if let lower = window.from, let upper = window.before, lower >= upper {
    throw ServerError.invalidArgument("\(names.0) must precede \(names.1)")
  }
  return window
}
private func requireQuery(_ query: String) throws {
  guard !query.isEmpty else { throw ServerError.invalidArgument("query must not be empty") }
}

struct ChatSearch: Sendable {
  var query: String?
  var kinds: [ChatKind]?
  var services, participants: [String]?
  var unread, muted: Bool?
  var activeFrom, activeBefore: String?
  var order = ChatSortField.lastMessageDate
  var direction = SortDirection.descending

  // Conditions on the columns of the chat list query. `matchingAddresses` are the
  // participants the text query found by address or contact name.
  func conditions(matchingAddresses: [String]) throws -> Conditions {
    let active = try window(
      from: activeFrom, before: activeBefore, names: ("activeFrom", "activeBefore"))
    let hasParticipant =
      "EXISTS (SELECT 1 FROM chat_handle_join p JOIN handle h ON h.ROWID = p.handle_id WHERE p.chat_id = c.ROWID AND h.id COLLATE NOCASE IN (SELECT value FROM json_each(?)))"
    var conditions = Conditions()
    if let query {
      try requireQuery(query)
      conditions.add(
        "text_matches(c.display_name, ?) OR \(hasParticipant)", .text(query),
        .list(matchingAddresses))
    }
    if let kinds {
      // Any style but a direct chat's is a group.
      let direct = "c.style = \(ChatKind.directStyle)"
      conditions.add(
        "(\(direct) AND ?) OR (NOT \(direct) AND ?)",
        .integer(kinds.contains(.direct) ? 1 : 0), .integer(kinds.contains(.group) ? 1 : 0))
    }
    if let services {
      conditions.add(
        "c.service_name COLLATE NOCASE IN (SELECT value FROM json_each(?))", .list(services))
    }
    if let participants { conditions.add(hasParticipant, .list(participants)) }
    if let unread { conditions.add(unread ? "unread_count > 0" : "unread_count = 0") }
    if let muted { conditions.add(muted ? "muted" : "NOT muted") }
    conditions.add("last_date", from: active.from, before: active.before)
    return conditions
  }
  var orderBy: String {
    let field = order == .unreadCount ? "unread_count" : "last_date"
    // Chats without messages sort last either way.
    return
      "last_date IS NULL, \(field) \(direction.rawValue), last_date DESC, c.ROWID DESC"
  }
}

struct MessageSearch: Sendable {
  var query: String?
  var chatIDs, senders: [String]?
  var isFromMe, unread, hasAttachments: Bool?
  var from, before: String?
  var direction = SortDirection.descending

  // Conditions on message m, its chat link j, and its chat c.
  func conditions() throws -> Conditions {
    let window = try window(from: from, before: before, names: ("from", "before"))
    var conditions = Conditions()
    conditions.add(isMessage)
    if let chatIDs {
      conditions.add(
        "j.chat_id IN (SELECT ROWID FROM chat WHERE guid IN (SELECT value FROM json_each(?)))",
        .list(chatIDs))
    }
    if let senders {
      conditions.add(
        "m.is_from_me = 0 AND m.handle_id IN (SELECT ROWID FROM handle WHERE id COLLATE NOCASE IN (SELECT value FROM json_each(?)))",
        .list(senders))
    }
    if let isFromMe { conditions.add("m.is_from_me = ?", .integer(isFromMe ? 1 : 0)) }
    if let unread { conditions.add(unread ? isUnread : "NOT (\(isUnread))") }
    if let hasAttachments {
      let attached =
        "m.cache_has_attachments = 1 AND EXISTS (SELECT 1 FROM message_attachment_join l JOIN attachment a ON a.ROWID = l.attachment_id WHERE l.message_id = m.ROWID AND a.hide_attachment = 0)"
      conditions.add(hasAttachments ? attached : "NOT (\(attached))")
    }
    conditions.add("j.message_date", from: window.from, before: window.before)
    // Last, so SQLite decodes text only for rows the other conditions keep.
    if let query {
      try requireQuery(query)
      conditions.add("body_matches(m.text, m.attributedBody, ?)", .text(query))
    }
    return conditions
  }
  var orderBy: String { "j.message_date \(direction.rawValue), j.message_id \(direction.rawValue)" }
}
