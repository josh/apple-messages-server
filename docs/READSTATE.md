# Read state

`updateChat` in GraphQL and `chats_update` in MCP mark a chat read or unread. Messages
has no public API for this, so the server drives the app, and Messages itself syncs the
change and sends any read receipt. Everything here was observed on macOS 27.3.

## What happens

1. A chat already in the requested state is returned as it is. Messages is not opened.
2. Messages comes to the front, launching when needed, and the link
   `sms://open?groupid=<chat_identifier>` selects the chat. It works for direct chats
   too.
3. The server waits until Messages reports the chat as selected, in its
   `CKLastSelectedItemIdentifier` preference.
4. The server presses Mark as Read or Mark as Unread in the Conversation menu, unless
   opening the chat has already marked it read.
5. The server reads the database until it shows the new state, and fails with
   `WRITE_FAILED` when it does not within five seconds.

Messages stays in front with the chat open. Changes run one at a time.

## Accessibility

Pressing a menu command needs macOS to let the server control Messages. Under System
Settings > Privacy & Security that is:

- From macOS 27.3, **System & App Protection Override**. Add the executable with the Add
  button (+), click Choose Apps, choose only Messages, and set it to At Any Time. See
  [Apple's guide](https://support.apple.com/en-us/149699). The Accessibility list is now
  for assistive apps with an entitlement from Apple.
- Before, **Accessibility**, which covers every app.

macOS 27.3 showed no dialog for this server, so add it by hand. Use the real path of the
executable rather than a symbolic link such as SwiftPM's `.build/debug`.

Without it only opening the chat is left, and that is not reliable. In tests it marked
chats read at first, then stopped once the Mac had been without mouse or keyboard input
for over two minutes. That Messages waits for someone to be present is an inference from
this. It also failed when the chat was selected already.
With the permission, every change succeeded in about a second, idle or not.

| Request     | Without this permission                                      |
| ----------- | ------------------------------------------------------------ |
| Mark read   | May work while the Mac is in use, otherwise `NOT_AUTHORIZED` |
| Mark unread | `NOT_AUTHORIZED`                                             |

## Limits

- Marking read covers the whole chat and can send a read receipt, which cannot be taken
  back.
- Marking unread makes only the last received message or tapback unread, as in Messages.
- Bringing Messages to the front can also mark the chat that was selected before as
  read, as it does when a person does it.
- The menu commands are found by identifiers that look derived from their English
  titles. Other system languages are untested.
- The preference names only the main window's chat. A chat open in a window of its own
  is untested.

## What does not work

- With Messages in the background, the link selects a chat but leaves it unread, and the
  menu commands are disabled.
- The Messages daemon refuses a client of the private IMCore framework that lacks
  Apple's entitlements, and the service behind Messages' own App Intents refuses the
  connection.
- Writing `is_read` to the database would not sync, so the server never does it.
