import Foundation

// Queries over the Messages database, each run inside one read transaction.
extension MessagesDatabase {
  // MARK: Chats

  func chats(_ search: ChatSearch, matchingAddresses: [String], page: PageRequest) throws
    -> Page<ChatRecord>
  {
    let found = try chatRows(
      search.conditions(matchingAddresses: matchingAddresses), orderBy: search.orderBy)
    return Page(items: try completed(page.slice(found)), totalCount: found.count)
  }
  // Chats by ID; an ID without a chat is left out.
  func chats(ids: [String]) throws -> [ChatRecord] {
    var conditions = Conditions()
    conditions.add("c.guid IN (SELECT value FROM json_each(?))", .list(ids))
    return try completed(chatRows(conditions, orderBy: "c.ROWID"))
  }
  // Every address that takes part in a chat.
  func participantAddresses() throws -> [String] {
    try rows(
      "SELECT DISTINCT h.id FROM handle h JOIN chat_handle_join p ON p.handle_id = h.ROWID"
    ) { $0.requiredText(0) }
  }

  private typealias ChatRow = (rowID: Int, lastMessageRowID: Int?, record: ChatRecord)

  private func chatRows(_ conditions: Conditions, orderBy: String) throws -> [ChatRow] {
    // Messages files Hide Alerts under the group ID a chat had when it was set, which
    // an older copy of the same conversation keeps as original_group_id.
    let muted = SQLValue.list(mutedGroupIDs())
    return try rows(
      """
      WITH unread AS (
        SELECT j.chat_id, count(*) AS n
        FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID
        WHERE \(isUnread) GROUP BY j.chat_id
      )
      SELECT c.ROWID, c.guid, c.style, c.service_name, c.display_name, c.chat_identifier,
        coalesce(unread.n, 0) AS unread_count, last.ROWID, last.date AS last_date,
        (coalesce(c.group_id, '') IN (SELECT value FROM json_each(?))
          OR coalesce(c.original_group_id, '') IN (SELECT value FROM json_each(?))) AS muted
      FROM chat c
      LEFT JOIN unread ON unread.chat_id = c.ROWID
      LEFT JOIN message last ON last.ROWID = (
        SELECT j.message_id FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
        WHERE j.chat_id = c.ROWID AND \(isMessage)
        ORDER BY j.message_date DESC, j.message_id DESC LIMIT 1
      )
      WHERE \(conditions.sql) ORDER BY \(orderBy)
      """, [muted, muted] + conditions.values
    ) { row in
      let last = row.integer(7)
      return (
        rowID: row.integer(0), lastMessageRowID: last == 0 ? nil : last,
        record: ChatRecord(
          id: row.requiredText(1), kind: ChatKind(style: row.integer(2)),
          service: row.requiredText(3), name: row.text(4), identifier: row.requiredText(5),
          unreadCount: row.integer(6), muted: row.boolean(9))
      )
    }
  }

  // Adds participants and last messages, read for all the chats at once.
  private func completed(_ chats: [ChatRow]) throws -> [ChatRecord] {
    var participants: [Int: [HandleRecord]] = [:]
    for (chat, handle) in try rows(
      """
      SELECT p.chat_id, h.id, h.service
      FROM chat_handle_join p JOIN handle h ON h.ROWID = p.handle_id
      WHERE p.chat_id IN (SELECT value FROM json_each(?)) ORDER BY p.chat_id, h.ROWID
      """, [.list(chats.map(\.rowID))],
      { ($0.integer(0), HandleRecord(address: $0.requiredText(1), service: $0.requiredText(2))) })
    {
      // One address can have a handle per service.
      if participants[chat]?.contains(where: { $0.address == handle.address }) != true {
        participants[chat, default: []].append(handle)
      }
    }
    let last = try messages(rowIDs: chats.compactMap(\.lastMessageRowID))
    return chats.map { chat in
      var record = chat.record
      record.participants = participants[chat.rowID] ?? []
      record.lastMessage = chat.lastMessageRowID.flatMap { last[$0] }
      return record
    }
  }

  // MARK: Messages

