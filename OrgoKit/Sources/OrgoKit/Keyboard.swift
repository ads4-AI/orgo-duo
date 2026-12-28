import Foundation

public enum Modifier: String, Hashable, Sendable {
    case shift, control, option, command, function

    /// The plain translation. On Linux and Windows ⌘ is Ctrl, which is what copies, pastes and opens a tab there.
    func keysym(on os: OperatingSystem) -> UInt32? {
        switch self {
        case .shift: 0xFFE1
        case .control: 0xFFE3
        // Apple's server takes Alt for ⌘, Meta for ⌥ and Super for ⌘ again.
        case .option: os == .mac ? 0xFFE7 : 0xFFE9
        case .command: os == .mac ? 0xFFEB : 0xFFE3
        case .function: nil  // Never leaves the keyboard: it only changes which key another one is.
        }
    }
}

public enum Keysym {
    public static let backspace: UInt32 = 0xFF08
    public static let tab: UInt32 = 0xFF09
    public static let enter: UInt32 = 0xFF0D
    public static let escape: UInt32 = 0xFF1B
    public static let home: UInt32 = 0xFF50
    public static let left: UInt32 = 0xFF51
    public static let up: UInt32 = 0xFF52
    public static let right: UInt32 = 0xFF53
    public static let down: UInt32 = 0xFF54
    public static let pageUp: UInt32 = 0xFF55
    public static let pageDown: UInt32 = 0xFF56
    public static let end: UInt32 = 0xFF57
    public static let f1: UInt32 = 0xFFBE
    public static let delete: UInt32 = 0xFFFF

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
        [key("esc", Keysym.escape, 1.75)] + (1...12).map { key("F\($0)", Keysym.f1 + UInt32($0) - 1, 1.0625) },
        characters("`~ 1! 2@ 3# 4$ 5% 6^ 7& 8* 9( 0) -_ =+") + [key("delete", Keysym.backspace, 1.5)],
        [key("tab", Keysym.tab, 1.5)] + characters("qQ wW eE rR tT yY uU iI oO pP [{ ]} \\|"),
        [KeyCap(id: "caps", label: "caps", shiftedLabel: nil, action: .capsLock, width: 1.75)]
            + characters("aA sS dD fF gG hH jJ kK lL ;: '\"") + [key("return", Keysym.enter, 1.75)],
        [modifier("shift", .shift, 2.25, side: "left")] + characters("zZ xX cC vV bB nN mM ,< .> /?")
            + [modifier("shift", .shift, 2.25, side: "right")],
        [
            modifier("fn", .function, 1), modifier("⌃", .control, 1), modifier("⌥", .option, 1), modifier("⌘", .command, 1.25),
            KeyCap(id: "space", label: "", shiftedLabel: nil, action: .character(" ", shifted: " "), width: 5),
            modifier("⌘", .command, 1.25, side: "right"),
            key("←", Keysym.left, 1), key("↑", Keysym.up, 1), key("↓", Keysym.down, 1), key("→", Keysym.right, 1),
        ],
    ]

    /// Height of each row next to a row of letters. The top one is slim, as on a MacBook.
    public static let heights = [0.66, 1, 1, 1, 1, 1]

    static func shifted(_ character: Character) -> Character {
        for case .character(character, let shifted) in rows.joined().map(\.action) { return shifted }
        return character
    }

    static func cap(_ id: String) -> KeyCap? { rows.joined().first { $0.id == id } }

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

/// Turns touches on key caps into key presses on the computer. The person types on a Mac keyboard; what is sent depends on
/// the computer and the program in front. Modifiers work both ways: hold one while pressing another key, or tap it and it
/// stays on for the next key or click.
public struct KeyboardState: Sendable {
    public struct Stroke: Equatable, Sendable {
        public let keysym: UInt32
        public let down: Bool
        public init(_ keysym: UInt32, down: Bool) {
            self.keysym = keysym
            self.down = down
        }
    }

    public let os: OperatingSystem
    /// The program in front, as far as is known.
    public var app = AppKind.other
    /// Set when the last press asked for a screenshot, which takes a command instead of keys.
    public private(set) var screenshot: ScreenshotRequest?
    public private(set) var capsLock = false

    private var held: [String: Modifier] = [:]
    /// Modifier caps pressed since the last ordinary key, so their release latches them.
    private var untouched: Set<String> = []
    private var latched: Set<Modifier> = []
    /// What each cap being pressed holds down on the computer. Nil when it stands for more than one press, or none.
    private var pressed: [String: Chord?] = [:]
    /// Modifiers down on the computer now.
    private var sent: Set<UInt32> = []
    /// A window switcher is open, and closes when the modifiers are let go.
    private var isChoosing = false
    private var accent: OptionLayer.Accent?

    public init(os: OperatingSystem = .linux) { self.os = os }

    // MARK: What to draw

    public func isOn(_ modifier: Modifier) -> Bool { latched.contains(modifier) || held.values.contains(modifier) }
    public var showsShifted: Bool { isOn(.shift) }
    public func showsUppercase(_ character: Character) -> Bool { character.isLetter && (isOn(.shift) != capsLock) }

