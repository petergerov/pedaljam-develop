import Foundation

// Copied from PedalBeat (Core/SampleKit.swift): the .pbkit format, which PedalJam's bass and pad kits use too.
import AudioToolbox

// MARK: - .pbkit file format
//
// A PedalBeat kit is a single Core Audio Format file (Apple Lossless, stereo,
// 16-bit) holding every sample of the kit back to back, plus a custom 'pbkt'
// chunk with a JSON manifest that maps drums -> velocity layers -> round-robin
// regions inside the audio stream. Any CAF reader can still play the audio.

public struct KitManifest: Codable, Sendable {
    public struct Region: Codable, Sendable {
        public var start: Int      // frame offset in the audio stream
        public var length: Int     // frames
        public var gain: Float     // linear gain to restore the recorded level
        public init(start: Int, length: Int, gain: Float) { self.start = start; self.length = length; self.gain = gain }
    }
    public struct Layer: Codable, Sendable {
        public var hiVelocity: Int // 1...127, layers sorted ascending
        public var regions: [Region]
        public init(hiVelocity: Int, regions: [Region]) { self.hiVelocity = hiVelocity; self.regions = regions }
    }
    public struct DrumMap: Codable, Sendable {
        public var volume: Float = 1
        public var pan: Float = 0  // -1...1 balance applied on top of the stereo sample
        public var layers: [Layer]
        /// Sustained sweep: regions are long continuous recordings played from a random
        /// point until the next sweep (crossfaded) or two beats, then released.
        public var sweep: Bool?
        /// Tuning in semitones (−12…+12; nil = as recorded): played faster or slower (Kit Editor).
        public var pitch: Float?
        public init(volume: Float = 1, pan: Float = 0, layers: [Layer], sweep: Bool? = nil, pitch: Float? = nil) {
            self.volume = volume; self.pan = pan; self.layers = layers; self.sweep = sweep; self.pitch = pitch
        }
    }

    /// A kit only for percussion layers or the shaker stack, not a drum kit.
    public var isPercussionOnly: Bool { category == "layer" || category == "shaker" }

    /// Optional `drums` key with a shaker's back strokes (`ShakerStack`); `shaker` holds the forward ones.
    public static let shakerUpKey = "shakerUp"

    public var format = 1
    public var id: String
    public var name: String
    public var category: String          // "acoustic", "jazz", "brushes", ...
    public var author: String
    public var license: String
    public var source: String
    public var notes: String = ""
    public var sampleRate: Double
    public var frames: Int
    public var fallbackSynthKit = 0      // synthesized kit used for drums the kit lacks
    public var suggestFor: [Int] = []    // synth-kit hints (song kitHint) this kit can stand in for
    public var drums: [String: DrumMap]  // key = Drum.key

    public init(id: String, name: String, category: String, author: String, license: String, source: String,
                notes: String = "", sampleRate: Double, frames: Int, fallbackSynthKit: Int = 0,
                suggestFor: [Int] = [], drums: [String: DrumMap]) {
        self.id = id; self.name = name; self.category = category; self.author = author; self.license = license
        self.source = source; self.notes = notes; self.sampleRate = sampleRate; self.frames = frames
        self.fallbackSynthKit = fallbackSynthKit; self.suggestFor = suggestFor; self.drums = drums
    }
}


public enum KitFileError: LocalizedError {
    case notAKit, badManifest(String), audio(OSStatus), unsupportedVersion(Int)
    public var errorDescription: String? {
        switch self {
        case .notAKit: "This file is not a PedalBeat kit (.pbkit)."
        case .badManifest(let m): "The kit file is damaged: \(m)"
        case .audio(let s): "The kit's audio could not be decoded (error \(s))."
        case .unsupportedVersion(let v): "This kit needs a newer version of PedalBeat (format \(v))."
        }
    }
}

public enum KitFile {
    static let chunkType: [UInt8] = Array("pbkt".utf8)

