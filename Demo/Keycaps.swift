import SwiftUI

extension Board {
    func legendFont(_ size: CGFloat, weight:Font.Weight = .regular) -> Font {
        .system(size:size,weight:weight)
    }
}

struct KeyPaint {
    typealias Ink = SwiftUI.Color
    var base, cap, modifier, text, highlight, secondary: Ink
    var accentInk: Ink {
        Ink(UIColor(rgb:KeyColour.accentInk(base:base.rgbNumber,accent:highlight.rgbNumber)))
    }
    init(_ board: Board, terminal: Palette) {
        self.init(board.colour,terminal:terminal)
        for (role,number) in board.colours ?? [:] {
            let colour = Ink(UIColor(rgb:number))
            switch role {
            case "Base": base = colour
            case "Letters": cap = colour
            case "Controls": modifier = colour
            case "Accent": highlight = colour
            case "Text": text = colour
            case "Hints": secondary = colour
            default: break
            }
        }
    }
    init(_ scheme: KeyColour, terminal: Palette) {
        if scheme == .automatic {
            base = terminal.paper
            cap = terminal.text.opacity(0.15)
            modifier = terminal.tint.opacity(0.15)
            text = terminal.text
            highlight = terminal.tint
            secondary = terminal.text.opacity(0.8)
            return
        }
        let values: [Int]
        switch scheme {
        case .basalt, .automatic: values = [0x171920,0x383C46,0x242832,0xF6F4EC,0xFF9261,0xBCC9DE]
        case .porcelain: values = [0xD4D9DD,0xF8F9F9,0xBBC6CF,0x17293A,0x205DB5,0x354F6C]
        case .ocean: values = [0x0C202B,0x1D4154,0x112E3E,0xE8F7FD,0x68E8D0,0xA4D8EF]
        case .orchid: values = [0x231D37,0x44365E,0x33294A,0xFFF1FC,0xFFACCE,0xD7BFFF]
        case .moss: values = [0x14241F,0x2B463B,0x20332E,0xF2F5D9,0xD1ED85,0xABDDC3]
        case .linen: values = [0xE1D9C8,0xFAF4E7,0xCDBFA8,0x352D24,0x954422,0x63503C]
        case .mono: values = [0x151516,0x323234,0x232325,0xFAFAFA,0xEFEFED,0xC6C6CB]
        }
        let c = values.map { Ink(UIColor(rgb: $0)) }
        (base,cap,modifier,text,highlight,secondary) = (c[0],c[1],c[2],c[3],c[4],c[5])
    }
}

struct Cap: ViewModifier {
    let board: Board
    let paint: KeyPaint
    var utility = false
    var active = false
    let width, height: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: board.radius, style: .continuous)
        let raised = board.finish == .sculpted
        let outline = board.finish == .outline
        let fill = active ? paint.highlight : outline ? paint.text.opacity(0.025) : utility ? paint.modifier : paint.cap
        return content
            .foregroundStyle(active ? paint.accentInk : utility ? paint.secondary : paint.text)
            .frame(width: max(1,width-4.5), height: max(1,height-(height < 40 ? 4 : 6)))
            .background {
                shape.fill(fill)
                    .overlay(shape.fill(LinearGradient(colors: [.white.opacity(raised && !active ? 0.08 : 0),.clear], startPoint: .top, endPoint: .bottom)))
                    .overlay(shape.strokeBorder(paint.text.opacity(outline ? 0.30 : raised ? 0.10 : 0), lineWidth: 0.8))
                    .background(shape.fill(.black.opacity(raised ? 0.34 : 0)).offset(y: 1.5))
            }
            .frame(width: width,height: height).contentShape(Rectangle())
    }
}

func keyLabel(_ key:String) -> Text {
    switch key {
    case "⇧": Text("Shift")
    case "⌫": Text("Delete")
    case "space": Text("Space")
    case "return": Text("Send Return")
    case "◎": Text("Keyboard menu")
    case "#+=": Text("Symbols")
    default: Text(verbatim:key)
    }
}

struct ArrowOrderMenu: View {
    @Binding var board: Board

