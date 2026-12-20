# Hide Alerts

`Chat.muted` in GraphQL and `muted` in MCP results say whether Hide Alerts is on for a
chat. The `muted` patch of `updateChat` and `chats_update` turns it on or off.
Everything here was observed on macOS 26.7.

## Where Messages keeps it

The database has no column for it. Messages keeps the list in its preferences, in the
domain `com.apple.MobileSMS.CKDNDList` under `CKDNDListKey`:

```
CKDNDListKey => {
  "8F2C3A1E-0B5D-4E7A-9C61-2D4B7E9F0A13" => 64092211200
  "iMessage;+;chat123456789012345678"    => 64092211200
}
```

- **Keys** are group IDs: the `group_id` a chat had when Hide Alerts was turned on. An
  older copy of the same conversation keeps that ID as `original_group_id`, so a chat
  counts as muted when either column is in the list.
- **Values** are when alerts come back on, in seconds since 1970. `64092211200` is the
  year 4001, which means until turned off. An entry whose time has passed is not muted.
- **Entries for deleted chats** stay in the list and match nothing.

The server reads the domain through `CFPreferences` on every chat query, so a change
shows up as soon as Messages saves it.

Hide Alerts is local to each device and does not sync, so the list covers this Mac
only; a chat muted on an iPhone is not muted here. Messages keeps the list in memory
and writes the whole of it when it changes; before the first change, the domain held
no list even though several chats had Hide Alerts on.

## Changing it

Writing the list would not work: Messages would not see the change and would overwrite
it on its next one. The server drives Messages instead, the same way it marks a
chat read (see [Read state](READSTATE.md) for the link, the selection check, and the
permission it needs):

1. A chat already in the requested state is returned as it is. Messages is not opened.
2. Messages comes to the front and the link selects the chat.
3. The server presses Hide Alerts in the Conversation menu once, by its identifier
   `hide_alerts`. The command is a toggle, so pressing it again would undo the change.
   With Messages in the background its menu names commands by selector instead, such as
   `toggleHideAlerts:`, and disables them.
4. The server reads the preferences until they show the new state, and fails with
   `WRITE_FAILED` when they do not within five seconds.

There is no fallback without the permission: the request fails with `NOT_AUTHORIZED`.

## Limits

- Opening the chat can mark it read and send a read receipt, as it does for a person,
  while someone is using the Mac. A sent receipt cannot be taken back.
- The menu commands are found by identifiers that look derived from their English
  titles, as for [read state](READSTATE.md). When the command is not found, the request
  fails with `WRITE_FAILED` without changing anything.
- Turning alerts back on for a chat matched only through `original_group_id` is
  untested.
