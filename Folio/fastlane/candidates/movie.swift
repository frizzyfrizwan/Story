// Trims a simulator recording and fits it to Apple's app preview size.
//
//   swift fastlane/candidates/movie.swift <in.mov> <out.mp4> <start> <end> iPhone|iPad
//
// Start and end are seconds into the recording. Nothing is added or sped up.
import AVFoundation

let arguments = CommandLine.arguments
guard arguments.count == 6, let start = Double(arguments[3]), let end = Double(arguments[4]) else {
    fatalError("movie.swift <in.mov> <out.mp4> <start> <end> iPhone|iPad")
}
let size = arguments[5] == "iPad" ? CGSize(width: 1200, height: 1600) : CGSize(width: 886, height: 1920)
let output = URL(fileURLWithPath: arguments[2])
try? FileManager.default.removeItem(at: output)

let asset = AVURLAsset(url: URL(fileURLWithPath: arguments[1]))
let track = try await asset.loadTracks(withMediaType: .video)[0]
let natural = try await track.load(.naturalSize)
let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))

let composition = AVMutableComposition()
let cut = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
try cut.insertTimeRange(range, of: track, at: .zero)

let scale = min(size.width / natural.width, size.height / natural.height)
let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: cut)
layer.setTransform(CGAffineTransform(scaleX: scale, y: scale).concatenating(
    CGAffineTransform(translationX: (size.width - natural.width * scale) / 2, y: (size.height - natural.height * scale) / 2)), at: .zero)
let instruction = AVMutableVideoCompositionInstruction()
instruction.timeRange = CMTimeRange(start: .zero, duration: range.duration)
instruction.layerInstructions = [layer]
let video = AVMutableVideoComposition()
video.renderSize = size
video.frameDuration = CMTime(value: 1, timescale: 30)
video.instructions = [instruction]

let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)!
export.videoComposition = video
try await export.export(to: output, as: .mp4)
print("\(output.lastPathComponent): \(Int(size.width)) x \(Int(size.height)), \(String(format: "%.1f", range.duration.seconds)) s")
