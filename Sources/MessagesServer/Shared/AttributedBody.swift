import Foundation

// Messages stores most text only in message.attributedBody: an NSAttributedString
// archived as a typedstream, the format before keyed archives. Its first string is the
// message text. Reading just that string needs neither the deprecated NSUnarchiver nor
// the objects the archive describes.
//
// The stream starts with version 4, the length-prefixed signature "streamtyped" (or
// "typedstream" when big-endian), and the string follows the type code "+", written as
// the bytes 01 2B. Its length is one byte, or 81 or 82 followed by two or four bytes.
// Returns nil for anything else.
func attributedBodyText(_ bytes: UnsafeRawBufferPointer) -> String? {
  let signature = 2..<13
  guard bytes.count > signature.upperBound, bytes[0] == 4, bytes[1] == 11 else { return nil }
  let littleEndian = bytes[signature].elementsEqual("streamtyped".utf8)
  guard littleEndian || bytes[signature].elementsEqual("typedstream".utf8) else { return nil }

  var index = signature.upperBound
  while index + 2 < bytes.count, !(bytes[index] == 0x01 && bytes[index + 1] == 0x2B) { index += 1 }
  guard index + 2 < bytes.count else { return nil }
  let head = bytes[index + 2]
  var start = index + 3
  let length: Int
  switch head {
  case 0x81, 0x82:
    let width = head == 0x81 ? 2 : 4
    guard start + width <= bytes.count else { return nil }
    let digits = bytes[start..<(start + width)]
    length = (littleEndian ? Array(digits.reversed()) : Array(digits))
      .reduce(0) { $0 << 8 | Int($1) }
    start += width
  case 0..<0x80: length = Int(head)
  default: return nil
  }
  guard length <= bytes.count - start else { return nil }
  return String(bytes: bytes[start..<(start + length)], encoding: .utf8)
}

// Message text without the U+FFFC characters that stand for attachments. Text on both
// sides of an attachment becomes separate lines. nil when no text is left.
func visibleText(_ text: String) -> String? {
  guard text.unicodeScalars.contains("\u{FFFC}") else { return text.isEmpty ? nil : text }
  let pieces = text.components(separatedBy: "\u{FFFC}")
    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
  return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
}

// How every text search compares: anywhere in the text, ignoring case and accents.
func matches(_ text: String, _ query: String) -> Bool {
  text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
}
