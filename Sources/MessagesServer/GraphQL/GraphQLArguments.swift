import Foundation

// Typed collection arguments. GraphQL has already checked their types and filled
// defaults; decoding gives resolvers named fields instead of map lookups.

struct GraphQLChatSearch: Decodable {
  let filter: Filter?
  let orderBy: Order?
  let limit, offset: Int

  struct Filter: Decodable {
    let query: String?
    let kinds: [ChatKind]?
    let services, participants: [String]?
    let unread, muted: Bool?
    let activeFrom, activeBefore: String?
  }
  struct Order: Decodable {
    let field: ChatSortField
    let direction: SortDirection?
  }

  var search: ChatSearch {
    var search = ChatSearch()
    if let filter {
      search.query = filter.query
      search.kinds = filter.kinds
      search.services = filter.services
      search.participants = filter.participants
      search.unread = filter.unread
      search.muted = filter.muted
      search.activeFrom = filter.activeFrom
      search.activeBefore = filter.activeBefore
    }
    if let orderBy {
      search.order = orderBy.field
      search.direction = orderBy.direction ?? .ascending
    }
    return search
  }
}

struct GraphQLMessageSearch: Decodable {
  let filter: Filter?
  let orderBy: Order?
  let limit, offset: Int

  struct Filter: Decodable {
    let query: String?
    let chatIds, senders: [String]?
    let isFromMe, unread, hasAttachments: Bool?
    let from, before: String?
  }
  struct Order: Decodable {
    let field: MessageSortField
    let direction: SortDirection?
  }

  var search: MessageSearch {
    var search = MessageSearch()
    if let filter {
      search.query = filter.query
      search.chatIDs = filter.chatIds
      search.senders = filter.senders
      search.isFromMe = filter.isFromMe
      search.unread = filter.unread
      search.hasAttachments = filter.hasAttachments
      search.from = filter.from
      search.before = filter.before
    }
    if let orderBy { search.direction = orderBy.direction ?? .ascending }
    return search
  }
}

struct GraphQLPatchArguments<Patch: Decodable>: Decodable {
  let id: String
  let patch: Patch
}

struct GraphQLIDArguments: Decodable {
  let id: String
}
