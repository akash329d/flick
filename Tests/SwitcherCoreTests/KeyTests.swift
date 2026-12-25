import Testing
@testable import SwitcherCore

private let tab: UInt16 = 48, ret: UInt16 = 36, esc: UInt16 = 53, del: UInt16 = 51, spc: UInt16 = 49

private func down(_ key: Key, _ code: UInt16, _ mods: Mods = [.option], rep: Bool = false) -> KeyEvent {
    KeyEvent(.down, code: code, key: key, mods: mods, isRepeat: rep)
}
private func up(_ code: UInt16, _ mods: Mods = [.option]) -> KeyEvent { KeyEvent(.up, code: code, mods: mods) }
private func flags(_ mods: Mods) -> KeyEvent { KeyEvent(.flags, mods: mods) }
private func ch(_ c: Character, _ code: UInt16 = 100) -> (Key, UInt16) { (.character(c), code) }

@Suite struct KeyTests {
    @Test func optionTabOpensAndReleaseSwitches() {
        var k = KeyMachine()
        #expect(k.handle(down(.tab, tab)) == KeyResult(consume: true, actions: [.open(reverse: false, stayOpen: false)]))
        #expect(k.handle(up(tab)).consume)  // Our Tab's key-up never reaches an app.
        #expect(k.handle(flags([])) == KeyResult(consume: false, actions: [.commit]))
        #expect(!k.active)
    }

    @Test func everyQuickTapSwitches() {
        var k = KeyMachine()
        for _ in 0..<20 {
            _ = k.handle(flags([.option]))
            #expect(k.handle(down(.tab, tab)).actions == [.open(reverse: false, stayOpen: false)])
            _ = k.handle(up(tab))
            #expect(k.handle(flags([])).actions == [.commit])
        }
    }

    @Test func plainTabPassesThrough() {
        var k = KeyMachine()
        #expect(k.handle(down(.tab, tab, [])) == .pass)
        #expect(k.handle(down(.tab, tab, [.command, .option])) == .pass)
    }

    @Test func shiftTabFirstOpensReversedAndShiftAloneDoesNothing() {
        var k = KeyMachine()
        #expect(k.handle(down(.tab, tab, [.option, .shift])).actions == [.open(reverse: true, stayOpen: false)])
        #expect(k.handle(flags([.option, .shift])) == .pass)
        #expect(k.handle(flags([.option])) == .pass)
        #expect(k.active)
    }

