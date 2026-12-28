import Foundation

public enum OperatingSystem: String, Sendable {
    case linux, windows, mac = "macos"
}

/// What sort of program is in front on the computer. The same Mac shortcut means different keys in each: ⌘C is Ctrl+C in a
/// browser, but in a terminal that would stop the running program.
public enum AppKind: Sendable, Equatable {
    case browser, files, terminal, editor, desktop, other

    /// From a window class on Linux, a process name on Windows, or a bundle ID on a Mac.
    public init(program: String) {
        let name = program.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { name.contains($0) } }
        self = if has(["chrom", "firefox", "brave", "edge", "opera", "vivaldi", "safari", "thebrowser", "zen-", "librewolf"]) { .browser }
            else if has(["term", "konsole", "alacritty", "kitty", "tilix", "ghostty", "powershell", "pwsh", "conhost", "cmd"]) { .terminal }
            else if has(["xfdesktop", "progman", "workerw", "shell_traywnd"]) || name.isEmpty { .desktop }
            else if has(["thunar", "nautilus", "nemo", "dolphin", "pcmanfm", "caja", "explorer", "finder"]) { .files }
            else if has(["code", "cursor", "codium", "sublime", "jetbrains", "idea", "pycharm", "webstorm", "zed", "windsurf"]) { .editor }
            else { .other }
    }
}

/// Things a MacBook's trackpad gestures ask of the whole desktop rather than of one place on it.
public enum DesktopAction: Sendable, CaseIterable {
    case missionControl, appWindows, showDesktop, apps, closeApps, previousDesktop, nextDesktop, back, forward, zoomIn, zoomOut, lookUp
}

/// A picture of the screen, as ⇧⌘3 and ⇧⌘4 take on a Mac: a file on the desktop, or with ⌃ on the clipboard.
public struct ScreenshotRequest: Equatable, Sendable {
    /// The person draws a frame around the part to keep.
    public let choosesArea: Bool
    public let copies: Bool
}

/// One key with the modifiers to hold around it, as keysyms.
struct Chord: Equatable, Sendable {
    var modifiers: Set<UInt32> = []
    var key: UInt32
}

/// What a shortcut becomes on the computer.
struct Meaning: Equatable, Sendable {
    /// Pressed in order. The last one stays down for as long as the finger does. None at all: the shortcut does nothing.
    var chords: [Chord]
    /// The modifiers stay down until ours are let go, so a window switcher stays open while you pick.
    var staysOpen = false
    /// Done with a command rather than keys.
    var screenshot: ScreenshotRequest?
}

/// Mac shortcuts as keys for Linux (Orgo's Xfce desktop) and Windows. A Mac gets the real thing, so nothing here applies.
///
/// Left is what is pressed, with modifiers in Apple's order ⌃⌥⇧⌘. Right is what is sent: "shift+home back" is two chords,
/// "" is nothing, "~" marks a window switcher, and "$" a screenshot. A shortcut found in no table keeps its key, with ⌘ as Ctrl and ⌥ as Alt.
enum Shortcuts {
    static func meaning(of key: String, _ modifiers: Set<Modifier>, on os: OperatingSystem, in app: AppKind) -> Meaning? {
        let tables = tables(os, app)
        func find(_ modifiers: Set<Modifier>) -> String? {
            let name = symbols(modifiers) + key
            return tables.lazy.compactMap { $0[name] }.first
        }
        if let found = find(modifiers) { return parse(found) }
        // ⇧ with a key that moves the cursor selects on the way.
        if modifiers.contains(.shift), motions.contains(key), let found = find(modifiers.subtracting([.shift])), var meaning = parse(found),
           !meaning.staysOpen, !meaning.chords.isEmpty {
            meaning.chords[meaning.chords.count - 1].modifiers.insert(keysyms["shift"]!)
            return meaning
        }
        // A terminal's own Ctrl keys stop programs, freeze the screen or close the shell. On a Mac ⌘ never does that.
        if app == .terminal, modifiers.contains(.command) { return Meaning(chords: []) }
        return nil
    }

    static func meaning(of action: DesktopAction, on os: OperatingSystem) -> Meaning {
        parse(actions[os]![action]!)!
    }

    private static func symbols(_ modifiers: Set<Modifier>) -> String {
        (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "")
    }