  func messages(_ search: MessageSearch, page: PageRequest) throws -> Page<MessageRecord> {
    let conditions = try search.conditions()
    // Reading every matching row ID and slicing evaluates a text search once, where a
    // separate count would double it.
    var seen = Set<Int>()
    let found = try rows(
      """
      SELECT j.message_id FROM chat_message_join j
      JOIN message m ON m.ROWID = j.message_id
      WHERE \(conditions.sql) ORDER BY \(search.orderBy)
      """, conditions.values
    ) { $0.integer(0) }
    // Messages sometimes links one message to two chats.
    .filter { seen.insert($0).inserted }
    let rowIDs = page.slice(found)
    let records = try messages(rowIDs: rowIDs)
    return Page(items: rowIDs.compactMap { records[$0] }, totalCount: found.count)
  }
  // nil for an ID that is not a message, or one whose chat is gone.
  func message(id: String) throws -> MessageRecord? {
    let found = try rows(
      """
      SELECT m.ROWID FROM message m WHERE m.guid = ? AND \(isMessage)
      AND EXISTS (SELECT 1 FROM chat_message_join j WHERE j.message_id = m.ROWID)
      """, [.text(id)]
    ) { $0.integer(0) }
    return try messages(rowIDs: found).values.first
  }

  private func messages(rowIDs: [Int]) throws -> [Int: MessageRecord] {
    guard !rowIDs.isEmpty else { return [:] }
    var records = Dictionary(
      uniqueKeysWithValues: try rows(
        """
        SELECT m.ROWID, m.guid,
          (SELECT c.guid FROM chat_message_join j JOIN chat c ON c.ROWID = j.chat_id
            WHERE j.message_id = m.ROWID ORDER BY c.ROWID LIMIT 1),
          m.is_from_me, h.id, h.service, m.text, m.attributedBody, m.subject, m.service,
          m.date, m.date_read, m.date_delivered, m.date_edited, m.is_read, m.is_empty,
          m.thread_originator_guid
        FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id
        WHERE m.ROWID IN (SELECT value FROM json_each(?))
        """, [.list(rowIDs)]
      ) { row in
        let isFromMe = row.boolean(3)
        let dateRead = row.date(11)
        let dateEdited = row.date(13)
        return (
          row.integer(0),
          MessageRecord(
            id: row.requiredText(1), chatID: row.requiredText(2),
            sender: isFromMe ? nil : row.handle(4), isFromMe: isFromMe,
            text: messageText(text: row.text(6), body: row.blob(7)), subject: row.text(8),
            service: row.requiredText(9), date: row.date(10) ?? .distantPast, dateRead: dateRead,
            dateDelivered: row.date(12), dateEdited: dateEdited,
            // On a sent message is_read is set without a read receipt, so only the date
            // says that the recipient read it.
            isRead: isFromMe ? dateRead != nil : row.boolean(14),
            // Unsending empties the message and leaves the edit date; Messages does not
            // fill date_retracted.
            isUnsent: row.boolean(15) && dateEdited != nil, replyToID: row.text(16))
        )
      })

    for (message, attachment) in try rows(
      """
      SELECT l.message_id, a.guid, a.transfer_name, a.mime_type, a.total_bytes, a.is_sticker
      FROM message_attachment_join l JOIN attachment a ON a.ROWID = l.attachment_id
      WHERE l.message_id IN (SELECT value FROM json_each(?)) AND a.hide_attachment = 0
      ORDER BY a.ROWID
      """, [.list(rowIDs)],
      { row in
        (
          row.integer(0),
          AttachmentRecord(
            id: row.requiredText(1), name: row.text(2), mimeType: row.text(3),
            size: row.integer(4), isSticker: row.boolean(5))
        )
      })
    { records[message]?.attachments.append(attachment) }

    let reactions = try reactions(to: records.values.map(\.id))
    for key in records.keys { records[key]!.reactions = reactions[records[key]!.id] ?? [] }
    return records
  }

