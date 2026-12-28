import AVFoundation
import CoreMedia

/// Writes one AAC audio track to an .m4a file. It holds no chapter track:
/// with one, Music can't sync the song to an iCloud library.
enum M4AWriter {
    /// - Parameters:
    ///   - buffers: packets in play order; their timestamps are replaced.
    ///   - format: description used for every packet (see `rebuilt`).
    ///   - priming/remainder: outer gapless trims, written as iTunSMPB.
    static func write(to url: URL, buffers: [CMSampleBuffer], format: CMFormatDescription, sampleRate: Double, framesPerPacket: Int,
                      priming: Int, remainder: Int, metadata: [AVMetadataItem]) async throws {
        let rate = CMTimeScale(sampleRate)
        var sequence: [CMSampleBuffer] = []
        var clock = 0
        for b in buffers {
            sequence.append(try rebuilt(b, format: format, pts: CMTime(value: CMTimeValue(clock), timescale: rate)))
            clock += CMSampleBufferGetNumSamples(b) * framesPerPacket
        }
        guard let first = sequence.first, let last = sequence.last else { throw StitchError.writingFailed("nothing to write") }
        setTrimDuration(first, kCMSampleBufferAttachmentKey_TrimDurationAtStart, CMTime(value: CMTimeValue(priming), timescale: rate))
        setTrimDuration(last, kCMSampleBufferAttachmentKey_TrimDurationAtEnd, CMTime(value: CMTimeValue(remainder), timescale: rate))

        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .m4a) } catch {
            throw StitchError.writingFailed(error.localizedDescription)
        }
        writer.movieTimeScale = rate
        writer.metadata = metadata
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
        audio.expectsMediaDataInRealTime = false
        writer.add(audio)

        guard writer.startWriting() else { throw StitchError.writingFailed(writer.error?.localizedDescription ?? "can't start writing") }
        writer.startSession(atSourceTime: .zero)

        var audioIndex = 0
        var idle = ContinuousClock.now
        while audioIndex < sequence.count {
            if audio.isReadyForMoreMediaData {
                guard audio.append(sequence[audioIndex]) else {
                    throw StitchError.writingFailed(writer.error?.localizedDescription ?? "audio append failed")
                }
                audioIndex += 1
                idle = .now
            } else {
                if writer.status == .failed { throw StitchError.writingFailed(writer.error?.localizedDescription ?? "writer failed") }
                if ContinuousClock.now - idle > .seconds(20) { throw StitchError.writingFailed("the writer stopped accepting data") }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        audio.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw StitchError.writingFailed(writer.error?.localizedDescription ?? "unknown error") }
    }
}