    /// The most specific first.
    private static func tables(_ os: OperatingSystem, _ app: AppKind) -> [[String: String]] {
        let isLinux = os == .linux
        switch app {
        case .browser: return (isLinux ? [linuxBrowser] : []) + [browser, isLinux ? linux : windows, textKeys, common]
        case .files: return [isLinux ? linuxFiles : windowsFiles, files, isLinux ? linux : windows, textKeys, common]
        case .desktop: return [desktop, isLinux ? linuxFiles : windowsFiles, files, isLinux ? linux : windows, common]
        case .terminal: return [isLinux ? linuxTerminal : windowsTerminal, isLinux ? linux : windows, common]
        case .editor: return [editor, isLinux ? linux : windows, textKeys, common]
        case .other: return [isLinux ? linux : windows, textKeys, common]
        }
    }

    private static let motions: Set<String> = ["←", "→", "↑", "↓", "A", "E", "F", "B", "N", "P"]

    private static let common = [
        // Moving and deleting in text.
        "⌘←": "home", "⌘→": "end", "⌘↑": "ctrl+home", "⌘↓": "ctrl+end",
        "⌥←": "ctrl+left", "⌥→": "ctrl+right", "⌥↑": "ctrl+up", "⌥↓": "ctrl+down",
        "⌥⌫": "ctrl+back", "⌥⌦": "ctrl+del", "⌘⌫": "shift+home back", "⌘⌦": "shift+end del",
        // Windows and tabs.
        "⌘Q": "alt+f4", "⌘⇥": "~alt+tab", "⇧⌘⇥": "~alt+shift+tab",
        "⇧⌘[": "ctrl+pgup", "⇧⌘]": "ctrl+pgdn", "⌥⌘←": "ctrl+pgup", "⌥⌘→": "ctrl+pgdn",
        "⌘.": "esc", "⇧⌘/": "f1", "⌃⌘F": "f11",
        // Alone, these are ordinary keys on a Mac. With Alt they would switch windows or open a window's menu.
        "⌥⇥": "tab", "⌥⎋": "esc",
        // On these computers the plain translation locks the screen, logs out, opens a menu, or kills or deletes something.
        "⌘⎋": "", "⌥⌘⎋": "", "⌃⌘Q": "", "⌃⌘D": "", "⌃⌘␣": "", "⌃⌥⌫": "", "⌃⌥⌦": "", "⌃⌥⎋": "", "⌥⌘⌫": "", "⌥⌘⌦": "",
        "⌃⌥L": "", "⌃⌥D": "", "⌃⌥F": "", "⌃⌥T": "", "⌥⌘L": "", "⌥⌘D": "", "⌥⌘F": "", "⌥⌘T": "",
    ]

    /// The Emacs-style keys that work in every Mac text field.
    private static let textKeys = [
        "⌃A": "home", "⌃E": "end", "⌃F": "right", "⌃B": "left", "⌃N": "down", "⌃P": "up",
        "⌃D": "del", "⌃H": "back", "⌃K": "shift+end del",
    ]

    private static let linux = [
        "⌘`": "~super+tab", "⇧⌘`": "~super+shift+tab", "⌘H": "alt+f9", "⌘M": "alt+f9", "⌥⌘M": "ctrl+alt+d", "⌥⌘H": "",
        "⌘␣": "alt+f1", "⌥⌘␣": "super+e", "⌃⌘F": "alt+f11",
        "⇧⌘3": "$all", "⇧⌘4": "$area", "⇧⌘5": "$area", "⌃⇧⌘3": "$all copy", "⌃⇧⌘4": "$area copy",
        "⌃←": "ctrl+alt+left", "⌃→": "ctrl+alt+right", "⌃↑": "~alt+tab", "⌃↓": "~super+tab",
    ]

    private static let windows = [
        "⌘`": "alt+esc", "⇧⌘`": "alt+shift+esc", "⌘H": "alt+space n", "⌘M": "alt+space n", "⌥⌘M": "super+d", "⌥⌘H": "super+home",
        "⌘␣": "super+s", "⌥⌘␣": "super+e", "⌃⌘␣": "super+.", "⌥⌘⎋": "ctrl+shift+esc", "⇧⌘Z": "ctrl+y",
        "⇧⌘3": "super+print", "⇧⌘4": "super+shift+s", "⇧⌘5": "super+shift+s", "⌃⇧⌘3": "print", "⌃⇧⌘4": "super+shift+s",
        "⌃←": "ctrl+super+left", "⌃→": "ctrl+super+right", "⌃↑": "super+tab", "⌃↓": "super+tab",
    ]

