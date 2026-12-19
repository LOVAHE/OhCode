import AVFAudio
import Foundation
import Sharing
import Synchronization

nonisolated enum DictationEngineChoice: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
  case server
  case onDevice = "on-device"

  var id: Self { self }

  var title: String {
    switch self {
    case .server: "Server (Codex)"
    case .onDevice: "On This iPhone"
    }
  }
}

nonisolated struct DictationCloud: Sendable {
  var serverID: String
  var transcribe: @Sendable (_ audio: Data, _ mime: String, _ language: String?) async throws -> String
}

nonisolated struct DictationPress: Sendable {
  var keyboard: String?
  var cloud: DictationCloud?

  init(keyboard: String? = nil, cloud: DictationCloud? = nil) {
    self.keyboard = keyboard
    self.cloud = cloud
  }
}

nonisolated enum DictationRoute: Equatable, Sendable {
  case server
  case onDevice

  static func choose(_ choice: DictationEngineChoice, serverLacksRoute: Bool, isOffline: Bool) -> Self {
    choice == .server && !serverLacksRoute && !isOffline ? .server : .onDevice
  }

  static func current(serverID: String) -> Self {
    @Shared(.dictationEngine) var choice
    @Shared(.dictationTranscribeUnsupportedServerIDs) var unsupported
    return choose(
      choice,
      serverLacksRoute: unsupported.contains(serverID),
      isOffline: NetworkPathMonitor.shared.current?.isOffline == true
    )
  }
}

nonisolated enum DictationCloudFallback: Equatable, Sendable {
  case unsupported
  case failed

  static let deadline: Duration = .seconds(20)
  static let notice = "Transcribed on this iPhone: the server couldn’t."

  static func after(_ error: any Error) -> Self {
    if let error = error as? OpenCodeClientError,
       error.isUnsupported || error.statusCode.map(OpenCodeClient.missingRouteStatuses.contains) == true {
      return .unsupported
    }
    return .failed
  }

  static func note(_ error: any Error, serverID: String) -> Self {
    let fallback = after(error)
    if fallback == .unsupported {
      @Shared(.dictationTranscribeUnsupportedServerIDs) var unsupported
      $unsupported.withLock { _ = $0.insert(serverID) }
    }
    return fallback
  }
}

nonisolated struct DictationCloudTimeout: Error {}

nonisolated enum DictationSettings {
  static func manualLanguage() -> String? {
    @Shared(.dictationLanguage) var manual
    return manual.isEmpty ? nil : manual
  }

  static func rememberedKeyboard() -> String? {
    @Shared(.dictationKeyboardLanguage) var remembered
    return remembered.isEmpty ? nil : remembered
  }

  static func serverLanguage(keyboard: String?) -> String? {
    DictationLanguage.serverCode(
      manual: manualLanguage(),
      keyboard: keyboard,
      remembered: rememberedKeyboard(),
      preferred: Locale.preferredLanguages,
      current: Locale.current.identifier(.bcp47)
    )
  }

  static func resolve(keyboard: String?, supported: DictationLocaleSupport) -> DictationLocale? {
    DictationLanguage.resolve(
      manual: manualLanguage(),
      keyboard: keyboard,
      remembered: rememberedKeyboard(),
      preferred: Locale.preferredLanguages,
      current: Locale.current.identifier(.bcp47),
      supported: supported
    )
  }
}

extension SharedKey where Self == InMemoryKey<Set<String>>.Default {
  nonisolated static var dictationTranscribeUnsupportedServerIDs: Self {
    Self[.inMemory("dictation-transcribe-unsupported-servers"), default: []]
  }
}

nonisolated final class DictationRecordedAudio: Sendable {
  nonisolated(unsafe) static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
  static let maxBytes = 16_000 * 2 * 60 * 10

  private struct State: @unchecked Sendable {
    var buffers: [AVAudioPCMBuffer] = []
    var bytes = 0
    var ended = false
    var waiting: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex(State())

  func append(_ buffer: AVAudioPCMBuffer) {
    state.withLock { state in
      let size = DictationPendingAudio.byteCount(of: buffer)
      guard !state.ended, buffer.frameLength > 0, state.bytes + size <= Self.maxBytes else { return }
      state.buffers.append(buffer)
      state.bytes += size
    }
  }

  func end() {
    let waiting = state.withLock { state in
      state.ended = true
      defer { state.waiting = [] }
      return state.waiting
    }
    for continuation in waiting { continuation.resume() }
  }

  func ended() async {
    await withCheckedContinuation { continuation in
      let done = state.withLock { state in
        if state.ended { return true }
        state.waiting.append(continuation)
        return false
      }
      if done { continuation.resume() }
    }
  }

  var buffers: [AVAudioPCMBuffer] { state.withLock { $0.buffers } }

  var isEmpty: Bool { state.withLock { $0.bytes == 0 } }
}

nonisolated enum DictationAudioEncoding {
  struct Encoded: Sendable {
    var data: Data
    var mime: String
  }

  static let bitRate = 24_000

  @concurrent
  static func encode(_ audio: DictationRecordedAudio) async -> Encoded? {
    let buffers = audio.buffers
    guard !buffers.isEmpty else { return nil }
    if let data = try? m4a(buffers) { return Encoded(data: data, mime: "audio/mp4") }
    return wav(buffers).map { Encoded(data: $0, mime: "audio/wav") }
  }

  static func m4a(_ buffers: [AVAudioPCMBuffer]) throws -> Data {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("dictation-\(UUID().uuidString)")
      .appendingPathExtension("m4a")
    defer {
      do {
        try FileManager.default.removeItem(at: url)
      } catch {
        AppLog.voice.error("Couldn’t remove the dictation recording: \((error as NSError).code)")
      }
    }
    let file = try AVAudioFile(
      forWriting: url,
      settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: DictationRecordedAudio.format.sampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: bitRate,
      ],
      commonFormat: .pcmFormatInt16,
      interleaved: true
    )
    for buffer in buffers { try file.write(from: buffer) }
    file.close()
    return try Data(contentsOf: url)
  }

  static func wav(_ buffers: [AVAudioPCMBuffer]) -> Data? {
    var audio = VoicePromptAudio(limit: .max)
    for buffer in buffers where !audio.append(buffer) { return nil }
    return audio.finish()
  }

  static func within<Value: Sendable>(
    _ deadline: Duration,
    _ operation: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
      group.addTask { try await operation() }
      group.addTask {
        try await Task.sleep(for: deadline)
        throw DictationCloudTimeout()
      }
      defer { group.cancelAll() }
      guard let value = try await group.next() else { throw CancellationError() }
      return value
    }
  }
}
