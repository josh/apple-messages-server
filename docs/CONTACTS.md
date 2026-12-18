# Contacts

The Messages database has addresses but no names. The server looks each address up
through the Contacts framework, which never launches Contacts. Email addresses match
exactly; phone numbers match however the card formats them, as long as the last seven
digits agree. That check is the server's own: the framework can also match a full number
to a short code on a card.

`Contact.id` is `CNContact.identifier` of a stored card, not of the unified card that
Contacts shows for linked cards. When several cards have the address, the first by
identifier that has a name is used, so the answer does not change between requests. A
card without a person's name uses its organization.

Lookups, including those that find nothing, are kept in memory until Contacts reports a
change.

## Without access

| Where                                        | Behavior                                     |
| -------------------------------------------- | -------------------------------------------- |
| GraphQL `Handle.contact`                     | Null, with a `NOT_AUTHORIZED` error.         |
| GraphQL `Chat.title`                         | The same, unless the chat has a name.        |
| The `query` filter on chats, GraphQL and MCP | The search fails with `NOT_AUTHORIZED`.      |
| Other MCP results                            | Addresses instead of names, and a `warning`. |
| Metrics                                      | Unaffected; the access gauge reports 0.      |
