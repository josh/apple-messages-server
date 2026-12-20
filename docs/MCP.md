# MCP

`POST /mcp` accepts one JSON-RPC 2.0 message using protocol `2025-11-25`.
Supports `initialize`, `ping`, `tools/list`, `tools/call`, and accepted notifications
(HTTP 202). GET returns 405. Stateless: no session header, SSE stream, server
requests, or resumability.

Send `Content-Type: application/json`, `Accept: application/json, text/event-stream`,
and, after initialization, `MCP-Protocol-Version: 2025-11-25`.

```sh
curl --unix-socket /path/to/server.sock http://localhost/mcp \
  -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"example","version":"1"}}}'
```

`tools/list` returns current descriptions and input/output schemas; the
[catalog](mcp-tools.json) is an export. Annotations do not grant permission.
The server requires `rw` for any tool without `readOnlyHint: true`.

## Tools

| Tool               | Returns                                                         |
| ------------------ | --------------------------------------------------------------- |
| `chats_search`     | Chats with their participants, unread count, and newest message |
| `chats_get`        | One chat                                                        |
| `chats_update`     | The chat, after marking it read or unread or hiding alerts      |
| `messages_search`  | Messages with their reactions and attachments                   |
| `messages_get`     | One message                                                     |
| `messages_summary` | Counts across the history                                       |

Only `chats_update` changes anything or opens Messages; see [Read state](READSTATE.md)
and [Hide Alerts](ALERTS.md).

To read a conversation, find its chat with `chats_search`, then pass its ID to
`messages_search` in `chatIds`.

Results include the contact name of each address and the title of each chat. Without
Contacts access they carry addresses instead and a `warning` that says why; only a
`chats_search` with `query` fails, because it searches those names. The filters follow
the [GraphQL rules](GRAPHQL.md#reads).

## Inputs and results

Reject unknown argument fields and explicit null anywhere in tool arguments,
including nested values; omit optional inputs instead. Pagination cursors are
decimal offsets, not snapshots: keep filters, ordering, and limit unchanged, and
expect concurrent changes to affect later pages.

Absent values and empty `reactions` and `attachments` are omitted. A missing item is
null in `*_get` results; a missing chat in `chats_update` is `NOT_FOUND`.

Successful calls return `structuredContent` and matching JSON text. Tool failures
set `isError: true` and omit `structuredContent`. Application errors return JSON
text shaped as `{"error":{"code":"...","message":"..."}}`; permission denials
return plain text. See [error codes](SERVER.md#errors).
Unknown tools and protocol/dispatch failures use JSON-RPC errors instead of tool
results. A successful HTTP response alone does not establish tool success.