    var body: some View {
        Menu {
            ForEach(Board.arrowPresets,id:\.self) { order in
                Button { board.arrangeArrows(order) } label: {
                    let title = order.joined(separator:"  ")
                    if order == board.arrowOrder { Label(title,systemImage:"checkmark") }
                    else { Text(verbatim:title) }
                }
            }
        } label: {
            HStack {
                Text(verbatim:board.arrowOrder.joined(separator:"  "))
                Image(systemName:"chevron.up.chevron.down").font(.caption)
            }
        }
    }
}

struct KeyboardRowControls: View {
    @Binding var board: Board

    private func option(_ path:WritableKeyPath<Board,Bool?>, default initial:Bool = false) -> Binding<Bool> {
        Binding(get:{ board[keyPath:path] ?? initial },set:{ board[keyPath:path] = $0 })
    }

    var body: some View {
        Toggle(isOn:option(\.functionRow)) { Text(verbatim:"F1–F12") }
        Toggle("Navigation",isOn:option(\.navigationRow))
        if board.rowCount > 1 {
            Toggle(isOn:option(\.modifierRow,default:true)) {
                Text(verbatim:board.rows(symbols:false,shift:false)[0].joined(separator:"  ")).lineLimit(1).minimumScaleFactor(0.65)
            }
        }
        if board.showsModifierRow && board.canArrangeArrows { ArrowOrderMenu(board:$board) }
        Toggle("Show shortcut row",isOn:$board.extra).disabled(!board.hasShortcutContent)
        Picker("Key labels",selection:option(\.symbolLabels)) {
            Text(verbatim:"esc   tab   ctrl   alt").tag(false)
            Text(verbatim:"⎋   ⇥   ⌃   ⌥").tag(true)
        }
    }
}

private struct KeyPosition: Hashable {
    let row, column: Int
}

private struct KeyFrames: PreferenceKey {
    static let defaultValue: [KeyPosition:CGRect] = [:]
    static func reduce(value: inout [KeyPosition:CGRect], nextValue: () -> [KeyPosition:CGRect]) {
        value.merge(nextValue(),uniquingKeysWith:{ _,new in new })
    }
}

private struct Slide: Equatable {
    let modifier: String
    let target: KeyPosition?
}

struct Keys: View {
    @Namespace private var keyboardSpace
    @State private var frames: [KeyPosition:CGRect] = [:]
    @GestureState private var slide: Slide?
    @Environment(\.scenePhase) private var phase

    let board: Board
    let palette: Palette
    var boardSelection: Binding<UUID?>?
    var applicationMode: () -> Bool = { false }
    var configure: (() -> Void)?
    var system: (() -> Void)?
    var swapMode = false
    var sizing = false
    var editingSymbols = false
    private var showingSymbols:Bool { swapMode ? editingSymbols : symbols }
    var marked: String?
    var pick: ((String) -> Void)?
    var exchange: ((String,String) -> Void)?
    let send: ([UInt8]) -> Void
    @EnvironmentObject private var boards: Boards
    @Environment(\.verticalSizeClass) private var vertical
    @State private var latch = ModifierLatch()
    @State private var mods = Modifiers()
    @State private var symbols = false
    private var caps: Bool { latch.caps }
    @State private var pending: KeyMacro?
    @State private var feedback = 0
    private var compact: Bool { vertical == .compact }

