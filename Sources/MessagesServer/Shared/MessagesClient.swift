import Foundation

// What both APIs call to read; updateChat is in ReadState.swift. Reads come from the Messages database and Contacts, so none of
// them launches Messages.

func searchChats(_ search: ChatSearch, page: PageRequest) async throws -> Page<ChatRecord> {
  // Names live in Contacts, not in the database, so a text query first finds which
  // participants it matches.
  var matching: [String] = []
  if let query = search.query {
    let addresses = try await readDatabase { try $0.participantAddresses() }
    let names = try await contacts(for: addresses)
    matching = addresses.filter { address in
      matches(address, query) || names[address].map { matches($0.name, query) } == true
    }
  }
  return try await readDatabase { [matching] in
    try $0.chats(search, matchingAddresses: matching, page: page)
  }
}
func readChats(ids: [String]) async throws -> [ChatRecord] {
  try await readDatabase { try $0.chats(ids: ids) }
}
func searchMessages(_ search: MessageSearch, page: PageRequest) async throws
  -> Page<MessageRecord>
{
  try await readDatabase { try $0.messages(search, page: page) }
}
func readMessage(id: String) async throws -> MessageRecord? {
  try await readDatabase { try $0.message(id: id) }
}
func readSummary() async throws -> MessagesSummary {
  try await readDatabase { try $0.summary() }
}

extension ChatRecord {
  // What Messages shows for the chat: its name, else who is in it.
  func title(_ names: [String: ContactRef]) -> String {
    if let name { return name }
    let people = participants.map { names[$0.address]?.name ?? $0.address }
    return people.isEmpty ? identifier : people.joined(separator: ", ")
  }
}
