import AVFoundation
import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct DictationLanguageTests {
  private let both = DictationLocaleSupport(
    speech: ["en-US", "en-GB", "zh-CN", "zh-TW", "ja-JP"],
    dictation: ["en-US", "zh-CN", "zh-TW", "zh-HK", "yue-CN", "vi-VN"]
  )

  private func resolve(
    manual: String? = nil,
    keyboard: String? = nil,
    remembered: String? = nil,
    preferred: [String] = ["en-US"],
    current: String = "en-US",
    supported: DictationLocaleSupport? = nil
  ) -> DictationLocale? {
    DictationLanguage.resolve(
      manual: manual,
      keyboard: keyboard,
      remembered: remembered,
      preferred: preferred,
      current: current,
      supported: supported ?? both
    )
  }

  @Test func aSimplifiedChineseKeyboardWithAnEnglishInterfaceDictatesMandarin() {
    #expect(resolve(keyboard: "zh-Hans") == DictationLocale(identifier: "zh-CN", engine: .speech))
  }

  @Test func aTraditionalChineseKeyboardDictatesTaiwanMandarin() {
    #expect(resolve(keyboard: "zh-Hant") == DictationLocale(identifier: "zh-TW", engine: .speech))
  }

  @Test func chineseFallsBackToTheDictationEngineWhenSpeechLacksIt() {
    let englishOnlySpeech = DictationLocaleSupport(speech: ["en-US"], dictation: both.dictation)
    #expect(resolve(keyboard: "zh-Hans", supported: englishOnlySpeech) == DictationLocale(identifier: "zh-CN", engine: .dictation))
    #expect(resolve(keyboard: "zh-Hant", supported: englishOnlySpeech) == DictationLocale(identifier: "zh-TW", engine: .dictation))
  }

  @Test func aLanguageOnlyTheDictationEngineKnowsUsesIt() {
    #expect(resolve(keyboard: "vi") == DictationLocale(identifier: "vi-VN", engine: .dictation))
  }

  @Test func anExactMatchWinsOverTheSameLanguage() {
    #expect(resolve(keyboard: "en-GB") == DictationLocale(identifier: "en-GB", engine: .speech))
  }

  @Test func theChoiceInSettingsOverridesTheKeyboard() {
    #expect(resolve(manual: "ja-JP", keyboard: "zh-Hans") == DictationLocale(identifier: "ja-JP", engine: .speech))
  }

  @Test func anUnsupportedChoiceInSettingsFallsBackToTheKeyboard() {
    #expect(resolve(manual: "xx-XX", keyboard: "zh-Hans") == DictationLocale(identifier: "zh-CN", engine: .speech))
  }

  @Test func withoutAKeyboardUpTheLastKeyboardDecides() {
    #expect(resolve(keyboard: nil, remembered: "zh-Hans") == DictationLocale(identifier: "zh-CN", engine: .speech))
    #expect(resolve(keyboard: "emoji", remembered: "zh-Hans") == DictationLocale(identifier: "zh-CN", engine: .speech))
    #expect(resolve(keyboard: "dictation", remembered: "zh-Hant") == DictationLocale(identifier: "zh-TW", engine: .speech))
  }

  @Test func anUnsupportedKeyboardFallsBackToTheRememberedOneThenPreferredLanguages() {
    #expect(resolve(keyboard: "xx", remembered: "zh-Hans") == DictationLocale(identifier: "zh-CN", engine: .speech))
    #expect(resolve(keyboard: "xx", preferred: ["xx", "ja-JP", "en-US"]) == DictationLocale(identifier: "ja-JP", engine: .speech))
  }

  @Test func withNoKeyboardSignalThePreferredLanguagesDecideInOrder() {
    #expect(resolve(preferred: ["zh-Hans-US", "en-US"]) == DictationLocale(identifier: "zh-CN", engine: .speech))
    #expect(resolve(preferred: ["en-US", "zh-Hans-US"]) == DictationLocale(identifier: "en-US", engine: .speech))
  }

  @Test func theCurrentLocaleThenUSEnglishComeLast() {
    #expect(resolve(preferred: [], current: "ja_JP") == DictationLocale(identifier: "ja-JP", engine: .speech))
    #expect(resolve(preferred: ["xx"], current: "xx_YY") == DictationLocale(identifier: "en-US", engine: .speech))
  }

  @Test func nothingSupportedResolvesToNothing() {
    #expect(resolve(keyboard: "zh-Hans", supported: DictationLocaleSupport(speech: [], dictation: [])) == nil)
  }

  @Test func cantoneseStaysCantonese() {
    #expect(resolve(keyboard: "yue-Hant") == DictationLocale(identifier: "yue-CN", engine: .dictation))
  }

  @Test func theServerHearsAnISOLanguageCode() {
    func code(manual: String? = nil, keyboard: String? = nil, remembered: String? = nil) -> String? {
      DictationLanguage.serverCode(manual: manual, keyboard: keyboard, remembered: remembered, preferred: ["en-US"], current: "en-US")
    }
    #expect(code(keyboard: "zh-Hans") == "zh")
    #expect(code(keyboard: "zh-Hant") == "zh")
    #expect(code(keyboard: "yue-Hant") == "zh")
    #expect(code(keyboard: "emoji", remembered: "ja-JP") == "ja")
    #expect(code(manual: "zh-CN", keyboard: "en-US") == "zh")
    #expect(code() == "en")
  }

  @Test func theUnionListsEachLocaleOnce() {
    #expect(both.all == ["en-US", "en-GB", "zh-CN", "zh-TW", "ja-JP", "zh-HK", "yue-CN", "vi-VN"])
  }
}

