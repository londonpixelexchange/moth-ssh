// Printable keycaps are also the text sent to the terminal.
enum KeyboardLayout: String, CaseIterable, Identifiable, Codable {
    case qwerty = "QWERTY"
    case qwertz = "QWERTZ"
    case azerty = "AZERTY"
    case dvorak = "Dvorak"
    case colemak = "Colemak"
    var id: String { rawValue }

    private var letters: [String] {
        switch self {
        case .qwerty: return ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .qwertz: return ["qwertzuiopü", "asdfghjklöä", "yxcvbnmß"]
        case .azerty: return ["azertyuiop", "qsdfghjklm", "wxcvbn"]
        case .dvorak: return ["',.pyfgcrl/", "aoeuidhtns-", ";qjkxbmwvz"]
        case .colemak: return ["qwfpgjluy;", "arstdhneio", "zxcvbkm"]
        }
    }
    private static let digits = "1234567890"
    private static let shifted = "!@#$%^&*()"
    private static let pairs = Dictionary(uniqueKeysWithValues: zip(
        (digits + ",./-';").map(String.init), (shifted + "<>?_\":").map(String.init)))

    static func hint(for key: String) -> String? {
        pairs[key]
    }

    func rows(symbols: Bool, shift: Bool, caps: Bool = false) -> [[String]] {
        if symbols {
            return Board(layout:self).rows(symbols:true,shift:shift,caps:caps)
        }
        let base = letters
        func keys(_ row: String) -> [String] {
            row.map { c in
                let key = String(c)
                guard shift || caps else { return key }
                if c == "ß" { return "ẞ" }
                return (shift ? Self.pairs[key] : nil) ?? key.uppercased()
            }
        }
        return [
            Board.defaultTopRow,
            (shift ? Self.shifted : Self.digits).map(String.init),
            keys(base[0]),
            keys(base[1]),
            ["⇧"] + keys(base[2]) + ["⌫"],
            ["#+=", "◎"] + keys("/") + ["space"] + keys("-,.") + ["return"]
        ]
    }
}

import Foundation
import Combine

enum KeyFinish: String, CaseIterable, Codable {
    case sculpted = "Sculpted", flat = "Flat", outline = "Outline"
}

enum KeyColour: String, CaseIterable, Codable {
    case automatic = "Terminal", basalt = "Basalt", porcelain = "Porcelain"
    case ocean = "Lagoon", orchid = "Orchid", moss = "Moss", linen = "Linen", mono = "Silver"

    var fixedColours: (base:Int,cap:Int,modifier:Int,text:Int,highlight:Int,secondary:Int)? {
        switch self {
        case .automatic: return nil
        case .basalt: return (0x171920,0x383C46,0x242832,0xF6F4EC,0xFF9261,0xBCC9DE)
        case .porcelain: return (0xD4D9DD,0xF8F9F9,0xBBC6CF,0x17293A,0x205DB5,0x354F6C)
        case .ocean: return (0x0C202B,0x1D4154,0x112E3E,0xE8F7FD,0x68E8D0,0xA4D8EF)
        case .orchid: return (0x231D37,0x44365E,0x33294A,0xFFF1FC,0xFFACCE,0xD7BFFF)
        case .moss: return (0x14241F,0x2B463B,0x20332E,0xF2F5D9,0xD1ED85,0xABDDC3)
        case .linen: return (0xE1D9C8,0xFAF4E7,0xCDBFA8,0x352D24,0x954422,0x574532)
        case .mono: return (0x151516,0x323234,0x232325,0xFAFAFA,0xEFEFED,0xC6C6CB)
        }
    }

