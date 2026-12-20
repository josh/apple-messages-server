import Foundation
import GraphQL

// Resolvers receive the Swift record their parent field returned.
func record<Source>(_ source: any Sendable, as _: Source.Type) throws -> Source {
  guard let value = source as? Source else {
    throw ServerError.internalError("Unexpected GraphQL source; expected \(Source.self)")
  }
  return value
}
func field<Source, Value: Sendable>(
  _ type: GraphQLOutputType, _ value: @escaping @Sendable (Source) throws -> Value,
  description: String? = nil
) -> GraphQLField {
  GraphQLField(
    type: type, description: description,
    resolve: { source, _, _, _ in try value(record(source, as: Source.self)) })
}
func requestContext(_ context: (any Sendable)?) throws -> GraphQLContext {
  guard let context = context as? GraphQLContext else {
    throw ServerError.internalError("Missing GraphQL request context")
  }
  return context
}
struct PageInfo: Sendable {
  let offset, limit: Int
  let hasNextPage, hasPreviousPage: Bool
}
struct GraphQLPage<Item: Sendable>: Sendable {
  let items: [Item]
  let totalCount: Int
  let pageInfo: PageInfo
  init(_ page: Page<Item>, _ request: PageRequest) {
    items = page.items
    totalCount = page.totalCount
    pageInfo = PageInfo(
      offset: request.offset, limit: request.limit,
      hasNextPage: request.offset + page.items.count < page.totalCount && !page.items.isEmpty,
      hasPreviousPage: request.offset > 0 && page.totalCount > 0)
  }
}
private func messagePage(args: Map, chatID: String? = nil) async throws
  -> GraphQLPage<MessageRecord>
{
  let arguments = try decodeInput(GraphQLMessageSearch.self, from: args)
  let request = try PageRequest(limit: arguments.limit, offset: arguments.offset)
  var search = arguments.search
  // Within a chat, a chatIds filter can only keep or exclude that chat.
  if let chatID { search.chatIDs = (search.chatIDs ?? [chatID]).filter { $0 == chatID } }
  return GraphQLPage(try await searchMessages(search, page: request), request)
}

// One cache per HTTP execution, so a page of messages from one chat reads that chat
// once. A Task caches failures as well as successes and coalesces concurrent resolvers.
actor GraphQLContext {
  private var chats: [String: Task<ChatRecord?, Error>] = [:]
  func chat(id: String) async throws -> ChatRecord? {
    let task = chats[id] ?? Task { try await readChats(ids: [id]).first }
    chats[id] = task
    return try await task.value
  }
}

