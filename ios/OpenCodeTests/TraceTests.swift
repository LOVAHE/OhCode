import ComposableArchitecture
import Foundation
import Testing
import UIKit
@testable import OpenCode

nonisolated private func temporaryDirectory() -> URL {
  FileManager.default.temporaryDirectory.appending(component: "reports-test-\(UUID().uuidString)", directoryHint: .isDirectory)
}

nonisolated private func event(_ name: String, at seconds: TimeInterval = 0, wall: Date = Date(timeIntervalSince1970: 1_000), kind: DiagnosticsEvent.Kind = .mark) -> DiagnosticsEvent {
  DiagnosticsEvent(id: UUID(), kind: kind, monotonicSeconds: seconds, wallDate: wall, name: name)
}

struct DiagnosticsJournalTests {
  @Test func rotatesWithinTwoSegmentsAndHandsTheTailToTheNextRun() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = DiagnosticsJournal(directory: directory, segmentBytes: 4_000)
    #expect(journal.open(recording: true).endedUnexpectedly == false)
    for index in 0..<400 { journal.append(event("event_\(index)", at: Double(index))) }
    journal.flush()

    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
    let total = try files.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
    #expect(total <= 2 * 4_000)
    let written = journal.currentRunEvents()
    #expect(written.last?.name == "event_399")
    #expect(written.count < 400)

    // The next launch reads this run as its previous one, newest last.
    let next = DiagnosticsJournal(directory: directory, segmentBytes: 4_000)
    _ = next.open(recording: true)
    #expect(next.previousRunEvents().map(\.name) == written.map(\.name))
    #expect(next.currentRunEvents().isEmpty)
  }

  @Test func aRunThatEndsInTheForegroundIsUnexpected() {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = DiagnosticsJournal(directory: directory)
    _ = first.open(recording: true)
    first.append(event("launched"))
    first.markForeground()
    first.flush()
    #expect(DiagnosticsJournal(directory: directory).open(recording: true).endedUnexpectedly)

    let second = DiagnosticsJournal(directory: directory)
    _ = second.open(recording: true)
    second.append(event("launched"))
    second.markForeground()
    second.markBackground(waits: true)  // waited for, as at termination
    #expect(DiagnosticsJournal(directory: directory).open(recording: true).endedUnexpectedly == false)
  }

  @Test func recorderPersistsEventsAndForgetsThemWhenTurnedOff() {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let journal = DiagnosticsJournal(directory: directory)
    let recorder = DiagnosticsRecorder(defaults: nil, defaultEnabled: true, journal: journal)
    #expect(recorder.isEnabled)
    recorder.recordMark("app_launch", sessionID: nil)
    journal.flush()
    #expect(journal.currentRunEvents().map(\.name) == ["app_launch"])

    recorder.setEnabled(false)
    journal.flush()
    #expect(journal.currentRunEvents().isEmpty)
    #expect(journal.previousRunEvents().isEmpty)
  }
}

struct InternalBuildTests {
  @Test func debugAndTestFlightRecordButTheAppStoreDoesNot() {
    #expect(InternalBuild.detect(isDebug: true, receiptURL: nil))
    #expect(InternalBuild.detect(isDebug: false, receiptURL: URL(fileURLWithPath: "/app/StoreKit/sandboxReceipt")))
    #expect(!InternalBuild.detect(isDebug: false, receiptURL: URL(fileURLWithPath: "/app/StoreKit/receipt")))
    #expect(!InternalBuild.detect(isDebug: false, receiptURL: nil))
  }

  @Test func recordingDefaultsOnOnlyWhereAsked() throws {
    #expect(DiagnosticsRecorder(defaults: nil, defaultEnabled: true).isEnabled)
    #expect(!DiagnosticsRecorder(defaults: nil).isEnabled)
    let suite = "diagnostics-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: DiagnosticsRecorder.defaultsKey)
    // Turning the toggle off sticks, even in builds that default on.
    #expect(!DiagnosticsRecorder(defaults: defaults, defaultEnabled: true).isEnabled)
  }

  @Test func voiceExcerptsFollowIncludeTranscripts() throws {
    let suite = "diagnostics-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let recorder = DiagnosticsRecorder(enabled: true, defaults: defaults, defaultEnabled: true)
    recorder.recordVoice("voice_user_transcript", sessionID: "ses_1", detail: "item=a", excerpt: String(repeating: "word ", count: 60))
    let first = try #require(recorder.snapshot().first)
    #expect(first.kind == .voice)
    #expect(first.excerpt?.count == DiagnosticsRecorder.excerptLimit)
    #expect(first.excerpt?.hasSuffix("…") == true)
    #expect(recorder.exportText().contains("voice_user_transcript item=a “word word"))
    recorder.setIncludesTranscripts(false)
    recorder.recordVoice("voice_user_transcript", sessionID: "ses_1", detail: "item=b", excerpt: "secret")
    let events = recorder.snapshot()
    #expect(events.map(\.kind) == [.voice, .voice])
    #expect(events.allSatisfy { $0.excerpt == nil })
    #expect(!recorder.exportText().contains("secret"))
  }
}

