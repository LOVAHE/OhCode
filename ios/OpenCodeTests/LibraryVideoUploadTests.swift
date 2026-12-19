import AVFoundation
import ComposableArchitecture
import Foundation
import Testing
import UIKit
@testable import OpenCode

/// A video picked in the photo sheet uploads its movie, as an All Photos
/// pick does, never a frame of it as a JPEG (opencode-ios#496).
@MainActor
struct LibraryVideoUploadTests {
  private let server = OpenCodeServer(url: "http://localhost:4096", username: "", password: "")
  private let session = OpenCodeSession(id: "ses_1", title: "Clips", projectID: "p", directory: "/project", updatedAt: .now)
  /// A QuickTime header and 300 KB more: bigger than any poster frame.
  private let movie = Data([0, 0, 0, 0x14]) + Data("ftypqt  ".utf8) + Data([0, 0, 0, 0]) + Data("qt  ".utf8)
    + Data(repeating: 7, count: 300 * 1024)

  /// The movie as the picker hands it over: staged under `id`, with its tile.
  private func stage(_ data: Data, named name: String, id: UUID = UUID()) async throws -> ComposerStagedFile {
    let folder = FileManager.default.temporaryDirectory.appending(component: "LibraryVideo-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(component: name)
    try data.write(to: source)
    let staged = try ComposerFileStaging.stage(source, id: id)
    return await ComposerMoviePoster.adding(to: staged)
  }

  @Test func aPickedVideoUploadsItsWholeMovieAsAVideoFile() async throws {
    let videoID = UUID()
    let file = try await stage(movie, named: "IMG_0001.MOV", id: videoID)
    defer { ComposerFileStaging.discard(file.url) }
    #expect(file.id == videoID, "The chip keeps the attachment ID chosen at the pick")
    #expect(file.name == "IMG_0001.MOV")
    #expect(file.mime == "video/quicktime")
    #expect(file.size == Int64(movie.count))
    #expect(try Data(contentsOf: file.url) == movie)

    // It goes up whole and is sent as a video reference, never image/jpeg.
    let uploaded = LockIsolated<[Int]>([])
    let path = "/tmp/opencode/uploads/u/IMG_0001.MOV"
    let store = TestStore(initialState: SessionFeature.State(server: server, session: session, cachedItems: [])) {
      SessionFeature()
    } withDependencies: {
      $0.openCodeClient.uploadFile = { _, _, url, _ in
        uploaded.withValue { $0.append((try? Data(contentsOf: url))?.count ?? -1) }
        return AsyncThrowingStream { continuation in
          continuation.yield(.finished(path: path))
          continuation.finish()
        }
      }
    }
    await store.send(.filesStaged([file])) {
      $0.pendingFiles = [ComposerFileAttachment(file)]
    }
    await store.receive(.fileUploadFinished(id: videoID, .success(path))) {
      $0.pendingFiles[0].status = .uploaded(path: path)
    }
    #expect(uploaded.value == [movie.count])
    #expect(store.state.pendingFiles.map(\.reference) == [OpenCodeFileReference(name: "IMG_0001.MOV", mime: "video/quicktime", path: path)])
    #expect(store.state.pendingAttachments.isEmpty, "No poster frame rides along as an image")
  }

  /// A real 2 s QuickTime movie, 64 × 48, so the tile has a frame to read.
  private static func writeMovie(to url: URL, seconds: Double = 2) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48,
    ])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for time in [0, seconds - 0.1] {
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer)
      let frame = try #require(buffer)
      CVPixelBufferLockBaseAddress(frame, [])
      memset(CVPixelBufferGetBaseAddress(frame), 0x80, CVPixelBufferGetDataSize(frame))
      CVPixelBufferUnlockBaseAddress(frame, [])
      while !input.isReadyForMoreMediaData { await Task.yield() }
      #expect(adaptor.append(frame, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600)))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
    await writer.finishWriting()
    #expect(writer.status == .completed)
  }

  /// The tile shows the video's frame and a 0:02 badge; the movie itself is
  /// what's sent.
  @Test func aPhotosVideoTileShowsItsFrameAndLength() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(component: "LibraryVideoTile-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(component: "IMG_0002.MOV")
    try await Self.writeMovie(to: source)
    let bytes = try Data(contentsOf: source)

    let id = UUID()
    let file = try await stage(bytes, named: "IMG_0002.MOV", id: id)
    defer { ComposerFileStaging.discard(file.url) }
    #expect(file.id == id)
    #expect(file.mime == "video/quicktime")
    #expect(try Data(contentsOf: file.url) == bytes, "The movie is sent as it is; the frame is only drawn")
    let poster = try #require(file.poster.flatMap(UIImage.init(data:)))
    #expect(poster.size.width > 0)
    let duration = try #require(file.videoDuration)
    #expect(abs(duration - 2) < 0.05)
    #expect(ClockText.duration(duration) == "0:02")

    let attachment = ComposerFileAttachment(file)
    #expect(attachment.poster == file.poster && attachment.videoDuration == file.videoDuration)
    // Tapped, it opens on its frame, and the flight carries its × and badge.
    let preview = try #require(ComposerPhotoViewer.preview(attachments: [], files: [attachment], selected: id))
    #expect(preview.pages.first?.image != nil)
    #expect(preview.pages.first?.videoURL != nil)
    let accessories = ComposerPhotoViewer.flightAccessories(mediaID: ComposerPhotoViewer.mediaID(id), attachments: [], files: [attachment])
    #expect(accessories.map(\.corner) == [.topTrailing, .bottomLeading])
  }

  /// A movie whose frame can't be read keeps the file card.
  @Test func aMovieWithoutAFrameKeepsTheFileCard() async throws {
    let file = try await stage(movie, named: "broken.mov")
    defer { ComposerFileStaging.discard(file.url) }
    #expect(file.poster == nil && file.videoDuration == nil)
    #expect(ComposerPhotoViewer.flightAccessories(mediaID: ComposerPhotoViewer.mediaID(file.id), attachments: [], files: [ComposerFileAttachment(file)]).isEmpty)
  }
}