    @Test func tabShiftTabAndArrowsMoveAndHeldTabRepeats() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab))
        _ = k.handle(up(tab))
        #expect(k.handle(down(.tab, tab)).actions == [.move(.next)])
        #expect(k.handle(down(.tab, tab, rep: true)).actions == [.move(.next)])
        #expect(k.handle(down(.tab, tab, [.option, .shift])).actions == [.move(.previous)])
        #expect(k.handle(down(.left, 123)).actions == [.move(.left)])
        #expect(k.handle(down(.right, 124)).actions == [.move(.right)])
        #expect(k.handle(down(.up, 126)).actions == [.move(.up)])
        #expect(k.handle(down(.down, 125, rep: true)).actions == [.move(.down)])
    }

    @Test func returnAndSpaceSwitchAtOnceAndNoAppGetsThem() {
        for (key, code) in [(Key.returnKey, ret), (Key.space, spc)] {
            var k = KeyMachine()
            _ = k.handle(down(.tab, tab))
            #expect(k.handle(down(key, code)) == KeyResult(consume: true, actions: [.commit]))
            #expect(!k.active)
            // Held Return: repeats and key-up still swallowed after the switch.
            #expect(k.handle(down(key, code, rep: true)) == .swallow)
            #expect(k.handle(up(code)).consume)
            #expect(k.handle(flags([])) == .pass)  // Releasing Option afterwards does nothing more.
        }
    }

    @Test func escapeCancelsAndItsRepeatsAreDropped() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab))
        #expect(k.handle(down(.escape, esc)) == KeyResult(consume: true, actions: [.cancel]))
        #expect(k.handle(down(.escape, esc, rep: true)) == .swallow)
        #expect(k.handle(up(esc)).consume)
    }

    @Test func unboundKeysAreSwallowed() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab))
        #expect(k.handle(down(.character("x"), 7)) == .swallow)
        #expect(k.handle(down(.other, 122)) == .swallow)
    }

    @Test func closeAndQuitDoNothingBeforePanelIsVisible() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab))
        #expect(k.handle(down(.character("w"), 13)) == .swallow)
        #expect(k.handle(down(.character("q"), 12)) == .swallow)
        #expect(k.handle(down(.delete, del)) == .swallow)
        k.visible = true
        #expect(k.handle(down(.character("w"), 13)).actions == [.closeSelected])
        #expect(k.handle(down(.character("q"), 12)).actions == [.quitSelected])
        #expect(k.handle(down(.delete, del)).actions == [.closeSelected])
        #expect(k.handle(down(.forwardDelete, 117)).actions == [.closeSelected])
    }

    @Test func repeatsOfCloseKeysAreDropped() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab)); k.visible = true
        #expect(k.handle(down(.character("w"), 13)).actions == [.closeSelected])
        #expect(k.handle(down(.character("w"), 13, rep: true)) == .swallow)
        #expect(k.handle(down(.delete, del, rep: true)) == .swallow)
        #expect(k.handle(down(.character("q"), 12, rep: true)) == .swallow)
    }

    @Test func wAndQWithExtraModifiersDoNothing() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab)); k.visible = true
        #expect(k.handle(down(.character("w"), 13, [.option, .command])) == .swallow)
        #expect(k.handle(down(.character("q"), 12, [.option, .command])) == .swallow)
        #expect(k.handle(down(.character("w"), 13, [.option, .control])) == .swallow)
        #expect(k.handle(down(.character("w"), 13, [.option, .shift])).actions == [.closeSelected])
    }

    @Test func ctrlCmdQStillLocksTheScreen() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab)); k.visible = true
        let r = k.handle(down(.character("q"), 12, [.option, .command, .control]))
        #expect(!r.consume)
    }

    @Test func screenshotShortcutPassesAndKeepsPanel() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab))
        let r = k.handle(down(.character("4"), 21, [.option, .command, .shift]))
        #expect(r == KeyResult(consume: false, actions: [.screenshotShortcut]))
        #expect(k.active)
    }

    @Test func ctrlOptionTabStaysOpen() {
        var k = KeyMachine()
        #expect(k.handle(down(.tab, tab, [.option, .control])).actions == [.open(reverse: false, stayOpen: true)])
        #expect(k.handle(flags([])) == .pass)
        #expect(k.active)
        // Without Option: Tab, arrows, Delete, Space, Return and Esc still work.
        k.visible = true
        #expect(k.handle(down(.tab, tab, [])).actions == [.move(.next)])
        #expect(k.handle(down(.right, 124, [])).actions == [.move(.right)])
        #expect(k.handle(down(.delete, del, [])).actions == [.closeSelected])
        #expect(k.handle(down(.returnKey, ret, [])).actions == [.commit])
    }

    @Test func ctrlOptionTabIsLeftToVoiceOver() {
        var k = KeyMachine(config: .init(trigger: .option, voiceOverOn: true))
        #expect(k.handle(down(.tab, tab, [.option, .control])) == .pass)
        #expect(!k.active)
    }

    @Test func stayOpenCancelsOnOtherShortcutAndPassesIt() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab, [.option, .control]))
        _ = k.handle(flags([]))
        let r = k.handle(down(.space, spc, [.command]))
        #expect(r == KeyResult(consume: false, actions: [.cancel]))
        #expect(!k.active)
    }

    @Test func searchKeepsPanelOpenAndTypes() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab)); k.visible = true
        #expect(k.handle(down(.character("s"), 1)).actions == [.startSearch])
        #expect(k.handle(flags([])) == .pass)  // Released Option: still open.
        #expect(k.active)
        #expect(k.handle(down(.character("w"), 13, [])).actions == [.query("w")])
        #expect(k.handle(down(.character("e"), 14, [])).actions == [.query("we")])
        #expect(k.handle(down(.space, spc, [])).actions == [.query("we ")])
        #expect(k.handle(down(.delete, del, [])).actions == [.query("we")])
    }

    @Test func afterSearchDeleteNeedsOptionToClose() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab)); k.visible = true
        _ = k.handle(down(.character("s"), 1))
        _ = k.handle(flags([]))
        _ = k.handle(down(.character("a"), 0, []))
        #expect(k.handle(down(.delete, del, [])).actions == [.query("")])
        #expect(k.handle(down(.delete, del, [])) == .swallow)  // One Backspace too many closes nothing.
        #expect(k.handle(down(.delete, del, [.option])).actions == [.closeSelected])
    }

    @Test func keyUpsOfUnrelatedKeysPass() {
        var k = KeyMachine()
        #expect(k.handle(up(7)) == .pass)
    }

    @Test func externalEndResets() {
        var k = KeyMachine()
        _ = k.handle(down(.tab, tab))
        k.end()
        #expect(!k.active)
        #expect(k.handle(flags([])) == .pass)
    }

    @Test func customTriggerCommand() {
        var k = KeyMachine(config: .init(trigger: .command))
        #expect(k.handle(down(.tab, tab, [.option])) == .pass)
        #expect(k.handle(down(.tab, tab, [.command])).actions == [.open(reverse: false, stayOpen: false)])
        #expect(k.handle(flags([])).actions == [.commit])
    }

    @Test func commandTriggerKeepsSystemShortcuts() {
        var k = KeyMachine(config: .init(trigger: .command))
        _ = k.handle(down(.tab, tab, [.command])); k.visible = true
        #expect(k.handle(down(.character("4"), 21, [.command, .shift])) == KeyResult(consume: false, actions: [.screenshotShortcut]))
        #expect(k.active)
        #expect(!k.handle(down(.character("q"), 12, [.command, .control])).consume)  // Lock screen passes.
        #expect(!k.active)
    }

    @Test func commandTriggerCloseQuitAndExtraModifiers() {
        var k = KeyMachine(config: .init(trigger: .command))
        _ = k.handle(down(.tab, tab, [.command])); k.visible = true
        #expect(k.handle(down(.character("w"), 13, [.command])).actions == [.closeSelected])
        #expect(k.handle(down(.character("q"), 12, [.command])).actions == [.quitSelected])
        #expect(k.handle(down(.character("w"), 13, [.command, .option])) == .swallow)
        #expect(k.handle(down(.character("x"), 7, [.command])) == .swallow)  // Unbound: swallowed, no app gets Cmd+X.
    }

    @Test func commandTriggerStayOpenGivesWayToSpotlight() {
        var k = KeyMachine(config: .init(trigger: .command))
        #expect(k.handle(down(.tab, tab, [.command, .control])).actions == [.open(reverse: false, stayOpen: true)])
        _ = k.handle(flags([]))
        #expect(k.active)
        #expect(k.handle(down(.space, spc, [.command])) == KeyResult(consume: false, actions: [.cancel]))
        #expect(!k.active)
    }

    @Test func commandTriggerReleaseSwitches() {
        var k = KeyMachine(config: .init(trigger: .command))
        _ = k.handle(down(.tab, tab, [.command]))
        #expect(k.handle(down(.tab, tab, [.command, .shift])).actions == [.move(.previous)])
        #expect(k.handle(flags([.command, .shift])) == .pass)
        #expect(k.handle(flags([])).actions == [.commit])
    }

    @Test func keyAboveTabOpensCurrentAppOnly() {
        var k = KeyMachine(config: .init(trigger: .command))
        #expect(k.handle(down(.aboveTab, 50, [.command])).actions == [.open(reverse: false, stayOpen: false, appOnly: true)])
        #expect(k.handle(down(.aboveTab, 50, [.command])).actions == [.move(.next)])
        #expect(k.handle(down(.aboveTab, 50, [.command, .shift])).actions == [.move(.previous)])
        #expect(k.handle(flags([])).actions == [.commit])
    }

    @Test func keyAboveTabWithShiftStartsFromTheEnd() {
        var k = KeyMachine(config: .init(trigger: .command))
        #expect(k.handle(down(.aboveTab, 50, [.command, .shift])).actions == [.open(reverse: true, stayOpen: false, appOnly: true)])
    }

    @Test func tabStillOpensAllWindows() {
        var k = KeyMachine(config: .init(trigger: .command))
        #expect(k.handle(down(.tab, tab, [.command])).actions == [.open(reverse: false, stayOpen: false, appOnly: false)])
    }

    @Test func keyAboveTabStepsBackInAllWindows() {
        var k = KeyMachine(config: .init(trigger: .command))
        _ = k.handle(down(.tab, tab, [.command]))
        #expect(k.handle(down(.aboveTab, 50, [.command])).actions == [.move(.previous)])
        #expect(k.handle(down(.aboveTab, 50, [.command, .shift])).actions == [.move(.next)])
    }

    @Test func shiftGoesBackOnPressWhenTurnedOn() {
        var k = KeyMachine(config: .init(trigger: .command, shiftTapGoesBack: true))
        _ = k.handle(flags([.command]))
        _ = k.handle(down(.tab, tab, [.command]))
        for _ in 0..<3 {
            #expect(k.handle(flags([.command, .shift])) == KeyResult(consume: false, actions: [.move(.previous)]))
            #expect(k.handle(flags([.command])) == .pass)
        }
        #expect(k.handle(down(.aboveTab, 50, [.command])).actions == [.move(.previous)])  // Not mistaken for Shift-Tab.
        #expect(k.handle(down(.tab, tab, [.command])).actions == [.move(.next)])
        #expect(k.handle(flags([])).actions == [.commit])
    }

    @Test func shiftTabStepsBackOncePerTab() {
        var k = KeyMachine(config: .init(trigger: .command, shiftTapGoesBack: true))
        _ = k.handle(flags([.command]))
        _ = k.handle(down(.tab, tab, [.command]))
        #expect(k.handle(flags([.command, .shift])).actions == [.move(.previous)])
        #expect(k.handle(down(.tab, tab, [.command, .shift])) == .swallow)  // Shift already took this step.
        #expect(k.handle(down(.tab, tab, [.command, .shift])).actions == [.move(.previous)])
        #expect(k.handle(flags([.command])).actions.isEmpty)
    }

    @Test func shiftDoesNotMoveWhileSearching() {
        var k = KeyMachine(config: .init(trigger: .command, shiftTapGoesBack: true))
        _ = k.handle(flags([.command]))
        _ = k.handle(down(.tab, tab, [.command]))
        _ = k.handle(down(.character("s"), 1, [.command]))
        _ = k.handle(flags([]))
        #expect(k.handle(flags([.shift])) == .pass)
        #expect(k.handle(down(.character("a"), 0, [.shift])).actions == [.query("a")])
    }

    @Test func shiftHeldToOpenIsNotATap() {
        var k = KeyMachine(config: .init(trigger: .command, shiftTapGoesBack: true))
        _ = k.handle(flags([.command]))
        _ = k.handle(flags([.command, .shift]))
        #expect(k.handle(down(.tab, tab, [.command, .shift])).actions == [.open(reverse: true, stayOpen: false)])
        #expect(k.handle(flags([.command])).actions.isEmpty)
    }

    @Test func shiftTapDoesNothingByDefault() {
        var k = KeyMachine(config: .init(trigger: .command))
        _ = k.handle(down(.tab, tab, [.command]))
        _ = k.handle(flags([.command, .shift]))
        #expect(k.handle(flags([.command])).actions.isEmpty)
    }
}