struct DiagnosticsPrivacyTests {
  @Test func turningTranscriptsOffForgetsEveryExcerpt() throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let suite = "diagnostics-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    // A previous run that kept an excerpt.
    let earlier = DiagnosticsJournal(directory: directory, build: "1 (1)")
    _ = earlier.open(recording: true)
    var spoken = event("voice_user_transcript", kind: .voice)
    spoken.excerpt = "my bank password is hunter2"
    earlier.append(spoken)
    earlier.flush()

    let journal = DiagnosticsJournal(directory: directory, build: "1 (1)")
    let recorder = DiagnosticsRecorder(defaults: defaults, defaultEnabled: true, journal: journal)
    recorder.recordVoice("voice_user_transcript", sessionID: nil, excerpt: "call my mother")
    journal.flush()
    #expect(recorder.snapshot().first?.excerpt == "call my mother")
    #expect(recorder.previousRunEvents().first?.excerpt == "my bank password is hunter2")

    recorder.setIncludesTranscripts(false)
    journal.flush()
    #expect(recorder.snapshot().allSatisfy { $0.excerpt == nil })
    #expect(recorder.previousRunEvents().allSatisfy { $0.excerpt == nil })
    #expect(journal.currentRunEvents().allSatisfy { $0.excerpt == nil })
    #expect(journal.previousRunEvents().allSatisfy { $0.excerpt == nil })
    let onDisk = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .map { String(decoding: (try? Data(contentsOf: $0)) ?? Data(), as: UTF8.self) }.joined()
    #expect(!onDisk.contains("hunter2"))
    #expect(!onDisk.contains("mother"))
    #expect(onDisk.contains("voice_user_transcript"), "The marks stay; only what was said goes")
  }

  @Test func pairingCodesAndFilePathsNeverReachTheTimeline() throws {
    #expect(DiagnosticsRecorder.redactedPath("/auth/connect/abc123-secret") == "/auth/connect/<redacted>")
    #expect(DiagnosticsRecorder.redactedPath("/api/fs/read/Users/kit/notes.md") == "/api/fs/read/<redacted>")
    #expect(DiagnosticsRecorder.redactedPath("/api/session/ses_1/message") == "/api/session/ses_1/message")
    let recorder = DiagnosticsRecorder(enabled: true, defaults: nil)
    let url = try #require(URL(string: "https://box.example/auth/connect/abc123-secret"))
    recorder.requestStarted(id: "pair", method: "GET", url: url, reason: "/auth/connect/abc123-secret")
    recorder.requestEnded(id: "pair", method: "GET", url: url, statusCode: 401, errorCategory: .unauthorized, decodedBytes: 0, contentEncoding: nil)
    let export = String(decoding: recorder.exportJSON(), as: UTF8.self) + recorder.exportText()
    #expect(!export.contains("abc123-secret"))
    #expect(export.contains("/auth/connect/<redacted>"))
  }

  @Test func changeNotificationsAreCoalesced() async throws {
    let recorder = DiagnosticsRecorder(enabled: true, defaults: nil)
    let posts = LockIsolated(0)
    let observer = NotificationCenter.default.addObserver(forName: DiagnosticsRecorder.didChange, object: recorder, queue: nil) { _ in
      posts.withValue { $0 += 1 }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    for index in 0..<300 { recorder.recordMark("mark_\(index)", sessionID: nil) }
    #expect(await eventually { posts.value > 0 })
    #expect((1...2).contains(posts.value), "\(posts.value) notifications for 300 events")
  }

  @Test func diagnosticsIndexesMetricsByRequest() {
    var metrics = event("network_metrics", kind: .networkMetrics)
    metrics.requestID = "r1"
    var end = event("request_end", kind: .requestEnd)
    end.requestID = "r1"
    #expect(DiagnosticsTroubleshootingView.metricsByRequest([end, metrics])["r1"]?.name == "network_metrics")
  }
}

struct CrashReportTests {
  @Test func anUpdateIsNotACrash() {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let old = DiagnosticsJournal(directory: directory, build: "0.1.0 (36)")
    _ = old.open(recording: true)
    old.append(event("launched"))
    old.markForeground()
    old.flush()
    // The update replaced the process while it was in the foreground.
    let updated = DiagnosticsJournal(directory: directory, build: "0.1.0 (37)").open(recording: true)
    #expect(updated.endedUnexpectedly == false)
  }
}
