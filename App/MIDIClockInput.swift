import CoreMIDI
import os

/// The app's MIDI Clock in: listens to one MIDI source (PedalBeat's "PedalBeat Clock", a DAW, a drum machine) or to
/// every source, and hands the clock's realtime messages (Clock, Start, Continue, Stop, Song Position) with their
/// timestamps to the engine (`JamEngine.clockIn`). The engine follows them while `JamEngine.midiClockSync` is on.
///
/// Main thread, except the receive block (CoreMIDI's own thread), which touches only the queue.
final class MIDIClockInput: @unchecked Sendable {
    /// Listen to every source.
    static let anySource = "*"
    private static let log = Logger(subsystem: "com.pedaljam.app", category: "midi")

    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var connected: [MIDIEndpointRef] = []
    /// nil: none; `anySource`: all; else a source's name.
    private var selection: String?
    /// Why MIDI couldn't start (nil: it works).
    private(set) var error: String?
    /// Sources came or went (main thread).
    var onSourcesChange: (() -> Void)?

    init(queue: MIDIClockQueue) {
        var status = MIDIClientCreateWithBlock("PedalJam" as CFString, &client) { [weak self] note in
            guard note.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.connect()
                self.onSourcesChange?()
            }
        }
        if status == noErr {
            status = MIDIInputPortCreateWithProtocol(client, "PedalJam Clock In" as CFString, ._1_0, &port) { list, _ in
                Self.receive(list, into: queue)
            }
        }
        if status != noErr {
            error = "MIDI couldn't start (error \(status))."
            Self.log.error("MIDI clock in: \(status)")
        }
    }

    deinit {
        if port != 0 { MIDIPortDispose(port) }
        if client != 0 { MIDIClientDispose(client) }
    }

    /// Listens to `source` (a name from `sourceNames`, `anySource`, or nil: nothing).
    func select(_ source: String?) {
        guard source != selection else { return }
        selection = source
        connect()
    }

    /// The MIDI sources there are now, by name.
    static func sourceNames() -> [String] {
        (0..<MIDIGetNumberOfSources()).compactMap { name(of: MIDIGetSource($0)) }
    }

    /// The selected source is there (or any source is wanted).
    var selectionPresent: Bool {
        guard let selection else { return false }
        return selection == Self.anySource || Self.sourceNames().contains(selection)
    }

    private func connect() {
        for s in connected { MIDIPortDisconnectSource(port, s) }
        connected = []
        guard port != 0, let selection else { return }
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            guard selection == Self.anySource || Self.name(of: src) == selection else { continue }
            if MIDIPortConnectSource(port, src, nil) == noErr { connected.append(src) }
        }
    }

    private static func name(of endpoint: MIDIEndpointRef) -> String? {
        var cf: Unmanaged<CFString>?
        guard endpoint != 0, MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &cf) == noErr,
              let s = cf?.takeRetainedValue() else { return nil }
        return s as String
    }

    /// CoreMIDI's receive thread: the realtime and common system messages (UMP type 1) into the queue.
    private static func receive(_ list: UnsafePointer<MIDIEventList>, into queue: MIDIClockQueue) {
        let wordsOffset = MemoryLayout<MIDIEventPacket>.offset(of: \.words) ?? 12
        for packet in list.unsafeSequence() {
            let time = packet.pointee.timeStamp
            let count = Int(packet.pointee.wordCount)
            let words = UnsafeRawPointer(packet).advanced(by: wordsOffset).assumingMemoryBound(to: UInt32.self)
            var i = 0
            while i < count {
                let w = words[i]
                let type = Int(w >> 28)
                if type == 0x1 {
                    let status = UInt8((w >> 16) & 0xFF)
                    switch status {
                    case 0xF8, 0xFA, 0xFB, 0xFC:
                        queue.push(status: status, hostTime: time)
                    case 0xF2:
                        queue.push(status: status, data1: UInt8((w >> 8) & 0x7F), data2: UInt8(w & 0x7F), hostTime: time)
                    default: break
                    }
                }
                // A UMP's size in words, by its type.
                i += [1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4][type]
            }
        }
    }
}
