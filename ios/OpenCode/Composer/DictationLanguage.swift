import Foundation
import Sharing
import UIKit

nonisolated struct DictationLocale: Hashable, Sendable {
  enum Engine: String, Hashable, Sendable {
    case speech
    case dictation
  }

  var identifier: String
  var engine: Engine

  var locale: Locale { Locale(identifier: identifier) }
}

nonisolated struct DictationLocaleSupport: Equatable, Sendable {
  var speech: [String]
  var dictation: [String]

  var all: [String] {
    var seen = Set<String>()
    return (speech + dictation).filter { seen.insert($0.lowercased()).inserted }
  }
}

nonisolated enum DictationLanguage {
  static func resolve(
    manual: String?,
    keyboard: String?,
    remembered: String?,
    preferred: [String],
    current: String,
    supported: DictationLocaleSupport
  ) -> DictationLocale? {
    for candidate in candidates(manual: manual, keyboard: keyboard, remembered: remembered, preferred: preferred, current: current) {
      if let found = match(candidate, in: supported) { return found }
    }
    return nil
  }

  static func serverCode(
    manual: String?,
    keyboard: String?,
    remembered: String?,
    preferred: [String],
    current: String
  ) -> String? {
    for candidate in candidates(manual: manual, keyboard: keyboard, remembered: remembered, preferred: preferred, current: current) {
      guard let code = Locale.Language(identifier: candidate).languageCode else { continue }
      if code.identifier == "yue" { return "zh" }
      if let alpha2 = code.identifier(.alpha2) { return alpha2 }
    }
    return nil
  }

  static func keyboardLanguage(_ primaryLanguage: String?) -> String? {
    guard let primaryLanguage, !primaryLanguage.isEmpty,
          primaryLanguage != "emoji", primaryLanguage != "dictation",
          Locale.Language(identifier: primaryLanguage).languageCode != nil else { return nil }
    return primaryLanguage
  }

  static func match(_ candidate: String, in supported: DictationLocaleSupport) -> DictationLocale? {
    let speech = closest(to: candidate, among: supported.speech)
    let dictation = closest(to: candidate, among: supported.dictation)
    switch (speech, dictation) {
    case let (speech?, dictation?):
      return dictation.rank < speech.rank
        ? DictationLocale(identifier: dictation.identifier, engine: .dictation)
        : DictationLocale(identifier: speech.identifier, engine: .speech)
    case let (speech?, nil):
      return DictationLocale(identifier: speech.identifier, engine: .speech)
    case let (nil, dictation?):
      return DictationLocale(identifier: dictation.identifier, engine: .dictation)
    case (nil, nil):
      return nil
    }
  }

  private static func candidates(
    manual: String?,
    keyboard: String?,
    remembered: String?,
    preferred: [String],
    current: String
  ) -> [String] {
    var candidates: [String] = []
    if let manual, !manual.isEmpty { candidates.append(manual) }
    candidates += [keyboard, remembered].compactMap(keyboardLanguage)
    candidates += preferred
    candidates += [current, "en-US"]
    return candidates
  }

  private static func closest(to candidate: String, among identifiers: [String]) -> (rank: Int, identifier: String)? {
    let wanted = Locale.Language(identifier: candidate)
    guard let code = wanted.languageCode else { return nil }
    let wantedIdentifier = Locale(identifier: candidate).identifier(.bcp47).lowercased()
    let wantedMaximal = wanted.maximalIdentifier
    let wantedScript = script(of: wanted)
    var best: (rank: Int, identifier: String)?
    for identifier in identifiers {
      let language = Locale.Language(identifier: identifier)
      guard language.languageCode == code else { continue }
      let rank = if identifier.lowercased() == wantedIdentifier {
        0
      } else if language.maximalIdentifier == wantedMaximal {
        1
      } else if wantedScript != nil, script(of: language) == wantedScript {
        2
      } else {
        3
      }
      if best.map({ rank < $0.rank }) ?? true { best = (rank, identifier) }
    }
    return best
  }

  private static func script(of language: Locale.Language) -> Locale.Script? {
    Locale.Language(identifier: language.maximalIdentifier).script
  }
}

@MainActor
enum DictationKeyboard {
  private static weak var focused: UITextView?
  private static var observer: NSObjectProtocol?

  static func focus(_ view: UITextView) {
    focused = view
    observeInputModes()
    remember(view.textInputMode?.primaryLanguage)
  }

  static func unfocus(_ view: UITextView) {
    if focused === view { focused = nil }
  }

  static func pressLanguage() -> String? {
    guard let view = focused, view.isFirstResponder else { return nil }
    let language = DictationLanguage.keyboardLanguage(view.textInputMode?.primaryLanguage)
    remember(language)
    return language
  }

  private static func observeInputModes() {
    guard observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: UITextInputMode.currentInputModeDidChangeNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        guard let view = focused, view.isFirstResponder else { return }
        remember(view.textInputMode?.primaryLanguage)
      }
    }
  }

  private static func remember(_ primaryLanguage: String?) {
    guard let language = DictationLanguage.keyboardLanguage(primaryLanguage) else { return }
    @Shared(.dictationKeyboardLanguage) var remembered
    guard remembered != language else { return }
    $remembered.withLock { $0 = language }
  }
}
