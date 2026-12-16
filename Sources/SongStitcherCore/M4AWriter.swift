import AVFoundation
import CoreMedia

struct Chapter {
    var title: String
    var start: Int      // frames
    var duration: Int   // frames
}

/// Writes one AAC audio track (plus optional chapters) to an .m4a file.
enum M4AWriter {
    /// - Parameters:
    ///   - buffers: packets in play order; their timestamps are replaced.
    ///   - format: description used for every packet (see `rebuilt`).
    ///   - priming/remainder: outer gapless trims, written as iTunSMPB.
    static func write(to url: URL, buffers: [CMSampleBuffer], format: CMFormatDescription, sampleRate: Double, framesPerPacket: Int,
                      priming: Int, remainder: Int, metadata: [AVMetadataItem], chapters: [Chapter]) async throws {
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

        var chapterInput: AVAssetWriterInput?
        var chapterSamples: [CMSampleBuffer] = []
        if !chapters.isEmpty {
            let textFormat = try chapterFormat()
            let input = AVAssetWriterInput(mediaType: .text, outputSettings: nil, sourceFormatHint: textFormat)
            input.expectsMediaDataInRealTime = false
            input.marksOutputTrackAsEnabled = false
            input.mediaTimeScale = rate
            if writer.canAdd(input) {
                writer.add(input)
                audio.addTrackAssociation(withTrackOf: input, type: AVAssetTrack.AssociationType.chapterList.rawValue)
                chapterInput = input
                chapterSamples = try chapters.map { try chapterSample($0, format: textFormat, rate: rate) }
            }
        }

        guard writer.startWriting() else { throw StitchError.writingFailed(writer.error?.localizedDescription ?? "can't start writing") }
        writer.startSession(atSourceTime: .zero)

        // The writer interleaves tracks by time and only takes more of one
        // track once the others have caught up, so feed each input whenever
        // it is ready rather than one after the other.
        var nextChapter = 0
        var audioIndex = 0
        var idle = ContinuousClock.now
        while audioIndex < sequence.count || (chapterInput != nil && nextChapter < chapterSamples.count) {
            var progressed = false
            if let chapterInput, nextChapter < chapterSamples.count, chapterInput.isReadyForMoreMediaData {
                guard chapterInput.append(chapterSamples[nextChapter]) else {
                    throw StitchError.writingFailed(writer.error?.localizedDescription ?? "chapter append failed")
                }
                nextChapter += 1
                if nextChapter == chapterSamples.count { chapterInput.markAsFinished() }
                progressed = true
            }
            if audioIndex < sequence.count, audio.isReadyForMoreMediaData {
                guard audio.append(sequence[audioIndex]) else {
                    throw StitchError.writingFailed(writer.error?.localizedDescription ?? "audio append failed")
                }
                audioIndex += 1
                if audioIndex == sequence.count { audio.markAsFinished() }
                progressed = true
            }
            if progressed {
                idle = .now
            } else {
                if writer.status == .failed { throw StitchError.writingFailed(writer.error?.localizedDescription ?? "writer failed") }
                if ContinuousClock.now - idle > .seconds(20) { throw StitchError.writingFailed("the writer stopped accepting data") }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        if chapterInput != nil && chapterSamples.isEmpty { chapterInput?.markAsFinished() }
        await writer.finishWriting()
        guard writer.status == .completed else { throw StitchError.writingFailed(writer.error?.localizedDescription ?? "unknown error") }
    }

    /// A 3GPP timed-text ("tx3g") sample description, the chapter track
    /// format Music and QuickTime read in .m4a/.m4b files.
    private static func chapterFormat() throws -> CMFormatDescription {
        var d = Data()
        func u8(_ v: UInt8) { d.append(v) }
        func u16(_ v: UInt16) { d.append(UInt8(v >> 8)); d.append(UInt8(v & 0xFF)) }
        func u32(_ v: UInt32) { u16(UInt16(v >> 16)); u16(UInt16(v & 0xFFFF)) }
        u32(0); d.append(contentsOf: Array("tx3g".utf8))    // size (patched below), type
        d.append(contentsOf: [0, 0, 0, 0, 0, 0]); u16(1)     // reserved, data reference index
        u32(0)                                              // display flags
        u8(1); u8(0xFF)                                     // justification: centre, bottom
        u32(0)                                              // background colour
        u16(0); u16(0); u16(0); u16(0)                      // default text box
        u16(0); u16(0); u16(1); u8(0); u8(18); u32(0xFFFF_FFFF)  // default style
        let font = Array("Serif".utf8)
        u32(UInt32(8 + 2 + 2 + 1 + font.count)); d.append(contentsOf: Array("ftab".utf8))
        u16(1); u16(1); u8(UInt8(font.count)); d.append(contentsOf: font)
        let size = UInt32(d.count)
        d[0] = UInt8(size >> 24); d[1] = UInt8((size >> 16) & 0xFF); d[2] = UInt8((size >> 8) & 0xFF); d[3] = UInt8(size & 0xFF)

        var format: CMFormatDescription?
        let status = d.withUnsafeBytes {
            CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(allocator: nil, bigEndianTextDescriptionData: $0.bindMemory(to: UInt8.self).baseAddress!,
                                                                          size: d.count, flavor: nil, mediaType: kCMMediaType_Text, formatDescriptionOut: &format)
        }
        guard status == noErr, let format else { throw StitchError.writingFailed("chapter format (\(status))") }
        return format
    }

    /// One chapter: a 16-bit length followed by the UTF-8 title.
    private static func chapterSample(_ chapter: Chapter, format: CMFormatDescription, rate: CMTimeScale) throws -> CMSampleBuffer {
        let text = Array(chapter.title.utf8.prefix(0xFFFF))
        var bytes = Data([UInt8(text.count >> 8), UInt8(text.count & 0xFF)])
        bytes.append(contentsOf: text)
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil,
                                                        offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block else { throw StitchError.writingFailed("chapter block (\(status))") }
        status = bytes.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) }
        guard status == noErr else { throw StitchError.writingFailed("chapter copy (\(status))") }
        var timing = CMSampleTimingInfo(duration: CMTime(value: CMTimeValue(chapter.duration), timescale: rate),
                                        presentationTimeStamp: CMTime(value: CMTimeValue(chapter.start), timescale: rate), decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        status = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                           sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
                                           sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw StitchError.writingFailed("chapter sample (\(status))") }
        return sample
    }
}
