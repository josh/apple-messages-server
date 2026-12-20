# GraphQL

`POST /graphql`. The [schema](messages.graphql) documents types, fields, inputs, and
validation. No subscriptions.

```sh
curl --unix-socket /path/to/server.sock http://localhost/graphql \
  -H 'Content-Type: application/json' \
  --data '{"query":"{ chats(limit: 10, filter: {unread: true}) { totalCount items { id title unreadCount lastMessage { text } } } }"}'
```

The endpoint follows [GraphQL over HTTP](https://http-spec.graphql.org/September2026/).
Responses use `application/graphql-response+json` when Accept allows it or is absent,
else `application/json` on 2xx; Accept without either returns 406.

Null `variables`/`operationName` mean absent. Request errors carry no `data`: a body
that is not JSON or a document that does not parse returns 400; a malformed envelope,
failed validation, an ambiguous operation, or variables that do not coerce return 422.
Other methods return 405 with `Allow: POST`. A read-only grant permits only the
selected query operation; mutations require write access (403). Execution errors use
HTTP 200 with `data` and `errors`; clients must inspect the body.

## Reads

Every field comes from the Messages database, except `Handle.contact` and
`Chat.title`, which use Contacts, and `Chat.muted`, which comes from Messages'
preferences (see [Hide Alerts](ALERTS.md)). No query launches Messages or marks a
message read.

Collections filter and sort before pagination. `limit` is 1–100 (default 50),
`offset` is nonnegative, and an offset beyond the end returns an empty page with
the full matching count. Pages across requests have no shared snapshot, so a message
that arrives meanwhile shifts the pages after it. Filter criteria intersect; an empty
list matches nothing. Date bounds are RFC 3339 timestamps or `YYYY-MM-DD` days meaning
midnight in the host zone; `from` is inclusive and `before` exclusive.

Without `orderBy`, chats come most recently active first and messages newest first.
With it, an omitted `direction` means `ASC`. Chats without messages sort last.

Text in `query` matches anywhere, ignoring case and accents. `participants` and
`senders` match whole addresses, as `Handle.id` gives them, ignoring case.

## Chats and messages

A chat is `DIRECT` or `GROUP`. The same people can have several chats, because Messages
may keep one per service or address.

A message is something a person sent. Tapbacks are `reactions` on the message they
point at, without the ones taken back. Poll votes and group events such as renames are
not returned. `attachments` describes each file; there is no path or content.

`replyTo` is set only for an inline reply. `isUnsent` marks a message its sender took
back, which has no text.

`isRead` and `dateRead` on a message the user sent mean that a read receipt arrived;
many recipients send none.

## Names

`Handle.contact` and `Chat.title` answer `NOT_AUTHORIZED` without Contacts access and
leave the rest of the result intact. So does the `query` filter on `chats`, which
searches names; `participants` needs no access. See [Contacts](CONTACTS.md).

## Marking a chat read or unread

```graphql
mutation {
  updateChat(id: "any;-;+15555550100", patch: { unread: false }) {
    id
    unreadCount
  }
}
```

This opens the chat in Messages and returns it once the change is stored. Marking read
can send a read receipt. Both directions need permission to
control Messages to be reliable. See
[Read state](READSTATE.md).

## Hiding alerts

```graphql
mutation {
  updateChat(id: "any;-;+15555550100", patch: { muted: true }) {
    id
    muted
  }
}
```

`muted: true` turns Hide Alerts on and `false` turns it off. It opens the chat the same
way and needs the same permission, with no fallback. One patch may set both `unread` and
`muted`; alerts change first. See [Hide Alerts](ALERTS.md).
