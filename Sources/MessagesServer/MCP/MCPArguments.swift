import Foundation

// Typed tool arguments. Each rejects keys its tool does not declare. MCP rejects
// explicit nulls before decoding, so optional fields are plain optionals.

struct IDArguments: Decodable {
  let id: String
  enum CodingKeys: String, CodingKey, CaseIterable { case id }
  init(from decoder: Decoder) throws {
    id = try decoder.inputContainer(keyedBy: CodingKeys.self).decode(String.self, forKey: .id)
    guard !id.isEmpty else { throw ServerError.invalidArgument("id required") }
  }
}

struct PatchArguments<Patch: Decodable>: Decodable {
  let id: String
  let patch: Patch
  enum CodingKeys: String, CodingKey, CaseIterable { case id, patch }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    guard !id.isEmpty else { throw ServerError.invalidArgument("id required") }
    patch = try c.decode(Patch.self, forKey: .patch)
  }
}

struct OrderArguments<Field: Decodable>: Decodable {
  let field: Field
  let direction: SortDirection
  enum CodingKeys: String, CodingKey, CaseIterable { case field, direction }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
    field = try c.decode(Field.self, forKey: .field)
    direction = try c.decodeIfPresent(SortDirection.self, forKey: .direction) ?? .ascending
  }
}

enum SearchKeys: String, CodingKey, CaseIterable { case filter, orderBy, limit, cursor }
// The page a search asks for. A cursor is the offset nextCursor gave.
private func pageRequest(_ c: KeyedDecodingContainer<SearchKeys>) throws -> PageRequest {
  let offset =
    try c.decodeIfPresent(String.self, forKey: .cursor).map { token in
      guard let value = Int(token), value >= 0 else {
        throw ServerError.invalidArgument(
          "cursor must be a nextCursor string from the previous response. Omit cursor for the first page."
        )
      }
      return value
    } ?? 0
  return try PageRequest(limit: c.decodeIfPresent(Int.self, forKey: .limit) ?? 50, offset: offset)
}

struct ChatSearchArguments: Decodable {
  let search: ChatSearch
  let page: PageRequest

  struct Filter: Decodable {
    var search = ChatSearch()
    enum CodingKeys: String, CodingKey, CaseIterable {
      case query, kinds, services, participants, unread, muted, activeFrom, activeBefore
    }
    init(from decoder: Decoder) throws {
      let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
      search.query = try c.decodeIfPresent(String.self, forKey: .query)
      search.kinds = try c.decodeIfPresent([ChatKind].self, forKey: .kinds)
      search.services = try c.decodeIfPresent([String].self, forKey: .services)
      search.participants = try c.decodeIfPresent([String].self, forKey: .participants)
      search.unread = try c.decodeIfPresent(Bool.self, forKey: .unread)
      search.muted = try c.decodeIfPresent(Bool.self, forKey: .muted)
      search.activeFrom = try c.decodeIfPresent(String.self, forKey: .activeFrom)
      search.activeBefore = try c.decodeIfPresent(String.self, forKey: .activeBefore)
    }
  }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: SearchKeys.self)
    var search = try c.decodeIfPresent(Filter.self, forKey: .filter)?.search ?? ChatSearch()
    if let order = try c.decodeIfPresent(OrderArguments<ChatSortField>.self, forKey: .orderBy) {
      search.order = order.field
      search.direction = order.direction
    }
    self.search = search
    page = try pageRequest(c)
  }
}

struct MessageSearchArguments: Decodable {
  let search: MessageSearch
  let page: PageRequest

  struct Filter: Decodable {
    var search = MessageSearch()
    enum CodingKeys: String, CodingKey, CaseIterable {
      case query, chatIds, senders, isFromMe, unread, hasAttachments, from, before
    }
    init(from decoder: Decoder) throws {
      let c = try decoder.inputContainer(keyedBy: CodingKeys.self)
      search.query = try c.decodeIfPresent(String.self, forKey: .query)
      search.chatIDs = try c.decodeIfPresent([String].self, forKey: .chatIds)
      search.senders = try c.decodeIfPresent([String].self, forKey: .senders)
      search.isFromMe = try c.decodeIfPresent(Bool.self, forKey: .isFromMe)
      search.unread = try c.decodeIfPresent(Bool.self, forKey: .unread)
      search.hasAttachments = try c.decodeIfPresent(Bool.self, forKey: .hasAttachments)
      search.from = try c.decodeIfPresent(String.self, forKey: .from)
      search.before = try c.decodeIfPresent(String.self, forKey: .before)
    }
  }
  init(from decoder: Decoder) throws {
    let c = try decoder.inputContainer(keyedBy: SearchKeys.self)
    var search = try c.decodeIfPresent(Filter.self, forKey: .filter)?.search ?? MessageSearch()
    if let order = try c.decodeIfPresent(OrderArguments<MessageSortField>.self, forKey: .orderBy) {
      search.direction = order.direction
    }
    self.search = search
    page = try pageRequest(c)
  }
}
