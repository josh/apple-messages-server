import CSQLite
import Darwin
import Foundation

// Messages has no framework for its history, so reads go to its SQLite database. Only
// Sendable records leave this file's queue.
//
// The connection is read-only and the server never writes to the database: Messages and
// its daemon own it, and a change made behind them would not sync to other devices.
//
// Reads have their own serial queue instead of the main actor, so a long search cannot
// trip the main-actor watchdog.
private let databasePath = NSHomeDirectory() + "/Library/Messages/chat.db"
private let databaseQueue = DispatchQueue(label: "apple-messages-server.database")

// Runs one read in a transaction, so every statement in it sees the same data.
func readDatabase<T: Sendable>(_ body: @escaping @Sendable (MessagesDatabase) throws -> T)
  async throws -> T
{
  try await withCheckedThrowingContinuation { continuation in
    databaseQueue.async {
      continuation.resume(
        with: Result {
          try autoreleasepool {
            let database = try currentDatabase()
            try database.execute("BEGIN")
            defer { try? database.execute("COMMIT") }
            return try body(database)
          }
        })
    }
  }
}

// Touched only on databaseQueue.
private final class DatabaseState: @unchecked Sendable { var database: MessagesDatabase? }
private let state = DatabaseState()

// The open connection. Messages replaces the file when its history is reset, and a
// connection to the old one would keep answering with stale data, so a file that is no
// longer the one opened is opened again.
private func currentDatabase() throws -> MessagesDatabase {
  let file = try databaseFile()
  if let database = state.database, database.file == file { return database }
  state.database = nil
  let database = try MessagesDatabase(file: file)
  state.database = database
  return database
}

struct DatabaseFile: Equatable {
  let device: dev_t
  let inode: ino_t
}
// SQLite reports a refusal by macOS like any other failed open, so the file is opened
// directly first: only then does errno say which it is.
private func databaseFile() throws -> DatabaseFile {
  let descriptor = open(databasePath, O_RDONLY)
  guard descriptor >= 0 else {
    switch errno {
    case EPERM, EACCES:
      throw ServerError.notAuthorized(
        "This server is not allowed to read the Messages database; add it in System Settings > Privacy & Security > Full Disk Access"
      )
    case ENOENT:
      throw ServerError.internalError("Messages has no database on this Mac")
    default:
      throw ServerError.internalError("The Messages database could not be opened (errno \(errno))")
    }
  }
  defer { close(descriptor) }
  var info = stat()
  guard fstat(descriptor, &info) == 0 else {
    throw ServerError.internalError("The Messages database could not be read (errno \(errno))")
  }
  return DatabaseFile(device: info.st_dev, inode: info.st_ino)
}

// A value bound to a statement parameter. Client input reaches SQL only this way.
enum SQLValue: Sendable {
  case integer(Int)
  case text(String)
  // A list, read in SQL with json_each(?). An empty list matches nothing.
  static func list(_ values: [String]) -> SQLValue { json(values) }
  static func list(_ values: [Int]) -> SQLValue { json(values) }
  private static func json(_ values: some Encodable) -> SQLValue {
    // Arrays of strings and integers always encode.
    .text(String(decoding: try! JSONEncoder().encode(values), as: UTF8.self))
  }
}

// One result row, valid only until the next one.
struct SQLRow {
  fileprivate let statement: OpaquePointer
  func integer(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
  func boolean(_ column: Int32) -> Bool { integer(column) != 0 }
  // Empty text reads as nil; Messages uses both for an absent value.
  func text(_ column: Int32) -> String? {
    guard let text = sqlite3_column_text(statement, column) else { return nil }
    return text.pointee == 0 ? nil : String(cString: text)
  }
  // Text of a column the schema always fills.
  func requiredText(_ column: Int32) -> String { text(column) ?? "" }
  func blob(_ column: Int32) -> UnsafeRawBufferPointer? {
    guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
    return UnsafeRawBufferPointer(
      start: bytes, count: Int(sqlite3_column_bytes(statement, column)))
  }
  // Dates are nanoseconds since 2001; zero means absent.
  func date(_ column: Int32) -> Date? {
    let value = integer(column)
    return value == 0 ? nil : Date(timeIntervalSinceReferenceDate: Double(value) / 1e9)
  }
}
func databaseTime(_ date: Date) -> SQLValue {
  // Dates far outside the database's range would not fit its integers.
  .integer(Int(max(-9e18, min(9e18, (date.timeIntervalSinceReferenceDate * 1e9).rounded()))))
}

final class MessagesDatabase {
  fileprivate let file: DatabaseFile
  private let handle: OpaquePointer