    private var active: Set<Modifier> { latched.union(held.values) }

    // MARK: Keys

    public mutating func press(_ cap: KeyCap) -> [Stroke] {
        screenshot = nil
        switch cap.action {
        case .capsLock:
            capsLock.toggle()
            return []
        case .modifier(let modifier):
            if latched.remove(modifier) == nil { untouched.insert(cap.id) }
            held[cap.id] = modifier
            return followModifiers()
        case .key, .character:
            untouched.removeAll()
            let meaning = meaning(of: cap)
            screenshot = meaning.screenshot
            if meaning.staysOpen { isChoosing = true }
            var strokes: [Stroke] = []
            for chord in meaning.chords.dropLast() { strokes += tap(chord) }
            if let last = meaning.chords.last { strokes += hold(last.modifiers) + [Stroke(last.key, down: true)] }
            pressed[cap.id] = .some(meaning.chords.last)
            return strokes
        }
    }

    public mutating func release(_ cap: KeyCap) -> [Stroke] {
        if let modifier = held.removeValue(forKey: cap.id) {
            if untouched.remove(cap.id) != nil { latched.insert(modifier) }
            return followModifiers()
        }
        guard let chord = pressed.removeValue(forKey: cap.id) else { return [] }
        latched.removeAll()
        return (chord.map { [Stroke($0.key, down: false)] } ?? []) + followModifiers()
    }

    /// The press to send again while a key is held.
    public mutating func repeated(_ cap: KeyCap) -> [Stroke] {
        guard let chord = pressed[cap.id] ?? nil else { return [] }
        return hold(chord.modifiers) + [Stroke(chord.key, down: true)]
    }

    /// Lets go of everything, for when the keyboard goes away mid-press. Otherwise a key would stay down remotely.
    public mutating func releaseAll() -> [Stroke] {
        let strokes = pressed.values.compactMap { $0 }.map { Stroke($0.key, down: false) } + hold([])
        let (app, capsLock) = (app, capsLock)
        self = KeyboardState(os: os)
        (self.app, self.capsLock) = (app, capsLock)
        return strokes
    }

    // MARK: Clicks and gestures

    /// Call before a mouse button goes down: ⌘-click and ⇧-click need their keys down first. On a Mac keyboard ⌃-click is a
    /// right click, which only a real Mac works out by itself.
    public mutating func willClick() -> (strokes: [Stroke], isRightClick: Bool) {
        untouched.removeAll()
        guard os != .mac else { return ([], false) }
        if active == [.control] { return (hold([]), true) }
        return (hold(Set(active.compactMap { $0.keysym(on: os) })), false)
    }

    /// Call after the button is up again.
    public mutating func didClick() -> [Stroke] {
        latched.removeAll()
        return followModifiers()
    }

    /// The whole press for a gesture such as the swipe to another desktop.
    public mutating func perform(_ action: DesktopAction) -> [Stroke] {
        let meaning = Shortcuts.meaning(of: action, on: os)
        return meaning.chords.flatMap { tap($0) } + followModifiers()
    }

    /// Opens the window switcher and leaves it open, for a gesture that goes on. Nil where the gesture is a plain press.
    public mutating func startChoosing(_ action: DesktopAction) -> [Stroke]? {
        let meaning = Shortcuts.meaning(of: action, on: os)
        guard meaning.staysOpen, let chord = meaning.chords.last else { return nil }
        isChoosing = true
        return tap(chord)
    }

    public mutating func choose(next: Bool) -> [Stroke] {
        isChoosing ? tap(Chord(modifiers: sent, key: next ? Keysym.right : Keysym.left)) : []
    }

    public mutating func stopChoosing() -> [Stroke] {
        isChoosing = false
        return followModifiers()
    }

    /// Pastes in the program that is in front.
    public mutating func paste() -> [Stroke] {
        let chord = os == .mac
            ? Chord(modifiers: [Modifier.command.keysym(on: .mac)!], key: Keysym.of("v"))
            : Shortcuts.meaning(of: "V", [.command], on: os, in: app)?.chords.last ?? Chord(modifiers: [0xFFE3], key: Keysym.of("v"))
        return tap(chord) + followModifiers()
    }

    /// Whether this press asks the computer to copy or cut.
    public func copies(_ cap: KeyCap) -> Bool {
        ["c", "x"].contains(cap.id) && (isOn(.command) || isOn(.control))
    }

    // MARK: Meaning