    /// Reads only the manifest (fast; used for validation and listing).
    public static func readManifest(url: URL) throws -> KitManifest {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        guard let head = try fh.read(upToCount: 8), head.count == 8, Array(head.prefix(4)) == Array("caff".utf8)
        else { throw KitFileError.notAKit }
        var offset: UInt64 = 8
        let end = try fh.seekToEnd()
        while offset + 12 <= end {
            try fh.seek(toOffset: offset)
            guard let hdr = try fh.read(upToCount: 12), hdr.count == 12 else { break }
            let type = Array(hdr.prefix(4))
            var size: Int64 = 0
            for b in hdr[4..<12] { size = size << 8 | Int64(b) }
            if type == chunkType {
                guard size > 0, size < 16 << 20, let json = try fh.read(upToCount: Int(size)) else { throw KitFileError.notAKit }
                let m: KitManifest
                do { m = try JSONDecoder().decode(KitManifest.self, from: json) }
                catch { throw KitFileError.badManifest(error.localizedDescription) }
                guard m.format == 1 else { throw KitFileError.unsupportedVersion(m.format) }
                return m
            }
            if size < 0 { break } // open-ended data chunk: must be last
            offset += 12 + UInt64(size)
        }
        throw KitFileError.notAKit
    }

    static func clientFormat(_ sampleRate: Double) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                    mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                    mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                    mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
    }

    /// Decodes the whole audio stream as interleaved stereo Int16.
    static func readAudio(url: URL, manifest: KitManifest) throws -> UnsafeMutableBufferPointer<Int16> {
        var fileID: AudioFileID?
        var st = AudioFileOpenURL(url as CFURL, .readPermission, kAudioFileCAFType, &fileID)
        guard st == noErr, let fileID else { throw KitFileError.audio(st) }
        defer { AudioFileClose(fileID) }
        var ext: ExtAudioFileRef?
        st = ExtAudioFileWrapAudioFileID(fileID, false, &ext)
        guard st == noErr, let ext else { throw KitFileError.audio(st) }
        defer { ExtAudioFileDispose(ext) }
        var fmt = clientFormat(manifest.sampleRate)
        st = ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat,
                                     UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &fmt)
        guard st == noErr else { throw KitFileError.audio(st) }

        let frames = manifest.frames
        let buf = UnsafeMutableBufferPointer<Int16>.allocate(capacity: frames * 2)
        buf.initialize(repeating: 0)
        var done = 0
        while done < frames {
            var n = UInt32(min(16384, frames - done))
            var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: n * 4, mData: UnsafeMutableRawPointer(buf.baseAddress! + done * 2)))
            st = ExtAudioFileRead(ext, &n, &abl)
            if st != noErr { buf.deallocate(); throw KitFileError.audio(st) }
            if n == 0 { break }
            done += Int(n)
        }
        return buf
    }

    /// Writes a kit file. `audio` is interleaved stereo Int16 at `manifest.sampleRate`.
    public static func write(url: URL, manifest: KitManifest, audio: [Int16]) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var alac = AudioStreamBasicDescription(mSampleRate: manifest.sampleRate, mFormatID: kAudioFormatAppleLossless,
                                               mFormatFlags: AudioFormatFlags(kAppleLosslessFormatFlag_16BitSourceData),
                                               mBytesPerPacket: 0, mFramesPerPacket: 4096, mBytesPerFrame: 0,
                                               mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        var ext: ExtAudioFileRef?
        var st = ExtAudioFileCreateWithURL(tmp as CFURL, kAudioFileCAFType, &alac, nil,
                                           AudioFileFlags.eraseFile.rawValue, &ext)
        guard st == noErr, let ext else { throw KitFileError.audio(st) }
        var fmt = clientFormat(manifest.sampleRate)
        st = ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat,
                                     UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &fmt)
        guard st == noErr else { ExtAudioFileDispose(ext); throw KitFileError.audio(st) }
        var samples = audio
        let frames = audio.count / 2
        var done = 0
        try samples.withUnsafeMutableBufferPointer { p in
            while done < frames {
                let n = min(16384, frames - done)
                var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(p.baseAddress! + done * 2)))
                st = ExtAudioFileWrite(ext, UInt32(n), &abl)
                guard st == noErr else { throw KitFileError.audio(st) }
                done += n
            }
        }
        st = ExtAudioFileDispose(ext)
        guard st == noErr else { throw KitFileError.audio(st) }

        // Append the manifest chunk.
        var data = try Data(contentsOf: tmp)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let json = try enc.encode(manifest)
        data.append(contentsOf: chunkType)
        var size = Int64(json.count).bigEndian
        withUnsafeBytes(of: &size) { data.append(contentsOf: $0) }
        data.append(json)
        try data.write(to: url, options: .atomic)
        _ = try readManifest(url: url) // sanity: data chunk must have a definite size
    }
}

// MARK: - In-memory kit (immutable once published; no ARC on the audio thread)

struct SRegion { var start: Int; var length: Int; var gain: Float }
struct SLayer { var hiVel: Float; var first: Int; var count: Int }
