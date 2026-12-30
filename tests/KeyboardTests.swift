import Foundation

@main enum KeyboardTests {
    @MainActor static func checkHistoryAndFiles() throws {
        let symbols=Board.symbolsAfter("#+=",showing:false)
        precondition(symbols && !Board.symbolsAfter("abc",showing:symbols))
        for key in ["/","_","$","!","1","£","~","|","+"] {
            precondition(!Board.symbolsAfter(key,showing:symbols))
        }
        for key in ["ctrl","alt","⇧","⌫","←","→","↑","↓","esc","tab","space","return"] {
            precondition(Board.symbolsAfter(key,showing:symbols))
            precondition(!Board.symbolsAfter(key,showing:false))
        }
        var shortWindow = Board.everyday()
        precondition(!shortWindow.compactKeys(paneHeight:550))
        shortWindow.functionRow = true
        shortWindow.navigationRow = true
        precondition(shortWindow.compactKeys(paneHeight:550))
        precondition(!shortWindow.compactKeys(paneHeight:720))
        precondition(shortWindow.compactKeys(paneHeight:380))
        var history = KeyboardHistory()
        let start = Board.everyday()
        var draft = start
        history.dragging(true,draft:draft)
        for radius in 11...16 {
            let old = draft
            draft.radius = Double(radius)
            history.record(from:old,to:draft)
        }
        history.dragging(false,draft:draft)
        let undone = history.step(from:draft,redo:false)
        history.record(from:draft,to:undone)
        precondition(undone == start && !history.canUndo && history.canRedo)
        let restored = history.step(from:undone,redo:true)
        history.record(from:undone,to:restored)
        precondition(restored == draft && !history.canRedo)
        // A slider can disappear on rotation or backgrounding before SwiftUI
        // delivers the final edit callback. Duplicate callbacks are harmless.
        var interrupted = KeyboardHistory()
        interrupted.dragging(true,draft:start)
        var intermediate = start
        intermediate.radius = 12
        interrupted.record(from:start,to:intermediate)
        interrupted.dragging(true,draft:intermediate)
        interrupted.dragging(false,draft:restored)
        interrupted.dragging(false,draft:restored)
        interrupted.record(from:intermediate,to:restored)
        precondition(interrupted.canUndo && !interrupted.canRedo)
        precondition(interrupted.step(from:restored,redo:false) == start)
        precondition(!interrupted.canUndo && interrupted.canRedo)
        let prior = history.step(from:restored,redo:false)
        history.record(from:restored,to:prior)
        draft = prior
        draft.edit(.addRow(["+","space"]),at:"1.0")
        precondition(draft != prior)
        history.record(from:prior,to:draft)
        precondition(!history.canRedo)
        for i in 0..<80 {
            let old = draft
            draft.name = String(i)
            history.record(from:old,to:draft)
        }
        for _ in 0..<64 { draft = history.step(from:draft,redo:false) }
        precondition(!history.canUndo && draft.name == "15")
        history.record(from:draft,to:Board.everyday())
        precondition(!history.canRedo && !history.canUndo)

        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = Boards(defaults:defaults)
        let saved = store.items
        draft.name = store.current.name
        draft.changeLayout(.azerty)
        draft.colours = ["Base":0x141519]
        draft.shortcuts.reverse()
        draft.saveMacro(KeyMacro(name:"Example",text:"private-value",enter:true))
        let bytes = try KeyboardTransfer.encode(draft)
        let json = String(decoding:bytes,as:UTF8.self)
        precondition(!json.contains("private-value") && !json.contains(draft.id.uuidString))
        var copy = try store.importedKeyboard(bytes)
        precondition(copy.id != draft.id && copy.name != draft.name && store.hasEdits(copy))
        precondition(store.items == saved && Boards(defaults:defaults).items == saved)
        copy.name = draft.name
        copy.id = draft.id
        draft.macros = nil
        precondition(copy == draft)
        for preset in saved { _ = try KeyboardTransfer.encode(preset) }
        func reject(_ board:Board,version:Int = 1) throws {
            let file = KeyboardTransfer(format:"dev.getmoth.keyboard",version:version,keyboard:board)
            let data = try JSONEncoder().encode(file)
            precondition((try? KeyboardTransfer.decode(data)) == nil)
        }
        try reject(copy,version:2)
        var bad = copy
        bad.saveMacro(KeyMacro(name:"Example",text:"ls"))
        try reject(bad)
        bad = copy
        bad.shortcuts = ["invalid"]
        try reject(bad)
        bad = copy
        bad.widths = ["2.0":99]
        try reject(bad)
        bad = copy
        bad.grids = ["QWERTY":[["unknown"]]]
        try reject(bad)
        bad = copy
        bad.alternates = ["2.99":"?"]
        try reject(bad)
        bad = copy
        bad.colours = ["Accent":0x1000000]
        try reject(bad)
        for name in ["unsupported", copy.layout.rawValue, KeyboardLayout.qwerty.rawValue] {
            bad = copy
            bad.inactiveLayouts = [name:Board.LayoutEdits(swaps:[:],widths:["8.99":1],alternates:["1.1":"return"])]
            try reject(bad)
        }
        precondition((try? KeyboardTransfer.decode(Data())) == nil)
        precondition((try? KeyboardTransfer.decode(Data(count:KeyboardTransfer.limit+1))) == nil)
        let longName = "a" + String(repeating:"\u{301}",count:255)
        precondition(Board.validName(longName) && !Board.validName(longName+" 2"))
        for invalid in [" ", "a\nb", "a\u{202e}b", String(repeating:"x",count:33)] {
            precondition(!Board.validName(invalid))
        }
        let longBoard = Board(name:longName)
        store.save(longBoard)
        let longCopy = try store.importedKeyboard(KeyboardTransfer.encode(longBoard))
        precondition(Board.validName(longCopy.name) && longCopy.name != longName)
        precondition(longBoard.exportFilename.utf8.count < 240)
        precondition(Board(name:"ab/c:d").exportFilename == "Moth - ab-c-d")
        _ = try KeyboardTransfer.encode(longCopy)
        print("Keyboard history and layout file tests passed")
    }