func makeSchema() throws -> GraphQLSchema {
  func enumeration(_ name: String, _ values: [String], descriptions: [String: String] = [:])
    throws -> GraphQLEnumType
  {
    try GraphQLEnumType(
      name: name,
      values: GraphQLEnumValueMap(
        uniqueKeysWithValues: values.map {
          ($0, GraphQLEnumValue(value: .string($0), description: descriptions[$0]))
        }))
  }
  let id = GraphQLNonNull(GraphQLID)
  let int = GraphQLNonNull(GraphQLInt)
  let string = GraphQLNonNull(GraphQLString)
  let boolean = GraphQLNonNull(GraphQLBoolean)
  func list(_ type: any GraphQLNullableType) -> GraphQLList { GraphQLList(GraphQLNonNull(type)) }
  let dateTime = try GraphQLScalarType(
    name: "DateTime", description: "RFC 3339 timestamp with an explicit offset, serialized in UTC.",
    // Every output date comes from timestamp() and is already canonical UTC.
    serialize: { value in
      guard let text = value as? String else {
        throw ServerError.internalError("DateTime output is not a string")
      }
      return .string(text)
    },
    parseValue: { value in
      _ = try parseTimestamp(value.stringValue())
      return value
    },
    parseLiteral: { node in
      let value = try valueFromASTUntyped(valueAST: node)
      _ = try parseTimestamp(value.stringValue())
      return value
    })
  let chatKind = try enumeration(
    "ChatKind", ChatKind.allCases.map(\.rawValue),
    descriptions: ["DIRECT": "A chat with one other person.", "GROUP": "A group chat."])
  let reactionKind = try enumeration(
    "ReactionKind", ReactionKind.allCases.map(\.rawValue),
    descriptions: [
      "EMOJI": "Any other emoji, given in emoji.", "STICKER": "A sticker sent as a tapback.",
      "UNKNOWN": "A tapback this server does not know.",
    ])
  let direction = try enumeration(
    "SortDirection", SortDirection.allCases.map(\.rawValue),
    descriptions: ["ASC": "Smallest or earliest first.", "DESC": "Largest or latest first."])
  let chatSortField = try enumeration(
    "ChatSortField", ChatSortField.allCases.map(\.rawValue),
    descriptions: [
      "LAST_MESSAGE_DATE": "When the newest message was sent.",
      "UNREAD_COUNT": "The number of unread messages; ties put the newest chat first.",
    ])
  let messageSortField = try enumeration(
    "MessageSortField", MessageSortField.allCases.map(\.rawValue),
    descriptions: ["DATE": "When the message was sent."])

  // Filters, orders, and paging.
  func input(_ type: any GraphQLInputType, _ description: String) -> InputObjectField {
    InputObjectField(type: type, description: description)
  }
  func order(_ name: String, _ field: GraphQLEnumType) throws -> GraphQLInputObjectType {
    try GraphQLInputObjectType(
      name: name,
      fields: [
        "field": input(GraphQLNonNull(field), FieldDocs.Order.field),
        "direction": input(direction, FieldDocs.Order.direction),
      ])
  }
  func pageArgs(filter: GraphQLInputObjectType, order: GraphQLInputObjectType)
    -> GraphQLArgumentConfigMap
  {
    [
      "limit": GraphQLArgument(type: int, description: "From 1 through 100.", defaultValue: 50),
      "offset": GraphQLArgument(type: int, defaultValue: 0),
      "filter": GraphQLArgument(type: filter), "orderBy": GraphQLArgument(type: order),
    ]
  }
  typealias Chats = FieldDocs.ChatFilter
  typealias Messages = FieldDocs.MessageFilter
  let chatArgs = pageArgs(
    filter: try GraphQLInputObjectType(
      name: "ChatFilter",
      fields: [
        "query": input(GraphQLString, Chats.query),
        "kinds": input(list(chatKind), Chats.kinds),
        "services": input(list(GraphQLString), Chats.services),
        "participants": input(list(GraphQLString), Chats.participants),
        "unread": input(GraphQLBoolean, Chats.unread),
        "muted": input(GraphQLBoolean, Chats.muted),
        "activeFrom": input(GraphQLString, Chats.activeFrom),
        "activeBefore": input(GraphQLString, Chats.activeBefore),
      ]), order: try order("ChatOrder", chatSortField))
  let messageArgs = pageArgs(
    filter: try GraphQLInputObjectType(
      name: "MessageFilter",
      fields: [
        "query": input(GraphQLString, Messages.query),
        "chatIds": input(list(GraphQLID), Messages.chatIDs),
        "senders": input(list(GraphQLString), Messages.senders),
        "isFromMe": input(GraphQLBoolean, Messages.isFromMe),
        "unread": input(GraphQLBoolean, Messages.unread),
        "hasAttachments": input(GraphQLBoolean, Messages.hasAttachments),
        "from": input(GraphQLString, Messages.from),
        "before": input(GraphQLString, Messages.before),
      ]), order: try order("MessageOrder", messageSortField))
  let pageInfo = try GraphQLObjectType(
    name: "PageInfo",
    fields: [
      "offset": field(int, \PageInfo.offset), "limit": field(int, \PageInfo.limit),
      "hasNextPage": field(boolean, \PageInfo.hasNextPage),
      "hasPreviousPage": field(boolean, \PageInfo.hasPreviousPage),
    ])
  func pageType<Item: Sendable>(
    _ name: String, _ item: GraphQLObjectType, of _: Item.Type, items: String, totalCount: String
  ) throws -> GraphQLObjectType {
    try GraphQLObjectType(
      name: name,
      fields: [
        "items": field(
          GraphQLNonNull(list(item)), \GraphQLPage<Item>.items, description: items),
        "totalCount": field(int, \GraphQLPage<Item>.totalCount, description: totalCount),
        "pageInfo": field(GraphQLNonNull(pageInfo), \GraphQLPage<Item>.pageInfo),
      ])
  }

  // People.
  let contact = try GraphQLObjectType(
    name: "Contact", description: "A stored card in Contacts.",
    fields: [
      "id": field(id, \ContactRef.id, description: FieldDocs.Contact.id),
      "name": field(string, \ContactRef.name, description: FieldDocs.Contact.name),
    ])
  let handle = try GraphQLObjectType(
    name: "Handle", description: "An address that sends or receives messages.",
    fields: [
      "id": field(id, \HandleRecord.address, description: FieldDocs.Handle.id),
      "service": field(string, \HandleRecord.service, description: FieldDocs.Handle.service),
      "contact": GraphQLField(
        type: contact, description: FieldDocs.Handle.contact,
        resolve: { source, _, _, _ in
          let address = try record(source, as: HandleRecord.self).address
          return try await contacts(for: [address])[address]
        }),
    ])

  // Messages.
  let reaction = try GraphQLObjectType(
    name: "Reaction", description: "A tapback.",
    fields: [
      "kind": field(
        GraphQLNonNull(reactionKind), { (reaction: ReactionRecord) in reaction.kind.rawValue },
        description: FieldDocs.Reaction.kind),
      "emoji": field(
        GraphQLString, \ReactionRecord.emoji, description: FieldDocs.Reaction.emoji),
      "sender": field(handle, \ReactionRecord.sender, description: FieldDocs.Reaction.sender),
      "isFromMe": field(
        boolean, \ReactionRecord.isFromMe, description: FieldDocs.Reaction.isFromMe),
      "date": field(
        GraphQLNonNull(dateTime), { (reaction: ReactionRecord) in timestamp(reaction.date) },
        description: FieldDocs.Reaction.date),
    ])
  let attachment = try GraphQLObjectType(
    name: "Attachment", description: "A file sent with a message, described but not served.",
    fields: [
      "id": field(id, \AttachmentRecord.id, description: FieldDocs.Attachment.id),
      "name": field(
        GraphQLString, \AttachmentRecord.name, description: FieldDocs.Attachment.name),
      "mimeType": field(
        GraphQLString, \AttachmentRecord.mimeType, description: FieldDocs.Attachment.mimeType),
      // GraphQL's Int is 32 bits, and an attachment can pass 2 GiB.
      "size": field(
        GraphQLNonNull(GraphQLFloat), { (attachment: AttachmentRecord) in Double(attachment.size) },
        description: FieldDocs.Attachment.size),
      "isSticker": field(
        boolean, \AttachmentRecord.isSticker, description: FieldDocs.Attachment.isSticker),
    ])
  func date(_ value: KeyPath<MessageRecord, Date?> & Sendable, _ description: String)
    -> GraphQLField
  {
    field(
      dateTime, { (message: MessageRecord) in message[keyPath: value].map(timestamp) },
      description: description)
  }
  typealias Docs = FieldDocs.Message
  let message = try GraphQLObjectType(
    name: "Message", description: "One message. Tapbacks are its reactions, not messages.",
    fields: [
      "id": field(id, \MessageRecord.id, description: Docs.id),
      "sender": field(handle, \MessageRecord.sender, description: Docs.sender),
      "isFromMe": field(boolean, \MessageRecord.isFromMe, description: Docs.isFromMe),
      "text": field(GraphQLString, \MessageRecord.text, description: Docs.text),
      "subject": field(GraphQLString, \MessageRecord.subject, description: Docs.subject),
      "service": field(string, \MessageRecord.service, description: Docs.service),
      "date": field(
        GraphQLNonNull(dateTime), { (message: MessageRecord) in timestamp(message.date) },
        description: Docs.date),
      "dateRead": date(\.dateRead, Docs.dateRead),
      "dateDelivered": date(\.dateDelivered, Docs.dateDelivered),
      "dateEdited": date(\.dateEdited, Docs.dateEdited),
      "isRead": field(boolean, \MessageRecord.isRead, description: Docs.isRead),
      "isUnsent": field(boolean, \MessageRecord.isUnsent, description: Docs.isUnsent),
      "reactions": field(
        GraphQLNonNull(list(reaction)), \MessageRecord.reactions, description: Docs.reactions),
      "attachments": field(
        GraphQLNonNull(list(attachment)), \MessageRecord.attachments,
        description: Docs.attachments),
    ])
  let messagePageType = try pageType(
    "MessagePage", message, of: MessageRecord.self, items: FieldDocs.Pages.messages,
    totalCount: FieldDocs.Pages.messageTotal)

  let chat = try GraphQLObjectType(
    name: "Chat", description: "A conversation with one person or a group.",
    fields: [
      "id": field(id, \ChatRecord.id, description: FieldDocs.Chat.id),
      "kind": field(
        GraphQLNonNull(chatKind), { (chat: ChatRecord) in chat.kind.rawValue },
        description: FieldDocs.Chat.kind),
      "service": field(string, \ChatRecord.service, description: FieldDocs.Chat.service),
      "name": field(GraphQLString, \ChatRecord.name, description: FieldDocs.Chat.name),
      // Nullable, so that without Contacts access only the title fails.
      "title": GraphQLField(
        type: GraphQLString, description: FieldDocs.Chat.title,
        resolve: { source, _, _, _ in
          let chat = try record(source, as: ChatRecord.self)
          if let name = chat.name { return name }
          return chat.title(try await contacts(for: chat.participants.map(\.address)))
        }),
      "participants": field(
        GraphQLNonNull(list(handle)), \ChatRecord.participants,
        description: FieldDocs.Chat.participants),
      "unreadCount": field(int, \ChatRecord.unreadCount, description: FieldDocs.Chat.unreadCount),
      "muted": field(boolean, \ChatRecord.muted, description: FieldDocs.Chat.muted),
      "lastMessageDate": field(
        dateTime, { (chat: ChatRecord) in (chat.lastMessage?.date).map(timestamp) },
        description: FieldDocs.Chat.lastMessageDate),
      "lastMessage": field(
        message, \ChatRecord.lastMessage, description: FieldDocs.Chat.lastMessage),
      "messages": GraphQLField(
        type: messagePageType,
        description: "Messages in this chat, newest first unless ordered otherwise.",
        args: messageArgs,
        resolve: { source, args, _, _ in
          try await messagePage(args: args, chatID: record(source, as: ChatRecord.self).id)
        }),
    ])
  let chatPageType = try pageType(
    "ChatPage", chat, of: ChatRecord.self, items: FieldDocs.Pages.chats,
    totalCount: FieldDocs.Pages.chatTotal)
  // Links back from a message, added once both types exist.
  var messageLinks = try message.fields()
  messageLinks["chat"] = GraphQLField(
    type: chat, description: Docs.chat,
    resolve: { source, _, context, _ in
      let id = try record(source, as: MessageRecord.self).chatID
      return try await requestContext(context).chat(id: id)
    })
  messageLinks["replyTo"] = GraphQLField(
    type: message, description: Docs.replyTo,
    resolve: { source, _, _, _ in
      guard let id = try record(source, as: MessageRecord.self).replyToID else { return nil }
      return try await readMessage(id: id)
    })
  message.fields = { messageLinks }

  let summary = try GraphQLObjectType(
    name: "Summary", description: "Counts across the whole history.",
    fields: [
      "chats": field(int, \MessagesSummary.chats, description: FieldDocs.Summary.chats),
      "messages": field(int, \MessagesSummary.messages, description: FieldDocs.Summary.messages),
      "unreadChats": field(
        int, \MessagesSummary.unreadChats, description: FieldDocs.Summary.unreadChats),
      "unreadMessages": field(
        int, \MessagesSummary.unreadMessages, description: FieldDocs.Summary.unreadMessages),
    ])
  let chatPatch = try GraphQLInputObjectType(
    name: "ChatPatch", description: FieldDocs.ChatPatch.patch,
    fields: [
      "unread": input(GraphQLBoolean, FieldDocs.ChatPatch.unread),
      "muted": input(GraphQLBoolean, FieldDocs.ChatPatch.muted),
    ])
  let mutation = try GraphQLObjectType(
    name: "Mutation",
    fields: [
      "updateChat": GraphQLField(
        type: chat, description: FieldDocs.ChatPatch.update,
        args: [
          "id": GraphQLArgument(type: id),
          "patch": GraphQLArgument(type: GraphQLNonNull(chatPatch)),
        ],
        resolve: { _, args, _, _ in
          let update = try decodeInput(GraphQLPatchArguments<ChatPatch>.self, from: args)
          return try await updateChat(id: update.id, patch: update.patch)
        })
    ])
  let idArg: GraphQLArgumentConfigMap = ["id": GraphQLArgument(type: id)]
  return try GraphQLSchema(
    query: GraphQLObjectType(
      name: "Query",
      fields: [
        "chats": GraphQLField(
          type: chatPageType,
          description: "Chats, the most recently active first unless ordered otherwise.",
          args: chatArgs,
          resolve: { _, args, _, _ in
            let arguments = try decodeInput(GraphQLChatSearch.self, from: args)
            let request = try PageRequest(limit: arguments.limit, offset: arguments.offset)
            return GraphQLPage(try await searchChats(arguments.search, page: request), request)
          }),
        "chat": GraphQLField(
          type: chat, description: "Find a chat by its ID; null when missing.", args: idArg,
          resolve: { _, args, context, _ in
            let id = try decodeInput(GraphQLIDArguments.self, from: args).id
            return try await requestContext(context).chat(id: id)
          }),
        "messages": GraphQLField(
          type: messagePageType,
          description: "Messages in every chat, newest first unless ordered otherwise.",
          args: messageArgs, resolve: { _, args, _, _ in try await messagePage(args: args) }),
        "message": GraphQLField(
          type: message, description: "Find a message by its ID; null when missing.", args: idArg,
          resolve: { _, args, _, _ in
            try await readMessage(id: decodeInput(GraphQLIDArguments.self, from: args).id)
          }),
        "summary": GraphQLField(
          type: summary, description: "Counts across the whole history.",
          resolve: { _, _, _, _ in try await readSummary() }),
      ]), mutation: mutation)
}
