import Foundation
import MCP
import NIOHTTP1

private struct PageOutput<Item: Encodable>: Encodable {
  let items: [Item]
  let totalCount: Int
  let nextCursor, warning: String?
  enum CodingKeys: String, CodingKey { case items, totalCount, nextCursor, warning }
  // nextCursor is the next page's offset; the client keeps the criteria unchanged.
  init(_ items: [Item], totalCount: Int, page: PageRequest, warning: String?) {
    self.items = items
    self.totalCount = totalCount
    let end = page.offset + items.count
    nextCursor = end < totalCount && !items.isEmpty ? String(end) : nil
    self.warning = warning
  }
}
private struct ChatOutput: Encodable {
  let chat: MCPChat?
  let warning: String?
  enum CodingKeys: CodingKey { case chat, warning }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(chat, forKey: .chat)
    try c.encodeIfPresent(warning, forKey: .warning)
  }
}
private struct MessageOutput: Encodable {
  let message: MCPMessage?
  let warning: String?
  enum CodingKeys: CodingKey { case message, warning }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(message, forKey: .message)
    try c.encodeIfPresent(warning, forKey: .warning)
  }
}
private func describe(_ value: Value, _ text: String) -> Value {
  guard case .object(var object) = value else { return value }
  object["description"] = .string(text)
  return .object(object)
}
private func object(_ properties: [String: Value], required: [String] = []) -> Value {
  .object([
    "type": .string(JSONType.object.rawValue), "properties": .object(properties),
    "required": .array(required.map(Value.string)), "additionalProperties": false,
  ])
}
// An object schema whose property names are the coding keys of the type it describes,
// so the schema cannot name a field the encoder or decoder does not use.
private func schema<Key: CodingKey>(
  _: Key.Type, _ properties: KeyValuePairs<Key, Value>, required: [Key] = []
) -> Value {
  object(
    Dictionary(uniqueKeysWithValues: properties.map { ($0.key.stringValue, $0.value) }),
    required: required.map(\.stringValue))
}
// JSON Schema type names.
private enum JSONType: String { case object, array, string, integer, number, boolean, null }
// A value of one JSON type, with optional keywords such as minimum or default.
private func primitive(_ type: JSONType, _ keywords: [String: Value] = [:]) -> Value {
  .object(keywords.merging(["type": .string(type.rawValue)]) { _, type in type })
}
private func array(_ item: Value) -> Value {
  .object(["type": .string(JSONType.array.rawValue), "items": item])
}
private func enumeration(_ values: [String]) -> Value {
  primitive(.string, ["enum": .array(values.map(Value.string))])
}
private func nullable(_ value: Value) -> Value {
  .object(["anyOf": .array([value, primitive(.null)])])
}
private func toolsCatalog() -> [Tool] {
  let integer = primitive(.integer)
  let string = primitive(.string)
  let boolean = primitive(.boolean)
  let limit = describe(
    primitive(.integer, ["minimum": 1, "maximum": 100, "default": 50]),
    "Maximum items in the page, from 1 through 100; defaults to 50.")
  let cursor = describe(
    string, "nextCursor from the previous page; omit for the first page.")
  let warning = describe(
    string, "Why names are missing from this result; omitted when they are not.")
  func page<Item: Encodable>(_: Item.Type, _ item: Value, _ items: String, _ totalCount: String)
    -> Value
  {
    schema(
      PageOutput<Item>.CodingKeys.self,
      [
        .items: describe(array(item), items),
        .totalCount: describe(integer, totalCount),
        .nextCursor: describe(string, "Cursor for the next page; omitted on the last page."),
        .warning: warning,
      ], required: [.items, .totalCount])
  }
  func byID(_ noun: String) -> Value {
    schema(
      IDArguments.CodingKeys.self,
      [.id: describe(string, "Unique identifier of the \(noun).")], required: [.id])
  }
  func search(filter: Value, sortFields: [String]) -> Value {
    schema(
      SearchKeys.self,
      [
        .filter: describe(filter, "Criteria to match; they intersect."),
        .orderBy: schema(
          OrderArguments<ChatSortField>.CodingKeys.self,
          [
            .field: describe(enumeration(sortFields), FieldDocs.Order.field),
            .direction: describe(
              enumeration(SortDirection.allCases.map(\.rawValue)), FieldDocs.Order.direction),
          ], required: [.field]),
        .limit: limit, .cursor: cursor,
      ])
  }
  let handle = schema(
    MCPHandle.CodingKeys.self,
    [
      .id: describe(string, FieldDocs.Handle.id),
      .service: describe(string, FieldDocs.Handle.service),
      .name: describe(string, FieldDocs.Handle.name),
      .contactId: describe(string, FieldDocs.Handle.contactID),
    ], required: [.id, .service])
  let reaction = schema(
    MCPReaction.CodingKeys.self,
    [
      .kind: describe(
        enumeration(ReactionKind.allCases.map(\.rawValue)), FieldDocs.Reaction.kind),
      .emoji: describe(string, FieldDocs.Reaction.emoji),
      .sender: describe(handle, FieldDocs.Reaction.sender),
      .isFromMe: describe(boolean, FieldDocs.Reaction.isFromMe),
      .date: describe(string, FieldDocs.Reaction.date),
    ], required: [.kind, .isFromMe, .date])
  let attachment = schema(
    AttachmentRecord.CodingKeys.self,
    [
      .id: describe(string, FieldDocs.Attachment.id),
      .name: describe(string, FieldDocs.Attachment.name),
      .mimeType: describe(string, FieldDocs.Attachment.mimeType),
      .size: describe(integer, FieldDocs.Attachment.size),
      .isSticker: describe(boolean, FieldDocs.Attachment.isSticker),
    ], required: [.id, .size, .isSticker])
  let message = schema(
    MCPMessage.CodingKeys.self,
    [
      .id: describe(string, FieldDocs.Message.id),
      .chatId: describe(string, FieldDocs.Message.chatID),
      .chatTitle: describe(string, FieldDocs.Message.chatTitle),
      .sender: describe(handle, FieldDocs.Message.sender),
      .isFromMe: describe(boolean, FieldDocs.Message.isFromMe),
      .text: describe(string, FieldDocs.Message.text),
      .subject: describe(string, FieldDocs.Message.subject),
      .service: describe(string, FieldDocs.Message.service),
      .date: describe(string, FieldDocs.Message.date),
      .dateRead: describe(string, FieldDocs.Message.dateRead),
      .dateDelivered: describe(string, FieldDocs.Message.dateDelivered),
      .dateEdited: describe(string, FieldDocs.Message.dateEdited),
      .isRead: describe(boolean, FieldDocs.Message.isRead),
      .isUnsent: describe(
        boolean, "\(FieldDocs.Message.isUnsent) Omitted when the sender did not."),
      .replyToId: describe(string, FieldDocs.Message.replyToID),
      .reactions: describe(
        array(reaction), "\(FieldDocs.Message.reactions) Omitted when there are none."),
      .attachments: describe(
        array(attachment), "\(FieldDocs.Message.attachments) Omitted when there are none."),
    ], required: [.id, .chatId, .isFromMe, .service, .date, .isRead])
  let chat = schema(
    MCPChat.CodingKeys.self,
    [
      .id: describe(string, FieldDocs.Chat.id),
      .kind: describe(enumeration(ChatKind.allCases.map(\.rawValue)), FieldDocs.Chat.kind),
      .service: describe(string, FieldDocs.Chat.service),
      .title: describe(string, FieldDocs.Chat.title),
      .name: describe(string, FieldDocs.Chat.name),
      .participants: describe(array(handle), FieldDocs.Chat.participants),
      .unreadCount: describe(integer, FieldDocs.Chat.unreadCount),
      .muted: describe(boolean, FieldDocs.Chat.muted),
      .lastMessage: describe(message, FieldDocs.Chat.lastMessage),
    ], required: [.id, .kind, .service, .title, .participants, .unreadCount, .muted])
  let chatFilter = schema(
    ChatSearchArguments.Filter.CodingKeys.self,
    [
      .query: describe(string, FieldDocs.ChatFilter.query),
      .kinds: describe(
        array(enumeration(ChatKind.allCases.map(\.rawValue))), FieldDocs.ChatFilter.kinds),
      .services: describe(array(string), FieldDocs.ChatFilter.services),
      .participants: describe(array(string), FieldDocs.ChatFilter.participants),
      .unread: describe(boolean, FieldDocs.ChatFilter.unread),
      .muted: describe(boolean, FieldDocs.ChatFilter.muted),
      .activeFrom: describe(string, FieldDocs.ChatFilter.activeFrom),
      .activeBefore: describe(string, FieldDocs.ChatFilter.activeBefore),
    ])
  let messageFilter = schema(
    MessageSearchArguments.Filter.CodingKeys.self,
    [
      .query: describe(string, FieldDocs.MessageFilter.query),
      .chatIds: describe(array(string), FieldDocs.MessageFilter.chatIDs),
      .senders: describe(array(string), FieldDocs.MessageFilter.senders),
      .isFromMe: describe(boolean, FieldDocs.MessageFilter.isFromMe),
      .unread: describe(boolean, FieldDocs.MessageFilter.unread),
      .hasAttachments: describe(boolean, FieldDocs.MessageFilter.hasAttachments),
      .from: describe(string, FieldDocs.MessageFilter.from),
      .before: describe(string, FieldDocs.MessageFilter.before),
    ])
  let annotations = Tool.Annotations(
    readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)
  let notes =
    "Filters intersect; empty arrays match nothing. Cursor is the next page offset; keep the criteria and limit unchanged across pages. Reading marks nothing as read."
  return [
    Tool(
      name: ToolName.chatsSearch.rawValue,
      description:
        "Read Messages chats with their participants and newest message, the most recently active first unless orderBy says otherwise. Use it to find a person's or group's chat, or chats with unread messages. \(notes)",
      inputSchema: search(
        filter: chatFilter, sortFields: ChatSortField.allCases.map(\.rawValue)),
      annotations: annotations,
      outputSchema: page(
        MCPChat.self, chat, FieldDocs.Pages.chats, FieldDocs.Pages.chatTotal)),
    Tool(
      name: ToolName.chatsGet.rawValue,
      description:
        "Read one chat by ID; returns null when absent. For its messages, use messages_search with chatIds.",
      inputSchema: byID("chat"), annotations: annotations,
      outputSchema: schema(
        ChatOutput.CodingKeys.self,
        [
          .chat: describe(nullable(chat), "The chat, or null when absent."), .warning: warning,
        ], required: [.chat])),
    Tool(
      name: ToolName.chatsUpdate.rawValue, description: FieldDocs.ChatPatch.update,
      inputSchema: schema(
        PatchArguments<ChatPatch>.CodingKeys.self,
        [
          .id: describe(string, "Unique identifier of the chat."),
          .patch: describe(
            schema(
              ChatPatch.CodingKeys.self,
              [
                .unread: describe(boolean, FieldDocs.ChatPatch.unread),
                .muted: describe(boolean, FieldDocs.ChatPatch.muted),
              ]),
            FieldDocs.ChatPatch.patch),
        ], required: [.id, .patch]),
      annotations: .init(
        readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: true),
      outputSchema: schema(
        ChatOutput.CodingKeys.self,
        [.chat: describe(chat, "The chat as Messages now has it."), .warning: warning],
        required: [.chat])),
    Tool(
      name: ToolName.messagesSearch.rawValue,
      description:
        "Read messages in every chat or the ones in chatIds, newest first unless orderBy says otherwise. Tapbacks are listed as reactions on their message. \(notes)",
      inputSchema: search(
        filter: messageFilter, sortFields: MessageSortField.allCases.map(\.rawValue)),
      annotations: annotations,
      outputSchema: page(
        MCPMessage.self, message, FieldDocs.Pages.messages, FieldDocs.Pages.messageTotal)),
    Tool(
      name: ToolName.messagesGet.rawValue,
      description: "Read one message by ID; returns null when absent.",
      inputSchema: byID("message"), annotations: annotations,
      outputSchema: schema(
        MessageOutput.CodingKeys.self,
        [
          .message: describe(nullable(message), "The message, or null when absent."),
          .warning: warning,
        ], required: [.message])),
    Tool(
      name: ToolName.messagesSummary.rawValue,
      description: "Count the chats and messages in the history, and the unread ones.",
      inputSchema: object([:]), annotations: annotations,
      outputSchema: schema(
        MessagesSummary.CodingKeys.self,
        [
          .chats: describe(integer, FieldDocs.Summary.chats),
          .messages: describe(integer, FieldDocs.Summary.messages),
          .unreadChats: describe(integer, FieldDocs.Summary.unreadChats),
          .unreadMessages: describe(integer, FieldDocs.Summary.unreadMessages),
        ], required: [.chats, .messages, .unreadChats, .unreadMessages])),
  ]
}
// MCP inputs omit optional values; an explicit null anywhere is invalid.
private func rejectNulls(_ value: Value) throws {
  switch value {
  case .null: throw ServerError.invalidArgument("Omit optional MCP inputs instead of sending null")
  case .object(let object): for value in object.values { try rejectNulls(value) }
  case .array(let array): for value in array { try rejectNulls(value) }
  default: break
  }
}
private func result<T: Encodable>(_ value: T) throws -> CallTool.Result {
  let bytes = try JSONEncoder().encode(value)
  return try .init(
    content: [.text(String(decoding: bytes, as: UTF8.self))],
    structuredContent: try JSONDecoder().decode(Value.self, from: bytes), isError: false)
}
// Tool names are the MCP contract; the catalog and dispatch both use these cases.
enum ToolName: String {
  case chatsGet = "chats_get"
  case chatsSearch = "chats_search"
  case chatsUpdate = "chats_update"
  case messagesGet = "messages_get"
  case messagesSearch = "messages_search"
  case messagesSummary = "messages_summary"
}
private func callTool(_ tool: ToolName, _ params: CallTool.Parameters) async throws
  -> CallTool.Result
{
  let args = params.arguments ?? [:]
  try rejectNulls(.object(args))
  func arguments<T: Decodable>(_ type: T.Type) throws -> T { try decodeInput(type, from: args) }
  switch tool {
  case .chatsSearch:
    let request = try arguments(ChatSearchArguments.self)
    let found = try await searchChats(request.search, page: request.page)
    let names = try await NameLookup(for: found.items)
    return try result(
      PageOutput(
        found.items.map { MCPChat($0, names) }, totalCount: found.totalCount, page: request.page,
        warning: names.warning))
  case .chatsGet:
    let chats = try await readChats(ids: [arguments(IDArguments.self).id])
    let names = try await NameLookup(for: chats)
    return try result(
      ChatOutput(chat: chats.first.map { MCPChat($0, names) }, warning: names.warning))
  case .chatsUpdate:
    let update = try arguments(PatchArguments<ChatPatch>.self)
    let chat = try await updateChat(id: update.id, patch: update.patch)
    let names = try await NameLookup(for: [chat])
    return try result(ChatOutput(chat: MCPChat(chat, names), warning: names.warning))
  case .messagesSearch:
    let request = try arguments(MessageSearchArguments.self)
    let found = try await searchMessages(request.search, page: request.page)
    let (items, names) = try await mcpMessages(found.items)
    return try result(
      PageOutput(
        items, totalCount: found.totalCount, page: request.page, warning: names.warning))
  case .messagesGet:
    let message = try await readMessage(id: arguments(IDArguments.self).id)
    let (items, names) = try await mcpMessages(message.map { [$0] } ?? [])
    return try result(MessageOutput(message: items.first, warning: names.warning))
  case .messagesSummary:
    guard args.isEmpty else { throw ServerError.invalidArgument("Unknown input field") }
    return try result(await readSummary())
  }
}
private let tools = toolsCatalog()
// A tool without readOnlyHint requires write access.
private let readOnlyTools = Set(tools.filter { $0.annotations.readOnlyHint == true }.map(\.name))