    var body: some View {
        let paint = KeyPaint(board,terminal:palette)
        let rows = board.rows(symbols: showingSymbols, shift: (mods.shift || (slide?.modifier == "⇧" && slide?.target != nil)) && !swapMode, caps: caps && !swapMode)
        VStack(spacing: 0) {
            if !swapMode { accessoryRows(paint) }
            ForEach(rows.indices, id: \.self) { i in
                if swapMode || i != 0 || board.firstRowVisible {
                    row(rows[i], index: i, paint:paint, count:rows.count - (swapMode || board.firstRowVisible ? 0 : 1))
                }
            }
        }
        .coordinateSpace(name:keyboardSpace)
        .onPreferenceChange(KeyFrames.self) { frames = $0 }
        .onChange(of:phase) { if phase != .active { reset() } }
        .environment(\.layoutDirection,.leftToRight)
        .padding(.horizontal, 4).padding(.vertical, 5)
        .background(paint.base.ignoresSafeArea(edges: .bottom))
        .sensoryFeedback(.impact(weight: .light, intensity: 0.45), trigger: feedback)
        .alert("Send macro and Return?", isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),presenting:pending) { macro in
            Button("Send") { send(macro.bytes); reset() }
            Button("Cancel",role:.cancel) {}
        } message: { macro in Text(macro.text) }
        .onChange(of: board) { reset(); pending = nil }
        .onChange(of: swapMode) { reset() }
    }

    @ViewBuilder private func accessoryRows(_ paint:KeyPaint) -> some View {
        let functions = board.functionRow == true ? Board.functions : []
        let navigation = board.navigationRow == true ? Board.movement : []
        let shortcuts = board.visibleShortcuts
        let macros = board.visibleMacros
        if compact {
            accessoryStrip(functions + navigation + shortcuts,macros:macros,paint:paint)
        } else {
            accessoryStrip(functions,paint:paint)
            accessoryStrip(navigation,paint:paint)
            accessoryStrip(shortcuts,macros:macros,paint:paint)
        }
    }

    @ViewBuilder private func accessoryStrip(_ keys:[String], macros:[KeyMacro] = [], paint:KeyPaint) -> some View {
        if !keys.isEmpty || !macros.isEmpty {
            let height: CGFloat = compact ? 32 : 44
            GeometryReader { geo in
                let minimum: CGFloat = keys == Board.functions ? 44 : 51
                let width = macros.isEmpty ? max(minimum,geo.size.width / CGFloat(max(1,keys.count))) : minimum
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:0) {
                        ForEach(macros) { macro in
                            Button {
                                if macro.enter { pending = macro }
                                else { send(macro.bytes); reset() }
                            } label: {
                                Label(macro.name,systemImage:macro.enter ? "return" : "text.cursor")
                                    .font(board.legendFont(14,weight:.medium)).lineLimit(1)
                                    .modifier(Cap(board:board,paint:paint,utility:true,width:max(80,CGFloat(macro.name.count)*9+40),height:height))
                            }.buttonStyle(.plain).disabled(!macro.valid)
                        }
                        ForEach(keys,id:\.self) { item in
                            Button { press(item) } label: {
                                Text(verbatim:item).font(board.legendFont(15,weight:.medium))
                                    .modifier(Cap(board:board,paint:paint,utility:true,width:width,height:height))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.frame(height:height)
        }
    }

    private func reset() {
        latch = ModifierLatch()
        mods = Modifiers()
        symbols = false
    }

    private func row(_ keys: [String], index: Int, paint:KeyPaint, count:Int) -> some View {
        let standard: CGFloat = board.height == .large ? 56 : board.height == .small ? 44 : 50
        let preferred:CGFloat = compact ? 32 : index == 0 ? 44 : standard
        let budget:CGFloat = compact ? 192 : max(300,standard * 6)
        return GeometryReader { geo in
            let layout = board.rowGeometry(keys,row:index,symbols:showingSymbols,width:geo.size.width)
            HStack(spacing:0) {
                ForEach(keys.indices,id:\.self) { column in
                    cell(keys[column],paint:paint,row:index,column:column,width:layout.widths[column],height:geo.size.height)
                        .background {
                            GeometryReader { cell in
                                Color.clear.preference(key:KeyFrames.self,value:[
                                    KeyPosition(row:index,column:column):cell.frame(in:.named(keyboardSpace))
                                ])
                            }
                        }
                        .padding(.leading,column == keys.count / 2 ? layout.gap : 0)
                }
            }.padding(.horizontal,layout.inset)
        }.frame(height:min(preferred,budget/CGFloat(count)))
    }

    @ViewBuilder private func cell(_ key: String, paint:KeyPaint, row: Int, column: Int, width: CGFloat, height: CGFloat) -> some View {
        let printable = Board.isPrintable(key)
        let target = Board.slot(row,column)
        let hovered = slide?.target == KeyPosition(row:row,column:column)
        let selected = hovered || slide?.modifier == key || (mods.ctrl && key == "ctrl") || (mods.alt && key == "alt") || ((mods.shift || caps) && key == "⇧") || marked == target
        let cap = Cap(board: board, paint: paint, utility: !printable,
                      active: selected || (!swapMode && key == "return"), width: width, height: height)
        let hint = !showingSymbols && printable ? board.alternate(row:row,column:column) : nil
        let alternate = hint == key ? nil : hint
        let label = legend(key, hint: hovered ? nil : alternate, paint:paint, active:selected).modifier(cap)
        if swapMode && editingSymbols && !printable {
            label.opacity(0.45).accessibilityHidden(true)
        } else if swapMode && !sizing {
            Button { pick?(target) } label: { label }
                .buttonStyle(.plain).accessibilityLabel(keyLabel(key))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .draggable(board.id.uuidString + ":" + target) { label }
                .dropDestination(for:String.self) { values,_ in
                    let prefix = board.id.uuidString + ":"
                    guard let value = values.first, value.hasPrefix(prefix) else { return false }
                    let origin = String(value.dropFirst(prefix.count))
                    guard origin != target else { return false }
                    exchange?(origin,target)
                    return true
                }
        } else if swapMode {
            Button { pick?(target) } label: { label }
                .buttonStyle(.plain)
                .accessibilityLabel(keyLabel(key))
                .accessibilityAddTraits(selected ? .isSelected : [])
        } else if ["ctrl","alt","⇧"].contains(key) {
            label.gesture(modifierGesture(key))
                .accessibilityElement()
                .accessibilityLabel(keyLabel(key))
                .accessibilityAddTraits(selected ? [.isButton,.isSelected] : .isButton)
                .accessibilityAction { press(key) }
        } else if key == "◎", let system, let configure {
            Menu {
                Button("Customise keyboard", systemImage: "slider.horizontal.3", action: configure)
                if let boardSelection {
                    Picker("Keyboard", selection:boardSelection) {
                        Text("Default").tag(UUID?.none)
                        ForEach(boards.items) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                Menu("Shortcuts",systemImage:"rectangle.split.3x1") {
                    KeyboardRowControls(board:Binding(get:{ boards.profile(for:board.id) },
                        set:{ boards.save($0,activate:false) }))
                }
                Menu("Layout") {
                    ForEach(KeyboardLayout.allCases) { item in
                        Button {
                            var updated = board
                            updated.changeLayout(item)
                            boards.save(updated,activate:false)
                        } label: {
                            if item == board.layout { Label(item.rawValue, systemImage: "checkmark") }
                            else { Text(item.rawValue) }
                        }
                    }
                }
                Button("System keyboard", systemImage: "keyboard", action: system)
            } label: { label }.accessibilityLabel("Keyboard menu")
        } else if key == "space" && board.glide != false {
            SpaceGlide(label:label,step:CGFloat(board.glideStep ?? 14),rate:board.repeatRate ?? 14,delay:board.repeatDelay ?? 400,press:press,beginHold:beginHold,emit:emit)
        } else if !symbols && printable {
            // Keep the gesture alive when one-shot Shift changes the hint.
            FlickKey(label: label, primary: key, alternate: alternate, rate:board.repeatRate ?? 14, delay:board.repeatDelay ?? 400, hold:board.hold == true, preview:board.previews == true, paint:paint, font:board.legendFont(23,weight:.medium), press: press,beginHold:beginHold,emit:emit)
        } else if Board.arrows[key] != nil || key == "⌫" || key == "space" || (key.count == 1 && key != "⇧" && key != "◎") {
            RepeatKey(label:label,key:key,rate:board.repeatRate ?? 14,delay:board.repeatDelay ?? 400,press:press,beginHold:beginHold,emit:emit)
        } else {
            Button { press(key) } label: { label }
                .buttonStyle(KeyPressStyle())
                .accessibilityLabel(keyLabel(key))
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func target(at point:CGPoint, modifier:String) -> (KeyPosition,String)? {
        guard let position = frames.first(where:{ $0.value.contains(point) })?.key,
              let key = board.slideKey(modifier:modifier,row:position.row,column:position.column,
                                       symbols:symbols,shifted:mods.shift,caps:caps) else { return nil }
        return (position,key)
    }

    private func modifierGesture(_ modifier:String) -> some Gesture {
        DragGesture(minimumDistance:0,coordinateSpace:.named(keyboardSpace))
            .updating($slide) { value,state,_ in
                state = Slide(modifier:modifier,target:target(at:value.location,modifier:modifier)?.0)
            }
            .onEnded { value in
                if hypot(value.translation.width,value.translation.height) < 12 {
                    press(modifier)
                } else if let (_,key) = target(at:value.location,modifier:modifier) {
                    if board.haptics { feedback += 1 }
                    send(mods.adding(modifier).bytes(key,application:applicationMode()))
                    mods = latch.retained()
                }
            }
    }

    private func legend(_ key: String, hint: String?, paint:KeyPaint, active:Bool) -> some View {
        let icons = ["◎":"globe", "⌫":"delete.left", "⇧":caps ? "capslock.fill" : "shift",
                     "←":"arrow.left", "→":"arrow.right", "↓":"arrow.down", "↑":"arrow.up", "return":"return"]
        let small = key.count > 1
        return Group {
            if key == "space" { SwiftUI.Color.clear }
            else if let icon = icons[key] ?? board.utilityIcon(key) {
                Image(systemName: icon).font(.system(size: compact ? 15 : 18, weight: .medium))
            } else {
                Text(verbatim:key)
                    .transaction { $0.animation = nil }
                    .font(board.legendFont(small ? 14 : (compact ? 20 : 22),weight:small ? .medium : .regular))
                    .padding(.top, Board.isPrintable(key) && !showingSymbols && board.hints && !compact ? 6 : 0)
            }
        }.minimumScaleFactor(0.6).lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if key != "⇧" && latch.locked.contains(key) {
                Image(systemName:"lock.fill").font(.system(size:8)).padding(3)
            } else if let hint, board.hints && !compact {
                Text(hint).font(board.legendFont(11,weight:.medium))
                    .foregroundStyle(active ? paint.accentInk : paint.secondary).padding(.trailing, 5).padding(.top, 2)
            }
        }
    }

    private func beginHold(_ key:String) -> HeldKey {
        let stroke = HeldKey(key:key,modifiers:mods)
        mods = latch.retained()
        return stroke
    }

    private func emit(_ stroke:HeldKey, arrow:String?) {
        if board.haptics { feedback += 1 }
        send(stroke.bytes(arrow:arrow,application:applicationMode()))
    }

    private func press(_ key: String) {
        if board.haptics { feedback += 1 }
        switch key {
        case "⇧":
            mods.shift = latch.tapShift(active:mods.shift)
            return
        case "ctrl": mods.ctrl = latch.toggle(key,active:mods.ctrl,sticky:board.sticky != false); return
        case "alt": mods.alt = latch.toggle(key,active:mods.alt,sticky:board.sticky != false); return
        case "#+=", "abc": symbols.toggle(); return
        case "◎": return
        default: break
        }
        send(mods.bytes(key, application: applicationMode()))
        mods = latch.retained()
    }
}

private struct FlickKey<Label: View>: View {
    let label: Label
    let primary: String
    let alternate: String?
    let rate, delay: Int
    @State private var heldKey: HeldKey?
    let hold, preview: Bool
    let paint: KeyPaint
    let font: Font
    @GestureState private var touch: FlickTouch?
    @State private var heldSince: Date?
    let press: (String) -> Void
    let beginHold: (String) -> HeldKey
    let emit: (HeldKey,String?) -> Void

    var body: some View {
        let zone = touch?.zone ?? .outside
        let holdsAlternate = hold && alternate != nil && heldKey == nil
        let start = holdsAlternate ? touch?.primarySince : nil
        let showAlternate = alternate != nil && (zone == .alternate || (start != nil && heldSince == start))
        label.brightness(zone == .outside ? 0 : 0.16)
            .overlay {
                if zone != .outside && heldKey == nil && (preview || showAlternate) {
                    Text(showAlternate ? (alternate ?? primary) : primary).font(font).foregroundStyle(paint.accentInk)
                        .frame(width: 40,height: 46).background(paint.highlight, in: RoundedRectangle(cornerRadius: 11,style:.continuous))
                        .shadow(color:.black.opacity(0.24),radius:4,y:2)
                        .offset(y: -41).allowsHitTesting(false)
                }
            }
            .zIndex(zone == .outside ? 0 : 2)
            .repeatWhilePressed(active: !holdsAlternate && zone == .primary, rate:rate,delay:delay) {
                let stroke = heldKey ?? beginHold(primary)
                if heldKey == nil { heldKey = stroke }
                emit(stroke,nil)
            }
            .onChange(of:touch == nil) { if touch == nil { heldKey = nil } }
            .task(id:start) {
                heldSince = nil
                guard let start else { return }
                do {
                    try await Task.sleep(for:.milliseconds(420))
                    if !Task.isCancelled { heldSince = start }
                } catch {}
            }
            .gesture(DragGesture(minimumDistance: 0).updating($touch) { value,state,_ in
                var current = state ?? FlickTouch()
                current.update(value.translation, at:value.time,hasAlternate:alternate != nil)
                state = current
            }.onEnded { value in
                defer { heldKey = nil; heldSince = nil }
                switch (touch ?? FlickTouch()).selection(at:value.translation, heldSince:heldSince, repeated:heldKey != nil,hasAlternate:alternate != nil) {
                case .primary: press(primary)
                case .alternate: if let alternate { press(alternate) }
                case .outside: break
                }
            })
            .accessibilityElement().accessibilityLabel(primary)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { press(primary) }
            .accessibilityActions {
                if let alternate { Button { press(alternate) } label: { Text("Type \(alternate)") } }
            }
    }
}

private struct KeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? 0.2 : 0)
    }
}


private struct SpaceGlide<Label: View>: View {
    let label: Label
    let step: CGFloat
    let rate, delay: Int
    @State private var heldKey: HeldKey?
    let press: (String) -> Void
    let beginHold: (String) -> HeldKey
    let emit: (HeldKey,String?) -> Void
    @GestureState private var down = false
    @State private var glide = CursorGlide()
    private func sendGesture(_ arrow:String?) {
        let stroke = heldKey ?? beginHold("space")
        if heldKey == nil { heldKey = stroke }
        emit(stroke,arrow)
    }
    var body: some View {
        label.brightness(down ? 0.15 : 0)
            .repeatWhilePressed(active:down && !glide.moved,rate:rate,delay:delay) {
                guard !glide.moved else { return }
                sendGesture(nil)
            }
            .overlay { if glide.moved { Image(systemName:"arrow.left.and.right").foregroundStyle(.secondary).allowsHitTesting(false) } }
            .gesture(DragGesture(minimumDistance:0).updating($down) { _,state,_ in state = true }
                .onChanged { value in
                    for arrow in glide.advance(to:value.translation,step:step) { sendGesture(arrow) }
                }.onEnded { value in
                    for arrow in glide.advance(to:value.translation,step:step) { sendGesture(arrow) }
                    if !glide.moved && heldKey == nil { press("space") }
                })
            .onChange(of:down) { if !down { heldKey = nil; glide = CursorGlide() } }
            .accessibilityElement().accessibilityLabel("Space").accessibilityAddTraits(.isButton)
            .accessibilityAction { press("space") }
    }
}

private struct RepeatKey<Label: View>: View {
    let label: Label
    let key: String
    let rate, delay: Int
    let press: (String) -> Void
    let beginHold: (String) -> HeldKey
    let emit: (HeldKey,String?) -> Void
    @GestureState private var down: Bool?
    @State private var heldKey: HeldKey?

    var body: some View {
        label.brightness(down == true ? 0.18 : 0)
            .gesture(DragGesture(minimumDistance:0).updating($down) { value,state,_ in
                state = abs(value.translation.width) < 44 && abs(value.translation.height) < 44
            }.onEnded { value in
                defer { heldKey = nil }
                if heldKey == nil && abs(value.translation.width) < 44 && abs(value.translation.height) < 44 {
                    press(key)
                }
            })
            // A finger outside the key can come back. Only clear repeat history
            // when the entire touch finishes or is cancelled.
            .onChange(of:down) { if down == nil { heldKey = nil } }
            .repeatWhilePressed(active:down == true,rate:rate,delay:delay) {
                let stroke = heldKey ?? beginHold(key)
                if heldKey == nil { heldKey = stroke }
                emit(stroke,nil)
            }
            .accessibilityElement().accessibilityLabel(keyLabel(key))
            .accessibilityAddTraits(.isButton).accessibilityAction { press(key) }
    }
}

private struct RepeatPress: ViewModifier {
    @Environment(\.scenePhase) private var phase
    let active: Bool
    let rate, delay: Int
    let action: () -> Void

    func body(content: Content) -> some View {
        let schedule = active && phase == .active ? KeyRepeat(rate:rate,delay:delay) : nil
        content.task(id:schedule) { @MainActor in
            await schedule?.run(action:action)
        }
    }
}

private extension View {
    func repeatWhilePressed(active:Bool, rate:Int, delay:Int, action:@escaping () -> Void) -> some View {
        modifier(RepeatPress(active:active,rate:rate,delay:delay,action:action))
    }
}