    static func checkEditCycles() throws {
        var draft = Board.everyday()
        let symbols=Board.symbolsAfter("#+=",showing:false)
        precondition(symbols && !Board.symbolsAfter("abc",showing:symbols))
        for key in ["/","_","$","!","1","£","~","|","+"] {
            precondition(!Board.symbolsAfter(key,showing:symbols))
        }
        for key in ["ctrl","alt","⇧","⌫","←","→","↑","↓","esc","tab","space","return"] {
            precondition(Board.symbolsAfter(key,showing:symbols))
            precondition(!Board.symbolsAfter(key,showing:false))
        }
        var shortWindow = Board.everyday()
        precondition(!shortWindow.compactKeys(paneHeight:550))
        shortWindow.functionRow = true
        shortWindow.navigationRow = true
        precondition(shortWindow.compactKeys(paneHeight:550))
        precondition(!shortWindow.compactKeys(paneHeight:720))
        precondition(shortWindow.compactKeys(paneHeight:380))
        var history = KeyboardHistory()
        var states = [draft]
        func edit(_ update:(inout Board) -> Void) {
            let previous = draft
            update(&draft)
            history.record(from:previous,to:draft)
            if previous != draft { states.append(draft) }
        }
        for pass in 0..<4 {
            for layout in KeyboardLayout.allCases {
                edit { $0.changeLayout(layout) }
                edit { $0.edit(.addRow(["space","/","return","⌫"]),at:"1.0") }
                edit { $0.edit(.moveRow(4),at:"2.0") }
                edit { $0.edit(.add("?"),at:"4.1") }
                edit { $0.edit(.swap("4.0"),at:"4.3") }
                edit { $0.edit(.move("4.2"),at:"4.1") }
                edit { $0.split = pass % 2 == 0 }
                edit { $0.edit(.removeRow,at:"4.0") }
                edit { $0.rearrangeSymbols(from:"2.0",to:"4.1",move:pass % 2 == 0) }
                let bytes = try KeyboardTransfer.encode(draft)
                var decoded = try KeyboardTransfer.decode(bytes)
                decoded.id = draft.id
                precondition(decoded == draft)
                for symbols in [false,true] {
                    for (index,row) in decoded.rows(symbols:symbols,shift:true).enumerated() {
                        for width in [320.0,579,580,1024] {
                            let g = decoded.rowGeometry(row,row:index,symbols:symbols,width:width)
                            precondition(g.widths.count == row.count && g.widths.allSatisfy { $0.isFinite && $0 > 0 })
                            precondition(abs(g.widths.reduce(0,+) + 2*g.inset + g.gap - width) < 0.0001)
                        }
                    }
                }
            }
        }
        precondition(states.count > KeyboardHistory.limit)
        let retained = states.suffix(KeyboardHistory.limit+1)
        for redo in [false,true] {
            let sequence = redo ? Array(retained) : Array(retained.reversed())
            for expected in sequence.dropFirst() {
                let previous = draft
                draft = history.step(from:draft,redo:redo)
                history.record(from:previous,to:draft)
                precondition(draft == expected)
            }
            precondition(redo ? !history.canRedo : !history.canUndo)
        }
        print("Keyboard edit cycles, split geometry, file round trips and complete undo/redo passed")
    }