func mcpToolsJSON() throws -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  return String(decoding: try encoder.encode(ListTools.Result(tools: tools)), as: UTF8.self)
}

// Tool errors are JSON like successful results, with the code clients act on.
private struct ToolError: Encodable {
  struct Body: Encodable {
    let code: ErrorCode
    let message: String
  }
  let error: Body
}
private func errorText(_ error: Error) -> String {
  let server = error as? ServerError
  let payload = ToolError(
    error: .init(
      code: server?.code ?? .internalError, message: server?.message ?? String(describing: error)))
  // Sorted keys put code before message; JSONEncoder does not keep declaration order.
  let encoder = JSONEncoder()
  encoder.outputFormatting = .sortedKeys
  // A code and a message are plain strings, which always encode.
  return String(decoding: try! encoder.encode(payload), as: UTF8.self)
}

// The JSON-RPC method of a request body, for logging.
private func jsonRPCMethod(_ body: Data) -> String {
  switch try? JSONDecoder().decode(RPCEnvelope.self, from: body) {
  case .message(let method?, _): method
  case .batch: "batch"
  default: "unknown"
  }
}
// The JSON-RPC envelope fields the server logs; params and results stay undecoded.
private enum RPCEnvelope: Decodable {
  case message(method: String?, hasError: Bool)
  case batch
  enum CodingKeys: String, CodingKey { case method, error }
  init(from decoder: Decoder) throws {
    guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
      _ = try decoder.unkeyedContainer()
      self = .batch
      return
    }
    self = .message(
      method: try? c.decode(String.self, forKey: .method), hasError: c.contains(.error))
  }
}