    private mutating func meaning(of cap: KeyCap) -> Meaning {
        var modifiers = active
        let withFunction = modifiers.remove(.function) != nil

        // An open switcher takes the arrows, Return and Esc as they are; other keys would close it.
        if isChoosing, case .key(let keysym) = cap.action, keysym != Keysym.tab {
            return Meaning(chords: [Chord(modifiers: sent, key: keysym)], staysOpen: true)
        }

        switch cap.action {
        case .key(var keysym):
            accent = nil
            if withFunction { keysym = Self.functionLayer[keysym] ?? keysym }
            if os == .mac { return Meaning(chords: [plain(keysym, modifiers)]) }
            if Self.isFunctionKey(keysym), modifiers == [.option] { modifiers = [] }  // Alt+F4 would close the window.
            let known = Self.symbols[keysym].flatMap { Shortcuts.meaning(of: $0, modifiers, on: os, in: app) }
            return known ?? Meaning(chords: [plain(keysym, modifiers)])

        case .character(let plain, let shifted):
            var name = plain.uppercased()
            if name == " " { name = "␣" }
            if withFunction, let globe = Self.globeShortcuts[name] { (name, modifiers) = globe }

            // Typing, as opposed to a shortcut.
            if modifiers.isSubset(of: [.shift]) {
                let upper = plain.isLetter ? modifiers.contains(.shift) != capsLock : modifiers.contains(.shift)
                return typed(upper ? shifted : plain, modifiers)
            }
            if modifiers.isSubset(of: [.shift, .option]) {
                switch OptionLayer.typed(plain, shift: modifiers.contains(.shift)) {
                case .accent(let new):
                    let waiting = accent
                    accent = new
                    return Meaning(chords: waiting.map { [Chord(key: Keysym.of($0.alone))] } ?? [])
                case .character(let special): return typed(special, [])
                case nil: return Meaning(chords: [])
                }
            }
            accent = nil
            // Caps Lock does not change shortcuts.
            let keysym = Keysym.of(modifiers.contains(.shift) ? shifted : plain)
            if os != .mac, let known = Shortcuts.meaning(of: name, modifiers, on: os, in: app) { return known }
            return Meaning(chords: [self.plain(globeKeysym(name, else: keysym), modifiers)])

        case .modifier, .capsLock:
            return Meaning(chords: [])
        }
    }

    /// A character, with the accent waiting for it if there is one.
    private mutating func typed(_ character: Character, _ modifiers: Set<Modifier>) -> Meaning {
        let chord = Chord(modifiers: Set(modifiers.compactMap { $0.keysym(on: os) }), key: Keysym.of(character))
        guard let accent else { return Meaning(chords: [chord]) }
        self.accent = nil
        if character == " " { return Meaning(chords: [Chord(key: Keysym.of(accent.alone))]) }
        if let joined = accent.on(character) { return Meaning(chords: [Chord(key: Keysym.of(joined))]) }
        return Meaning(chords: [Chord(key: Keysym.of(accent.alone)), chord])
    }

    private func plain(_ keysym: UInt32, _ modifiers: Set<Modifier>) -> Chord {
        Chord(modifiers: Set(modifiers.compactMap { $0.keysym(on: os) }), key: keysym)
    }

    private func globeKeysym(_ name: String, else keysym: UInt32) -> UInt32 { name == "␣" ? 0x20 : keysym }

    private static func isFunctionKey(_ keysym: UInt32) -> Bool { (f1...f1 + 11).contains(keysym) }
    private static let f1 = Keysym.f1

    /// What fn turns a key into.
    private static let functionLayer: [UInt32: UInt32] = [
        Keysym.left: Keysym.home, Keysym.right: Keysym.end, Keysym.up: Keysym.pageUp, Keysym.down: Keysym.pageDown,
        Keysym.backspace: Keysym.delete,
    ]

    /// 🌐F is full screen and 🌐E the emoji picker, on a Mac's own keyboard only: the key itself has no code to send.
    private static let globeShortcuts: [String: (String, Set<Modifier>)] = [
        "F": ("F", [.control, .command]), "E": ("␣", [.control, .command]),
    ]

    private static let symbols: [UInt32: String] = [
        Keysym.left: "←", Keysym.right: "→", Keysym.up: "↑", Keysym.down: "↓", Keysym.backspace: "⌫", Keysym.delete: "⌦",
        Keysym.tab: "⇥", Keysym.escape: "⎋", Keysym.enter: "⏎",
    ]

    // MARK: Modifiers on the computer

    private mutating func tap(_ chord: Chord) -> [Stroke] {
        hold(chord.modifiers) + [Stroke(chord.key, down: true), Stroke(chord.key, down: false)]
    }

    private mutating func hold(_ wanted: Set<UInt32>) -> [Stroke] {
        let strokes = sent.subtracting(wanted).sorted().map { Stroke($0, down: false) }
            + wanted.subtracting(sent).sorted().map { Stroke($0, down: true) }
        sent = wanted
        return strokes
    }

    /// A Mac sees each modifier as it is pressed. Linux and Windows see one only around the key it changes: there, a bare
    /// Alt opens a menu and a bare Super opens another, and which key ⌘ stands for is not known until the next one.
    private mutating func followModifiers() -> [Stroke] {
        if os == .mac { return hold(Set(active.compactMap { $0.keysym(on: .mac) })) }
        if isChoosing {
            if !active.isDisjoint(with: [.command, .control, .option]) {
                return active.contains(.shift) ? [] : hold(sent.subtracting([Modifier.shift.keysym(on: os)!]))
            }
            isChoosing = false
        }
        return pressed.isEmpty ? hold([]) : []
    }
}
