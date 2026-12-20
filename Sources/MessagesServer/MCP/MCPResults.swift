import Foundation

// Records as MCP returns them: names are filled in, so a result reads without a second
// call, and absent values and empty lists are omitted to keep it short.

// The names a result needs, looked up once. Without Contacts access the result falls
// back to addresses, and `warning` says so.
struct NameLookup: Sendable {
  var contacts: [String: ContactRef] = [:]
  var warning: String?

  init(for chats: [ChatRecord], _ messages: [MessageRecord] = []) async throws {
    let messages = messages + chats.compactMap(\.lastMessage)
    let handles =
      chats.flatMap(\.participants) + messages.compactMap(\.sender)
      + messages.flatMap { $0.reactions.compactMap(\.sender) }
    guard !handles.isEmpty else { return }
    do {
      contacts = try await MessagesServer.contacts(for: handles.map(\.address))
    } catch let error as ServerError where error.code == .notAuthorized {
      warning = "Names are missing: \(error.message)"
    }
  }
}

struct MCPHandle: Encodable {
  let id, service: String
  let name, contactId: String?
  enum CodingKeys: CodingKey { case id, service, name, contactId }
  init(_ handle: HandleRecord, _ names: NameLookup) {
    id = handle.address
    service = handle.service
    let contact = names.contacts[handle.address]
    name = contact?.name
    contactId = contact?.id
  }
}

struct MCPReaction: Encodable {
  let kind: ReactionKind
  let emoji: String?
  let sender: MCPHandle?
  let isFromMe: Bool
  let date: String
  enum CodingKeys: CodingKey { case kind, emoji, sender, isFromMe, date }
  init(_ reaction: ReactionRecord, _ names: NameLookup) {
    kind = reaction.kind
    emoji = reaction.emoji
    sender = reaction.sender.map { MCPHandle($0, names) }
    isFromMe = reaction.isFromMe
    date = timestamp(reaction.date)
  }
}

struct MCPMessage: Encodable {
  let id, chatId: String
  // Left out of a chat's own last message, which is already inside its chat.
  let chatTitle: String?
  let sender: MCPHandle?
  let isFromMe: Bool
  let text, subject: String?
  let service, date: String
  let dateRead, dateDelivered, dateEdited: String?
  let isRead: Bool
  let isUnsent: Bool?
  let replyToId: String?
  let reactions: [MCPReaction]?
  let attachments: [AttachmentRecord]?
  enum CodingKeys: CodingKey {
    case id, chatId, chatTitle, sender, isFromMe, text, subject, service, date, dateRead
    case dateDelivered, dateEdited, isRead, isUnsent, replyToId, reactions, attachments
  }
  init(_ message: MessageRecord, chatTitle: String? = nil, _ names: NameLookup) {
    id = message.id
    chatId = message.chatID
    self.chatTitle = chatTitle
    sender = message.sender.map { MCPHandle($0, names) }
    isFromMe = message.isFromMe
    text = message.text
    subject = message.subject
    service = message.service
    date = timestamp(message.date)
    dateRead = message.dateRead.map(timestamp)
    dateDelivered = message.dateDelivered.map(timestamp)
    dateEdited = message.dateEdited.map(timestamp)
    isRead = message.isRead
    isUnsent = message.isUnsent ? true : nil
    replyToId = message.replyToID
    reactions =
      message.reactions.isEmpty ? nil : message.reactions.map { MCPReaction($0, names) }
    attachments = message.attachments.isEmpty ? nil : message.attachments
  }
}

struct MCPChat: Encodable {
  let id: String
  let kind: ChatKind
  let service, title: String
  let name: String?
  let participants: [MCPHandle]
  let unreadCount: Int
  let muted: Bool
  let lastMessage: MCPMessage?
  enum CodingKeys: CodingKey {
    case id, kind, service, title, name, participants, unreadCount, muted, lastMessage
  }
  init(_ chat: ChatRecord, _ names: NameLookup) {
    id = chat.id
    kind = chat.kind
    service = chat.service
    title = chat.title(names.contacts)
    name = chat.name
    participants = chat.participants.map { MCPHandle($0, names) }
    unreadCount = chat.unreadCount
    muted = chat.muted
    lastMessage = chat.lastMessage.map { MCPMessage($0, names) }
  }
}

// Messages with the titles of the chats they belong to.
func mcpMessages(_ messages: [MessageRecord]) async throws -> (items: [MCPMessage], NameLookup) {
  let chats = try await readChats(ids: Array(Set(messages.map(\.chatID))))
  let names = try await NameLookup(for: chats, messages)
  let titles = Dictionary(
    chats.map { ($0.id, $0.title(names.contacts)) }, uniquingKeysWith: { first, _ in first })
  return (messages.map { MCPMessage($0, chatTitle: titles[$0.chatID], names) }, names)
}
