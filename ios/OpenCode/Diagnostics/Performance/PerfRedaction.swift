import Foundation

nonisolated enum PerfRedaction {
  static let keptQueryValues: Set<String> = ["limit", "order", "refresh", "archived", "descendants", "resume", "omit_script", "type", "status"]

  private static let placeholderParents: [String: String] = [
    "mcp": "{name}", "integration": "{id}", "oauth": "{id}", "job": "{id}", "shell": "{id}",
    "form": "{id}", "inbox": "{id}", "permission": "{id}", "media": "{hash}",
  ]

  static func route(_ path: String) -> String {
    let redacted = DiagnosticsRecorder.redactedPath(path)
    if redacted != path { return redacted.replacingOccurrences(of: "<redacted>", with: "{x}") }
    var segments: [String] = []
    var previous = ""
    for raw in path.split(separator: "/", omittingEmptySubsequences: true) {
      let segment = String(raw)
      let template = segmentTemplate(segment, after: previous)
      segments.append(template)
      previous = segment.lowercased()
    }
    return "/" + segments.joined(separator: "/")
  }

  static func segmentTemplate(_ segment: String, after previous: String) -> String {
    if let prefix = prefixedID(segment) { return "{\(prefix)}" }
    if isHex(segment, length: 64) { return "{hash}" }
    if UUID(uuidString: segment) != nil { return "{uuid}" }
    if segment.allSatisfy(\.isNumber) { return "{n}" }
    if let placeholder = placeholderParents[previous], previous == "mcp" || previous == "integration" || !isRouteWord(segment) {
      return placeholder
    }
    return isRouteWord(segment) ? segment : "{x}"
  }

  static func prefixedID(_ segment: String) -> String? {
    guard let underscore = segment.firstIndex(of: "_") else { return nil }
    let prefix = segment[..<underscore]
    let rest = segment[segment.index(after: underscore)...]
    guard (2...6).contains(prefix.count), prefix.allSatisfy({ $0.isASCII && $0.isLowercase }),
          rest.count >= 6, rest.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
    return String(prefix)
  }

  static func isHex(_ segment: String, length: Int) -> Bool {
    segment.utf8.count == length && segment.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
  }

  static func isRouteWord(_ segment: String) -> Bool {
    guard (1...32).contains(segment.utf8.count) else { return false }
    return segment.utf8.allSatisfy { (97...122).contains($0) || $0 == 45 }
  }

  static func query(_ url: URL?) -> String? {
    guard let url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, !items.isEmpty else {
      return nil
    }
    return items.map { item -> String in
      let key = isQueryKey(item.name) ? item.name : "{key}"
      guard keptQueryValues.contains(item.name), let value = item.value, isPlainValue(value) else { return key + "=*" }
      return key + "=" + value
    }.joined(separator: "&")
  }

  private static func isQueryKey(_ name: String) -> Bool {
    (1...40).contains(name.utf8.count) && name.utf8.allSatisfy {
      (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 91 || $0 == 93 || $0 == 45
    }
  }

  private static func isPlainValue(_ value: String) -> Bool {
    (1...16).contains(value.utf8.count) && value.utf8.allSatisfy {
      (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 45 || $0 == 46
    }
  }

  static func caseName(_ value: Any, maxDepth: Int = 10) -> String {
    var names: [String] = []
    var current: Any = value
    for _ in 0..<maxDepth {
      let mirror = Mirror(reflecting: current)
      guard mirror.displayStyle == .enum else { break }
      guard let child = mirror.children.first, let label = child.label else {
        names.append(bareCaseName(current))
        break
      }
      names.append(label)
      let payload = Mirror(reflecting: child.value)
      if payload.displayStyle == .enum {
        current = child.value
      } else if payload.displayStyle == .tuple,
                let next = payload.children.first(where: { $0.label == "action" })
                  ?? payload.children.first(where: { Mirror(reflecting: $0.value).displayStyle == .enum }) {
        current = next.value
      } else {
        break
      }
    }
    return names.isEmpty ? String(describing: type(of: value)) : names.joined(separator: ".")
  }

  private static func bareCaseName(_ value: Any) -> String {
    if value is any CustomStringConvertible || value is any CustomDebugStringConvertible {
      return "{" + String(describing: type(of: value)) + "}"
    }
    let name = String(describing: value)
    return isIdentifier(name) ? name : "{" + String(describing: type(of: value)) + "}"
  }

  private static func isIdentifier(_ name: String) -> Bool {
    (1...64).contains(name.utf8.count) && name.utf8.allSatisfy {
      (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 95
    }
  }

  static func sseEventType(_ line: String) -> String {
    let marker = Array("\"type\":".utf8)
    let window = Array(line.utf8.prefix(192))
    guard let start = firstIndex(of: marker, in: window) else { return "unknown" }
    var index = start + marker.count
    while index < window.count, window[index] == 32 { index += 1 }
    guard index < window.count, window[index] == 34 else { return "unknown" }
    index += 1
    var name: [UInt8] = []
    while index < window.count, window[index] != 34, name.count < 64 {
      let byte = window[index]
      guard (97...122).contains(byte) || (65...90).contains(byte) || (48...57).contains(byte) || byte == 46 || byte == 95 || byte == 45 else {
        return "unknown"
      }
      name.append(byte)
      index += 1
    }
    guard index < window.count, window[index] == 34, !name.isEmpty else { return "unknown" }
    return String(decoding: name, as: UTF8.self)
  }

  private static func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
    guard haystack.count >= needle.count else { return nil }
    for start in 0...(haystack.count - needle.count) where haystack[start] == needle[0] {
      if haystack[start..<(start + needle.count)].elementsEqual(needle) { return start }
    }
    return nil
  }

  static func label(_ name: String) -> String {
    let kept = name.unicodeScalars.prefix(64).map { scalar -> Character in
      let value = scalar.value
      let plain = (97...122).contains(value) || (65...90).contains(value) || (48...57).contains(value)
        || value == 46 || value == 95 || value == 45 || value == 47 || value == 32 || value == 58
      return plain ? Character(scalar) : "_"
    }
    return kept.isEmpty ? "unnamed" : String(kept)
  }
}
