// Field descriptions shared by the GraphQL schema and the MCP catalog.
enum FieldDocs {
  enum Chat {
    static let id = "The chat's GUID, as Messages stores it."
    static let kind = "DIRECT for a chat with one other person, GROUP otherwise."
    static let service = "The service the chat last used, such as iMessage, SMS, or RCS."
    static let name = "The name given to a group; absent when nobody named it."
    static let title =
      "What to call the chat: its name, else its participants by contact name or address."
    static let participants = "Everyone in the chat except the user."
    static let unreadCount =
      "Received messages and tapbacks the user has not read, as Messages counts them."
    static let muted =
      "Whether Hide Alerts is on for the chat on this Mac. It is set per device and does not sync."
    static let lastMessageDate = "When the newest message was sent; absent in an empty chat."
    static let lastMessage = "The newest message; absent in an empty chat."
  }
  enum Handle {
    static let id = "The phone number in E.164 form, email address, or short code."
    static let service = "The service this address was used on."
    static let contact = "The contact with this address; null when Contacts has none."
    static let name = "The name of the contact with this address; omitted when Contacts has none."
    static let contactID =
      "Identifier of that contact's stored card, as CNContact.identifier reports it."
  }
  enum Contact {
    static let id = "The stored card's identifier, as CNContact.identifier reports it."
    static let name = "The name as Contacts formats it."
  }
  enum Message {
    static let id = "The message's GUID, as Messages stores it."
    static let chat = "The chat the message belongs to."
    static let chatID = "ID of the chat the message belongs to."
    static let chatTitle = "What to call that chat: its name, else its participants."
    static let sender = "Who sent the message; absent when the user did."
    static let isFromMe = "Whether the user sent the message."
    static let text =
      "The text, without formatting; absent for a message of attachments alone and an unsent one."
    static let subject = "The subject line, when one was sent."
    static let service = "The service that carried the message, such as iMessage, SMS, or RCS."
    static let date = "When the message was sent."
    static let dateRead =
      "When the message was read: by the user if received, by the recipient if sent. Absent when unknown, as it is for a recipient who sends no read receipts."
    static let dateDelivered = "When the message was delivered; often absent."
    static let dateEdited = "When the message was last edited or unsent."
    static let isRead =
      "Whether the user read a received message, or a read receipt arrived for a sent one."
    static let isUnsent = "Whether the sender took the message back."
    static let replyTo = "The message this one replies to inline; null when it no longer exists."
    static let replyToID = "ID of the message this one replies to inline."
    static let reactions = "Tapbacks on the message, oldest first, without the ones taken back."
    static let attachments = "Files sent with the message. Their content is not served."
  }
  enum Reaction {
    static let kind = "Which tapback it is."
    static let emoji = "The emoji of an EMOJI tapback."
    static let sender = "Who reacted; absent when the user did."
    static let isFromMe = "Whether the user reacted."
    static let date = "When the reaction was sent."
  }
  enum Attachment {
    static let id = "The attachment's GUID, as Messages stores it."
    static let name = "The file name."
    static let mimeType = "The MIME type, when Messages knows it."
    static let size = "The size in bytes."
    static let isSticker = "Whether it is a sticker."
  }
  enum Summary {
    static let chats = "Chats in the history, empty ones included."
    static let messages = "Messages in those chats."
    static let unreadChats = "Chats with anything unread."
    static let unreadMessages =
      "Received messages and tapbacks the user has not read, as Messages counts them."
  }
  enum ChatFilter {
    static let query =
      "Text in the group's name, or in a participant's contact name or address. Ignores case and accents. Needs Contacts access."
    static let kinds = "Chats of any of these kinds."
    static let services = "Chats that last used any of these services, such as iMessage."
    static let participants =
      "Chats with any of these addresses: full E.164 phone numbers or email addresses."
    static let unread =
      "true for chats with anything unread, tapbacks included; false for the others."
    static let muted = "true for chats with Hide Alerts on; false for the others."
    static let activeFrom =
      "Newest message at or after this RFC 3339 timestamp or YYYY-MM-DD day in the host zone."
    static let activeBefore =
      "Newest message before this RFC 3339 timestamp or YYYY-MM-DD day in the host zone."
  }
  enum ChatPatch {
    static let update =
      "Mark a chat read or unread, or turn Hide Alerts on or off, and return it as Messages then has it. This opens the chat in Messages, launching it when needed. Marking read can send the sender a read receipt, which cannot be taken back, and so can opening the chat while someone uses the Mac. A chat already in that state is left alone."
    static let patch = "Fields to change; at least one."
    static let unread =
      "false marks everything in the chat read. true marks the chat unread, as Mark as Unread does in Messages: its last received message or tapback becomes unread."
    static let muted =
      "true turns Hide Alerts on for the chat, false turns it off, as the Conversation menu does in Messages."
  }
  enum MessageFilter {
    static let query = "Text anywhere in the message. Ignores case and accents."
    static let chatIDs = "Messages in any of these chats, by ID."
    static let senders =
      "Received messages from any of these addresses: full E.164 phone numbers or email addresses."
    static let isFromMe = "true for messages the user sent, false for received ones."
    static let unread =
      "true for received messages the user has not read, false for all others."
    static let hasAttachments = "Whether the message has attachments."
    static let from =
      "Sent at or after this RFC 3339 timestamp or YYYY-MM-DD day in the host zone."
    static let before = "Sent before this RFC 3339 timestamp or YYYY-MM-DD day in the host zone."
  }
  enum Order {
    static let field = "What to sort by."
    static let direction = "ASC by default when orderBy is given."
  }
  enum Pages {
    static let chats = "Chats on this page."
    static let chatTotal = "Number of chats that match, on every page."
    static let messages = "Messages on this page."
    static let messageTotal = "Number of messages that match, on every page."
  }
}
