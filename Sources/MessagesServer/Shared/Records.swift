import Foundation

// Codes are the client contract. GraphQL reports them in extensions.code and
// MCP in the error payload; the message is a sentence for people.
enum ErrorCode: String, Encodable, Sendable {
  case invalidArgument = "INVALID_ARGUMENT"
  case forbidden = "FORBIDDEN"
  case notAuthorized = "NOT_AUTHORIZED"
  case notFound = "NOT_FOUND"
  case writeFailed = "WRITE_FAILED"
  case internalError = "INTERNAL"
}
struct ServerError: Error, CustomStringConvertible, Sendable {
  let code: ErrorCode
  let message: String
  var description: String { message }
  static func invalidArgument(_ message: String) -> Self {
    .init(code: .invalidArgument, message: message)
  }
  static func forbidden(_ message: String) -> Self { .init(code: .forbidden, message: message) }
  static func notAuthorized(_ message: String) -> Self {
    .init(code: .notAuthorized, message: message)
  }
  static func notFound(_ message: String) -> Self { .init(code: .notFound, message: message) }
  static func writeFailed(_ message: String) -> Self {
    .init(code: .writeFailed, message: message)
  }
  static func internalError(_ message: String) -> Self {
    .init(code: .internalError, message: message)
  }
}

enum ChatKind: String, CaseIterable, Codable, Sendable {
  case direct = "DIRECT"
  case group = "GROUP"

  // chat.style.
  static let directStyle = 45
  init(style: Int) { self = style == Self.directStyle ? .direct : .group }
}

// A phone number, email address, or short code on one service.
struct HandleRecord: Sendable {
  let address: String
  let service: String
}
// A stored card in Contacts that has the handle's phone number or email address.
struct ContactRef: Sendable {
  let id: String
  let name: String
}

struct ChatRecord: Sendable {
  let id: String
  let kind: ChatKind
  let service: String
  let name: String?
  // The address of a direct chat, or an opaque identifier for a group.
  let identifier: String
  let unreadCount: Int
  let muted: Bool
  var participants: [HandleRecord] = []
  var lastMessage: MessageRecord?
}

struct MessageRecord: Sendable {
  let id: String
  let chatID: String
  // nil for a message the user sent.
  let sender: HandleRecord?
  let isFromMe: Bool
  let text: String?
  let subject: String?
  let service: String
  let date: Date
  let dateRead, dateDelivered, dateEdited: Date?
  let isRead, isUnsent: Bool
  let replyToID: String?
  var reactions: [ReactionRecord] = []
  var attachments: [AttachmentRecord] = []
}

enum ReactionKind: String, CaseIterable, Encodable, Sendable {
  case love = "LOVE"
  case like = "LIKE"
  case dislike = "DISLIKE"
  case laugh = "LAUGH"
  case emphasize = "EMPHASIZE"
  case question = "QUESTION"
  case emoji = "EMOJI"
  case sticker = "STICKER"
  case unknown = "UNKNOWN"

  // message.associated_message_type, 2000 for the first case.
  init(type: Int) {
    let index = type - 2000
    self = Self.allCases.indices.contains(index) ? Self.allCases[index] : .unknown
  }
}
struct ReactionRecord: Sendable {
  let kind: ReactionKind
  // Set only for the EMOJI kind.
  let emoji: String?
  let sender: HandleRecord?
  let isFromMe: Bool
  let date: Date
}

struct AttachmentRecord: Encodable, Sendable {
  let id: String
  let name: String?
  let mimeType: String?
  let size: Int
  let isSticker: Bool
  enum CodingKeys: CodingKey { case id, name, mimeType, size, isSticker }
}

struct MessagesSummary: Encodable, Sendable {
  let chats, messages, unreadChats, unreadMessages: Int
  enum CodingKeys: CodingKey { case chats, messages, unreadChats, unreadMessages }
}

// One page of a search and how many items match in all.
struct Page<Item: Sendable>: Sendable {
  let items: [Item]
  let totalCount: Int
}
// A checked page request: limit is 1...100 and offset is not negative.
struct PageRequest: Sendable {
  let limit, offset: Int
  init(limit: Int, offset: Int) throws {
    guard (1...100).contains(limit), offset >= 0 else {
      throw ServerError.invalidArgument("limit must be 1...100 and offset must be nonnegative")
    }
    self.limit = limit
    self.offset = offset
  }
  func slice<Item>(_ items: [Item]) -> [Item] { Array(items.dropFirst(offset).prefix(limit)) }
}