    private static let browser = [
        "⌘[": "alt+left", "⌘]": "alt+right", "⌘Y": "ctrl+h", "⇧⌘J": "ctrl+j", "⌥⌘L": "ctrl+j", "⇧⌘H": "alt+home",
        "⌥⌘I": "ctrl+shift+i", "⌥⌘J": "ctrl+shift+j", "⌥⌘C": "ctrl+shift+c", "⌥⌘U": "ctrl+u", "⌥⌘B": "ctrl+shift+o",
        "⌥⌘F": "ctrl+k", "⇧⌘⌫": "ctrl+shift+del", "⌃⌘F": "f11",
    ]

    private static let linuxBrowser = Dictionary(uniqueKeysWithValues: (1...9).map { ("⌘\($0)", "alt+\($0)") })

    private static let files = [
        "⌘⌫": "del", "⌘⌦": "", "⌥⌦": "", "⇧⌘⌫": "", "⌘↑": "alt+up", "⌘↓": "enter", "⌘O": "enter", "⌘[": "alt+left", "⌘]": "alt+right",
        "⌘I": "alt+enter", "⌘D": "ctrl+c ctrl+v",  // Plain Ctrl+D deletes files on Windows.
        "⌃D": "", "⌃H": "", "⌃K": "", "⌘E": "",
    ]

    private static let linuxFiles = ["⇧⌘.": "ctrl+h", "⇧⌘G": "ctrl+l", "⇧⌘H": "alt+home"]
    private static let windowsFiles = ["⇧⌘.": "", "⇧⌘G": "alt+d", "⇧⌘H": ""]

    /// Closing the desktop itself would open the log-out or shut-down window.
    private static let desktop = ["⌘Q": "", "⌘W": "", "⇧⌘W": "", "⌘H": "", "⌘M": ""]

    private static let linuxTerminal = [
        "⌘C": "ctrl+shift+c", "⌘V": "ctrl+shift+v", "⌘A": "ctrl+shift+a", "⌘F": "ctrl+shift+f", "⌘K": "ctrl+l",
        "⌘T": "ctrl+shift+t", "⌘N": "ctrl+shift+n", "⌘W": "ctrl+shift+w", "⇧⌘W": "alt+f4",
        "⌘=": "ctrl+shift+=", "⇧⌘=": "ctrl+shift+=", "⌘-": "ctrl+-", "⌘0": "ctrl+0",
        "⌘⌫": "ctrl+u", "⌘⌦": "ctrl+k", "⌥⌫": "alt+back", "⌘↑": "shift+home", "⌘↓": "shift+end",
    ].merging((1...9).map { ("⌘\($0)", "alt+\($0)") }) { first, _ in first }

    /// Ctrl+Insert copies in a Windows console without the risk Ctrl+C has: with nothing selected, that stops the program.
    private static let windowsTerminal = [
        "⌘C": "ctrl+ins", "⌘V": "shift+ins", "⌘A": "alt+space e s", "⌘F": "alt+space e f", "⌘K": "ctrl+l", "⌘W": "alt+f4", "⇧⌘W": "alt+f4",
        "⌘⌫": "ctrl+home", "⌘⌦": "ctrl+end", "⌘↑": "", "⌘↓": "",
    ]

    private static let editor = [
        "⌥↑": "alt+up", "⌥↓": "alt+down", "⌥⌘F": "ctrl+h", "⌥⌘[": "ctrl+shift+[", "⌥⌘]": "ctrl+shift+]",
    ]

    private static let actions: [OperatingSystem: [DesktopAction: String]] = [
        .linux: [
            .missionControl: "~alt+tab", .appWindows: "~super+tab", .showDesktop: "ctrl+alt+d", .apps: "alt+f1", .closeApps: "esc",
            .previousDesktop: "ctrl+alt+left", .nextDesktop: "ctrl+alt+right", .back: "alt+left", .forward: "alt+right",
            .zoomIn: "ctrl+=", .zoomOut: "ctrl+-", .lookUp: "",
        ],
        .windows: [
            .missionControl: "super+tab", .appWindows: "super+tab", .showDesktop: "super+d", .apps: "super", .closeApps: "esc",
            .previousDesktop: "ctrl+super+left", .nextDesktop: "ctrl+super+right", .back: "alt+left", .forward: "alt+right",
            .zoomIn: "ctrl+=", .zoomOut: "ctrl+-", .lookUp: "",
        ],
        .mac: [
            .missionControl: "ctrl+up", .appWindows: "ctrl+down", .showDesktop: "f11",
            // No key opens the Apps view on every Mac: see `OrgoClient.openApps`. It is part of Spotlight, which ⌘Space closes.
            .apps: "", .closeApps: "cmd+space",
            .previousDesktop: "ctrl+left", .nextDesktop: "ctrl+right", .back: "cmd+[", .forward: "cmd+]",
            .zoomIn: "cmd+=", .zoomOut: "cmd+-", .lookUp: "ctrl+cmd+d",
        ],
    ]

