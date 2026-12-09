import AVFoundation
import Flutter
import UIKit

/// Joins a download's picture file and sound file into one .mp4. iOS gives the app no ffmpeg, so a video download is two
/// files (see QueueItem.audioPath) and the picture alone is silent.
///
/// The passthrough preset copies the streams into a new container
/// without re-encoding: quality is untouched and it takes seconds, not
/// minutes. The files iOS downloads are H.264 and AAC, which it accepts.
/// Anything else fails and Dart says so.
class MediaMergePlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "mytube/media_merge", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(MediaMergePlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "merge":
      guard let args = call.arguments as? [String: String],
        let video = args["video"], let audio = args["audio"], let out = args["out"]
      else {
        result(FlutterError(code: "bad_args", message: "video, audio and out are required", details: nil))
        return
      }
      merge(video: video, audio: audio, out: out, args: args, result: result)
    case "extractAudio":
      guard let args = call.arguments as? [String: String],
        let src = args["src"], let out = args["out"]
      else {
        result(FlutterError(code: "bad_args", message: "src and out are required", details: nil))
        return
      }
      extractAudio(src: src, out: out, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Writes the sound of a file to an .m4a, for sharing it on its own.
  /// iOS has no mp3 encoder, so this is AAC: the sound re-wrapped, which
  /// takes seconds, and which every app that takes an mp3 takes too.
  private func extractAudio(src: String, out: String, result: @escaping FlutterResult) {
    let asset = AVURLAsset(url: URL(fileURLWithPath: src))
    guard let export = AVAssetExportSession(
      asset: asset, presetName: AVAssetExportPresetAppleM4A)
    else {
      result(FlutterError(code: "failed", message: "no export session for this file", details: nil))
      return
    }
    try? FileManager.default.removeItem(atPath: out)
    export.outputURL = URL(fileURLWithPath: out)
    export.outputFileType = .m4a
    var background = UIBackgroundTaskIdentifier.invalid
    background = UIApplication.shared.beginBackgroundTask(withName: "mytube.extract") {
      UIApplication.shared.endBackgroundTask(background)
      background = .invalid
    }
    Task {
      await export.export()
      DispatchQueue.main.async {
        if background != .invalid {
          UIApplication.shared.endBackgroundTask(background)
        }
        if export.status == .completed {
          result(out)
        } else {
          try? FileManager.default.removeItem(atPath: out)
          result(FlutterError(
            code: "failed", message: export.error?.localizedDescription ?? "extract failed",
            details: nil))
        }
      }
    }
  }

  private func merge(
    video: String, audio: String, out: String, args: [String: String],
    result: @escaping FlutterResult) {
    let videoAsset = AVURLAsset(url: URL(fileURLWithPath: video))
    let audioAsset = AVURLAsset(url: URL(fileURLWithPath: audio))
    // A merge of a big video can outlast the app being on screen: ask iOS
    // for the time to finish it. Begun here, on the main thread.
    var background = UIBackgroundTaskIdentifier.invalid
    background = UIApplication.shared.beginBackgroundTask(withName: "mytube.merge") {
      UIApplication.shared.endBackgroundTask(background)
      background = .invalid
    }
    // Flutter wants its replies on the main thread.
    func finish(_ value: Any?) {
      DispatchQueue.main.async {
        if background != .invalid {
          UIApplication.shared.endBackgroundTask(background)
          background = .invalid
        }
        result(value)
      }
    }
    Task {
      do {
        let composition = AVMutableComposition()
        let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        guard let sourceVideo = videoTracks.first, let sourceAudio = audioTracks.first else {
          throw NSError(domain: "merge", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "a file has no picture or no sound track"])
        }
        // How long the files really are. A track's own timeRange cannot be
        // trusted here: on iPadOS 27 it came back as twice the file's
        // length, and the merged file then claimed the doubled length,
        // with the player showing 1:39 for a 49 minute video. The asset's
        // duration, the length yt-dlp reported for the video, and each
        // file's own shortest answer bound it instead.
        let videoRange = try await sourceVideo.load(.timeRange)
        let audioRange = try await sourceAudio.load(.timeRange)
        let videoLength = try await videoAsset.load(.duration)
        let audioLength = try await audioAsset.load(.duration)
        var length = CMTimeMinimum(
          CMTimeMinimum(videoRange.duration, audioRange.duration),
          CMTimeMinimum(videoLength, audioLength))
        var expectedNote = ""
        if let expected = args["seconds"].flatMap(Double.init), expected > 0 {
          // The doubled answers are half the truth at the very least, so
          // a length far below half of them is not to be believed: it
          // would cut the video short.
          if expected < 0.4 * CMTimeMinimum(videoLength, audioLength).seconds {
            throw NSError(domain: "merge", code: 3, userInfo: [
              NSLocalizedDescriptionKey:
                "expected \(expected)s is far shorter than the files"])
          }
          // yt-dlp rounds to whole seconds, so half a second of room.
          length = CMTimeMinimum(length, CMTime(seconds: expected + 0.5, preferredTimescale: 600))
          expectedNote = " expected \(expected)s"
        }
        let nominal = try await sourceVideo.load(.nominalFrameRate)
        let note = "fps \(nominal) track video \(videoRange.duration.seconds)s audio \(audioRange.duration.seconds)s"
          + " asset video \(videoLength.seconds)s audio \(audioLength.seconds)s\(expectedNote)"
          + " -> \(length.seconds)s"
        let range = CMTimeRange(start: .zero, duration: length)
        let tracks = (
          composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
          composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        )
        try tracks.0?.insertTimeRange(range, of: sourceVideo, at: .zero)
        try tracks.1?.insertTimeRange(range, of: sourceAudio, at: .zero)
        tracks.0?.preferredTransform = try await sourceVideo.load(.preferredTransform)

        try? FileManager.default.removeItem(atPath: out)
        guard let export = AVAssetExportSession(
          asset: composition, presetName: AVAssetExportPresetPassthrough)
        else {
          throw NSError(domain: "merge", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "no export session for these files"])
        }
        export.outputURL = URL(fileURLWithPath: out)
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        export.timeRange = range
        await export.export()
        switch export.status {
        case .completed:
          let made = try await AVURLAsset(url: URL(fileURLWithPath: out)).load(.duration)
          // The output must be as long as what was asked for. A shorter
          // one has lost the end of the video, and the caller deletes the
          // two files it was made from.
          if abs(made.seconds - length.seconds) > 2 {
            throw NSError(domain: "merge", code: 4, userInfo: [
              NSLocalizedDescriptionKey:
                "merged file is \(made.seconds)s, expected \(length.seconds)s"])
          }
          finish("\(out)|\(note) out \(made.seconds)s")
        default:
          try? FileManager.default.removeItem(atPath: out)
          finish(FlutterError(
            code: "failed", message: export.error?.localizedDescription ?? "merge failed",
            details: nil))
        }
      } catch {
        try? FileManager.default.removeItem(atPath: out)
        finish(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
      }
    }
  }
}
