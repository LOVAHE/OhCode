import AVFAudio
import Foundation
import Synchronization

nonisolated enum DictationPCM {
  /// Copies an `AVAudioPCMBuffer` whose backing memory belongs to a render tap.
  static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard buffer.frameLength > 0,
          let copied = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
    else { return nil }
    copied.frameLength = buffer.frameLength
    let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
    let destination = UnsafeMutableAudioBufferListPointer(copied.mutableAudioBufferList)
    for (from, to) in zip(source, destination) {
      guard let fromData = from.mData, let toData = to.mData else { return nil }
      memcpy(toData, fromData, Int(min(from.mDataByteSize, to.mDataByteSize)))
    }
    return copied
  }
}

/// Converts the microphone's `AVAudioPCMBuffer`s
/// to the mono 16-bit signed integer format `SpeechAnalyzer` expects.
nonisolated final class DictationAudioConverter: @unchecked Sendable {
  let targetFormat: AVAudioFormat
  private let expectedSourceFormat: AVAudioFormat?
  private var cachedSourceFormat: AVAudioFormat?
  private var converter: AVAudioConverter?

  init?(from expectedSourceFormat: AVAudioFormat? = nil, targetFormat: AVAudioFormat) {
    if let expectedSourceFormat {
      guard expectedSourceFormat.channelCount > 0,
            expectedSourceFormat.sampleRate > 0,
            expectedSourceFormat.sampleRate.isFinite
      else { return nil }
    }
    let validRate = targetFormat.sampleRate > 0 && targetFormat.sampleRate.isFinite
    let normalized: AVAudioFormat? = if targetFormat.commonFormat == .pcmFormatInt16,
                                        targetFormat.channelCount == 1,
                                        validRate {
      targetFormat
    } else {
      AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: validRate ? targetFormat.sampleRate : 16_000,
        channels: 1,
        interleaved: true
      )
    }
    guard let normalized else { return nil }
    self.targetFormat = normalized
    self.expectedSourceFormat = expectedSourceFormat
    if let expectedSourceFormat, expectedSourceFormat != normalized {
      guard let created = AVAudioConverter(from: expectedSourceFormat, to: normalized) else { return nil }
      created.primeMethod = .none
      cachedSourceFormat = expectedSourceFormat
      converter = created
    }
  }

  /// Converts `buffer` to `targetFormat`. When `ownsMemory` is false (an `AVAudioEngine`
  /// render tap), matching-format buffers are copied so reusable tap memory never aliases.
  func convert(_ buffer: AVAudioPCMBuffer, ownsMemory: Bool = false) -> AVAudioPCMBuffer? {
    let source = buffer.format
    if let expectedSourceFormat, source != expectedSourceFormat { return nil }
    guard buffer.frameLength > 0,
          source.channelCount > 0,
          source.sampleRate > 0,
          source.sampleRate.isFinite
    else { return nil }
    if source == targetFormat {
      return ownsMemory ? buffer : DictationPCM.copy(buffer)
    }
    if cachedSourceFormat != source {
      cachedSourceFormat = source
      converter = AVAudioConverter(from: source, to: targetFormat)
      converter?.primeMethod = .none
    }
    guard let converter else { return nil }
    let ratio = targetFormat.sampleRate / source.sampleRate
    let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
    guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
    var supplied = false
    var error: NSError?
    converter.convert(to: converted, error: &error) { _, status in
      if supplied {
        status.pointee = .noDataNow
        return nil
      }
      supplied = true
      status.pointee = .haveData
      return buffer
    }
    guard error == nil, converted.frameLength > 0 else { return nil }
    return converted
  }
}

/// Audio captured before `SpeechAnalyzer` is ready (the model warming up or
/// downloading), held in its source format and replayed in order once it
/// connects, so the first word spoken on touch-down is never lost. Bounded
/// by bytes: past `capacity` the newest buffers are dropped, keeping the
/// start of what was said.
nonisolated struct DictationPendingAudio: @unchecked Sendable {
  /// About 32 s of 48 kHz mono Float32 (the usual hardware tap).
  static let defaultCapacity = 6 * 1_048_576

  let capacity: Int
  private(set) var buffers: [AVAudioPCMBuffer] = []
  private(set) var bytes = 0

  init(capacity: Int = DictationPendingAudio.defaultCapacity) {
    self.capacity = capacity
  }

  static func byteCount(of buffer: AVAudioPCMBuffer) -> Int {
    Int(buffer.frameLength) * Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
      * (buffer.format.isInterleaved ? 1 : Int(buffer.format.channelCount))
  }

  /// Keeps `buffer` if it fits, copied unless this owns its memory (a
  /// render tap reuses its own).
  @discardableResult
  mutating func append(_ buffer: AVAudioPCMBuffer, ownsMemory: Bool = true) -> Bool {
    let size = Self.byteCount(of: buffer)
    guard buffer.frameLength > 0, bytes + size <= capacity,
          let kept = ownsMemory ? buffer : DictationPCM.copy(buffer) else { return false }
    buffers.append(kept)
    bytes += size
    return true
  }

  /// Hands back everything held, oldest first, and empties.
  mutating func drain() -> [AVAudioPCMBuffer] {
    defer { removeAll() }
    return buffers
  }

  mutating func removeAll() {
    buffers = []
    bytes = 0
  }
}