    @MainActor static func main() async throws {
        try checkEditCycles()
        try checkHistoryAndFiles()
        for layout in KeyboardLayout.allCases {
            var board = Board(layout:layout)
            board.edit(.remove,at:"2.1")
            board.edit(.add(layout.rows(symbols:false,shift:false)[2][1]),at:"2.0")
            precondition(board.customGrid == nil)
            board.widths = ["5.3":11.5]
            board.edit(.swap("2.0"),at:"5.3")
            precondition(board.widths == ["2.0":11.5])
            precondition(board.rows(symbols:true,shift:false)[2][0] == "space")
            let horizontal = board.rows(symbols:false,shift:false)[2]
            let widths = board.rowGeometry(horizontal,row:2,symbols:false,width:390).widths
            precondition(widths[0] > 190 && abs(widths.reduce(0,+)-390) < 0.001)
            for symbol in layout.rows(symbols:true,shift:false).joined() {
                precondition(board.rows(symbols:true,shift:false).joined().contains(symbol))
            }
            let last = board.rows(symbols:false,shift:false)[4].count-1
            board.edit(.move("0.1"),at:"4." + String(last))
            precondition(board.rows(symbols:false,shift:false)[0][1] == "⌫")
            board.edit(.add(","),at:"5.0")
            precondition(board.rows(symbols:false,shift:true)[5][1] == "<")
            board.edit(.remove,at:"5.1")
            board.edit(.swap("3.0"),at:"5.5")
            precondition(board.alternate(row:3,column:0) == "<")
            let saved = try JSONDecoder().decode(Board.self,from:JSONEncoder().encode(board))
            board.changeLayout(layout == .qwerty ? .dvorak : .qwerty)
            precondition(board.customGrid == nil)
            board.changeLayout(layout)
            precondition(saved == board)
            board.edit(.reset,at:"0.0")
            precondition(board.customGrid == nil && board.widths == ["5.3":11.5])
        }
        do {
            var board = Board(layout:.dvorak)
            board.widths = ["2.1":1.5,"5.5":3.5]
            board.edit(.swap("5.5"),at:"2.1")
            precondition(board.widths == ["2.1":3.5,"5.5":1.5])
            board.edit(.move("3.2"),at:"0.5")
            board.arrangeArrows(Board.arrowPresets[1])
            precondition(board.arrowOrder == Board.arrowPresets[1])
            let before = board
            board.edit(.add("invalid"),at:"0.0")
            board.edit(.move("99.0"),at:"0.0")
            precondition(board == before)
        }
        for layout in KeyboardLayout.allCases {
            var board = Board(layout:layout)
            board.widths = ["5.3":11]
            board.alternates = ["2.0":"?"]
            let initial = board
            let inserted = board.edit(.addRow(Board.functions),at:"1.1")
            precondition(inserted == "2.0" && board.rowCount == 7)
            precondition(board.widths?["6.3"] == 11 && board.alternates?["3.0"] == "?")
            board.edit(.moveRow(6),at:"2.0")
            precondition(board.rows(symbols:true,shift:true)[6] == Board.functions)
            board.edit(.removeRow,at:"6.0")
            precondition(board == initial)
            board.modifierRow = false
            for _ in 0..<6 { board.edit(.removeRow,at:"0.0") }
            precondition(board.rowCount == 1 && board.firstRowVisible)
            precondition(board.rows(symbols:true,shift:false).count == 1)
            for _ in 0..<12 { board.edit(.addRow(["space"]),at:"0.0") }
            precondition(board.rowCount == Board.maximumRows)
            let suite = "keyboard.rows." + UUID().uuidString
            let preferences = UserDefaults(suiteName:suite)!
            defer { preferences.removePersistentDomain(forName:suite) }
            Boards(defaults:preferences).save(board)
            let restored = Boards(defaults:preferences).current
            precondition(restored.customGrid == board.customGrid && restored.widths == board.widths)
            board.grids?[layout.rawValue] = []
            Boards(defaults:preferences).save(board)
            precondition(Boards(defaults:preferences).current.rowCount == 6)
            board = restored
            board.edit(.reset,at:"0.0")
            precondition(board.customGrid == nil && board.rowCount == 6)
        }
        for layout in KeyboardLayout.allCases {
            var board = Board(layout:layout)
            if layout == .qwerty {
                for _ in 0..<3 { board.edit(.remove,at:"5.4") }
                board.edit(.remove,at:"5.2")
                precondition(board.rows(symbols:true,shift:false)[5] == ["abc","◎","space","return"])
                let zx = board.rows(symbols:true,shift:false)[4]
                precondition(zx[1] == "!" && zx[2] == "?")
            }
            board.widths = ["2.0":2.4]
            board.alternates = ["2.0":"~"]
            let letters = board.rows(symbols:false,shift:false)
            let original = board.rows(symbols:true,shift:false)
            precondition(original[2][0] == "~")
            board.rearrangeSymbols(from:"2.0",to:"4.1",move:false)
            precondition(board.alternate(row:4,column:1) == "~")
            precondition(board.alternate(row:2,column:0) == original[4][1])
            board.rearrangeSymbols(from:"4.1",to:"1.1",move:true)
            precondition(board.rows(symbols:true,shift:false)[1][1] == "~")
            precondition(board.rows(symbols:false,shift:false) == letters && board.widths == ["2.0":2.4])
            board.edit(.moveRow(1),at:"4.0")
            board.edit(.addRow(["/","space","⌫","return"]),at:"2.0")
            let loaded = try JSONDecoder().decode(Board.self,from:JSONEncoder().encode(board))
            let symbols = loaded.rows(symbols:true,shift:false)
            for (r,row) in loaded.rows(symbols:false,shift:false).enumerated() {
                precondition(loaded.weights(row,row:r,symbols:false) == loaded.weights(symbols[r],row:r,symbols:true))
                for (c,key) in row.enumerated() where Board.isPrintable(key) {
                    precondition(symbols[r][c] == (loaded.alternate(row:r,column:c) ?? key))
                }
            }
        }
        print("Symbol layer matches hints across layouts")
        print("Custom grid across layouts passed")
        struct Theme: Decodable { let background, foreground, accent:Int; let light:Bool }
        let themes = try JSONDecoder().decode([Theme].self,from:Data(contentsOf:URL(fileURLWithPath:"Demo/Themes.json")))
        func checkInk(_ base:Int, _ accent:Int) {
            let ink = KeyColour.accentInk(base:base,accent:accent)
            let a = KeyColour.luminance(ink) + 0.05, b = KeyColour.luminance(accent) + 0.05
            precondition(max(a,b) / min(a,b) >= 4.5)
        }
        func checkFace(_ face:Int, ink:Int) {
            // The brightest part of the sculpted face has an 8% white highlight.
            func lifted(_ shift:Int) -> Int {
                let channel = (face >> shift) & 255
                return ((92 * channel + 8 * 255 + 50) / 100) << shift
            }
            for surface in [face, lifted(16) | lifted(8) | lifted(0)] {
                let a = KeyColour.luminance(surface) + 0.05
                let b = KeyColour.luminance(ink) + 0.05
                precondition(max(a,b) / min(a,b) >= 4.5)
            }
        }
        for theme in themes {
            checkInk(theme.background,theme.accent)
            let cap = theme.light ? 0xFFFFFF : KeyColour.darkFace(background:theme.background,tint:theme.foreground)
            let modifier = theme.light ? theme.background : KeyColour.darkFace(background:theme.background,tint:theme.accent)
            for face in [cap,modifier,theme.background] { checkFace(face,ink:theme.foreground) }
        }
        for scheme in KeyColour.allCases {
            guard let colours = scheme.fixedColours else { continue }
            checkInk(colours.base,colours.highlight)
            for face in [colours.cap,colours.modifier,colours.base] {
                checkFace(face,ink:colours.text)
                checkFace(face,ink:colours.secondary)
            }
        }
        for level in 0...255 { checkInk(level * 0x010101,level * 0x010101) }
        precondition(KeyColour.accentInk(base:0x171920,accent:0xFF9261) == 0x171920)
        precondition(KeyColour.accentInk(base:0x000000,accent:0x000000) == 0xFFFFFF)
        precondition(KeyColour.accentInk(base:0xFFFFFF,accent:0xFFFFFF) == 0)
        print("Accent key contrast passed for all terminal themes and 256 grey levels")
        do {
            var rows = Board()
            precondition(rows.showsModifierRow && rows.visibleShortcuts.isEmpty)
            precondition(rows.utilityIcon("ctrl") == nil)
            let original = rows.rows(symbols:false,shift:false)
            rows.symbolLabels = true
            let labels = ["esc":"escape","tab":"arrow.right.to.line","ctrl":"control","alt":"option"]
            for (key,symbol) in labels { precondition(rows.utilityIcon(key) == symbol) }
            precondition(rows.rows(symbols:false,shift:false) == original)
            rows.setShortcuts(["F12","^C","home","F1"])
            rows.saveMacro(KeyMacro(name:"List",text:"ls"))
            rows.functionRow = true
            precondition(rows.visibleShortcuts == ["^C","home"])
            rows.navigationRow = true
            rows.modifierRow = false
            precondition(rows.visibleShortcuts == ["^C"] && rows.visibleMacros.count == 1)
            let data = try JSONEncoder().encode(rows)
            var reloaded = try JSONDecoder().decode(Board.self,from:data)
            precondition(reloaded == rows && !reloaded.showsModifierRow)
            reloaded.extra = false
            precondition(reloaded.visibleShortcuts.isEmpty && reloaded.visibleMacros.isEmpty)
            reloaded.extra = true
            reloaded.functionRow = false
            reloaded.navigationRow = false
            precondition(reloaded.visibleShortcuts == ["F12","^C","home","F1"])
            let suffixes = ["OP","OQ","OR","OS","[15~","[17~","[18~","[19~","[20~","[21~","[23~","[24~"]
            precondition(Board.functions.count == suffixes.count)
            for (key,suffix) in zip(Board.functions,suffixes) {
                precondition(Modifiers().bytes(key,application:false) == [27] + Array(suffix.utf8))
            }
            print("Function rows, symbol legends, shortcut restoration and F1–F12 encoding passed")
        }
        do {
            var keyboard = Board()
            let directions = ["↑","↓","←","→"]
            let codes = ["↑":"A","↓":"B","←":"D","→":"C"]
            precondition(Board.arrowPresets.contains(directions))
            keyboard.swap("esc","→")
            keyboard.swap("ctrl","tab")
            var tested = 0
            for a in directions {
                for b in directions where b != a {
                    for c in directions where c != a && c != b {
                        let order = [a,b,c] + directions.filter { ![a,b,c].contains($0) }
                        keyboard.arrangeArrows(order)
                        let keys = [a,"ctrl","tab","alt",b,c,order[3],"esc"]
                        precondition(keyboard.topRow == keys && keyboard.arrowOrder == order)
                        for symbols in [false,true] {
                            precondition(keyboard.rows(symbols:symbols,shift:true)[0] == keys)
                            for (column,key) in keys.enumerated() {
                                guard let code = codes[key] else { continue }
                                let target = keyboard.slideKey(modifier:"ctrl",row:0,column:column,symbols:symbols,shifted:false)
                                precondition(target == key)
                                for application in [true,false] {
                                    let expected = [UInt8(27),application ? 79 : 91] + Array(code.utf8)
                                    precondition(Modifiers().bytes(key,application:application) == expected)
                                }
                            }
                        }
                        tested += 1
                    }
                }
            }
            precondition(tested == 24)
            let saved = try JSONEncoder().encode(keyboard)
            var restored = try JSONDecoder().decode(Board.self,from:saved)
            restored.changeLayout(.azerty)
            restored.swap("esc","q")
            restored.arrangeArrows(["↑","↑","↑","↑"])
            precondition(restored.topRow == keyboard.topRow)
            restored.topRowOrder = Array(repeating:"esc",count:8)
            precondition(restored.rows(symbols:false,shift:false)[0] == Board.defaultTopRow)
            print("All 24 arrow orders, modifier swaps, cursor modes and restoration passed")
        }
        var shortcutBoard = Board()
        shortcutBoard.setShortcuts(shortcutBoard.shortcuts)
        precondition(!shortcutBoard.showsShortcuts)
        shortcutBoard.setShortcuts(["^C","^D"])
        precondition(shortcutBoard.showsShortcuts)
        shortcutBoard.setShortcuts(["^D","^C"])
        precondition(shortcutBoard.shortcuts == ["^D","^C"])
        let shortcutMacro = KeyMacro(name:"List", text:"ls")
        shortcutBoard.macros = [shortcutMacro]
        shortcutBoard.setShortcuts([])
        precondition(shortcutBoard.showsShortcuts)
        shortcutBoard.removeMacro(shortcutMacro.id)
        precondition(!shortcutBoard.hasShortcutContent && !shortcutBoard.extra)
        shortcutBoard.setShortcuts(["F1"])
        shortcutBoard.setShortcuts([])
        precondition(!shortcutBoard.showsShortcuts && !shortcutBoard.extra)
        print("Shortcut edits, unchanged hidden row and last macro removal passed")
        var touch = FlickTouch()
        let touchStart = Date(), later = touchStart.addingTimeInterval(0.5)
        touch.update(CGSize(width:0,height:0), at:touchStart)
        touch.update(CGSize(width:5,height:-14), at:later)
        precondition(touch.selection(at:CGSize(width:0,height:0),heldSince:touchStart,repeated:false) == .alternate)
        for delta in [CGSize(width:-44,height:0), CGSize(width:44,height:-20), CGSize(width:0,height:38)] {
            touch.update(delta, at:later)
            precondition(touch.primarySince == nil && touch.zone == .outside)
            precondition(touch.selection(at:delta,heldSince:touchStart,repeated:false) == .outside)
            touch.update(CGSize(width:0,height:0), at:later)
            precondition(touch.selection(at:CGSize(width:0,height:0),heldSince:touchStart,repeated:false) == .primary)
        }
        let up = CGSize(width:0,height:-15)
        precondition(touch.selection(at:up,heldSince:nil,repeated:false) == .alternate)
        precondition(touch.selection(at:up,heldSince:nil,repeated:true) == .outside)
        touch.update(up, at:later)
        precondition(touch.primarySince == nil && touch.zone == .alternate)
        for height in [-100.0,-300.0] {
            let far = CGSize(width:0,height:height)
            touch.update(far,at:later)
            precondition(touch.zone == .outside && touch.selection(at:far,heldSince:nil,repeated:false) == .outside)
        }
        precondition(FlickTouch.zone(for:CGSize(width:0,height:-99)) == .alternate)
        touch.update(up,at:later,hasAlternate:false)
        precondition(touch.zone == .primary && touch.primarySince == later)
        precondition(touch.selection(at:up,heldSince:later,repeated:false,hasAlternate:false) == .primary)
        precondition(touch.selection(at:up,heldSince:nil,repeated:true,hasAlternate:false) == .outside)
        precondition(FlickTouch.zone(for:CGSize(width:0,height:-44),hasAlternate:false) == .outside)
        print("Flick boundaries, interrupted hold and release after repeat passed")
        var presses = 0
        await KeyRepeat(rate:0,delay:200).run { presses += 1 }
        let cancelled = Task { @MainActor in
            await KeyRepeat(rate:14,delay:400).run { presses += 1 }
        }
        cancelled.cancel()
        await cancelled.value
        precondition(presses == 0)
        let held = Task { @MainActor in
            await KeyRepeat(rate:30,delay:200).run {
                presses += 1
                if presses == 3 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await held.value
        precondition(presses == 3)
        print("Disabled repeat, cancelled touch and cancellation during repeat passed")
        for mask in 1...8 {
            let flags = mask - 1
            var next = Modifiers(shift:flags & 1 != 0,ctrl:flags & 4 != 0,alt:flags & 2 != 0)
            let heldArrow = HeldKey(key:"→",modifiers:next)
            let heldSpace = HeldKey(key:"space",modifiers:next)
            next = ModifierLatch().retained()
            for application in [false,true,false] {
                let expected = mask == 3 ? "\u{1b}f" : mask == 1 ? (application ? "\u{1b}OC" : "\u{1b}[C") : "\u{1b}[1;\(mask)C"
                precondition(heldArrow.bytes(application:application) == Array(expected.utf8))
                precondition(heldSpace.bytes(arrow:"→",application:application) == Array(expected.utf8))
            }
            precondition(next.bytes("space",application:false) == [32])
        }
        let heldControl = HeldKey(key:"c",modifiers:Modifiers(ctrl:true))
        for _ in 0..<5 { precondition(heldControl.bytes(application:false) == [3]) }
        print("Repeat and cursor glide preserve all modifier combinations across cursor mode changes")
        for speed: CGFloat in [8,14,22] {
            func travel(_ samples: [CGFloat]) -> [String] {
                var cursor = CursorGlide()
                return samples.flatMap { cursor.advance(to:CGSize(width:$0,height:0),step:speed) }
            }
            let end = 5 + speed * 5
            let expected = Array(repeating:"→",count:5)
            precondition(travel([end]) == expected)
            precondition(travel([speed+9,2*speed+6,3*speed+8,end]) == expected)
            precondition(travel([-end]) == Array(repeating:"←",count:5))
            var cursor = CursorGlide()
            precondition(cursor.advance(to:CGSize(width:3,height:speed+4),step:speed).isEmpty && !cursor.moved)
            precondition(cursor.advance(to:CGSize(width:3,height:speed+5),step:speed) == ["↓"])
            precondition(cursor.advance(to:CGSize(width:3,height:5),step:speed) == ["↑"])
            precondition(cursor.advance(to:CGSize(width:3+speed,height:5),step:speed) == ["→"])
            let jump = CGSize(width:2000,height:5)
            precondition(cursor.advance(to:jump,step:speed).count == 8)
            precondition(cursor.advance(to:jump,step:speed).isEmpty)
        }
        print("Spacebar cursor speeds, direction changes and event coalescing passed")
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let first = Board(name:"Custom",layout:.colemak)
        var duplicate = first
        duplicate.name = "Alternate"
        duplicate.widths = ["2.0":1.7]
        struct Fixture: Encodable {
            let items: [Board]
            let active = UUID()
            let fontRevision = 1
        }
        defaults.set(try JSONEncoder().encode(Fixture(items:[first,duplicate])),forKey:"keyboards.v1")
        let repaired = Boards(defaults:defaults)
        precondition(repaired.current == first && repaired.items.count == 2)
        let alternate = repaired.items[1]
        precondition(alternate.id != first.id && alternate.widths == duplicate.widths)
        precondition(Boards(defaults:defaults).items == repaired.items)
        repaired.remove(first)
        precondition(repaired.current == alternate)
        repaired.remove(alternate)
        precondition(repaired.items == [alternate])
        for layout in KeyboardLayout.allCases {
            var damagedBoard = Board(layout:layout)
            damagedBoard.radius = 1e60
            damagedBoard.repeatRate = -20
            damagedBoard.repeatDelay = Int.max
            damagedBoard.glideStep = 0
            damagedBoard.widths = ["2.0":1.7,"2.1":-1,"4.2":1000]
            damagedBoard.swaps = ["a":"b","b":"c","c":"a","d":"c","e":"f","f":"⇧","⇧":"p"]
            let next:KeyboardLayout = layout == .qwerty ? .colemak : .qwerty
            damagedBoard.inactiveLayouts = [next.rawValue:Board.LayoutEdits(swaps:["x":"y","y":"x","z":"y"],widths:["1.0":-1],alternates:["1.2":"?"])]
            let archived = try JSONEncoder().encode(Fixture(items:[damagedBoard]))
            defaults.set(archived,forKey:"keyboards.v1")
            let store = Boards(defaults:defaults)
            var safe = store.current
            precondition(safe.radius == 18 && safe.repeatDelay == 800 && safe.repeatRate == nil && safe.glideStep == nil)
            precondition(safe.widths == ["2.0":1.7,"2.1":0.8,"4.2":12])
            precondition(safe.swaps == ["a":"b","b":"c","c":"a"])
            for shift in [false,true] {
                let keys = safe.rows(symbols:false,shift:shift).joined().sorted()
                precondition(keys == layout.rows(symbols:false,shift:shift).joined().sorted())
            }
            safe.changeLayout(next)
            precondition(safe.swaps == ["x":"y","y":"x"] && safe.widths == ["1.0":0.8] && safe.alternates == ["1.2":"?"])
            precondition(defaults.data(forKey:"keyboards.v1") == archived)
            store.save(safe)
            precondition(defaults.data(forKey:"keyboards.v1.recovery") == archived)
            precondition(Boards(defaults:defaults).current == safe)
        }
        print("Keyboard bounds, broken swap chains, preserved rotations and inactive layout recovery passed")
        var damagedGrid = first
        let otherLayout = KeyboardLayout.qwerty.rawValue
        damagedGrid.grids = [first.layout.rawValue:[["2.2","+a"]],otherLayout:[["+b"]]]
        damagedGrid.colours = ["Accent":0xabcdef,"Text":-1,"Unsupported":1]
        damagedGrid.widths = ["0.1":2,"2.2":3]
        damagedGrid.alternates = ["0.0":"!","0.1":"return","2.2":"?"]
        let edits = Board.LayoutEdits(swaps:[:],widths:["0.0":2,"0.1":3],alternates:["0.0":"?","0.1":"!"])
        damagedGrid.inactiveLayouts = [otherLayout:edits,first.layout.rawValue:edits,"unknown":edits]
        let damagedData = try JSONEncoder().encode(Fixture(items:[damagedGrid]))
        defaults.set(damagedData,forKey:"keyboards.v1")
        let recoveredGrid = Boards(defaults:defaults)
        var gridCopy = recoveredGrid.current
        precondition(gridCopy.colours == ["Accent":0xabcdef])
        precondition(gridCopy.widths == ["0.1":2] && gridCopy.alternates == ["0.0":"!"])
        precondition(gridCopy.inactiveLayouts?.count == 1)
        _ = try KeyboardTransfer.encode(gridCopy)
        gridCopy.changeLayout(.qwerty)
        precondition(gridCopy.widths == ["0.0":2] && gridCopy.alternates == ["0.0":"?"])
        precondition(defaults.data(forKey:"keyboards.v1") == damagedData)
        recoveredGrid.save(gridCopy)
        precondition(defaults.data(forKey:"keyboards.v1.recovery") == damagedData)
        precondition(Boards(defaults:defaults).current == gridCopy)
        print("Recovered custom grids preserve valid positions and remain exportable")
        var mixedKeys = first
        mixedKeys.shortcuts = ["F2","unknown","^C","F2","text\r","\\"]
        mixedKeys.alternates = ["1.0":"enter\r","2.0":"^C","2.1":"%"]
        var secondMacro = shortcutMacro
        secondMacro.name = "Other"
        mixedKeys.macros = [shortcutMacro,secondMacro]
        let rawKeys = try JSONEncoder().encode(Fixture(items:[mixedKeys]))
        defaults.set(rawKeys,forKey:"keyboards.v1")
        let cleaned = Boards(defaults:defaults)
        var edited = cleaned.current
        precondition(edited.shortcuts == ["F2","^C","\\"])
        precondition(edited.alternate(row:1,column:0) == "!" && edited.alternate(row:2,column:0) == "[")
        precondition(edited.alternate(row:2,column:1) == "%")
        precondition(edited.macros?.count == 2 && edited.macros?[1].id != shortcutMacro.id)
        edited.saveMacro(shortcutMacro)
        precondition(!edited.extra && !cleaned.hasEdits(edited))
        for bad in ["\u{2028}","\u{2029}","\r","\n","\u{1b}"] {
            edited.saveMacro(KeyMacro(name:"Test",text:"a"+bad+"b"))
            edited.saveMacro(KeyMacro(name:"a"+bad+"b",text:"ls"))
            precondition(!cleaned.hasEdits(edited))
        }
        edited.removeMacro(shortcutMacro.id)
        precondition(edited.macros?.count == 1 && edited.macros?[0].name == "Other")
        precondition(defaults.data(forKey:"keyboards.v1") == rawKeys)
        cleaned.save(edited)
        precondition(defaults.data(forKey:"keyboards.v1.recovery") == rawKeys)
        precondition(Boards(defaults:defaults).current == edited)
        print("Shortcut filtering, macro ID recovery, hidden row and single-line validation passed")
        let raw = try JSONEncoder().encode([first,alternate])
        let profiles = try JSONSerialization.jsonObject(with:raw) as! [[String:Any]]
        var unknown = profiles[0]
        unknown["layout"] = "Unknown"
        let mixed = try JSONSerialization.data(withJSONObject:[
            "items":[profiles[0],unknown,NSNull(),profiles[1]] as [Any],
            "active":alternate.id.uuidString, "fontRevision":1
        ])
        defaults.set(mixed,forKey:"keyboards.v1")
        let partial = Boards(defaults:defaults)
        precondition(partial.items == [first,alternate] && partial.current == alternate)
        precondition(defaults.data(forKey:"keyboards.v1") == mixed)
        partial.save(first)
        precondition(defaults.data(forKey:"keyboards.v1.recovery") == mixed)
        precondition(Boards(defaults:defaults).items == [first,alternate])
        let missingSelection = try JSONSerialization.data(withJSONObject:["items":profiles,"active":"broken","fontRevision":1])
        defaults.set(missingSelection,forKey:"keyboards.v1")
        let recovered = Boards(defaults:defaults)
        precondition(recovered.current == first && recovered.items == [first,alternate])
        precondition(defaults.data(forKey:"keyboards.v1") == missingSelection)
        print("Partial keyboard archive recovery and original data retention passed")
        let damaged = Data("unreadable".utf8)
        defaults.set(damaged,forKey:"keyboards.v1")
        let fallback = Boards(defaults:defaults)
        precondition(defaults.data(forKey:"keyboards.v1") == damaged)
        fallback.save(first)
        precondition(Boards(defaults:defaults).current == first)
        precondition(defaults.data(forKey:"keyboards.v1.recovery") == damaged)
        var draft = first
        precondition(!fallback.hasEdits(draft))
        draft.swap("q","w")
        precondition(fallback.hasEdits(draft))
        draft.swap("q","w")
        precondition(!fallback.hasEdits(draft))
        var reverted = draft
        reverted.split = false
        reverted.hold = false
        reverted.glide = true
        reverted.glideStep = 14
        reverted.repeatRate = 14
        reverted.repeatDelay = 400
        reverted.sticky = true
        reverted.previews = false
        reverted.macros = []
        reverted.widths = ["5.3":2.5,"2.0":1.0000000000000002]
        reverted.alternates = ["1.0":"!","2.0":"["]
        precondition(!fallback.hasEdits(reverted))
        precondition(fallback.current == first)
        reverted.repeatRate = 0
        precondition(fallback.hasEdits(reverted))
        reverted.repeatRate = nil
        reverted.alternates?["2.0"] = "~"
        precondition(fallback.hasEdits(reverted))
        reverted.alternates = [:]
        reverted.widths = [:]
        precondition(!fallback.hasEdits(reverted))
        reverted.widths = ["5.3":2.4]
        precondition(fallback.hasEdits(reverted))
        precondition(reverted.alternate(row:1,column:10) == nil)
        for other in KeyboardLayout.allCases where other != first.layout {
            var switched = first
            switched.changeLayout(other)
            switched.widths = ["2.0":1.0000000000000002,"5.3":2.5]
            switched.alternates = ["1.1":"@","2.0":"["]
            switched.changeLayout(first.layout)
            precondition(!fallback.hasEdits(switched))
            switched.changeLayout(other)
            switched.alternates?["2.0"] = "%"
            switched.changeLayout(first.layout)
            precondition(fallback.hasEdits(switched))
            switched.changeLayout(other)
            switched.alternates = nil
            switched.widths = ["2.0":1.2]
            switched.changeLayout(first.layout)
            precondition(fallback.hasEdits(switched))
            switched.changeLayout(other)
            switched.widths = nil
            let keys = switched.rows(symbols:false,shift:false)[2]
            switched.swap(keys[0],keys[1])
            switched.changeLayout(first.layout)
            precondition(fallback.hasEdits(switched))
            switched.changeLayout(other)
            switched.swap(keys[1],keys[0])
            switched.changeLayout(first.layout)
            precondition(!fallback.hasEdits(switched))
        }
        precondition(fallback.current == first)
        print("Inactive keyboard drafts distinguish reverted defaults from actual edits")
        print("Restored typing defaults, widths and flick symbols leave no unsaved changes")
        draft.name = String(repeating:"é",count:32)
        draft.id = UUID()
        precondition(fallback.hasEdits(draft))
        fallback.save(draft,activate:false)
        let nextName = fallback.duplicateName(for:draft)
        precondition(nextName.count == 32 && nextName.hasSuffix(" 2"))
        var copy = draft
        copy.id = UUID()
        copy.name = nextName.uppercased()
        fallback.save(copy,activate:false)
        precondition(fallback.duplicateName(for:draft).hasSuffix(" 3"))
        precondition(fallback.current == first && !fallback.hasEdits(draft))
        precondition(fallback.saveForTab(first,selection:nil) == nil)
        precondition(fallback.saveForTab(first,selection:first.id) == first.id)
        let customTab = fallback.saveForTab(draft,selection:nil)
        precondition(customTab == draft.id && fallback.current == first)
        precondition(fallback.profile(for:customTab) == draft)
        precondition(fallback.profile(for:nil) == first && fallback.profile(for:UUID()) == first)
        let loadedTabs = Boards(defaults:defaults)
        precondition(loadedTabs.current == first && loadedTabs.profile(for:customTab) == draft)
        loadedTabs.save(copy)
        precondition(loadedTabs.profile(for:nil) == copy && loadedTabs.profile(for:customTab) == draft)
        loadedTabs.remove(draft)
        precondition(loadedTabs.profile(for:customTab) == copy)
        print("Tab keyboard selection, default inheritance, deletion and persisted global choice passed")
        print("Keyboard draft changes, reverted edits and duplicate names passed")
        print("Keyboard profile recovery, duplicate IDs and last-profile protection passed")
        var board = Board()
        let shifted = board.slideKey(modifier:"⇧",row:1,column:8,symbols:false,shifted:false)
        precondition(shifted == "(")
        precondition(Modifiers().adding("ctrl").bytes("c",application:false) == [3])
        precondition(Modifiers().adding("alt").bytes("x",application:false) == [27,120])
        precondition(Modifiers().adding("⇧").bytes("tab",application:false) == [27,91,90])
        precondition(board.slideKey(modifier:"ctrl",row:5,column:7,symbols:false,shifted:false) == nil)
        precondition(board.slideKey(modifier:"alt",row:4,column:55,symbols:false,shifted:false) == nil)
        board.swap("q","c")
        precondition(board.slideKey(modifier:"⇧",row:2,column:0,symbols:false,shifted:false) == "C")
        precondition(board.slideKey(modifier:"alt",row:2,column:0,symbols:true,shifted:false) == "[")
        var latch = ModifierLatch()
        let now = Date()
        precondition(latch.tapShift(active:false,now:now))
        precondition(!latch.tapShift(active:true,now:now.addingTimeInterval(0.2)))
        precondition(latch.caps && latch.retained().mask == 1)
        precondition(latch.retained().bytes("tab",application:false) == [9])
        for layout in KeyboardLayout.allCases {
            for symbols in [false,true] {
                let base = layout.rows(symbols:symbols,shift:false)
                let locked = layout.rows(symbols:symbols,shift:false,caps:true)
                for (original,key) in zip(base.joined(),locked.joined()) {
                    let expected = original == "ß" ? "ẞ" : original.count == 1 ? original.uppercased() : original
                    precondition(key == expected)
                }
            }
        }
        precondition(board.slideKey(modifier:"alt",row:2,column:0,symbols:false,shifted:false,caps:true) == "C")
        precondition(board.slideKey(modifier:"⇧",row:1,column:8,symbols:false,shifted:false,caps:true) == "(")
        precondition(!latch.tapShift(active:false,now:now.addingTimeInterval(0.3)))
        precondition(!latch.caps)
        print("Letter-only Caps Lock, punctuation, tab and modifier slides passed")
        precondition(latch.toggle("ctrl",active:false,sticky:true,now:now))
        precondition(latch.toggle("ctrl",active:true,sticky:true,now:now.addingTimeInterval(0.2)))
        precondition(latch.retained().bytes("c",application:false) == [3])
        precondition(!latch.toggle("ctrl",active:true,sticky:true))
        precondition(latch.retained().bytes("c",application:false) == [99])
        precondition(latch.toggle("alt",active:false,sticky:false))
        precondition(!latch.toggle("alt",active:true,sticky:false))
        precondition(latch.locked.isEmpty)
        do {
            let suite = UUID().uuidString
            let preferences = UserDefaults(suiteName:suite)!
            defer { preferences.removePersistentDomain(forName:suite) }
            var legacy = Board()
            legacy.mono = true
            legacy.radius += 1
            let encoded = try JSONSerialization.jsonObject(with:JSONEncoder().encode(legacy))
            let data = try JSONSerialization.data(withJSONObject:["items":[encoded],"active":legacy.id.uuidString,"fontRevision":1])
            preferences.set(data,forKey:"keyboards.v1")
            let loaded = Boards(defaults:preferences)
            legacy.mono = false
            precondition(loaded.items == [legacy])
            print("Legacy keyboard retains custom settings with system labels")
        }
        do {
            let suite = UUID().uuidString
            let preferences = UserDefaults(suiteName:suite)!
            defer { preferences.removePersistentDomain(forName:suite) }
            let fresh = Boards(defaults:preferences).current
            precondition(fresh.colour == .automatic && fresh.height == .large && fresh.radius == 10)
            precondition(fresh.symbolLabels == true && !fresh.hints && !fresh.showsShortcuts)
            let base = fresh.rows(symbols:false,shift:false)
            let symbols = fresh.rows(symbols:true,shift:false)
            precondition(base[0] == ["esc","tab","ctrl","alt","↑","↓","←","→"])
            precondition(base[5] == ["#+=","◎","space","return"])
            precondition(symbols[5] == ["abc","◎","space","return"])
            precondition(symbols[1].joined() == "1234567890")
            precondition(symbols[2].joined() == "[]{}<>|\\\u{60}~")
            precondition(symbols[3].joined() == "-/:;()£&@")
            precondition(symbols[4].joined() == "⇧.,?!'_=⌫")
            let printableSymbols = symbols[1...4].joined().filter(Board.isPrintable)
            precondition(printableSymbols.count == 36 && Set(printableSymbols).count == 36)
            let shiftedSymbols = fresh.rows(symbols:true,shift:true)
            precondition(shiftedSymbols[1].joined() == "!@#$%^&*()")
            precondition(shiftedSymbols[4].joined() == "⇧.,?!\"_+⌫")
            precondition(fresh.slideKey(modifier:"⇧",row:4,column:5,symbols:true,shifted:false) == "\"")
            precondition(fresh.rows(symbols:true,shift:false,caps:true) == symbols)
            precondition(fresh.weights(base[0],row:0,symbols:false) == [1.5,1.5,2,1.5,1,1,1,1])
            precondition(fresh.weights(base[5],row:5,symbols:false) == [1.8,1,7,2])
            var typed = Set<String>()
            for layer in [base,symbols,shiftedSymbols,fresh.rows(symbols:false,shift:true)] {
                for key in layer.joined() { typed.insert(key == "space" ? " " : key) }
            }
            precondition((32...126).allSatisfy { typed.contains(String(UnicodeScalar($0)!)) })
            var reopened = Boards(defaults:preferences).current
            precondition(reopened == fresh)
            reopened.changeLayout(.azerty)
            reopened.changeLayout(.qwerty)
            precondition(reopened == fresh)
            precondition(fresh.alternate(row:3,column:1) == "/" && fresh.alternate(row:4,column:6) == "_")
            var reset = fresh
            reset.alternates = ["3.1":"#"]
            precondition(reset.alternate(row:3,column:1) == "#")
            reset.alternates = nil
            precondition(reset.rows(symbols:true,shift:false) == symbols)
            var previous = fresh
            previous.shiftedSymbols = nil
            previous.alternates = ["4.1":".","4.2":",","4.3":"?","4.4":"!","4.5":"'","4.6":"/","4.7":"="]
            func loadPrevious(_ old:Board) throws -> Boards {
                let profiles = try JSONSerialization.jsonObject(with:JSONEncoder().encode([old]))
                let data = try JSONSerialization.data(withJSONObject:["items":profiles,"active":old.id.uuidString,"fontRevision":1])
                preferences.set(data,forKey:"keyboards.v1")
                return Boards(defaults:preferences)
            }
            let migrated = try loadPrevious(previous)
            var expected = previous
            expected.alternates?["3.1"] = "/"
            expected.alternates?["4.6"] = "_"
            precondition(migrated.current == expected)
            precondition(Boards(defaults:preferences).current == expected)
            migrated.save(previous)
            precondition(Boards(defaults:preferences).current == previous)
            previous.alternates?["3.1"] = "+"
            let customised = try loadPrevious(previous)
            precondition(customised.current == previous)
            print("Everyday preset, both layers, 95 printable characters and persistence passed")
        }
        var custom = Board()
        precondition(Board.punctuation.count == 33 && Set(Board.punctuation).count == 33)
        let original = try JSONEncoder().encode(custom)
        let restored = try JSONDecoder().decode(Board.self,from:original)
        precondition(restored == custom && restored.widths == nil && restored.glide == nil)
        custom.widths = ["2.0":1.6]
        custom.alternates = ["2.0":"~"]
        custom.split = true
        custom.colours = ["Base":0xabcdef]
        custom.macros = [KeyMacro(name:"Status",text:"git status")]
        let updated = try JSONDecoder().decode(Board.self,from:JSONEncoder().encode(custom))
        precondition(updated == custom)
        precondition(updated.alternate(row:2,column:0) == "~")
        for shifted in [true,false] {
            let row = updated.rows(symbols:false,shift:shifted)[2]
            precondition(updated.weights(row,row:2,symbols:false)[0] == 1.6)
            precondition(updated.weights(row,row:2,symbols:true)[0] == 1.6)
        }
        precondition(updated.macros?[0].bytes == Array("git status".utf8))
        var template = KeyMacro(name:"Example",text:"echo {{word}} {{word}} {{count}}",enter:true)
        precondition(template.bytes == Array((template.text+"\r").utf8))
        template.prompts = true
        precondition(template.bytes.isEmpty && template.variables == ["word","count"])
        precondition(template.filling(["word":"abc"]) == nil)
        precondition(template.filling(["word":"a\nb","count":"3"]) == nil)
        precondition(template.filling(["word":"\u{1b}","count":"3"]) == nil)
        precondition(template.filling(["word":String(repeating:"界",count:1024),"count":"3"]) == nil)
        let resolved = template.filling(["word":"界{{count}}","count":"3"])
        precondition(resolved?.bytes == Array("echo 界{{count}} 界{{count}} 3\r".utf8))
        precondition(KeyMacro(name:"Test",text:"echo £",enter:true).bytes == Array("echo £\r".utf8))
        precondition(!KeyMacro(name:"Test",text:"line\nline").valid)
        precondition(!KeyMacro(name:"Test",text:"\u{1b}").valid)
        custom.changeLayout(.dvorak)
        precondition(custom.widths == nil && custom.alternates == nil && custom.macros == updated.macros)
        custom.changeLayout(.qwerty)
        precondition(custom == updated)
        var expected = [String:Board.LayoutEdits]()
        for (i, layout) in KeyboardLayout.allCases.enumerated() {
            custom.changeLayout(layout)
            let row = custom.rows(symbols:false,shift:false)[2]
            custom.swap(row[0],row[1])
            custom.widths = ["2.0":Double(i+10)/10]
            custom.alternates = ["2.0":String(Array("!@#$%")[i])]
            expected[layout.rawValue] = Board.LayoutEdits(swaps:custom.swaps,widths:custom.widths,alternates:custom.alternates)
        }
        fallback.save(custom)
        var reopened = Boards(defaults:defaults).current
        for layout in KeyboardLayout.allCases.reversed() {
            reopened.changeLayout(layout)
            let edits = Board.LayoutEdits(swaps:reopened.swaps,widths:reopened.widths,alternates:reopened.alternates)
            precondition(edits == expected[layout.rawValue])
            precondition(reopened.macros == updated.macros && reopened.colours == updated.colours)
            precondition(reopened.inactiveLayouts?[layout.rawValue] == nil)
        }
        reopened.swaps = [:]
        reopened.widths = [:]
        reopened.alternates = [:]
        reopened.changeLayout(.dvorak)
        reopened.changeLayout(.qwerty)
        precondition(reopened.swaps.isEmpty && reopened.widths == nil && reopened.alternates == nil)
        print("Per-layout edits survived switching and reload, reset stayed local")
        print("Keyboard archives, alternate symbols, widths and macros passed")
        precondition(Modifiers(ctrl:true).bytes("c",application:false) == [3])
        precondition(Modifiers().bytes("^C",application:false) == [3])
        precondition(Modifiers(alt:true).bytes("x",application:false) == [27,120])
        precondition(Modifiers().bytes("↑",application:true) == [27,79,65])
        precondition(Modifiers().bytes("F12",application:false) == [27,91,50,52,126])
        precondition(Modifiers().bytes("space",application:false) == [32])
        precondition(Modifiers(ctrl:true).bytes(" ",application:false) == [0])
        precondition(Modifiers(ctrl:true).bytes("ß",application:false) == Array("ß".utf8))
        precondition(Modifiers(alt:true).bytes("^C",application:false) == [27,3])
        let aliases: [(String,UInt8)] = [("2@",0),("3[",27),("4\\",28),("5]",29),
                                         ("6^",30),("7_/-",31),("8?",127)]
        for (keys,byte) in aliases {
            for character in keys {
                let key = String(character)
                for application in [false,true] {
                    precondition(Modifiers(ctrl:true).bytes(key,application:application) == [byte])
                    precondition(Modifiers(ctrl:true,alt:true).bytes(key,application:application) == [27,byte])
                    precondition(Modifiers().bytes(key,application:application) == Array(key.utf8))
                }
            }
        }
        for key in ["0","1","9","ü","é","ẞ"] {
            precondition(Modifiers(ctrl:true).bytes(key,application:false) == Array(key.utf8))
        }
        print("Control aliases, Meta prefixes and unchanged printable keys passed")
        for mask in 2...8 {
            let flags = mask - 1
            let mods = Modifiers(shift:flags & 1 != 0,ctrl:flags & 4 != 0,alt:flags & 2 != 0)
            for application in [false,true] {
                for (key,code) in [("←","1;\(mask)D"),("F1","1;\(mask)P"),("del","3;\(mask)~")] {
                    let expected = mask == 3 && key == "←" ? "\u{1b}b" : "\u{1b}[\(code)"
                    precondition(mods.bytes(key,application:application) == Array(expected.utf8))
                }
            }
        }
        for mode in [false,true] {
            let slide = Modifiers().adding("alt")
            precondition(slide.bytes("←",application:mode) == [27,98])
            precondition(slide.bytes("→",application:mode) == [27,102])
            precondition(HeldKey(key:"←",modifiers:slide).bytes(application:mode) == [27,98])
            precondition(slide.bytes("↑",application:mode) == [27,91,49,59,51,65])
        }
        print("Word navigation with Alt taps, slides and repeats passed")
        let printable = Set((32...126).compactMap(UnicodeScalar.init).map(String.init))
        for layout in KeyboardLayout.allCases {
            var board = Board(layout:layout)
            let original = board.rows(symbols:false,shift:false)
            let pair = original[2]
            board.swap(pair[0],pair[1])
            precondition(board.rows(symbols:false,shift:false)[2][0] == pair[1])
            precondition(board.rows(symbols:false,shift:true)[2][0] == layout.rows(symbols:false,shift:true)[2][1])
            board.swap(pair[1],pair[0])
            precondition(board.swaps.isEmpty)
            precondition(board.alternate(row:1,column:8) == "(" && board.alternate(row:1,column:9) == ")")
            var typed = Set<String>()
            for symbols in [false, true] {
                for shift in [false, true] {
                    let rows = layout.rows(symbols: symbols, shift: shift)
                    precondition(rows.count == 6)
                    for row in rows {
                        precondition(Set(row).count == row.count, "Duplicate key in \(row)")
                        for key in row { typed.insert(key == "space" ? " " : key) }
                    }
                    if !shift { precondition(rows[5].contains(symbols ? "<" : ",")) }
                    if symbols || shift { precondition(rows[1].suffix(2) == ["(",")"]) }
                }
            }
            board.widths = ["2.0":3,"3.1":0.8,"5.3":0,"4.1":Double.infinity]
            for split in [false,true] {
                board.split = split
                for width in [312.0,367,374,394,458,579,580,600,610,736,844,943,1024,1366] {
                    for symbols in [false,true] {
                        for shift in [false,true] {
                            let rows = board.rows(symbols:symbols,shift:shift)
                            for (i,keys) in rows.enumerated() {
                                let geometry = board.rowGeometry(keys,row:i,symbols:symbols,width:width)
                                let sizes = geometry.widths
                                precondition(sizes.count == keys.count && sizes.allSatisfy { $0.isFinite && $0 > 0 })
                                precondition(abs(sizes.reduce(0,+)+geometry.gap+2*geometry.inset-width) < 0.001)
                                if split && width >= 580 {
                                    let left = sizes.prefix(keys.count/2).reduce(0,+)
                                    precondition(geometry.gap == min(240,width*0.19))
                                    precondition(abs(2*left+geometry.gap-width) < 0.001)
                                } else { precondition(geometry.gap == 0) }
                            }
                        }
                    }
                }
            }
            let missing = printable.subtracting(typed)
            precondition(missing.isEmpty, "\(layout) missing \(missing)")
            print(layout.rawValue, "95/95 printable characters")
        }
    }
}