  // Tapbacks on the given messages, oldest first. A tapback points at its message as
  // the GUID alone, "bp:" and the GUID, or "p:", a part number, "/" and the GUID. The
  // GUID is always the last 36 characters, and the partial index on that column keeps
  // this scan to the associated messages.
  private func reactions(to ids: [String]) throws -> [String: [ReactionRecord]] {
    typealias Row = (target: String, part: String, type: Int, record: ReactionRecord)
    let found: [Row] = try rows(
      """
      SELECT substr(m.associated_message_guid, -36), m.associated_message_guid,
        m.associated_message_type, m.associated_message_emoji, m.is_from_me, h.id, h.service,
        m.date
      FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id
      WHERE m.associated_message_guid IS NOT NULL
        AND m.associated_message_type BETWEEN 2000 AND 3999
        AND substr(m.associated_message_guid, -36) IN (SELECT value FROM json_each(?))
      ORDER BY m.date, m.ROWID
      """, [.list(ids)]
    ) { row in
      let type = row.integer(2)
      let isFromMe = row.boolean(4)
      return (
        target: row.requiredText(0), part: row.requiredText(1), type: type,
        record: ReactionRecord(
          kind: ReactionKind(type: type < 3000 ? type : type - 1000), emoji: row.text(3),
          sender: isFromMe ? nil : row.handle(5), isFromMe: isFromMe,
          date: row.date(7) ?? .distantPast)
      )
    }
    // A type from 3000 up takes back the same tapback 1000 below it.
    var current: [Row] = []
    for row in found {
      if row.type >= 3000 {
        current.removeAll {
          $0.part == row.part && $0.type == row.type - 1000
            && $0.record.emoji == row.record.emoji && $0.record.isFromMe == row.record.isFromMe
            && $0.record.sender?.address == row.record.sender?.address
        }
      } else {
        current.append(row)
      }
    }
    return Dictionary(grouping: current, by: \.target).mapValues { $0.map(\.record) }
  }

  // MARK: Counts

  func summary() throws -> MessagesSummary {
    func count(_ sql: String) throws -> Int { try rows(sql) { $0.integer(0) }.first ?? 0 }
    let linked = "FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID WHERE"
    return MessagesSummary(
      chats: try count("SELECT count(*) FROM chat"),
      messages: try count("SELECT count(DISTINCT m.ROWID) \(linked) \(isMessage)"),
      unreadChats: try count("SELECT count(DISTINCT j.chat_id) \(linked) \(isUnread)"),
      unreadMessages: try count("SELECT count(DISTINCT m.ROWID) \(linked) \(isUnread)"))
  }
  func metricCounts() throws -> MetricCounts {
    // Every chat link is checked before grouping, as in summary().
    let messages = try rows(
      """
      SELECT m.service, m.is_from_me, count(*), max(m.date) FROM message m
      WHERE \(isMessage) AND EXISTS (SELECT 1 FROM chat_message_join j WHERE j.message_id = m.ROWID)
      GROUP BY m.service, m.is_from_me ORDER BY m.service, m.is_from_me
      """
    ) {
      (
        count: MetricCounts.Messages(
          service: $0.requiredText(0), isFromMe: $0.boolean(1), count: $0.integer(2)),
        last: $0.date(3)
      )
    }
    return MetricCounts(
      summary: try summary(),
      chats: try rows(
        """
        SELECT c.style = \(ChatKind.directStyle) AS direct, c.service_name, count(*) FROM chat c
        GROUP BY direct, c.service_name ORDER BY direct DESC, c.service_name
        """
      ) {
        MetricCounts.Chats(
          kind: $0.boolean(0) ? .direct : .group, service: $0.requiredText(1),
          count: $0.integer(2))
      },
      messages: messages.map(\.count),
      attachments: try rows(
        """
        SELECT count(*) FROM attachment a WHERE a.hide_attachment = 0 AND EXISTS (
          SELECT 1 FROM message_attachment_join l
          JOIN chat_message_join j ON j.message_id = l.message_id
          WHERE l.attachment_id = a.ROWID)
        """
      ) { $0.integer(0) }.first ?? 0,
      handles: try rows("SELECT count(DISTINCT id) FROM handle") { $0.integer(0) }.first ?? 0,
      lastMessage: messages.compactMap(\.last).max())
  }
}

struct MetricCounts: Sendable {
  struct Chats: Sendable {
    let kind: ChatKind
    let service: String
    let count: Int
  }
  struct Messages: Sendable {
    let service: String
    let isFromMe: Bool
    let count: Int
  }
  let summary: MessagesSummary
  let chats: [Chats]
  let messages: [Messages]
  let attachments, handles: Int
  let lastMessage: Date?
}

extension SQLRow {
  // A handle's address and service in two adjacent columns.
  fileprivate func handle(_ column: Int32) -> HandleRecord? {
    text(column).map { HandleRecord(address: $0, service: requiredText(column + 1)) }
  }
}
