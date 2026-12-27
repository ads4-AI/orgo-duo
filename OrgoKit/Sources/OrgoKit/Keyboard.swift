import Foundation

public enum Modifier: String, CaseIterable, Hashable, Sendable {
    case shift, control, option, command

    /// ⌘ sends Ctrl: on a Linux desktop that is what copies, pastes and opens a tab, as ⌘ does on a Mac.
    var keysym: UInt32 {
        switch self {
        case .shift: 0xFFE1
        case .control, .command: 0xFFE3
        case .option: 0xFFE9
        }
    }
}

public enum Keysym {
    public static let backspace: UInt32 = 0xFF08
    public static let tab: UInt32 = 0xFF09
    public static let enter: UInt32 = 0xFF0D
    public static let escape: UInt32 = 0xFF1B
    public static let left: UInt32 = 0xFF51
    public static let up: UInt32 = 0xFF52
    public static let right: UInt32 = 0xFF53
    public static let down: UInt32 = 0xFF54

    public static func of(_ character: Character) -> UInt32 {
        switch character {
        case "\n", "\r", "\r\n": return enter
        case "\t": return tab
        case "€": return 0x20AC  // Has a keysym of its own, and programs ignore the Unicode one.
        default:
            let value = character.unicodeScalars.first!.value
            return value < 0x100 ? value : 0x0100_0000 | value
        }
    }
}

public struct KeyCap: Hashable, Identifiable, Sendable {
    public enum Action: Hashable, Sendable {
        case character(Character, shifted: Character)
        case key(UInt32)
        case modifier(Modifier)
        case capsLock
    }

    public let id: String
    public let label: String
    public let shiftedLabel: String?
    public let action: Action
    /// In units of one letter key.
    public let width: Double

    public var repeats: Bool {
        switch action {
        case .character, .key: true
        case .modifier, .capsLock: false
        }
    }
}

public enum KeyboardLayout {
    /// A US MacBook keyboard. Every row is 14.5 units wide, so both edges line up.
    public static let rows: [[KeyCap]] = [
        characters("`~ 1! 2@ 3# 4$ 5% 6^ 7& 8* 9( 0) -_ =+") + [key("delete", Keysym.backspace, 1.5)],
        [key("tab", Keysym.tab, 1.5)] + characters("qQ wW eE rR tT yY uU iI oO pP [{ ]} \\|"),
        [KeyCap(id: "caps", label: "caps", shiftedLabel: nil, action: .capsLock, width: 1.75)]
            + characters("aA sS dD fF gG hH jJ kK lL ;: '\"") + [key("return", Keysym.enter, 1.75)],
        [modifier("shift", .shift, 2.25, side: "left")] + characters("zZ xX cC vV bB nN mM ,< .> /?")
            + [modifier("shift", .shift, 2.25, side: "right")],
        [
            key("esc", Keysym.escape, 1), modifier("⌃", .control, 1), modifier("⌥", .option, 1), modifier("⌘", .command, 1.25),
            KeyCap(id: "space", label: "", shiftedLabel: nil, action: .character(" ", shifted: " "), width: 5),
            modifier("⌘", .command, 1.25, side: "right"),
            key("←", Keysym.left, 1), key("↑", Keysym.up, 1), key("↓", Keysym.down, 1), key("→", Keysym.right, 1),
        ],
    ]

    private static func characters(_ pairs: String) -> [KeyCap] {
        pairs.split(separator: " ").map { pair in
            let (plain, shifted) = (pair.first!, pair.last!)
            return KeyCap(
                id: String(plain), label: String(plain), shiftedLabel: plain.isLetter ? nil : String(shifted),
                action: .character(plain, shifted: shifted), width: 1)
        }
    }

    private static func key(_ label: String, _ keysym: UInt32, _ width: Double) -> KeyCap {
        KeyCap(id: label, label: label, shiftedLabel: nil, action: .key(keysym), width: width)
    }

    private static func modifier(_ label: String, _ modifier: Modifier, _ width: Double, side: String = "left") -> KeyCap {
        KeyCap(id: "\(modifier.rawValue)-\(side)", label: label, shiftedLabel: nil, action: .modifier(modifier), width: width)
    }
}

/// Turns touches on key caps into key presses. Modifiers work both ways: hold one while pressing another key, or tap it
/// and it stays on for the next key.
public struct KeyboardState: Sendable {
    public struct Stroke: Equatable, Sendable {
        public let keysym: UInt32
        public let down: Bool
        public init(_ keysym: UInt32, down: Bool) {
            self.keysym = keysym
            self.down = down
        }
    }

    private var held: [String: Modifier] = [:]
    /// Modifier caps pressed since the last ordinary key, so their release latches them.
    private var untouched: Set<String> = []
    private var latched: Set<Modifier> = []
    private var pressed: [String: UInt32] = [:]
    private var sent: Set<UInt32> = []
    public private(set) var capsLock = false

    public init() {}

    public func isOn(_ modifier: Modifier) -> Bool { latched.contains(modifier) || held.values.contains(modifier) }
    public var showsShifted: Bool { isOn(.shift) }
    public func showsUppercase(_ character: Character) -> Bool { character.isLetter && (isOn(.shift) != capsLock) }

    public mutating func press(_ cap: KeyCap) -> [Stroke] {
        switch cap.action {
        case .capsLock:
            capsLock.toggle()
            return []
        case .modifier(let modifier):
            if latched.remove(modifier) == nil { untouched.insert(cap.id) }
            held[cap.id] = modifier
            return syncModifiers()
        case .key(let keysym):
            return pressKey(cap, keysym)
        case .character(let plain, let shifted):
            let useShifted = plain.isLetter ? showsUppercase(plain) : isOn(.shift)
            return pressKey(cap, Keysym.of(useShifted ? shifted : plain))
        }
    }

    public mutating func release(_ cap: KeyCap) -> [Stroke] {
        if let modifier = held.removeValue(forKey: cap.id) {
            if untouched.remove(cap.id) != nil { latched.insert(modifier) }
            return syncModifiers()
        }
        guard let keysym = pressed.removeValue(forKey: cap.id) else { return [] }
        latched.removeAll()
        return [Stroke(keysym, down: false)] + syncModifiers()
    }

    /// The press to send again while a key is held.
    public func repeated(_ cap: KeyCap) -> [Stroke] { pressed[cap.id].map { [Stroke($0, down: true)] } ?? [] }

    /// Lets go of everything, for when the keyboard goes away mid-press. Otherwise a key would stay down remotely.
    public mutating func releaseAll() -> [Stroke] {
        let keys = pressed.values.map { Stroke($0, down: false) }
        let caps = capsLock
        self = KeyboardState(sent: sent)
        capsLock = caps
        return keys + syncModifiers()
    }

    private init(sent: Set<UInt32>) { self.sent = sent }

    private mutating func pressKey(_ cap: KeyCap, _ keysym: UInt32) -> [Stroke] {
        untouched.removeAll()
        pressed[cap.id] = keysym
        return syncModifiers() + [Stroke(keysym, down: true)]
    }

    private mutating func syncModifiers() -> [Stroke] {
        // Control and command share a keysym, so compare what the computer should see, not our own names.
        let wanted = Set((latched.union(held.values)).map(\.keysym))
        let strokes = sent.subtracting(wanted).sorted().map { Stroke($0, down: false) }
            + wanted.subtracting(sent).sorted().map { Stroke($0, down: true) }
        sent = wanted
        return strokes
    }
}
