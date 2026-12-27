import Foundation

/// AAC audio as it is recorded: ADTS (`.aac`), a plain row of small frames that each say how long they are. Such a
/// file can be read up to the point where it was cut off; an `.m4a` can't be read at all before its index is written,
/// which happens when recording stops (THE-12).
///
/// `writeM4A` puts the same frames, unchanged, into an `.m4a`: no quality is lost, it takes about as long as copying
/// the file, and it is synchronous, so quitting the app can wait for it (`AVAssetExportSession` can't do that).
struct ADTSAudio {
    enum Failure: LocalizedError, Equatable {
        case noAudio, tooLong, copyUnreadable
        var errorDescription: String? {
            switch self {
            case .noAudio: "There is no audio in the file."
            case .tooLong: "The recording is too long."
            case .copyUnreadable: "The finished recording couldn’t be checked."
            }
        }
    }

    private static let rates = [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350]
    private static let samplesPerFrame = 1024

    private let data: Data
    /// Each frame's AAC data in `data`, without its header.
    private(set) var frames: [Range<Int>] = []
    let sampleRate: Int
    let channels: Int
    /// The two bytes that tell an MP4 decoder what the frame headers said (`AudioSpecificConfig`).
    private let config: [UInt8]

    var duration: TimeInterval { Double(frames.count * Self.samplesPerFrame) / Double(sampleRate) }