@MainActor
@Suite(.serialized)
struct DictationCloudTests {
  private let server = OpenCodeServer(url: "https://box.example:4096", username: "opencode", password: "pw")

  @Test func theServerIsUsedOnlyWhenChosenReachableAndAble() {
    #expect(DictationRoute.choose(.server, serverLacksRoute: false, isOffline: false) == .server)
    #expect(DictationRoute.choose(.onDevice, serverLacksRoute: false, isOffline: false) == .onDevice)
    #expect(DictationRoute.choose(.server, serverLacksRoute: true, isOffline: false) == .onDevice)
    #expect(DictationRoute.choose(.server, serverLacksRoute: false, isOffline: true) == .onDevice)
    #expect(DictationRoute.choose(.claude, serverLacksRoute: false, isOffline: false) == .claude)
    #expect(DictationRoute.choose(.claude, serverLacksRoute: true, isOffline: false) == .onDevice)
    #expect(DictationRoute.fallbackID(serverID: "s", choice: .claude) != DictationRoute.fallbackID(serverID: "s", choice: .server))
  }

  @Test func aMissingRouteIsRememberedAndFallsBackQuietly() {
    @Shared(.dictationTranscribeUnsupportedServerIDs) var unsupported
    $unsupported.withLock { $0 = [] }
    defer { $unsupported.withLock { $0 = [] } }
    for status in [404, 405, 501] {
      let error = Result { () throws(OpenCodeClientError) in
        try OpenCodeClient.transcription(status: status, body: Data())
      }
      guard case let .failure(failure) = error else {
        Issue.record("HTTP \(status) must fail")
        continue
      }
      #expect(DictationCloudFallback.note(failure, serverID: "server-\(status)") == .unsupported)
      #expect(unsupported.contains("server-\(status)"))
      #expect(DictationRoute.choose(.server, serverLacksRoute: unsupported.contains("server-\(status)"), isOffline: false) == .onDevice)
    }
  }

  @Test func otherFailuresFallBackWithANoticeAndAreNotRemembered() {
    @Shared(.dictationTranscribeUnsupportedServerIDs) var unsupported
    $unsupported.withLock { $0 = [] }
    for status in [413, 502, 500] {
      let error = Result { () throws(OpenCodeClientError) in
        try OpenCodeClient.transcription(status: status, body: Data())
      }
      guard case let .failure(failure) = error else {
        Issue.record("HTTP \(status) must fail")
        continue
      }
      #expect(DictationCloudFallback.note(failure, serverID: "flaky") == .failed)
    }
    #expect(DictationCloudFallback.after(DictationCloudTimeout()) == .failed)
    #expect(DictationCloudFallback.after(URLError(.notConnectedToInternet)) == .failed)
    #expect(unsupported.isEmpty)
  }

