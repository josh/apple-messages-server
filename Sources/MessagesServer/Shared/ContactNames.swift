import Contacts
import Foundation

import struct os.OSAllocatedUnfairLock

// Names for handles, from the Contacts framework, which never launches Contacts. Only
// Sendable values leave this file's queue.
//
// The store has its own serial queue instead of the main actor: its calls block for as
// long as they take, and that wait must not trip the main-actor watchdog.
private let settingsPath = "System Settings > Privacy & Security > Contacts"
private let contactsQueue = DispatchQueue(label: "apple-messages-server.contacts")

func statusName() -> String {
  switch CNContactStore.authorizationStatus(for: .contacts) {
  case .notDetermined: return "notDetermined"
  case .restricted: return "restricted"
  case .denied: return "denied"
  case .authorized: return "authorized"
  default: return "unknown"
  }
}
var hasContactsAccess: Bool {
  CNContactStore.authorizationStatus(for: .contacts) == .authorized
}
// Checked before every lookup: one made while macOS is still asking would wait on the
// queue behind the prompt. The message says how to fix the state macOS reports.
func requireContactsAccess() throws {
  let problem: String
  switch CNContactStore.authorizationStatus(for: .contacts) {
  case .authorized: return
  case .denied: problem = "Contacts access is denied; allow it in \(settingsPath)"
  case .restricted:
    problem = "Contacts access is restricted on this Mac, for example by a profile or Screen Time"
  case .notDetermined:
    problem =
      "Contacts access has not been granted; answer the server's prompt, or set \(ConfigVariable.requestAccess.rawValue)=1 in the launchd plist so the server can ask"
  default:
    problem = "Contacts access is in a state this server does not recognize; check \(settingsPath)"
  }
  throw ServerError.notAuthorized(problem)
}
// Asks macOS for access. A refusal is reported, not fatal: the server keeps answering,
// and requireContactsAccess explains the state to each caller.
func authorizeContacts() async throws {
  let granted: Bool
  do { granted = try await CNContactStore().requestAccess(for: .contacts) } catch {
    let native = error as NSError
    // The framework reports a refusal as an error; requireContactsAccess words it better.
    try requireContactsAccess()
    throw ServerError.notAuthorized(
      "Contacts authorization failed (\(native.domain) code \(native.code))")
  }
  try requireContactsAccess()
  guard granted else { throw ServerError.notAuthorized("the access request was refused") }
}

// Lookups by address, including the ones that found no contact. Touched only on
// contactsQueue.
private final class ContactCache: @unchecked Sendable { var contacts: [String: ContactRef?] = [:] }
private let cache = ContactCache()
private let cacheStale = OSAllocatedUnfairLock(initialState: false)

// The framework posts one coarse notification for any change, on a background thread. It
// is delivered only while the process holds a store.
private let observedStore = CNContactStore()
func observeContactChanges() {
  _ = observedStore
  _ = NotificationCenter.default.addObserver(
    forName: .CNContactStoreDidChange, object: nil, queue: nil
  ) { _ in
    serverLogger.debug("Contacts changed")
    cacheStale.withLock { $0 = true }
  }
}

// The contact for each address that has one.
func contacts(for addresses: some Sequence<String> & Sendable) async throws -> [String: ContactRef]
{
  try requireContactsAccess()
  return try await withCheckedThrowingContinuation { continuation in
    contactsQueue.async {
      continuation.resume(
        with: Result {
          try autoreleasepool {
            // Cleared before reading, so a change that arrives meanwhile is not lost.
            let stale = cacheStale.withLock { stale in
              defer { stale = false }
              return stale
            }
            if stale { cache.contacts = [:] }
            let store = CNContactStore()
            var found: [String: ContactRef] = [:]
            for address in Set(addresses) {
              let contact: ContactRef?
              if let cached = cache.contacts[address] {
                contact = cached
              } else {
                contact = try lookUp(address, in: store)
                cache.contacts[address] = .some(contact)
              }
              if let contact { found[address] = contact }
            }
            return found
          }
        })
    }
  }
}

// The framework matches a phone number however the card formats it. Unification is off
// so the identifier is a stored card's, the one apple-contacts-server uses. Several cards
// can share an address; the first named one by identifier keeps the answer stable.
private func lookUp(_ address: String, in store: CNContactStore) throws -> ContactRef? {
  // The predicates need the keys they match on: without them a lookup fails with a data
  // access error or, worse, finds nothing.
  let request = CNContactFetchRequest(keysToFetch: [
    CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
    CNContactOrganizationNameKey as CNKeyDescriptor,
    CNContactPhoneNumbersKey as CNKeyDescriptor,
    CNContactEmailAddressesKey as CNKeyDescriptor,
  ])
  request.unifyResults = false
  request.predicate =
    address.contains("@")
    ? CNContact.predicateForContacts(matchingEmailAddress: address)
    : CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: address))
  var cards: [ContactRef] = []
  do {
    try store.enumerateContacts(with: request) { contact, _ in
      guard address.contains("@") || hasNumber(contact, address) else { return }
      let name =
        CNContactFormatter.string(from: contact, style: .fullName) ?? contact.organizationName
      if !name.isEmpty { cards.append(ContactRef(id: contact.identifier, name: name)) }
    }
  } catch {
    let native = error as NSError
    throw ServerError.internalError(
      "Contacts could not be searched (\(native.domain) code \(native.code))")
  }
  return cards.min { $0.id < $1.id }
}

// Whether the card really has the number. The framework can also match a full number to
// a short code on a card that happens to begin it. The last seven digits are the same
// however a card writes the country or trunk prefix; a short code must be equal.
private func hasNumber(_ contact: CNContact, _ address: String) -> Bool {
  func digits(_ text: String) -> String {
    text.compactMap(\.wholeNumberValue).map(String.init).joined()
  }
  let wanted = digits(address)
  return contact.phoneNumbers.contains {
    let number = digits($0.value.stringValue)
    return number == wanted || wanted.count >= 7 && number.contains(wanted.suffix(7))
  }
}