  fileprivate init(file: DatabaseFile) throws {
    self.file = file
    var opened: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
    let code = sqlite3_open_v2(databasePath, &opened, flags, nil)
    guard let opened, code == SQLITE_OK else {
      sqlite3_close_v2(opened)
      throw ServerError.internalError("The Messages database could not be opened (SQLite \(code))")
    }
    handle = opened
    // Messages checkpoints its write-ahead log while this reads.
    sqlite3_busy_timeout(handle, 5000)
    try execute("PRAGMA query_only = 1")
    registerSearchFunctions(handle)
    try checkSchema()
  }
  deinit { sqlite3_close_v2(handle) }

  private func failure() -> ServerError {
    .internalError(
      "Reading the Messages database failed (SQLite \(sqlite3_extended_errcode(handle))): \(String(cString: sqlite3_errmsg(handle)))"
    )
  }
  fileprivate func execute(_ sql: String) throws {
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
  }
  func rows<T>(_ sql: String, _ values: [SQLValue] = [], _ read: (SQLRow) throws -> T) throws
    -> [T]
  {
    var prepared: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
      throw failure()
    }
    defer { sqlite3_finalize(prepared) }
    for (index, value) in values.enumerated() {
      let code: Int32
      switch value {
      case .integer(let value):
        code = sqlite3_bind_int64(prepared, Int32(index + 1), Int64(value))
      case .text(let value):
        code = sqlite3_bind_text(
          prepared, Int32(index + 1), value, Int32(value.utf8.count), transient)
      }
      guard code == SQLITE_OK else { throw failure() }
    }
    var results: [T] = []
    while true {
      switch sqlite3_step(prepared) {
      case SQLITE_ROW: results.append(try read(SQLRow(statement: prepared)))
      case SQLITE_DONE: return results
      default: throw failure()
      }
    }
  }

  // Apple changes this schema without notice. Checking it once on open names what is
  // missing instead of failing in whichever query needs it first.
  private func checkSchema() throws {
    for (table, columns) in requiredColumns {
      let present = Set(
        try rows("SELECT name FROM pragma_table_info(?)", [.text(table)]) { $0.requiredText(0) })
      let missing = columns.filter { !present.contains($0) }
      guard missing.isEmpty else {
        throw ServerError.internalError(
          "This version of Messages is not supported: \(table) has no \(missing.joined(separator: ", "))"
        )
      }
    }
  }
}
private let requiredColumns: KeyValuePairs<String, [String]> = [
  "chat": [
    "guid", "style", "chat_identifier", "service_name", "display_name", "group_id",
    "original_group_id",
  ],
  "handle": ["id", "service"],
  "message": [
    "guid", "text", "attributedBody", "subject", "service", "handle_id", "date", "date_read",
    "date_delivered", "date_edited", "is_from_me", "is_read", "is_finished", "is_empty",
    "is_system_message", "item_type", "cache_has_attachments", "associated_message_guid",
    "associated_message_type", "associated_message_emoji", "thread_originator_guid",
  ],
  "attachment": [
    "guid", "transfer_name", "mime_type", "total_bytes", "is_sticker", "hide_attachment",
  ],
  "chat_handle_join": ["chat_id", "handle_id"],
  "chat_message_join": ["chat_id", "message_id", "message_date"],
  "message_attachment_join": ["message_id", "attachment_id"],
]

// SQLite copies the bound text before the call returns.
private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// SQLite's LIKE folds only ASCII and cannot see attributedBody, so searches call back:
//   text_matches(text, query)
//   body_matches(text, attributedBody, query)
private func registerSearchFunctions(_ handle: OpaquePointer) {
  let flags = SQLITE_UTF8 | SQLITE_DETERMINISTIC
  sqlite3_create_function_v2(
    handle, "text_matches", 2, flags, nil,
    { context, _, arguments in
      let text = sqlite3_value_text(arguments![0]).map { String(cString: $0) }
      let query = sqlite3_value_text(arguments![1]).map { String(cString: $0) }
      sqlite3_result_int(context, text.map { matches($0, query ?? "") } == true ? 1 : 0)
    }, nil, nil, nil)
  sqlite3_create_function_v2(
    handle, "body_matches", 3, flags, nil,
    { context, _, arguments in
      let text = messageText(
        text: sqlite3_value_text(arguments![0]).map { String(cString: $0) },
        body: sqlite3_value_blob(arguments![1]).map {
          UnsafeRawBufferPointer(start: $0, count: Int(sqlite3_value_bytes(arguments![1])))
        })
      let query = sqlite3_value_text(arguments![2]).map { String(cString: $0) }
      sqlite3_result_int(context, text.map { matches($0, query ?? "") } == true ? 1 : 0)
    }, nil, nil, nil)
}

// The text people see: the archived body, or the plain column on rows without one.
func messageText(text: String?, body: UnsafeRawBufferPointer?) -> String? {
  (body.flatMap(attributedBodyText) ?? text).flatMap(visibleText)
}