  @Test func aSuccessfulAnswerIsItsText() throws {
    let text = try OpenCodeClient.transcription(status: 200, body: Data(#"{"text":"你好，世界"}"#.utf8))
    #expect(text == "你好，世界")
  }

  @Test func theRequestPostsTheAudioWithItsTypeAndLanguage() throws {
    let request = try #require(OpenCodeClient.transcribeRequest(server, audio: Data([1, 2, 3]), mime: "audio/mp4", language: "zh"))
    #expect(request.httpMethod == "POST")
    let url = try #require(request.url)
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(components.path == "/api/omp/transcribe")
    #expect(components.queryItems == [URLQueryItem(name: "language", value: "zh")])
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "audio/mp4")
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    #expect(request.value(forHTTPHeaderField: "Authorization") != nil)
    #expect(request.timeoutInterval == OpenCodeClient.transcribeTimeout)
  }

  @Test func eachPressLoadsTheModelForItsOwnKeyboard() async throws {
    let support = DictationLocaleSupport(speech: ["en-US", "zh-CN"], dictation: ["en-US", "zh-CN", "zh-TW"])
    let keyboards = LockIsolated<[String?]>([])
    let loaded = LockIsolated<[DictationLocale]>([])
    let engine = DictationEngine(
      isPermissionGranted: { true },
      requestPermission: { true },
      claimSession: { 1 },
      sessionOwner: { 1 },
      startCapture: { _, _, _ in
        DictationCapture(format: AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!) {}
      },
      releaseSession: { _, _ in },
      loadModel: { locale in
        loaded.withValue { $0.append(locale) }
        let (results, feed) = AsyncThrowingStream<DictationResult, Error>.makeStream()
        return DictationModel(start: { _, _ in results }, finish: { feed.finish() }, cancel: { feed.finish() })
      },
      resolveLocale: { keyboard in
        keyboards.withValue { $0.append(keyboard) }
        return DictationLanguage.resolve(
          manual: nil, keyboard: keyboard, remembered: nil, preferred: ["en-US"], current: "en-US", supported: support
        ) ?? DictationLocale(identifier: "none", engine: .speech)
      }
    )
    let dictation = LiveDictation(engine: engine)
    let chinese = DictationLocale(identifier: "zh-CN", engine: .speech)
    let english = DictationLocale(identifier: "en-US", engine: .speech)

    let first = dictation.begin(press: DictationPress(keyboard: "zh-Hans"))
    _ = try await dictation.start(first)
    for _ in 0..<500 where !loaded.value.contains(chinese) { try await Task.sleep(for: .milliseconds(2)) }
    await dictation.stop(first)

    let second = dictation.begin(press: DictationPress(keyboard: "en-US"))
    _ = try await dictation.start(second)
    for _ in 0..<500 where !loaded.value.contains(english) { try await Task.sleep(for: .milliseconds(2)) }
    await dictation.stop(second)

    #expect(keyboards.value.contains("zh-Hans"))
    #expect(keyboards.value.contains("en-US"))
    #expect(loaded.value.first == chinese)
    #expect(loaded.value.contains(english), "a new keyboard language never reuses the last language's model")
  }

  @Test func claudeTakesOnlyTheLanguagesItKnows() {
    #expect(ClaudeDictation.language("ja") == "ja")
    #expect(ClaudeDictation.language("nb") == "no")
    #expect(ClaudeDictation.language(nil) == "en")
    #expect(ClaudeDictation.language("zh") == nil)
  }

  @Test func theLiveRequestOpensASecureSocketWithItsLanguage() throws {
    let request = try #require(OpenCodeClient.transcribeLiveRequest(server, language: "ja"))
    #expect(request.url?.absoluteString == "wss://box.example:4096/api/omp/transcribe/stream?language=ja")
    #expect(request.value(forHTTPHeaderField: "Authorization") != nil)
    #expect(OpenCodeClient.liveTranscriptionError(status: 501).isUnsupported)
    #expect(OpenCodeClient.liveTranscriptionError(status: 502).statusCode == 502)
  }

  @Test func recordedAudioStreamsWhatWasHeardThenWhatFollows() async throws {
    let recorded = DictationRecordedAudio()
    func buffer(_ sample: Int16) throws -> AVAudioPCMBuffer {
      let buffer = try #require(AVAudioPCMBuffer(pcmFormat: DictationRecordedAudio.format, frameCapacity: 1))
      buffer.frameLength = 1
      buffer.int16ChannelData?[0][0] = sample
      return buffer
    }
    recorded.append(try buffer(1))
    let chunks = recorded.chunks()
    recorded.append(try buffer(2))
    recorded.end()
    var heard: [Data] = []
    for await chunk in chunks { heard.append(chunk) }
    #expect(heard == [Data([1, 0]), Data([2, 0])])
  }

  @Test func liveWordsShowOnlyWhileARecordingHoldsThem() {
    var state = DictationFeature.State()
    state.showsLiveWords = true
    state.base = "Typed "
    state.hold = .init(text: "Typed")
    #expect(state.liveWords.isEmpty)
    #expect(state.show("hello there") == nil)
    #expect(state.liveWords == "hello there")
    state.hold = nil
    #expect(state.liveWords.isEmpty)

    state.showsLiveWords = false
    state.hold = .init(text: "Typed")
    _ = state.show("hidden")
    #expect(state.liveWords.isEmpty)
  }

  @Test func newWordsFadeInBehindTheOnesAlreadyShown() {
    #expect(DictationWordsRenderer.opacity(index: 0, revealed: 0) == 0)
    #expect(DictationWordsRenderer.opacity(index: 0, revealed: 20) == 1)
    #expect(DictationWordsRenderer.opacity(index: 20, revealed: 20) == 0)
  }

  @Test func withoutALanguageTheServerDetectsIt() throws {
    let request = try #require(OpenCodeClient.transcribeRequest(server, audio: Data(), mime: "audio/wav", language: nil))
    let url = try #require(request.url)
    #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == nil)
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "audio/wav")
  }
}
