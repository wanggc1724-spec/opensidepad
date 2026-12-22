import CoreMedia
import Foundation

enum VideoCodec { case hevc, h264 }

/// Turns the host's Annex B frames into sample buffers the system can decode and show.
struct FrameConverter {
    var codec = VideoCodec.hevc { didSet { if codec != oldValue { format = nil; parameterSets = [] } } }
    private(set) var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []

    /// Nil until a keyframe has brought the parameter sets.
    mutating func sampleBuffer(from frame: Data) -> CMSampleBuffer? {
        var sets: [Data] = []
        var picture = Data(capacity: frame.count + 16)
        for range in Self.nalUnits(in: frame) {
            let header = frame[range.lowerBound]
            let isParameterSet = codec == .hevc ? (32...34).contains((header >> 1) & 0x3F) : [7, 8].contains(header & 0x1F)
            if isParameterSet {
                sets.append(frame[range])
            } else {
                withUnsafeBytes(of: UInt32(range.count).bigEndian) { picture.append(contentsOf: $0) }
                picture.append(frame[range])
            }
        }
        if !sets.isEmpty, sets != parameterSets, let new = Self.format(codec, sets) {
            format = new
            parameterSets = sets
        }
        guard let format, !picture.isEmpty else { return nil }
        return Self.sampleBuffer(picture, format)
    }

    /// The NAL units between start codes (00 00 01), without the zeros that pad them.
    static func nalUnits(in frame: Data) -> [Range<Int>] {
        frame.withUnsafeBytes { bytes in
            var units: [Range<Int>] = []
            var start: Int?
            func close(at end: Int) {
                guard let first = start else { return }
                var end = end
                while end > first, bytes[end - 1] == 0 { end -= 1 }
                if end > first { units.append(frame.startIndex + first ..< frame.startIndex + end) }
            }
            var i = 0
            while i + 2 < bytes.count {
                if bytes[i + 2] > 1 {
                    i += 3
                } else if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                    close(at: i)
                    start = i + 3
                    i += 3
                } else {
                    i += 1
                }
            }
            close(at: bytes.count)
            return units
        }
    }

    private static func format(_ codec: VideoCodec, _ sets: [Data]) -> CMVideoFormatDescription? {
        let storage = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let copy = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            set.copyBytes(to: copy, count: set.count)
            return copy
        }
        defer { storage.forEach { $0.deallocate() } }
        let pointers = storage.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        var format: CMFormatDescription?
        switch codec {
        case .hevc:
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format
            )
        case .h264:
            CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: nil, parameterSetCount: pointers.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, formatDescriptionOut: &format
            )
        }
        return format
    }

    private static func sampleBuffer(_ picture: Data, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: picture.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: picture.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        guard picture.withUnsafeBytes({
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: picture.count)
        }) == noErr else { return nil }

        var sample: CMSampleBuffer?
        var size = picture.count
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
            sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        // There is no timeline: show each picture as soon as it is decoded.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}
