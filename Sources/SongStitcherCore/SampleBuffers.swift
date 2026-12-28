import AVFoundation
import CoreMedia

// Helpers for compressed (AAC) sample buffers. A buffer holds one or more
// packets; every packet is `framesPerPacket` frames long.

func trimDuration(_ buffer: CMSampleBuffer, _ key: CFString) -> CMTime? {
    guard let dict = CMGetAttachment(buffer, key: key, attachmentModeOut: nil) as? NSDictionary else { return nil }
    return CMTimeMakeFromDictionary(dict)
}

func setTrimDuration(_ buffer: CMSampleBuffer, _ key: CFString, _ time: CMTime?) {
    if let time, time > .zero {
        CMSetAttachment(buffer, key: key, value: CMTimeCopyAsDictionary(time, allocator: nil), attachmentMode: kCMAttachmentMode_ShouldPropagate)
    } else {
        CMRemoveAttachment(buffer, key: key)
    }
}

func clearTrims(_ buffer: CMSampleBuffer) {
    setTrimDuration(buffer, kCMSampleBufferAttachmentKey_TrimDurationAtStart, nil)
    setTrimDuration(buffer, kCMSampleBufferAttachmentKey_TrimDurationAtEnd, nil)
}

/// Packets [start, end) of `buffer`.
func slice(_ buffer: CMSampleBuffer, from start: Int, to end: Int) throws -> CMSampleBuffer {
    var out: CMSampleBuffer?
    let status = CMSampleBufferCopySampleBufferForRange(allocator: nil, sampleBuffer: buffer,
                                                        sampleRange: CFRange(location: start, length: end - start), sampleBufferOut: &out)
    guard status == noErr, let out else { throw StitchError.writingFailed("couldn't slice packets (\(status))") }
    return out
}

func packetDescriptions(_ buffer: CMSampleBuffer) throws -> [AudioStreamPacketDescription] {
    var descs = [AudioStreamPacketDescription](repeating: AudioStreamPacketDescription(), count: CMSampleBufferGetNumSamples(buffer))
    let status = CMSampleBufferGetAudioStreamPacketDescriptions(buffer, allocatedSize: descs.count * MemoryLayout<AudioStreamPacketDescription>.stride,
                                                                packetDescriptionsOut: &descs, packetDescriptionsSizeNeededOut: nil)
    guard status == noErr else { throw StitchError.writingFailed("no packet descriptions (\(status))") }
    return descs
}

/// The bytes of each packet in `buffer`.
func packetBytes(_ buffer: CMSampleBuffer) throws -> [Data] {
    guard let block = CMSampleBufferGetDataBuffer(buffer) else { return [] }
    let length = CMBlockBufferGetDataLength(block)
    var all = Data(count: length)
    let status = all.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
    guard status == noErr else { throw StitchError.writingFailed("couldn't read packet data (\(status))") }
    return try packetDescriptions(buffer).map { all.subdata(in: Int($0.mStartOffset) ..< Int($0.mStartOffset) + Int($0.mDataByteSize)) }
}

/// A new buffer holding `packets`, described by `format`, starting at `pts`.
func makeCompressedBuffer(packets: [Data], format: CMFormatDescription, pts: CMTime = .zero) throws -> CMSampleBuffer {
    var bytes = Data()
    var descs: [AudioStreamPacketDescription] = []
    for p in packets {
        descs.append(AudioStreamPacketDescription(mStartOffset: Int64(bytes.count), mVariableFramesInPacket: 0, mDataByteSize: UInt32(p.count)))
        bytes.append(p)
    }
    var block: CMBlockBuffer?
    var status = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil,
                                                    offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    guard status == noErr, let block else { throw StitchError.writingFailed("block buffer (\(status))") }
    status = bytes.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) }
    guard status == noErr else { throw StitchError.writingFailed("block buffer copy (\(status))") }
    var out: CMSampleBuffer?
    status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: descs.count,
                                                                   presentationTimeStamp: pts, packetDescriptions: &descs, sampleBufferOut: &out)
    guard status == noErr, let out else { throw StitchError.writingFailed("sample buffer (\(status))") }
    return out
}

/// `format` reduced to what a decoder needs: the stream description, the
/// AAC configuration and the channel layout.
///
/// Songs bought from iTunes carry a signed purchase record ("pinf") in their
/// sample description. It belongs to that one song, so it must not be copied
/// into a joined file.
func plainFormat(_ format: CMFormatDescription) throws -> CMFormatDescription {
    guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { throw StitchError.writingFailed("not an audio format") }
    var cookieSize = 0, layoutSize = 0
    let cookie = CMAudioFormatDescriptionGetMagicCookie(format, sizeOut: &cookieSize)
    let layout = CMAudioFormatDescriptionGetChannelLayout(format, sizeOut: &layoutSize)
    var out: CMAudioFormatDescription?
    let status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: asbd, layoutSize: layoutSize, layout: layout,
                                                magicCookieSize: cookieSize, magicCookie: cookie, extensions: nil, formatDescriptionOut: &out)
    guard status == noErr, let out else { throw StitchError.writingFailed("audio format (\(status))") }
    return out
}

/// The same packets under another (decoder-compatible) format description,
/// at presentation time `pts`. Trims are not carried over.
///
/// Every packet of a joined file is written under one format description:
/// AVFoundation resets its decoder whenever the description changes, which
/// clicks in the middle of a stream.
func rebuilt(_ buffer: CMSampleBuffer, format: CMFormatDescription, pts: CMTime) throws -> CMSampleBuffer {
    guard let data = CMSampleBufferGetDataBuffer(buffer) else { throw StitchError.writingFailed("buffer without data") }
    var descs = try packetDescriptions(buffer)
    var out: CMSampleBuffer?
    let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: data, formatDescription: format, sampleCount: descs.count,
                                                                       presentationTimeStamp: pts, packetDescriptions: &descs, sampleBufferOut: &out)
    guard status == noErr, let out else { throw StitchError.writingFailed("rebuilding buffer (\(status))") }
    return out
}