    /// Reads the frames of an ADTS file. A last frame that was cut off is left out; damage in the middle is skipped up
    /// to the next frame. Throws `noAudio` when the file doesn't start with a complete frame.
    init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let read: (frames: [Range<Int>], first: [UInt8]) = try data.withUnsafeBytes { bytes in
            guard bytes.count >= 7, bytes[0] == 0xFF, bytes[1] & 0xF6 == 0xF0 else { throw Failure.noAudio }
            let first = [UInt8](bytes[0..<4])
            var frames: [Range<Int>] = [], at = 0
            while at + 7 <= bytes.count {
                let b3 = bytes[at + 3]
                // These bits (format, rate, channels) are the same in every frame of a file. The lengths differ.
                guard bytes[at] == first[0], bytes[at + 1] == first[1], bytes[at + 2] == first[2], b3 & 0xF0 == first[3] & 0xF0 else { at += 1; continue }
                let length = Int(b3 & 0x03) << 11 | Int(bytes[at + 4]) << 3 | Int(bytes[at + 5]) >> 5
                let header = first[1] & 1 == 1 ? 7 : 9   // 9 with a checksum
                // Recorders write one block of audio per frame (the last two bits are 0).
                guard length > header, at + length <= bytes.count, bytes[at + 6] & 0x03 == 0 else { at += 1; continue }
                frames.append(at + header..<at + length)
                at += length
            }
            return (frames, first)
        }
        let first = read.first, rate = Int(first[2] >> 2 & 0x0F), channels = Int(first[2] & 1) << 2 | Int(first[3] >> 6)
        guard !read.frames.isEmpty, rate < Self.rates.count, channels > 0 else { throw Failure.noAudio }
        self.data = data
        frames = read.frames
        sampleRate = Self.rates[rate]
        self.channels = channels
        let objectType = Int(first[2] >> 6) + 1
        config = [UInt8(objectType << 3 | rate >> 1), UInt8((rate & 1) << 7 | channels << 3)]
    }

    /// Writes a complete `.m4a` (index first) and waits until it is on the disk. Throws when it doesn't fit there.
    func writeM4A(to url: URL) throws {
        let framesPerChunk = max(1, sampleRate / Self.samplesPerFrame)   // about a second
        let audioBytes = frames.reduce(0) { $0 + $1.count }
        // Sizes and times in the index are 32 bits: 27 hours at 44.1 kHz.
        guard audioBytes < Int(UInt32.max) / 2, frames.count * Self.samplesPerFrame <= Int(UInt32.max) else { throw Failure.tooLong }

        let fileType = Self.box("ftyp", Data("M4A ".utf8), Self.u32(0), Data("M4A mp42isom".utf8))
        // The index's own size doesn't depend on the offsets in it.
        let audioStart = fileType.count + index(framesPerChunk, audioBytes, audioStart: 0).count + 8
        var out = fileType + index(framesPerChunk, audioBytes, audioStart: audioStart) + Self.u32(audioBytes + 8) + Data("mdat".utf8)

        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        for frame in frames {
            out.append(data[frame])
            if out.count > 1 << 20 { try file.write(contentsOf: out); out.removeAll(keepingCapacity: true) }
        }
        try file.write(contentsOf: out)
        try file.synchronize()
    }

    // MARK: The .m4a's index (ISO/IEC 14496-12 and -14)

    private func index(_ framesPerChunk: Int, _ audioBytes: Int, audioStart: Int) -> Data {
        let length = Self.u32(frames.count * Self.samplesPerFrame)
        let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].reduce(into: Data()) { $0 += Self.u32($1) }
        let zero = Self.u32(0)

        let movieHeader = Self.box("mvhd", zero, zero, zero, Self.u32(sampleRate), length, Self.u32(0x10000), Self.u16(0x100), Data(count: 10),
                                   matrix, Data(count: 24), Self.u32(2))
        // Flags 7: the track is on, part of the movie and of its preview.
        let trackHeader = Self.box("tkhd", Self.u32(7), zero, zero, Self.u32(1), zero, length, Data(count: 12), Self.u16(0x100), Self.u16(0),
                                   matrix, zero, zero)
        let mediaHeader = Self.box("mdhd", zero, zero, zero, Self.u32(sampleRate), length, Self.u16(0x55C4), Self.u16(0))   // no language
        let handler = Self.box("hdlr", zero, zero, Data("soun".utf8), Data(count: 12), Data("Sound\0".utf8))
        let dataHere = Self.box("dinf", Self.box("dref", zero, Self.u32(1), Self.box("url ", Self.u32(1))))

        // What the decoder needs: AAC (0x40), an audio stream (0x15), buffer size, highest and average bit rate, `config`.
        let bitRate = Int(Double(audioBytes * 8) / duration)
        let largest = frames.map(\.count).max() ?? 0
        let peak = largest * 8 * sampleRate / Self.samplesPerFrame
        let decoder = Data([0x40, 0x15]) + Self.u32(largest).suffix(3) + Self.u32(peak) + Self.u32(bitRate) + Self.descriptor(5, Data(config))
        let stream = Self.descriptor(3, Self.u16(0) + Data([0]) + Self.descriptor(4, decoder) + Self.descriptor(6, Data([2])))
        let format = Self.box("mp4a", Data(count: 6), Self.u16(1), Data(count: 8), Self.u16(channels), Self.u16(16), zero,
                              Self.u32(sampleRate < 0x10000 ? sampleRate << 16 : 0), Self.box("esds", zero, stream))

        var sizes = Data(capacity: frames.count * 4), offsets = Data(), at = audioStart
        for (i, frame) in frames.enumerated() {
            if i % framesPerChunk == 0 { offsets += Self.u32(at) }
            sizes += Self.u32(frame.count)
            at += frame.count
        }
        // Full chunks, then a shorter last one.
        let full = frames.count / framesPerChunk, rest = frames.count % framesPerChunk
        var chunks: [(first: Int, frames: Int)] = []
        if full > 0 { chunks.append((1, framesPerChunk)) }
        if rest > 0 { chunks.append((full + 1, rest)) }
        let chunkTable = chunks.reduce(into: Data()) { $0 += Self.u32($1.first) + Self.u32($1.frames) + Self.u32(1) }

        let table = Self.box("stbl",
                             Self.box("stsd", zero, Self.u32(1), format),
                             Self.box("stts", zero, Self.u32(1), Self.u32(frames.count), Self.u32(Self.samplesPerFrame)),
                             Self.box("stsc", zero, Self.u32(chunks.count), chunkTable),
                             Self.box("stsz", zero, zero, Self.u32(frames.count), sizes),
                             Self.box("stco", zero, Self.u32(offsets.count / 4), offsets))
        let media = Self.box("mdia", mediaHeader, handler, Self.box("minf", Self.box("smhd", zero, zero), dataHere, table))
        return Self.box("moov", movieHeader, Self.box("trak", trackHeader, media))
    }

    private static func u32(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
    private static func u16(_ value: Int) -> Data { withUnsafeBytes(of: UInt16(value).bigEndian) { Data($0) } }
    private static func box(_ type: String, _ parts: Data...) -> Data {
        parts.reduce(into: u32(8 + parts.reduce(0) { $0 + $1.count }) + Data(type.utf8)) { $0 += $1 }
    }
    private static func descriptor(_ tag: UInt8, _ body: Data) -> Data { Data([tag, UInt8(body.count)]) + body }   // under 128 bytes
}