/// The analyzer already receives mono PCM16. Reserve the WAV header up front
/// so finishing a long press never copies its entire recording on the UI thread.
nonisolated struct VoicePromptAudio {
  var bytes = Data(count: 44)
  var rate: UInt32 = 0
  var limit = AttachmentFileType.maxInlineBytes

  mutating func append(_ pcm: AVAudioPCMBuffer) -> Bool {
    let size = Int(pcm.frameLength) * 2
    guard let samples = pcm.int16ChannelData?[0], pcm.format.channelCount == 1,
          let hz = UInt32(exactly: pcm.format.sampleRate), hz > 0, hz <= UInt32.max / 2,
          rate == 0 || rate == hz, bytes.count + size <= limit else { return false }
    rate = hz
    bytes.append(UnsafeRawBufferPointer(start: samples, count: size).bindMemory(to: UInt8.self))
    return true
  }

  mutating func finish() -> Data? {
    guard bytes.count > 44 else { return nil }
    let size = UInt32(bytes.count - 44)
    var header = Data("RIFF".utf8)
    func write<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
    }
    write(size + 36)
    header.append(contentsOf: "WAVEfmt ".utf8)
    write(UInt32(16))
    write(UInt16(1)) // PCM
    write(UInt16(1)) // mono
    write(rate)
    write(rate * 2)
    write(UInt16(2))
    write(UInt16(16))
    header.append(contentsOf: "data".utf8)
    write(size)
    bytes.replaceSubrange(0..<44, with: header)
    return bytes
  }
}

/// Thread-safe bridge from an audio render tap to a speech
/// analyzer: holds pre-warmup buffers in `DictationPendingAudio` until `connect`, then
/// converts and delivers mono Int16 buffers in order.
nonisolated final class DictationAudioStream: Sendable {
  private struct State: @unchecked Sendable {
    var pending: DictationPendingAudio
    var converter: DictationAudioConverter?
    var deliver: (@Sendable (AVAudioPCMBuffer) -> Void)?
    var finish: (@Sendable () -> Void)?
    var ended = false
    var discarded = false
    var audio: VoicePromptAudio?

    mutating func feed(_ buffer: AVAudioPCMBuffer?, to deliver: @Sendable (AVAudioPCMBuffer) -> Void) {
      guard let buffer else {
        audio = nil
        return
      }
      if audio?.append(buffer) == false { audio = nil }
      deliver(buffer)
    }
  }

  private let state: Mutex<State>

  init(capacity: Int = DictationPendingAudio.defaultCapacity, capturesAudio: Bool = false) {
    state = Mutex(State(
      pending: DictationPendingAudio(capacity: capacity),
      audio: capturesAudio ? VoicePromptAudio() : nil
    ))
  }

  /// Only a complete recording may replace the transcript in a voice prompt.
  func takeAudio() -> Data? {
    state.withLock { state in
      defer { state.audio = nil }
      guard state.ended, !state.discarded else { return nil }
      return state.audio?.finish()
    }
  }

  func append(_ buffer: AVAudioPCMBuffer, ownsMemory: Bool = false) {
    state.withLock { state in
      guard !state.ended, !state.discarded else { return }
      if let converter = state.converter, let deliver = state.deliver {
        state.feed(converter.convert(buffer, ownsMemory: ownsMemory), to: deliver)
      } else if !state.pending.append(buffer, ownsMemory: ownsMemory) {
        state.audio = nil
      }
    }
  }

  @discardableResult
  func connect(
    converter: DictationAudioConverter?,
    deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
    finish: @escaping @Sendable () -> Void
  ) -> Bool {
    state.withLock { state in
      guard !state.discarded, let converter else {
        state.pending.removeAll()
        state.audio = nil
        finish()
        return false
      }
      for buffered in state.pending.drain() {
        state.feed(converter.convert(buffered, ownsMemory: true), to: deliver)
      }
      state.converter = converter
      state.deliver = deliver
      state.finish = finish
      if state.ended { finish() }
      return true
    }
  }

  func end() {
    state.withLock { state in
      state.ended = true
      state.finish?()
    }
  }

  func discard() {
    state.withLock { state in
      state.pending.removeAll()
      state.discarded = true
      state.audio = nil
      state.ended = true
      state.finish?()
    }
  }

  var isDiscarded: Bool { state.withLock { $0.discarded } }
}
