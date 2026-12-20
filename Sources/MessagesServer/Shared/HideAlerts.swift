import Foundation

// Hide Alerts is not in the database. Messages keeps the chats it applies to in its
// CKDNDList preferences, as a dictionary from a chat's group ID to the time alerts come
// back on, in seconds since 1970; the year 4001 means until turned off. See
// docs/ALERTS.md.
private let alertsDomain = "com.apple.MobileSMS.CKDNDList" as CFString

// Group IDs of the chats with Hide Alerts on now. A missing or unreadable list mutes
// nothing.
func mutedGroupIDs(now: Date = .now) -> [String] {
  CFPreferencesAppSynchronize(alertsDomain)
  guard
    let list = CFPreferencesCopyAppValue("CKDNDListKey" as CFString, alertsDomain)
      as? [String: Any]
  else { return [] }
  return list.compactMap { groupID, until in
    let end: Date? =
      switch until {
      case let date as Date: date
      case let seconds as NSNumber: Date(timeIntervalSince1970: seconds.doubleValue)
      default: nil
      }
    return end.map { $0 > now } == true ? groupID : nil
  }
}