// Records the tool outcome so the logger need not reparse large result bodies.
private final class ToolOutcome: @unchecked Sendable {
  var ran = false
  var failed = false
}
@Sendable func handleMCP(
  method: HTTPMethod, headers: [String: String], body: Data,
  access: Capabilities.Access
) async throws -> ServiceResponse {
  let outcome = ToolOutcome()
  // Each HTTP request has isolated SDK protocol state, permitting independent clients.
  // The HTTP listener enforces Origin policy for all endpoints.
  let transport = StatelessHTTPServerTransport(
    validators: [
      AcceptHeaderValidator(mode: .requiresJSON),
      ContentTypeValidator(),
      ProtocolVersionValidator(),
    ])
  let server = Server(
    name: "apple-messages-server", version: "0.1.0",
    capabilities: .init(tools: .init(listChanged: false)))
  await server.setHandler(for: ListTools.self) { params, _ in
    guard params.cursor == nil else { throw MCPError.invalidParams("Tool catalog has no cursor") }
    outcome.ran = true
    return .init(tools: tools)
  }
  await server.setHandler(for: CallTool.self) { params, _ in
    guard let tool = ToolName(rawValue: params.name) else {
      throw MCPError.invalidParams("Unknown tool")
    }
    outcome.ran = true
    guard access == .write || (access == .read && readOnlyTools.contains(params.name)) else {
      outcome.failed = true
      return .init(
        content: [
          .text("Forbidden: MCP write access required")
        ], isError: true)
    }
    do { return try await callTool(tool, params) } catch {
      outcome.failed = true
      return .init(
        content: [.text(errorText(error))], isError: true)
    }
  }
  do { try await server.start(transport: transport) } catch {
    await server.stop()
    throw error
  }
  let response = await transport.handleRequest(
    .init(method: method.rawValue, headers: headers, body: body, path: Route.mcp.rawValue))
  await server.stop()
  let responseBody = response.bodyData ?? Data()
  var failure: Failure? = outcome.failed ? .mcpTool : nil
  // Protocol replies (no tool or catalog handler ran) report errors in the JSON-RPC body.
  if !outcome.ran,
    case .message(_, hasError: true)? = try? JSONDecoder().decode(
      RPCEnvelope.self, from: responseBody)
  {
    failure = .mcpProtocol
  }
  var headers = HTTPHeaders(response.headers.map { ($0.key, $0.value) })
  if !headers.contains(name: "Content-Type") {
    headers.add(name: "Content-Type", value: "application/json")
  }
  return ServiceResponse(
    status: .init(statusCode: response.statusCode), headers: headers, body: responseBody,
    failure: failure,
    logMetadata: method == .POST ? ["rpc": jsonRPCMethod(body)] : [:])
}