    static func luminance(_ rgb:Int) -> Double {
        func linear(_ shift:Int) -> Double {
            let value = Double((rgb >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055,2.4)
        }
        return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
    }

    // Resolve the face before drawing the shadow so it cannot change the contrast.
    static func darkFace(background:Int, tint:Int) -> Int {
        func channel(_ shift:Int) -> Int {
            let base = (background >> shift) & 255
            let colour = (tint >> shift) & 255
            return ((88 * base + 12 * colour + 50) / 100) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    // The accent is user selectable. Keep the theme ink when it remains legible.
    static func accentInk(base:Int, accent:Int) -> Int {
        let a = luminance(accent) + 0.05, b = luminance(base) + 0.05
        if max(a,b) >= 4.5 * min(a,b) { return base }
        return a / 0.05 >= 1.05 / a ? 0 : 0xFFFFFF
    }
}

enum KeyHeight: String, CaseIterable, Codable {
    case small = "Compact", medium = "Standard", large = "Tall"
}

struct KeyMacro: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var text = ""
    var enter = false
    // Opt in explicitly. Existing macros containing template syntax remain literal.
    var prompts: Bool?
    private static let variable = try! NSRegularExpression(pattern:#"\{\{([A-Za-z_][A-Za-z_0-9]{0,31})\}\}"#)
    private var fields:[NSTextCheckingResult] {
        guard prompts == true, text.utf8.count <= 2048 else { return [] }
        return Self.variable.matches(in:text,range:NSRange(text.startIndex...,in:text))
    }
    var variables:[String] {
        var seen = Set<String>()
        return fields.map { (text as NSString).substring(with:$0.range(at:1)) }.filter { seen.insert($0).inserted }
    }
    func filling(_ values:[String:String]) -> KeyMacro? {
        guard valid else { return nil }
        let result = NSMutableString(string:text)
        for field in fields.reversed() {
            let name = (text as NSString).substring(with:field.range(at:1))
            guard let value = values[name], !value.isEmpty, value.utf8.count <= 2048,
                  !value.unicodeScalars.contains(where:{ $0.properties.isBidiControl }) else { return nil }
            result.replaceCharacters(in:field.range,with:value)
            guard result.length <= 8192 else { return nil }
        }
        var copy = self
        copy.text = result as String
        copy.prompts = nil
        return copy.valid ? copy : nil
    }
    var valid: Bool {
        let forbidden = CharacterSet.controlCharacters.union(.newlines)
        return !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && name.count <= 16 &&
            !name.unicodeScalars.contains(where:forbidden.contains) &&
            !text.isEmpty && text.utf8.count <= 2048 &&
            !text.unicodeScalars.contains(where:forbidden.contains) &&
            (prompts != true || (1...12).contains(variables.count))
    }
    var bytes: [UInt8] { valid && prompts != true ? Array(text.utf8) + (enter ? [13] : []) : [] }
}

struct Board: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = String(localized:"Everyday")
    var layout = KeyboardLayout.qwerty
    var finish = KeyFinish.sculpted
    var colour = KeyColour.basalt
    var height = KeyHeight.medium
    var radius = 8.0
    var hints = true
    var haptics = true
    // Retained for compatibility with keyboards.v1 archives.
    var mono = false
    var extra = false
    var shortcuts = Board.navigation
    var swaps: [String:String] = [:]

    // Optional fields keep existing keyboard archives readable.
    var widths: [String:Double]?
    var alternates: [String:String]?
    var macros: [KeyMacro]?
    var split: Bool?
    var hold: Bool?
    var glide: Bool?
    var glideStep: Int?
    var repeatRate: Int?
    var repeatDelay: Int?
    var sticky: Bool?
    var previews: Bool?
    var colours: [String:Int]?

    var functionRow: Bool?
    var navigationRow: Bool?
    var modifierRow: Bool?
    var topRowOrder: [String]?
    var grids: [String:[[String]]]?
    var symbolLabels: Bool?
    var shiftedSymbols: Bool?

    // Leave space for the session toolbar and terminal even in short windows.
    func compactKeys(paneHeight: CGFloat) -> Bool {
        let extraRows = (functionRow == true ? 1 : 0) + (navigationRow == true ? 1 : 0)
            + (visibleShortcuts.isEmpty && visibleMacros.isEmpty ? 0 : 1)
        let rowBudget: CGFloat = height == .large ? 336 : 300
        return paneHeight < rowBudget + CGFloat(extraRows) * 44 + 160
    }

    var visibleShortcuts: [String] {
        guard showsShortcuts else { return [] }
        return shortcuts.filter { key in
            !(functionRow == true && Self.functions.contains(key)) &&
            !(navigationRow == true && Self.movement.contains(key))
        }
    }
    var visibleMacros: [KeyMacro] { showsShortcuts ? macros ?? [] : [] }
    var showsModifierRow: Bool { modifierRow ?? true }

    func utilityIcon(_ key:String) -> String? {
        guard symbolLabels == true else { return nil }
        switch key {
        case "esc": return "escape"
        case "tab": return "arrow.right.to.line"
        case "ctrl": return "control"
        case "alt": return "option"
        default: return nil
        }
    }

    var hasShortcutContent: Bool { !shortcuts.isEmpty || macros?.isEmpty == false }
    var showsShortcuts: Bool { extra && hasShortcutContent }

    mutating func setShortcuts(_ keys: [String]) {
        guard shortcuts != keys else { return }
        shortcuts = keys
        extra = !keys.isEmpty || showsShortcuts
    }

    mutating func saveMacro(_ macro:KeyMacro) {
        guard macro.valid else { return }
        var items = macros ?? []
        if let index = items.firstIndex(where:{ $0.id == macro.id }) {
            guard items[index] != macro else { return }
            items[index] = macro
        } else {
            items.append(macro)
        }
        macros = items
        extra = true
    }

    fileprivate mutating func recoverSettings() {
        grids = grids?.filter { name, grid in
            guard let layout = KeyboardLayout(rawValue:name), (1...Self.maximumRows).contains(grid.count) else { return false }
            let allowed = Set(Self.slots(for:layout).joined()).union(Self.addable.map { "+" + $0 })
            return grid.allSatisfy { (1...Self.rowLimit).contains($0.count) && $0.allSatisfy(allowed.contains) }
        }
        if grids?.isEmpty == true { grids = nil }
        recoverShortcuts()
        if topRow == Self.defaultTopRow { topRowOrder = nil }
        radius = min(18,max(2,radius))
        if let repeatRate, ![0,7,14,26].contains(repeatRate) { self.repeatRate = nil }
        if let repeatDelay { self.repeatDelay = min(800,max(200,repeatDelay)) }
        if let glideStep, ![8,14,22].contains(glideStep) { self.glideStep = nil }

        colours = colours?.filter {
            ["Base","Letters","Controls","Accent","Text","Hints"].contains($0.key) && (0...0xffffff).contains($0.value)
        }
        let current = LayoutEdits(swaps:swaps,widths:widths,alternates:alternates)
            .recovered(for:layout,grid:customGrid)
        swaps = current.swaps
        widths = current.widths
        alternates = current.alternates
        if var saved = inactiveLayouts {
            for (key,edits) in saved {
                guard let other = KeyboardLayout(rawValue:key), other != layout else {
                    saved[key] = nil
                    continue
                }
                saved[key] = edits.recovered(for:other,grid:grids?[key])
            }
            inactiveLayouts = saved
        }
    }

    // The shortcut row contains key identifiers, never free-form macro text.
    private mutating func recoverShortcuts() {
        let supported = Set(Self.available)
        var seen = Set<String>()
        shortcuts = shortcuts.filter { supported.contains($0) && seen.insert($0).inserted }
        if var items = macros {
            var ids = Set<UUID>()
            for index in items.indices where !ids.insert(items[index].id).inserted {
                items[index].id = UUID()
                ids.insert(items[index].id)
            }
            macros = items
        }
    }

    mutating func removeMacro(_ id: UUID) {
        macros?.removeAll { $0.id == id }
        if !hasShortcutContent { extra = false }
    }

    // Keep the active layout in the original fields for existing keyboard archives.
    struct LayoutEdits: Codable, Equatable {
        let swaps: [String:String]
        let widths: [String:Double]?
        let alternates: [String:String]?
        // A swap sequence is a permutation. Keep complete cycles, including
        // longer rotations, without letting a broken chain hide a key.
        func recovered(for layout:KeyboardLayout,grid:[[String]]?) -> Self {
            let letters = Set(layout.rows(symbols:false,shift:false)[2...4].joined()).subtracting(["⇧","⌫"])
            var valid = [String:String]()
            for start in letters where swaps[start] != nil {
                var key = start
                var visited = Set<String>()
                while letters.contains(key), visited.insert(key).inserted, let next = swaps[key] {
                    key = next
                }
                if key == start && visited.count > 1 { valid[start] = swaps[start] }
            }
            // Overrides address displayed positions, not the source slots
            // carried by keys rearranged in a custom grid.
            var positions = Set<String>()
            if widths != nil || alternates != nil {
                for (row,keys) in (grid ?? Board.slots(for:layout)).enumerated() {
                    for column in keys.indices { positions.insert(Board.slot(row,column)) }
                }
            }
            let sizes = widths?.filter { positions.contains($0.key) }
                .mapValues { min(Board.maximumWeight,max(0.8,$0)) }
            let symbols = alternates?.filter {
                positions.contains($0.key) && Board.isPrintable($0.value) && Board.addable.contains($0.value)
            }
            return Self(swaps:valid,widths:sizes,alternates:symbols)
        }
        var isEmpty: Bool { swaps.isEmpty && widths?.isEmpty != false && alternates?.isEmpty != false }
    }
    var inactiveLayouts: [String:LayoutEdits]?

    // Seed only new profiles. Keep the original slot numbering for archived keyboards.
    static func everyday(layout:KeyboardLayout = .qwerty,extra:Bool = false) -> Board {
        var board = Board(colour:.automatic,height:.large,radius:10,hints:false,extra:extra)
        board.symbolLabels = true
        board.topRowOrder = ["esc","tab","ctrl","alt","↑","↓","←","→"]
        var grid = slots(for:.qwerty)
        grid[5] = [0,1,3,7].map { slot(5,$0) }
        board.grids = [KeyboardLayout.qwerty.rawValue:grid]
        board.widths = ["0.0":1.5,"0.1":1.5,"0.2":2,"0.3":1.5,"5.0":1.8,"5.2":7]
        board.shiftedSymbols = true
        board.changeLayout(layout)
        return board
    }

    static func presets(layout:KeyboardLayout,extra:Bool) -> [Board] {
        let initial = everyday(layout:layout,extra:extra)
        var shell = Board(name:String(localized:"Shell"),layout:layout,finish:.flat,colour:.ocean,height:.small,radius:5,extra:true)
        shell.shortcuts = ["^C","^D","^L","^R","|","~","$","[","]","home","end"]
        let minimal = Board(name:String(localized:"Minimal"),layout:layout,finish:.outline,colour:.automatic,radius:12,hints:false)
        return [initial,shell,minimal]
    }

    static func validName(_ name:String) -> Bool {
        name.utf8.count <= 512 && name.count <= 32 &&
        !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        !name.unicodeScalars.contains { $0.properties.isBidiControl ||
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }

    // Keep the copy number intact even when one grapheme spans hundreds of bytes.
    static func numberedName(_ name:String, _ index:Int) -> String {
        let suffix = " " + String(index)
        var prefix = String(name.prefix(32 - suffix.count))
        while prefix.utf8.count + suffix.utf8.count > 512 { prefix.removeLast() }
        prefix = prefix.trimmingCharacters(in:.whitespacesAndNewlines)
        return prefix.isEmpty ? String(index) : prefix + suffix
    }

    var exportFilename:String {
        let safe = name.replacingOccurrences(of:"/",with:"-").replacingOccurrences(of:":",with:"-")
        return safe.utf8.count <= 220 ? "Moth - " + safe : "Moth"
    }

    static func slot(_ row: Int, _ column: Int) -> String { "\(row).\(column)" }
    static func weight(_ key: String) -> Double {
        switch key {
        case "space": 2.5
        case "return": 2
        case "⌫", "⇧": 1.5
        default: 1
        }
    }
    func weights(_ keys: [String], row: Int, symbols: Bool) -> [Double] {
        keys.enumerated().map { i,key in
            guard let width = widths?[Self.slot(row,i)], width.isFinite else { return Self.weight(key) }
            return min(Board.maximumWeight,max(0.8,width))
        }
    }
    // Decide whether to split using the full width, before staggering the home row.
    func rowGeometry(_ keys:[String], row:Int, symbols:Bool, width:Double)
        -> (inset:Double, gap:Double, widths:[Double]) {
        let weights = weights(keys,row:row,symbols:symbols)
        let splitRow = split == true && width >= 580 && keys.count >= 2
        let home = customGrid?[row].contains(where:{ $0.hasPrefix("3.") }) ?? (row == 3)
        let inset = !splitRow && home && keys.count == 9 ? min(15,width/4) : 0
        if !splitRow {
            let unit = (width - 2*inset) / max(0.8,weights.reduce(0,+))
            return (inset,0,weights.map { $0 * unit })
        }
        let gap = min(240,width * 0.19)
        let middle = weights.count / 2
        let half = (width - gap) / 2
        let left = half / weights.prefix(middle).reduce(0,+)
        let right = half / weights.dropFirst(middle).reduce(0,+)
        return (0,gap,weights.enumerated().map { i,weight in weight * (i < middle ? left : right) })
    }
    static let movement = ["home","end","pgup","pgdn","del","ins"]
    static let functions = (1...12).map { "F" + String($0) }
    static let navigation = movement + functions
    static let chords = ["^A","^C","^D","^E","^K","^L","^R","^U","^W","^Z"]
    static let punctuation = "()[]{}<>|\\~" + "\u{60}" + "'\"$:;=+*&_@!?#%,./-^£"
    static let available = chords + navigation + punctuation.map(String.init)
    static let arrows = ["←":"D", "↓":"B", "↑":"A", "→":"C"]

    mutating func changeLayout(_ value: KeyboardLayout) {
        guard value != layout else { return }
        var saved = inactiveLayouts ?? [:]
        let current = LayoutEdits(swaps:swaps,widths:widths,alternates:alternates)
        saved[layout.rawValue] = current.isEmpty ? nil : current
        let next = saved.removeValue(forKey:value.rawValue)
        inactiveLayouts = saved.isEmpty ? nil : saved
        layout = value
        swaps = next?.swaps ?? [:]
        widths = next?.widths
        alternates = next?.alternates
    }
    static let defaultTopRow = ["esc","tab","ctrl","alt","←","↓","↑","→"]
    static let arrowPresets = [["←","↓","↑","→"], ["↑","↓","←","→"], ["←","↑","↓","→"]]

    var topRow: [String] {
        guard let order = topRowOrder, order.count == Self.defaultTopRow.count,
              Set(order) == Set(Self.defaultTopRow) else { return Self.defaultTopRow }
        return order
    }

    var arrowOrder: [String] { rows(symbols:false,shift:false).joined().filter { Self.arrows[$0] != nil } }

    mutating func arrangeArrows(_ order:[String]) {
        guard order.count == Self.arrows.count, Set(order) == Set(Self.arrows.keys) else { return }
        if customGrid != nil {
            let rows = rows(symbols:false,shift:false)
            var places = [String]()
            for (r,row) in rows.enumerated() {
                for (c,k) in row.enumerated() where Self.arrows[k] != nil { places.append(Self.slot(r,c)) }
            }
            var current = arrowOrder
            guard current.sorted() == order.sorted() else { return }
            for (i,key) in order.enumerated() {
                if let j = current.firstIndex(of:key), i != j {
                    edit(.swap(places[j]),at:places[i])
                    current.swapAt(i,j)
                }
            }
            return
        }
        var keys = topRow
        for (index,key) in zip(keys.indices.filter({ Self.arrows[keys[$0]] != nil }),order) {
            keys[index] = key
        }
        topRowOrder = keys == Self.defaultTopRow ? nil : keys
    }

    mutating func swap(_ a: String, _ b: String) {
        var keys = topRow
        if let first = keys.firstIndex(of:a), let second = keys.firstIndex(of:b) {
            keys.swapAt(first,second)
            topRowOrder = keys == Self.defaultTopRow ? nil : keys
            return
        }
        guard a != b else { return }
        let original = layout.rows(symbols: false, shift: false)[2...4].flatMap { $0 }.filter { $0 != "⇧" && $0 != "⌫" }
        guard let left = original.first(where: { (swaps[$0] ?? $0) == a }),
              let right = original.first(where: { (swaps[$0] ?? $0) == b }) else { return }
        swaps[left] = b
        swaps[right] = a
        swaps = swaps.filter { $0.key != $0.value }
    }
    var canArrangeArrows:Bool { arrowOrder.sorted() == Self.arrows.keys.sorted() }
    static func symbolsAfter(_ key:String,showing:Bool) -> Bool {
        if key == "#+=" || key == "abc" {return !showing}
        return showing && !isPrintable(key)
    }

    static func isPrintable(_ key:String) -> Bool {
        key.count == 1 && !["⇧","◎","⌫"].contains(key) && arrows[key] == nil
    }
    static let maximumWeight = 12.0
    static let maximumRows = 9
    static let rowLimit = 16
    static let controls = ["space","⌫","return","⇧","#+=","◎"] + defaultTopRow
    static let characters = "abcdefghijklmnopqrstuvwxyzäöüßéèàçù1234567890".map(String.init)
    static let addable = controls + characters + punctuation.map(String.init) + navigation + chords

    // A source slot carries the key's Shift, Caps and Symbols behaviour.
    // Added keys have a literal + prefix, including duplicate punctuation.
    private static func slots(for layout:KeyboardLayout) -> [[String]] {
        layout.rows(symbols:false,shift:false).enumerated().map { row,keys in
            keys.indices.map { slot(row,$0) }
        }
    }
    var customGrid: [[String]]? { grids?[layout.rawValue] }
    var rowCount:Int { customGrid?.count ?? 6 }
    var firstRowVisible:Bool { rowCount == 1 || showsModifierRow }
    enum GridEdit {
        case swap(String), move(String), add(String), remove, reset
        case addRow([String]), removeRow, moveRow(Int)
    }
    // Reuse missing source slots, including their Shift and Symbols layers.
    private func sources(for keys:[String],in grid:[[String]]) -> [String] {
        var present = Set(grid.joined())
        let base = baseRows(shift:false)
        return keys.map { key in
            for (r,row) in base.enumerated() {
                for (c,label) in row.enumerated() where label == key {
                    let source = Self.slot(r,c)
                    if present.insert(source).inserted { return source }
                }
            }
            return "+" + key
        }
    }

    @discardableResult mutating func edit(_ action:GridEdit, at slot:String) -> String? {
        let original = Self.slots(for:layout)
        let grid = customGrid ?? original
        typealias Entry = (source:String, old:String)
        var entries:[[Entry]] = grid.enumerated().map { r,row in
            row.enumerated().map { c,key in (key,Self.slot(r,c)) }
        }
        func locate(_ id:String) -> (Int,Int)? {
            for r in entries.indices {
                if let c = entries[r].firstIndex(where:{ $0.old == id }) { return (r,c) }
            }
            return nil
        }
        guard let (r,c) = locate(slot) else { return nil }
        let item = entries[r][c]
        var selection:String?
        switch action {
        case .swap(let id):
            guard let (i,j) = locate(id) else { return nil }
            entries[r][c] = entries[i][j]
            entries[i][j] = item
        case .move(let id):
            guard let (i,j) = locate(id), r == i || (entries[r].count > 1 && entries[i].count < Self.rowLimit) else { return nil }
            entries[r].remove(at:c)
            entries[i].insert(item,at:j)
        case .add(let key):
            guard Self.addable.contains(key), entries[r].count < Self.rowLimit else { return nil }
            entries[r].insert((sources(for:[key],in:grid)[0],""),at:c+1)
            selection = Self.slot(r,c+1)
        case .addRow(let keys):
            guard grid.count < Self.maximumRows, (1...Self.rowLimit).contains(keys.count),
                  keys.allSatisfy(Self.addable.contains) else { return nil }
            entries.insert(sources(for:keys,in:grid).map { ($0,"") },at:r+1)
            selection = Self.slot(r+1,0)
        case .removeRow:
            guard grid.count > 1 else { return nil }
            entries.remove(at:r)
            selection = Self.slot(min(r,entries.count-1),0)
        case .moveRow(let destination):
            guard entries.indices.contains(destination) else { return nil }
            let moving = entries.remove(at:r)
            entries.insert(moving,at:destination)
            selection = Self.slot(destination,c)
        case .remove:
            guard entries[r].count > 1 else { return nil }
            entries[r].remove(at:c)
        case .reset:
            let previous = entries.flatMap { $0 }
            entries = original.map { row in row.map { key in (key,previous.first { $0.source == key }?.old ?? "") } }
            swaps = [:]
            topRowOrder = nil
        }
        var sizes = [String:Double](), hints = [String:String]()
        for (i,row) in entries.enumerated() {
            for (j,key) in row.enumerated() where !key.old.isEmpty {
                sizes[Self.slot(i,j)] = widths?[key.old]
                hints[Self.slot(i,j)] = alternates?[key.old]
            }
        }
        widths = sizes.isEmpty ? nil : sizes
        alternates = hints.isEmpty ? nil : hints
        let updated = entries.map { $0.map { $0.source } }
        var saved = grids ?? [:]
        saved[layout.rawValue] = updated == original ? nil : updated
        grids = saved.isEmpty ? nil : saved
        return selection
    }

    func rows(symbols:Bool, shift:Bool, caps:Bool = false) -> [[String]] {
        if symbols {
            // Keep every modifier, width and row boundary in the same place.
            let primary = rows(symbols:false,shift:false)
            return primary.enumerated().map { r,row in
                row.enumerated().map { c,key in
                    if key == "#+=" { return "abc" }
                    guard Self.isPrintable(key) else { return key }
                    let value = alternate(row:r,column:c) ?? key
                    if shiftedSymbols == true, layout == .qwerty, shift {
                        if value == "=" { return "+" }
                        if value == "'" { return "\"" }
                        if "1234567890".contains(value), let shifted = KeyboardLayout.hint(for:value) { return shifted }
                    }
                    return shift || caps ? (value == "ß" ? "ẞ" : value.uppercased()) : value
                }
            }
        }
        let layer = baseRows(shift:shift,caps:caps)
        guard let grid = customGrid else { return layer }
        var labels = [String:String]()
        for (r,row) in layer.enumerated() {
            for (c,key) in row.enumerated() { labels[Self.slot(r,c)] = key }
        }
        return grid.map { row in row.map { token in
            if let label = labels[token] { return label }
            let key = String(token.dropFirst())
            if shift, let shifted = KeyboardLayout.hint(for:key) { return shifted }
            guard (shift || caps), key.count == 1 else { return key }
            return key == "ß" ? "ẞ" : key.uppercased()
        } }
    }

    // Move only alternate assignments, skipping controls and preserving the base grid.
    mutating func rearrangeSymbols(from:String,to:String,move:Bool) {
        guard from != to else { return }
        var slots = [String](), values = [String]()
        for (r,row) in rows(symbols:true,shift:false).enumerated() {
            for (c,value) in row.enumerated() where Self.isPrintable(value) {
                slots.append(Self.slot(r,c))
                values.append(value)
            }
        }
        guard let i = slots.firstIndex(of:from), let j = slots.firstIndex(of:to) else { return }
        let previous = values
        if move {
            let value = values.remove(at:i)
            values.insert(value,at:j)
        } else { values.swapAt(i,j) }
        var assignments = alternates ?? [:]
        for index in slots.indices where previous[index] != values[index] {
            assignments[slots[index]] = values[index]
        }
        alternates = assignments.isEmpty ? nil : assignments
    }

    private func baseRows(shift: Bool, caps: Bool = false) -> [[String]] {
        var keys = layout.rows(symbols:false, shift:shift, caps:caps)
        keys[0] = topRow
        if swaps.isEmpty { return keys }
        let base = layout.rows(symbols: false, shift: false)
        let source = Array(base[2...4].joined())
        let target = Array(keys[2...4].joined())
        for i in 2...4 {
            for j in base[i].indices {
                if let other = swaps[base[i][j]], let k = source.firstIndex(of: other) {
                    keys[i][j] = target[k]
                }
            }
        }
        return keys
    }

    func slideKey(modifier:String, row:Int, column:Int, symbols:Bool, shifted:Bool, caps:Bool = false) -> String? {
        let layout = rows(symbols:symbols,shift:shifted || modifier == "⇧",caps:caps)
        guard layout.indices.contains(row), layout[row].indices.contains(column) else { return nil }
        let key = layout[row][column]
        guard !["⇧","ctrl","alt","◎","#+=","abc","return"].contains(key) else { return nil }
        return key
    }

    func alternate(row: Int, column: Int) -> String? {
        if let value = alternates?[Self.slot(row,column)], Self.isPrintable(value),
           Self.addable.contains(value) { return value }
        if let grid = customGrid {
            guard grid.indices.contains(row), grid[row].indices.contains(column) else { return nil }
            let token = grid[row][column]
            if token.hasPrefix("+") {
                let key = String(token.dropFirst())
                if let hint = KeyboardLayout.hint(for:key) { return hint }
                for (r,row) in layout.rows(symbols:false,shift:false).enumerated() {
                    if let c = row.firstIndex(of:key) { return defaultHint(r,c) }
                }
                return nil
            }
            let indices = token.split(separator:".").compactMap { Int($0) }
            guard indices.count == 2 else { return nil }
            return defaultHint(indices[0],indices[1])
        }
        return defaultHint(row,column)
    }
    private static let everydaySymbols = ["", "1234567890", "[]{}<>|\\\u{60}~", "-/:;()£&@", ".,?!'_="]
        .map { $0.map(String.init) }

    private func defaultHint(_ row:Int,_ column:Int) -> String? {
        if shiftedSymbols == true, layout == .qwerty, (1...4).contains(row) {
            let keys = Self.everydaySymbols[row]
            let index = column - (row == 4 ? 1 : 0)
            return keys.indices.contains(index) ? keys[index] : nil
        }
        if row == 5 {
            let keys = layout.rows(symbols:false,shift:false)[5]
            return keys.indices.contains(column) ? KeyboardLayout.hint(for:keys[column]) : nil
        }
        if row == 1 {
            let digits = Array("!@#$%^&*()")
            return digits.indices.contains(column) ? String(digits[column]) : nil
        }
        guard (2...4).contains(row) else { return nil }
        let index = column - (row == 4 ? 1 : 0)
        if layout == .azerty {
            if row == 3 && column == 9 { return "ù" }
            if row == 4 {
                let accents = Array("!?éèàç")
                return accents.indices.contains(index) ? String(accents[index]) : nil
            }
        }
        let hints = ["[]{}<>|\\^~@", "-_+=:;\"'\u{60}?!", "!?@#$%&*()"][row-2].map(String.init)
        return hints.indices.contains(index) ? hints[index] : nil
    }

    // Older archives omit default settings. Compare the effective values without
    // rewriting the saved profile when a user merely previews an edit.
    fileprivate var comparableDraft: Board {
        var result = self
        result.functionRow = functionRow ?? false
        result.navigationRow = navigationRow ?? false
        result.modifierRow = showsModifierRow
        result.symbolLabels = symbolLabels ?? false
        result.split = split ?? false
        result.hold = hold ?? false
        result.glide = glide ?? true
        result.glideStep = glideStep ?? 14
        result.repeatRate = repeatRate ?? 14
        result.repeatDelay = repeatDelay ?? 400
        result.sticky = sticky ?? true
        result.previews = previews ?? false
        if macros?.isEmpty == true { result.macros = nil }
        if colours?.isEmpty == true { result.colours = nil }
        let current = comparableLayout
        result.widths = current.widths
        result.alternates = current.alternates
        if var saved = inactiveLayouts {
            for (name,edits) in saved {
                guard let layout = KeyboardLayout(rawValue:name) else { continue }
                var board = self
                board.layout = layout
                board.swaps = edits.swaps
                board.widths = edits.widths
                board.alternates = edits.alternates
                let normal = board.comparableLayout
                saved[name] = normal.isEmpty ? nil : normal
            }
            result.inactiveLayouts = saved.isEmpty ? nil : saved
        }
        return result
    }

    private var comparableLayout: LayoutEdits {
        var result = self
        if widths != nil || alternates != nil {
            var defaults = self
            defaults.alternates = nil
            for (row,keys) in rows(symbols:false,shift:false).enumerated() {
                for (column,key) in keys.enumerated() {
                    let slot = Self.slot(row,column)
                    if let width = widths?[slot], abs(width - Self.weight(key)) < 0.000001 {
                        result.widths?[slot] = nil
                    }
                    if let value = alternates?[slot], value == defaults.alternate(row:row,column:column) {
                        result.alternates?[slot] = nil
                    }
                }
            }
            if result.widths?.isEmpty == true { result.widths = nil }
            if result.alternates?.isEmpty == true { result.alternates = nil }
        }
        return LayoutEdits(swaps:swaps,widths:result.widths,alternates:result.alternates)
    }
}

struct FlickTouch {
    enum Zone { case primary, alternate, outside }
    private(set) var zone = Zone.outside
    private(set) var primarySince: Date?

    static func zone(for delta: CGSize, hasAlternate:Bool = true) -> Zone {
        guard abs(delta.width) < 44, delta.height < 38 else { return .outside }
        // Shift can make a key identical to its hint. In that case use the
        // normal repeat-key tolerance instead of dropping a small upward drift.
        guard hasAlternate else { return delta.height > -44 ? .primary : .outside }
        guard delta.height > -100 else { return .outside }
        return delta.height < -14 ? .alternate : .primary
    }

    mutating func update(_ delta: CGSize, at time: Date, hasAlternate:Bool = true) {
        zone = Self.zone(for:delta,hasAlternate:hasAlternate)
        primarySince = zone == .primary ? (primarySince ?? time) : nil
    }

    func selection(at delta: CGSize, heldSince: Date?, repeated: Bool, hasAlternate:Bool = true) -> Zone {
        guard !repeated else { return .outside }
        let end = Self.zone(for:delta,hasAlternate:hasAlternate)
        return hasAlternate && end == .primary && heldSince != nil && heldSince == primarySince ? .alternate : end
    }
}

struct KeyRepeat: Equatable {
    let rate: Int
    let delay: Int

    @MainActor func run(action: () -> Void) async {
        guard rate > 0, !Task.isCancelled else { return }
        let interval = Duration.milliseconds(max(16,1000/rate))
        do {
            try await Task.sleep(for:.milliseconds(max(100,delay)))
            while !Task.isCancelled {
                action()
                try await Task.sleep(for:interval)
            }
        } catch {
            return
        }
    }
}

/// Track cumulative drag translation so cursor travel is independent of event frequency.
struct CursorGlide {
    private var origin = CGSize(width:0,height:0)
    private(set) var moved = false

    mutating func advance(to translation: CGSize, step: CGFloat) -> [String] {
        let x = translation.width - origin.width
        let y = translation.height - origin.height
        guard x.isFinite, y.isFinite, step.isFinite, step > 0 else { return [] }
        let horizontal = abs(x) >= abs(y)
        let delta = horizontal ? x : y
        let threshold: CGFloat = moved ? 0 : 5
        let distance = abs(delta) - threshold
        guard distance >= step else { return [] }
        let count = Int(min(8,distance / step))
        // Keep fractional motion on the active axis, but discard large jumps after the cap.
        let remainder = distance.truncatingRemainder(dividingBy:step) * (delta > 0 ? 1 : -1)
        origin = translation
        if horizontal { origin.width -= remainder } else { origin.height -= remainder }
        moved = true
        let arrow = horizontal ? (x > 0 ? "→" : "←") : (y > 0 ? "↓" : "↑")
        return Array(repeating:arrow,count:count)
    }
}

// A repeat or glide is one gesture. Capture one-shot modifiers once while
// still respecting changes in terminal cursor mode between emitted keys.
struct HeldKey {
    let key: String
    let modifiers: Modifiers

    func bytes(arrow: String? = nil, application: Bool) -> [UInt8] {
        modifiers.bytes(arrow ?? key, application:application)
    }
}

struct Modifiers {
    var shift = false
    var ctrl = false
    var alt = false
    var mask: Int { 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (ctrl ? 4 : 0) }

    func adding(_ modifier: String) -> Self {
        var result = self
        switch modifier {
        case "⇧": result.shift = true
        case "ctrl": result.ctrl = true
        case "alt": result.alt = true
        default: break
        }
        return result
    }

    func bytes(_ key: String, application: Bool) -> [UInt8] {
        let escape = "\u{1b}"
        // Readline and ZLE word navigation, including application cursor mode.
        if alt && !ctrl && !shift {
            if key == "←" { return [27,98] }
            if key == "→" { return [27,102] }
        }
        var value = ["esc":escape, "tab":"\t", "return":"\r", "space":" ", "⌫":"\u{7f}"][key] ?? key
        let codes = ["H","F","5~","6~","3~","2~","P","Q","R","S","15~","17~","18~","19~","20~","21~","23~","24~"]
        if Board.chords.contains(key), let last = key.utf8.last { return alt ? [27, last & 31] : [last & 31] }
        if let i = Board.navigation.firstIndex(of: key) {
            let code = codes[i]
            if mask > 1 {
                let prefix = code.hasSuffix("~") ? String(code.dropLast()) : "1"
                value = escape + "[" + prefix + ";" + String(mask) + String(code.suffix(1))
            } else {
                let ss3 = (6...9).contains(i) || (i < 2 && application)
                value = escape + (ss3 ? "O" : "[") + code
            }
        } else if key == "tab" && shift {
            value = escape + "[Z"
        } else if let code = Board.arrows[key] {
            value = escape + (mask == 1 ? (application ? "O" : "[") : "[1;\(mask)") + code
        } else {
            // Traditional terminal aliases let the number row reach control codes
            // without switching to the symbols layer.
            if ctrl, value.utf8.count == 1, let byte = value.utf8.first {
                let control: UInt8
                switch value {
                case "2", " ": control = 0
                case "3"..."7": control = byte - 0x33 + 27
                case "-", "/": control = 31
                case "8", "?": control = 127
                case "@"..."_", "a"..."z": control = byte & 31
                default: control = byte
                }
                return alt ? [27, control] : [control]
            }
            if alt { value = escape + value }
        }
        return Array(value.utf8)
    }
}

struct ModifierLatch {
    private(set) var locked = Set<String>()
    private var taps: [String:Date] = [:]

    mutating func toggle(_ name:String, active:Bool, sticky:Bool, now:Date = Date()) -> Bool {
        if locked.remove(name) != nil {
            taps[name] = nil
            return false
        }
        if sticky, active, let previous = taps[name], now.timeIntervalSince(previous) < 0.38 {
            locked.insert(name)
            taps[name] = nil
            return true
        }
        taps[name] = now
        return !active
    }

    var caps: Bool { locked.contains("⇧") }

    // Caps Lock changes letter case without sending Shift to the terminal.
    mutating func tapShift(active:Bool, now:Date = Date()) -> Bool {
        let selected = toggle("⇧",active:active,sticky:true,now:now)
        return selected && !caps
    }

    func retained() -> Modifiers {
        Modifiers(ctrl:locked.contains("ctrl"),alt:locked.contains("alt"))
    }
}

final class Boards: ObservableObject {
    @Published private(set) var items: [Board]
    @Published private(set) var active: UUID { didSet { persist() } }
    private let defaults: UserDefaults
    private var unreadableArchive: Data?
    var current: Board { items.first { $0.id == active } ?? items[0] }
    // Decode profiles independently so a single unsupported layout or corrupt
    // record cannot hide the rest of the user's keyboards.
    private struct SavedProfiles: Decodable {
        struct Slot: Decodable {
            let board: Board?
            init(from decoder:Decoder) { board = try? Board(from:decoder) }
        }
        let items: [Slot]
        let active: UUID?
        let fontRevision: Int?
        let symbolRevision: Int?
        enum CodingKeys: CodingKey { case items, active, fontRevision, symbolRevision }
        init(from decoder:Decoder) throws {
            let values = try decoder.container(keyedBy:CodingKeys.self)
            items = try values.decode([Slot].self,forKey:.items)
            active = try? values.decode(UUID.self,forKey:.active)
            fontRevision = try values.decodeIfPresent(Int.self,forKey:.fontRevision)
            symbolRevision = try values.decodeIfPresent(Int.self,forKey:.symbolRevision)
        }
    }
    private struct Archive: Encodable {
        var items: [Board]
        var active: UUID
        var fontRevision: Int?
        var symbolRevision = 1
    }

    // Only the original Everyday grid used this pair. Leave user-defined
    // positions and all other profile settings intact.
    private static func updateEveryday(_ board: inout Board) {
        guard board.layout == .qwerty, board.shiftedSymbols != true,
              board.customGrid == Board.everyday().customGrid,
              board.alternate(row:3,column:1) == "_",
              board.alternate(row:4,column:6) == "/" else { return }
        board.rearrangeSymbols(from:"3.1",to:"4.6",move:false)
    }
    static func savedBoards(defaults:UserDefaults = .standard) -> [Board] {
        guard let data = defaults.data(forKey:"keyboards.v1"),
              let archive = try? JSONDecoder().decode(SavedProfiles.self,from:data) else { return [] }
        return archive.items.compactMap(\.board)
    }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let data = defaults.data(forKey:"keyboards.v1")
        let archive = data.flatMap { try? JSONDecoder().decode(SavedProfiles.self,from:$0) }
        let readable = archive?.items.compactMap(\.board) ?? []
        if let archive, !readable.isEmpty {
            var seen = Set<UUID>()
            var recovered = readable
            for index in recovered.indices {
                if !seen.insert(recovered[index].id).inserted {
                    recovered[index].id = UUID()
                    seen.insert(recovered[index].id)
                }
            }
            let beforeRecovery = recovered
            for index in recovered.indices { recovered[index].recoverSettings() }
            let selected = archive.active.flatMap { seen.contains($0) ? $0 : nil } ?? recovered[0].id
            items = recovered.map { board in
                var updated = board
                updated.mono = false
                return updated
            }
            active = selected
            if archive.symbolRevision == nil, archive.items.first?.board != nil {
                Self.updateEveryday(&items[0])
            }
            if readable.count != archive.items.count || archive.active == nil || recovered != beforeRecovery {
                // Preserve the original until the user changes their profiles.
                unreadableArchive = data
            } else if archive.symbolRevision == nil || archive.fontRevision == nil || selected != archive.active || recovered != readable {
                persist()
            }
        } else {
            let layout = KeyboardLayout(rawValue:defaults.string(forKey:"terminal.layout") ?? "") ?? .qwerty
            let presets = Board.presets(layout:layout,extra:defaults.bool(forKey:"terminal.functions"))
            items = presets; active = presets[0].id
            // Keep unreadable data intact unless a user explicitly saves a replacement.
            unreadableArchive = data
            if data == nil { persist() }
        }
    }
    func hasEdits(_ draft:Board) -> Bool {
        guard let original = items.first(where:{ $0.id == draft.id }) else { return true }
        return original != draft && original.comparableDraft != draft.comparableDraft
    }

    func duplicateName(for board:Board) -> String {
        let existing = Set(items.map { $0.name.lowercased() } + [board.name.lowercased()])
        var number = 2
        while true {
            let candidate = Board.numberedName(board.name,number)
            if !existing.contains(candidate.lowercased()) { return candidate }
            number += 1
        }
    }

    func profile(for selection:UUID?) -> Board {
        items.first { $0.id == selection } ?? current
    }

    // Editing a shared profile updates its contents. Selecting another one
    // from a tab must not change which profile other tabs inherit.
    func saveForTab(_ board:Board, selection:UUID?) -> UUID? {
        save(board,activate:false)
        return selection == nil && board.id == active ? nil : board.id
    }

    func save(_ board: Board, activate:Bool = true) {
        if let i = items.firstIndex(where: { $0.id == board.id }) { items[i] = board }
        else { items.append(board) }
        if activate { active = board.id } else { persist() }
    }
    func remove(_ board: Board) {
        guard items.count > 1 else { return }
        items.removeAll { $0.id == board.id }
        if active == board.id { active = items[0].id } else { persist() }
    }
    func syncRecords(_ updated:[Board]) throws {
        guard Set(items.map(\.id)).isSubset(of:updated.map(\.id)), unreadableArchive == nil else {
            throw CocoaError(.fileWriteUnknown)
        }
        if items != updated { items=updated; persist() }
    }

    func mergeBackup(_ added:[Board], activate:UUID?) {
        items.append(contentsOf:added)
        if let activate { active = activate }
        else if !added.isEmpty { persist() }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(Archive(items: items, active: active, fontRevision:1)) {
            if let unreadableArchive {
                defaults.set(unreadableArchive,forKey:"keyboards.v1.recovery")
                self.unreadableArchive = nil
            }
            defaults.set(data, forKey: "keyboards.v1")
        }
    }
}


// History belongs to one open draft. A continuous drag is a single edit.
struct KeyboardHistory {
    static let limit = 64
    private var past = [Board]()
    private var future = [Board]()
    private var dragStart:Board?
    private var applied:Board?
    var canUndo:Bool { !past.isEmpty && dragStart == nil }
    var canRedo:Bool { !future.isEmpty && dragStart == nil }

    mutating func dragging(_ active:Bool,draft:Board) {
        if active {
            guard dragStart == nil else { return }
            dragStart = draft
        } else if let start = dragStart {
            dragStart = nil
            record(from:start,to:draft)
            applied = draft
        }
    }

    mutating func record(from old:Board,to new:Board) {
        guard old.id == new.id else { self = Self(); return }
        let replay = applied == new
        applied = nil
        guard !replay, dragStart == nil, old != new else { return }
        if past.count == Self.limit { past.removeFirst() }
        past.append(old)
        future.removeAll()
    }

    mutating func step(from draft:Board,redo:Bool) -> Board {
        guard redo ? canRedo : canUndo else { return draft }
        let next = redo ? future.removeLast() : past.removeLast()
        guard next.id == draft.id else { self = Self(); return draft }
        if redo { past.append(draft) } else { future.append(draft) }
        applied = next
        return next
    }
}

struct KeyboardTransfer:Codable {
    static let limit = 256 * 1024
    let format:String
    let version:Int
    let keyboard:Board

    static func encode(_ draft:Board) throws -> Data {
        var portable = draft
        portable.id = UUID()
        portable.macros = nil
        if !portable.hasShortcutContent { portable.extra = false }
        portable.mono = false
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        let data = try encoder.encode(Self(format:"dev.getmoth.keyboard",version:1,keyboard:portable))
        _ = try decode(data)
        return data
    }

    static func decode(_ data:Data) throws -> Board {
        let invalid = CocoaError(.fileReadCorruptFile)
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        let file = try JSONDecoder().decode(Self.self,from:data)
        var board = file.keyboard
        guard file.format == "dev.getmoth.keyboard",file.version == 1,
              board.macros == nil, !board.mono, Board.validName(board.name) else { throw invalid }
        // Local archives can be repaired. Exchanged files must already be
        // valid, including overrides belonging to inactive keyboard layouts.
        board.recoverSettings()
        guard board == file.keyboard else { throw invalid }
        board.id = UUID()
        return board
    }
}

extension Boards {
    func importedKeyboard(_ data:Data) throws -> Board {
        var board = try KeyboardTransfer.decode(data)
        if items.contains(where:{ $0.name.lowercased() == board.name.lowercased() }) {
            board.name = duplicateName(for:board)
        }
        return board
    }
}
