import Foundation

/// A key of this Mac's keyboard going down or coming up, as a simulator's hardware keyboard takes
/// it: by the key's number on the USB keyboard page, which names the key and not the letter on it.
public struct KeyChange: Equatable, Sendable {
    public let usage: UInt32
    public let isDown: Bool

    public init(usage: UInt32, isDown: Bool) {
        self.usage = usage
        self.isDown = isDown
    }
}

/// Follows which keys are down while a simulator from another Mac has the keyboard, so that every
/// key that goes down there comes up again: a key still held when the window loses the keyboard
/// would otherwise go on typing, or leave Command held, on the other Mac.
public struct KeyTracker: Sendable {
    private var held: Set<UInt32> = []

    public init() {}

    /// A key went down. A key that repeats while held is not sent again: iOS repeats it itself.
    public mutating func keyDown(code: UInt16, isRepeat: Bool = false) -> [KeyChange] {
        guard !isRepeat, let usage = Self.usage(forKeyCode: code), held.insert(usage).inserted else { return [] }
        return [KeyChange(usage: usage, isDown: true)]
    }

    public mutating func keyUp(code: UInt16) -> [KeyChange] {
        guard let usage = Self.usage(forKeyCode: code), held.remove(usage) != nil else { return [] }
        return [KeyChange(usage: usage, isDown: false)]
    }

    /// A modifier key changed. macOS says which key and which modifiers are now down, but not
    /// whether this key went down or up, so: a key not yet down whose modifier is now on went down,
    /// and anything else is a release. With the modifier off altogether, both keys of the pair are up.
    public mutating func modifierChanged(code: UInt16, shift: Bool, control: Bool, option: Bool, command: Bool, capsLock: Bool) -> [KeyChange] {
        guard let usage = Self.usage(forKeyCode: code) else { return [] }
        if usage == Self.capsLock {
            // Caps Lock reports each press as one change: press and release it over there too.
            return [KeyChange(usage: usage, isDown: true), KeyChange(usage: usage, isDown: false)]
        }
        let pairs: [(on: Bool, keys: [UInt32])] = [(control, [224, 228]), (shift, [225, 229]), (option, [226, 230]), (command, [227, 231])]
        guard let pair = pairs.first(where: { $0.keys.contains(usage) }) else { return [] }
        if !pair.on {
            return pair.keys.filter { held.remove($0) != nil }.map { KeyChange(usage: $0, isDown: false) }
        }
        if held.insert(usage).inserted { return [KeyChange(usage: usage, isDown: true)] }
        held.remove(usage)
        return [KeyChange(usage: usage, isDown: false)]
    }

    /// Everything still down comes up: the window lost the keyboard, or the simulator was left.
    public mutating func releaseAll() -> [KeyChange] {
        defer { held.removeAll() }
        return held.sorted().map { KeyChange(usage: $0, isDown: false) }
    }

    static let capsLock: UInt32 = 57

    /// The USB keyboard usage of a Mac virtual key code; nil for a key a hardware keyboard for
    /// iOS does not have (the function key, the media keys).
    public static func usage(forKeyCode code: UInt16) -> UInt32? { table[code] }

    private static let table: [UInt16: UInt32] = [
        0x00: 4, 0x0B: 5, 0x08: 6, 0x02: 7, 0x0E: 8, 0x03: 9, 0x05: 10, 0x04: 11, 0x22: 12, 0x26: 13, 0x28: 14, 0x25: 15, 0x2E: 16,
        0x2D: 17, 0x1F: 18, 0x23: 19, 0x0C: 20, 0x0F: 21, 0x01: 22, 0x11: 23, 0x20: 24, 0x09: 25, 0x0D: 26, 0x07: 27, 0x10: 28, 0x06: 29,
        0x12: 30, 0x13: 31, 0x14: 32, 0x15: 33, 0x17: 34, 0x16: 35, 0x1A: 36, 0x1C: 37, 0x19: 38, 0x1D: 39,
        0x24: 40, 0x35: 41, 0x33: 42, 0x30: 43, 0x31: 44, 0x1B: 45, 0x18: 46, 0x21: 47, 0x1E: 48, 0x2A: 49,
        0x29: 51, 0x27: 52, 0x32: 53, 0x2B: 54, 0x2F: 55, 0x2C: 56, 0x39: 57,
        0x7A: 58, 0x78: 59, 0x63: 60, 0x76: 61, 0x60: 62, 0x61: 63, 0x62: 64, 0x64: 65, 0x65: 66, 0x6D: 67, 0x67: 68, 0x6F: 69,
        0x73: 74, 0x74: 75, 0x75: 76, 0x77: 77, 0x79: 78, 0x7C: 79, 0x7B: 80, 0x7D: 81, 0x7E: 82,
        0x47: 83, 0x4B: 84, 0x43: 85, 0x4E: 86, 0x45: 87, 0x4C: 88,
        0x53: 89, 0x54: 90, 0x55: 91, 0x56: 92, 0x57: 93, 0x58: 94, 0x59: 95, 0x5B: 96, 0x5C: 97, 0x52: 98, 0x41: 99,
        0x0A: 100, 0x51: 103, 0x69: 104, 0x6B: 105, 0x71: 106, 0x6A: 107, 0x40: 108, 0x4F: 109, 0x50: 110, 0x5A: 111, 0x72: 117,
        0x3B: 224, 0x38: 225, 0x3A: 226, 0x37: 227, 0x3E: 228, 0x3C: 229, 0x3D: 230, 0x36: 231,
    ]
}