    /// For the tests, which check that every line above can be sent.
    static var everything: [String] {
        [common, textKeys, linux, windows, browser, linuxBrowser, files, linuxFiles, windowsFiles, desktop, linuxTerminal, windowsTerminal, editor]
            .flatMap(\.values) + actions.values.flatMap(\.values)
    }

    private static let keysyms: [String: UInt32] = [
        "ctrl": 0xFFE3, "shift": 0xFFE1, "alt": 0xFFE9, "super": 0xFFEB, "cmd": 0xFFEB,
        "left": Keysym.left, "up": Keysym.up, "right": Keysym.right, "down": Keysym.down,
        "home": Keysym.home, "end": Keysym.end, "pgup": Keysym.pageUp, "pgdn": Keysym.pageDown,
        "back": Keysym.backspace, "del": Keysym.delete, "ins": 0xFF63, "print": 0xFF61,
        "enter": Keysym.enter, "tab": Keysym.tab, "esc": Keysym.escape, "space": 0x20,
        "f1": 0xFFBE, "f4": 0xFFC1, "f9": 0xFFC6, "f11": 0xFFC8,
    ]

    static func parse(_ text: String) -> Meaning? {
        if text.hasPrefix("$") {
            return Meaning(chords: [], screenshot: ScreenshotRequest(choosesArea: text.contains("area"), copies: text.contains("copy")))
        }
        var chords: [Chord] = []
        for part in text.drop(while: { $0 == "~" }).split(separator: " ") {
            let names = part.split(separator: "+")
            let codes = names.compactMap { name in keysyms[String(name)] ?? (name.count == 1 ? Keysym.of(name.first!) : nil) }
            guard codes.count == names.count, var key = codes.last, let name = names.last else { return nil }
            let modifiers = Set(codes.dropLast())
            // Windows drops ⇧ from "c" with ⇧, and keeps it for "C".
            if modifiers.contains(keysyms["shift"]!), name.count == 1 { key = Keysym.of(KeyboardLayout.shifted(name.first!)) }
            chords.append(Chord(modifiers: modifiers, key: key))
        }
        return Meaning(chords: chords, staysOpen: text.hasPrefix("~"))
    }
}

/// What ⌥ types on a US Mac keyboard, alone and with ⇧.
enum OptionLayer {
    enum Result: Equatable { case character(Character), accent(Accent) }

    /// An accent waits for the letter it goes on.
    struct Accent: Equatable, Sendable {
        let alone: Character
        let combining: Unicode.Scalar

        /// "é" for ´ and "e", or nil when there is no such letter.
        func on(_ letter: Character) -> Character? {
            let joined = (String(letter) + String(combining)).precomposedStringWithCanonicalMapping
            return joined.unicodeScalars.count == 1 ? joined.first : nil
        }
    }

    static func typed(_ key: Character, shift: Bool) -> Result? {
        if !shift, let accent = accents[key] { return .accent(accent) }
        return (shift ? shifted : plain)[key].map(Result.character)
    }

    private static let accents: [Character: Accent] = [
        "`": Accent(alone: "`", combining: "\u{300}"), "e": Accent(alone: "´", combining: "\u{301}"), "u": Accent(alone: "¨", combining: "\u{308}"),
        "i": Accent(alone: "ˆ", combining: "\u{302}"), "n": Accent(alone: "˜", combining: "\u{303}"),
    ]

    private static func table(_ keys: String, _ typed: String) -> [Character: Character] { Dictionary(uniqueKeysWithValues: zip(keys, typed)) }

    private static let plain = table("1234567890-=qwrtyop[]\\asdfghjkl;'zxcvbm,./ ", "¡™£¢∞§¶•ªº–≠œ∑®†¥øπ“‘«åß∂ƒ©˙∆˚¬…æΩ≈ç√∫µ≤≥÷\u{A0}")
    private static let shifted = table("`1234567890-=qwertyuiop[]\\asdfghjl;'zxcvbnm,./ ", "`⁄€‹›ﬁﬂ‡°·‚—±Œ„´‰ˇÁ¨ˆØ∏”’»ÅÍÎÏ˝ÓÔÒÚÆ¸˛Ç◊ı˜Â¯˘¿\u{A0}")
}
