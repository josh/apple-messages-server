# Database

Messages has no public framework, and its scripting dictionary can send but not read,
so the server reads `~/Library/Messages/chat.db` with SQLite. Everything here was
observed on macOS 27.3; Apple documents none of it and can change it.

The connection is read-only. It is checked for the tables and columns the server needs
when it opens, and a missing one is named in an `INTERNAL` error. When Messages
replaces the file, the server opens the new one.

## Identity

Chats, messages, and attachments are identified by the GUIDs Messages stores. A handle
is identified by its address: a phone number in E.164 form, an email address, or a
short code. Messages keeps one handle row per address and service; the API merges them
within a chat.

## Text

The `text` column is empty on most rows. The text is in `attributedBody`, an
`NSAttributedString` archived in the old typedstream format. The server reads the first
string of that archive itself instead of using the deprecated `NSUnarchiver`; both gave
the same text for every one of 264,871 messages. Formatting, mentions, and links'
metadata are not decoded.

U+FFFC, which stands for an attachment inside the text, is removed.

## What counts as a message

| Rows                                  | Treatment                                             |
| ------------------------------------- | ----------------------------------------------------- |
| `item_type` other than 0              | Left out: group renames, joins, and other events.     |
| `associated_message_type` 2000–2007   | Tapbacks, returned as reactions on their message.     |
| `associated_message_type` 3000–3007   | Removed tapbacks, which cancel the one they refer to. |
| `associated_message_type` 4000 and up | Left out: poll votes.                                 |
| No chat link                          | Left out: remnants of deleted conversations.          |
| `is_empty` with an edit date          | Unsent messages. `date_retracted` is never filled.    |

A row counts as unread when it was received, is complete, is not an event, and has
`is_read` 0, the conditions of Messages' own unread index. Tapbacks count too. Marking a
chat unread in Messages clears `is_read` on its last received row and leaves
`date_read`, so a chat can be unread because of a tapback, with no unread message in its
list, and an unread message can have a read date.

`is_read` is not reliable on sent messages, so there `isRead` means that a read date
exists.

`reply_to_guid` names the previous message in the chat, not the one replied to. Inline
replies use `thread_originator_guid`.

Attachments that Messages hides, such as link previews, are left out.
