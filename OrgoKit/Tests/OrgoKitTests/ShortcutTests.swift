import Testing
@testable import OrgoKit

private func sent(_ shortcut: String, _ os: OperatingSystem = .linux, _ app: AppKind = .other) -> String {
    var keys = Typist(os, app)
    return keys.shortcut(shortcut)
}

@Suite struct ShortcutTests {
    @Test func everyTableEntryCanBeSent() {
        for entry in Shortcuts.everything { #expect(Shortcuts.parse(entry) != nil, "\(entry)") }
        for os in [OperatingSystem.linux, .windows, .mac] {
            for action in DesktopAction.allCases { #expect(!Shortcuts.meaning(of: action, on: os).chords.isEmpty || action == .lookUp || (os, action) == (.mac, .apps)) }
        }
    }

    @Test(arguments: [
        ("⌘C", "ctrl+c"), ("⌘V", "ctrl+v"), ("⌘X", "ctrl+x"), ("⌘Z", "ctrl+z"), ("⇧⌘Z", "ctrl+shift+Z"), ("⌘A", "ctrl+a"), ("⌘S", "ctrl+s"),
        ("⌘T", "ctrl+t"), ("⇧⌘T", "ctrl+shift+T"), ("⌘W", "ctrl+w"), ("⌘Q", "alt+f4"), ("⌘L", "ctrl+l"), ("⌘=", "ctrl+="), ("⌘-", "ctrl+-"), ("⌘0", "ctrl+0"),
        ("⌘←", "home"), ("⌘→", "end"), ("⌘↑", "ctrl+home"), ("⌘↓", "ctrl+end"), ("⇧⌘←", "shift+home"), ("⇧⌘↓", "ctrl+shift+end"),
        ("⌥←", "ctrl+left"), ("⇧⌥→", "ctrl+shift+right"), ("⇧→", "shift+right"),
        ("⌥⌫", "ctrl+back"), ("⌘⌫", "shift+home back"), ("🌐⌫", "del"), ("🌐⌥⌫", "ctrl+del"), ("🌐←", "home"), ("🌐→", "end"), ("🌐↑", "pgup"), ("🌐↓", "pgdn"),
        ("⌃A", "home"), ("⌃E", "end"), ("⌃⇧E", "shift+end"), ("⌃K", "shift+end del"), ("⌃D", "del"), ("⌃C", "ctrl+c"),
        ("⇧⌘[", "ctrl+pgup"), ("⇧⌘]", "ctrl+pgdn"), ("⌥⌘→", "ctrl+pgdn"), ("⌘.", "esc"), ("⌃⇥", "ctrl+tab"), ("⌃⇧⇥", "ctrl+shift+tab"),
        ("⌘⏎", "ctrl+enter"), ("F5", "f5"), ("⌥F4", "f4"), ("⎋", "esc"),
    ]) func everywhereOnLinux(_ pressed: String, _ expected: String) { #expect(sent(pressed) == expected) }

    @Test(arguments: [
        ("⌘␣", "alt+f1", "super+s"), ("⌘M", "alt+f9", "alt+space n"), ("⌘H", "alt+f9", "alt+space n"), ("⌘`", "super+tab", "alt+esc"),
        ("⇧⌘3", "", "super+print"), ("⇧⌘4", "", "shift+super+S"),
        ("⌃←", "ctrl+alt+left", "ctrl+super+left"), ("⌃→", "ctrl+alt+right", "ctrl+super+right"), ("⌃↑", "alt+tab", "super+tab"),
        ("⇧⌘Z", "ctrl+shift+Z", "ctrl+y"), ("⌥⌘⎋", "", "ctrl+shift+esc"),
    ]) func desktopShortcuts(_ pressed: String, _ linux: String, _ windows: String) {
        #expect(sent(pressed, .linux) == linux)
        #expect(sent(pressed, .windows) == windows)
    }

    @Test(arguments: [
        ("⌘[", "alt+left"), ("⌘]", "alt+right"), ("⌘Y", "ctrl+h"), ("⌥⌘I", "ctrl+shift+I"), ("⇧⌘N", "ctrl+shift+N"), ("⌘3", "alt+3"), ("⌃⌘F", "f11"), ("🌐F", "f11"),
        ("⇧⌘⌫", "ctrl+shift+del"),
    ]) func inABrowser(_ pressed: String, _ expected: String) { #expect(sent(pressed, .linux, .browser) == expected) }

    @Test func screenshotsAreTakenWithACommandOnLinux() {
        var keys = Typist()
        _ = keys.shortcut("⇧⌘3")
        #expect(keys.state.screenshot == ScreenshotRequest(choosesArea: false, copies: false))
        _ = keys.shortcut("⌃⇧⌘4")
        #expect(keys.state.screenshot == ScreenshotRequest(choosesArea: true, copies: true))
        _ = keys.tap("a")
        #expect(keys.state.screenshot == nil)
    }

    @Test func aTerminalNeverGetsAControlKeyFromCommand() {
        #expect(sent("⌘C", .linux, .terminal) == "ctrl+shift+C")
        #expect(sent("⌘V", .linux, .terminal) == "ctrl+shift+V")
        #expect(sent("⌘C", .windows, .terminal) == "ctrl+ins")
        #expect(sent("⌘V", .windows, .terminal) == "shift+ins")
        #expect(sent("⌃C", .linux, .terminal) == "ctrl+c")
        #expect(sent("⌃A", .linux, .terminal) == "ctrl+a")
        #expect(sent("⌘K", .linux, .terminal) == "ctrl+l")
        // These would close the shell, freeze its output or suspend the program.
        for key in ["⌘D", "⌘S", "⌘Z", "⌘X", "⌘R", "⌘P"] {
            #expect(sent(key, .linux, .terminal) == "")
            #expect(sent(key, .windows, .terminal) == "")
        }
    }

    @Test func nothingLocksLogsOutKillsOrDeletesByAccident() {
        for os in [OperatingSystem.linux, .windows] {
            for app in [AppKind.browser, .files, .terminal, .editor, .desktop, .other] {
                for key in ["⌃⌘Q", "⌃⌥⌫", "⌃⌥⎋", "⌥⌘L", "⌃⌥L", "⌥⌘⌫"] {
                    let keys = sent(key, os, app)
                    #expect(!keys.contains("ctrl+alt") && !keys.contains("super+l"), "\(key) in \(app) sent \(keys)")
                }
            }
            #expect(sent("⌘Q", os, .desktop) == "")
            #expect(!sent("⌘D", os, .files).contains("ctrl+d"))
            #expect(sent("⌘⌫", os, .files) == "del")
            #expect(sent("⌃D", os, .files) == "")
        }
    }

    @Test func theWindowSwitcherStaysOpenUntilCommandIsLetGo() {
        var keys = Typist()
        keys.press("command-left")
        #expect(keys.tap("tab") == "alt+tab")
        #expect(keys.down == [0xFFE9])
        #expect(keys.tap("tab") == "alt+tab")
        #expect(keys.tap("shift-left", holding: ["tab"]) == "shift+alt+tab")
        #expect(keys.tap("→") == "alt+right")
        #expect(keys.down == [0xFFE9])
        keys.release("command-left")
        #expect(keys.down.isEmpty)
        // Tapped rather than held: one switch, and nothing stays down.
        _ = keys.tap("command-left")
        #expect(keys.tap("tab") == "alt+tab")
        #expect(keys.down.isEmpty)
    }

    @Test func gesturesCanDriveTheSwitcher() {
        var keys = Typist()
        #expect(keys.apply(keys.state.startChoosing(.missionControl)!) == "alt+tab")
        #expect(keys.apply(keys.state.choose(next: true)) == "alt+right")
        #expect(keys.down == [0xFFE9])
        keys.apply(keys.state.stopChoosing())
        #expect(keys.down.isEmpty)
        var windows = Typist(.windows)
        #expect(windows.state.startChoosing(.missionControl) == nil)
        #expect(windows.apply(windows.state.perform(.missionControl)) == "super+tab")
        #expect(windows.apply(windows.state.perform(.apps)) == "super")
        #expect(windows.down.isEmpty)
    }

    @Test func optionTypesMacCharacters() {
        #expect(sent("⌥P") == "π")
        #expect(sent("⇧⌥8") == "°")
        #expect(sent("⌥-") == "–")
        #expect(sent("⇧⌥2", .windows) == "€")
        #expect(sent("⌥G", .mac).hasSuffix("©"))
        var keys = Typist()
        #expect(keys.shortcut("⌥E") == "")
        #expect(keys.tap("e") == "é")
        #expect(keys.shortcut("⌥N") == "")
        #expect(keys.tap("shift-left", holding: ["n"]) == "Ñ")
        #expect(keys.shortcut("⌥E") == "")
        #expect(keys.tap("x") == "´ x")
        #expect(keys.shortcut("⌥U") == "")
        #expect(keys.tap("space") == "¨")
        #expect(keys.tap("e") == "e")
    }

    @Test func clicksCarryTheirModifiers() {
        var keys = Typist()
        keys.press("command-left")
        let click = keys.state.willClick()
        keys.apply(click.strokes)
        #expect(!click.isRightClick)
        #expect(keys.down == [0xFFE3])
        keys.apply(keys.state.didClick())
        #expect(keys.down.isEmpty)
        keys.release("command-left")
        #expect(!keys.state.isOn(.command))  // It was used, so letting go does not latch it.

        _ = keys.tap("control-left")
        let right = keys.state.willClick()
        #expect(right.isRightClick && right.strokes.isEmpty)
        keys.apply(keys.state.didClick())
        #expect(!keys.state.isOn(.control))
    }

    @Test func aMacGetsItsOwnKeys() {
        var keys = Typist(.mac)
        keys.press("command-left")
        #expect(keys.down == [0xFFEB])
        #expect(keys.tap("c") == "super+c")
        #expect(keys.tap("shift-left", holding: ["4"]) == "shift+super+$")
        #expect(keys.tap("tab") == "super+tab")
        #expect(keys.down == [0xFFEB])
        keys.release("command-left")
        #expect(keys.down.isEmpty)
        #expect(sent("⌥←", .mac) == "meta+left")
        #expect(sent("⌃↑", .mac) == "ctrl+up")
        #expect(sent("🌐E", .mac) == "ctrl+super+space")
        #expect(keys.state.willClick().strokes.isEmpty)
    }

    @Test func pastingFitsTheProgram() {
        for (os, app, expected) in [
            (OperatingSystem.linux, AppKind.other, "ctrl+v"), (.linux, .terminal, "ctrl+shift+V"), (.windows, .terminal, "shift+ins"), (.mac, .other, "super+v"),
        ] {
            var keys = Typist(os, app)
            #expect(keys.apply(keys.state.paste()) == expected)
            #expect(keys.down.isEmpty)
        }
    }

    @Test(arguments: [
        ("WM_CLASS(STRING) = \"google-chrome\", \"Google-chrome\"", AppKind.browser), ("\"xfce4-terminal\", \"Xfce4-terminal\"", .terminal),
        ("\"thunar\", \"Thunar\"", .files), ("\"xfdesktop\", \"Xfdesktop\"", .desktop), ("explorer CabinetWClass", .files), ("explorer Progman", .desktop),
        ("powershell ConsoleWindowClass", .terminal), ("msedge Chrome_WidgetWin_1", .browser), ("\"code\", \"Code\"", .editor), ("notepad Notepad", .other),
        ("com.apple.Safari", .browser), ("com.apple.finder", .files), ("", .desktop),
    ]) func programsAreRecognised(_ program: String, _ kind: AppKind) { #expect(AppKind(program: program) == kind) }
}
