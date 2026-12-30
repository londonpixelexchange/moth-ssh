import UniformTypeIdentifiers
import SwiftUI

struct KeyboardEditor: View {
    @EnvironmentObject var boards: Boards
    @Environment(\.dismiss) var dismiss
    @Environment(\.verticalSizeClass) var vertical
    @Environment(\.horizontalSizeClass) var horizontal
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase
    @State var draft: Board
    let palette: Palette
    var tabKeyboard: Binding<UUID?>? = nil
    @State private var section = 0
    @State private var showControls = false
    @State private var mark: String?
    @State private var sample = ""
    @State private var removing = false
    @State private var removingRow = false
    @State private var naming = false
    @State private var newName = ""
    private var proposedName:String {
        String(newName.trimmingCharacters(in:.whitespacesAndNewlines).prefix(32))
    }
    @State private var duplicate = false
    @State private var picking = false
    @State private var editingSymbols = false
    @State private var tool = 0
    private var sizing:Bool { tool == 1 }
    private func rearrange(_ first:String,_ second:String) {
        if editingSymbols {
            draft.rearrangeSymbols(from:first,to:second,move:tool == 2)
        } else {
            draft.edit(tool == 2 ? .move(second) : .swap(second),at:first)
        }
        mark = nil
    }
    @State private var macro: KeyMacro?
    private enum PendingAction { case close, switchTo(Board) }
    @State private var pendingAction: PendingAction?
    private var hasEdits: Bool { boards.hasEdits(draft) }

    @State private var history = KeyboardHistory()
    @State private var importing = false
    @State private var reading = false
    @State private var exporting = false
    @State private var confirmExport = false
    @State private var file:KeyFile?
    @State private var transferError = ""

    private func step(_ redo:Bool) {
        let next = history.step(from:draft,redo:redo)
        mark = nil
        draft = next
    }

    private func prepareExport() {
        do {
            file = KeyFile(try KeyboardTransfer.encode(draft))
            exporting = true
        } catch { transferError = error.localizedDescription }
    }

    private func readKeyboard(_ url:URL) {
        reading = true
        Task { @MainActor in
            defer { reading = false }
            do {
                let data = try await Task.detached { try ImportFile.read(url,limit:KeyboardTransfer.limit) }.value
                let item = try boards.importedKeyboard(data)
                if hasEdits { pendingAction = .switchTo(item) }
                else { draft = item }
            } catch { transferError = String(localized:"Could not read the selected file.") }
        }
    }

    var body: some View {
        editor
            .onChange(of:draft) { old,new in history.record(from:old,to:new) }
            .onChange(of:phase) {
                if phase != .active { history.dragging(false,draft:draft) }
                if phase == .background { sample = "" }
            }
            .disabled(reading)
            .overlay { if reading { ProgressView() } }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
                switch result {
                case .success(let url): readKeyboard(url)
                case .failure(let error): transferError = error.localizedDescription
                }
            }
            .fileExporter(isPresented:$exporting,document:file,contentType:.json,
                          defaultFilename:draft.exportFilename) { result in
                file = nil
                if case .failure(let error) = result { transferError = error.localizedDescription }
            }
            .confirmationDialog("Macros are excluded.",isPresented:$confirmExport,titleVisibility:.visible) {
                Button("Export \(draft.name)") { prepareExport() }
                Button("Cancel",role:.cancel) {}
            }
            .alert("Keyboards",isPresented:Binding(get:{ !transferError.isEmpty },set:{ if !$0 { transferError = "" } })) {
                Button("OK") {}
            } message: { Text(verbatim:transferError) }
    }

    private var editor: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if vertical == .compact {
                    GeometryReader { bounds in
                        HStack(alignment:.top,spacing:12) {
                            if showControls {
                                ScrollView { controls }
                                    .frame(width:min(320,bounds.size.width * 0.42))
                                    .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:18))
                            }
                            keyboard
                                .frame(maxWidth:.infinity)
                                .clipShape(RoundedRectangle(cornerRadius:18,style:.continuous))
                                .frame(maxHeight:.infinity,alignment:showControls ? .top : .center)
                        }
                        .padding(.horizontal,6)
                        .padding(.vertical,4)
                    }
                } else {
                    ScrollView { controls }
                    keyboard
                }
            }
            .background(Color(uiColor:.systemBackground))
            .navigationTitle("Keyboards").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if vertical == .compact {
                    ToolbarItem(placement:.principal) {
                        Button {
                            showControls.toggle()
                        } label: {
                            HStack(spacing:8) {
                                Image(systemName:"slider.horizontal.3")
                                Text("Controls").font(.headline)
                                Image(systemName:showControls ? "chevron.up" : "chevron.down")
                                    .font(.caption.bold())
                            }.frame(minHeight:44)
                        }.accessibilityAddTraits(showControls ? .isSelected : [])
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasEdits { pendingAction = .close }
                        else { dismiss() }
                    }.tint(.primary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let tabKeyboard {
                            tabKeyboard.wrappedValue = boards.saveForTab(draft,selection:tabKeyboard.wrappedValue)
                        } else {
                            boards.save(draft)
                        }
                        dismiss()
                    }.tint(.primary)
                }
            }
            .sheet(item:$macro) { item in
                MacroEditor(item:item) { draft.saveMacro($0) }
            }
            .sheet(isPresented: $picking) {
                ShortcutList(items:draft.shortcuts) { draft.setShortcuts($0) }
            }
            .alert(duplicate ? "Duplicate keyboard" : "Rename keyboard", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    if duplicate { draft.id = UUID() }
                    draft.name = proposedName
                }.disabled(!Board.validName(proposedName))
            }
            .confirmationDialog("Delete \(draft.name)?", isPresented: $removing, titleVisibility: .visible) {
                Button("Delete keyboard", role: .destructive) {
                    boards.remove(draft)
                    dismiss()
                }
            }
            .confirmationDialog("Discard unsaved keyboard changes?", isPresented: Binding(
                get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }
            ), titleVisibility: .visible, presenting: pendingAction) { action in
                Button("Discard edits", role: .destructive) {
                    switch action {
                    case .close: dismiss()
                    case .switchTo(let item): draft = item
                    }
                }
                Button("Cancel", role:.cancel) {}
            }
        }
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-TypingPreview") { section = 3 }
            if ProcessInfo.processInfo.arguments.contains("-KeyDesign") {
                draft.colour = .ocean
                draft.split = true
                draft.widths = ["2.0":1.6]
                draft.alternates = ["2.0":"~"]
                tool = 1
                section = 1
                Task { try? await Task.sleep(for:.milliseconds(350)); mark = "2.0" }
            }
            #endif
        }
        .interactiveDismissDisabled(hasEdits)
        .onChange(of:tool) { mark = nil }
        .onChange(of: section) { mark = nil }
        .onChange(of: draft.id) { mark = nil; sample = "" }
    }

    var keyboard: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: section == 1 ? "arrow.left.arrow.right" : "chevron.right")
                    .foregroundStyle(palette.tint)
                Text(section == 1 ? sizing ? (selectedKey.map { String(localized:"Editing \($0.key)") } ?? String(localized:"Tap a key to edit")) : (selectedKey.map { tool == 2 ? String(localized:"Move") + " " + $0.key : String(localized:"Swap \($0.key) with…") } ?? String(localized:"Drag to reorder")) :
                        sample.isEmpty ? String(localized:"Try the keys here") : sample)
                    .font(draft.legendFont(15)).lineLimit(1).truncationMode(.head)
                    .foregroundStyle(sample.isEmpty ? palette.text.opacity(0.75) : palette.text)
                Spacer(minLength: 3)
                HStack(spacing:0) {
                    Button { step(false) } label: {
                        Image(systemName:"arrow.uturn.backward").frame(width:44,height:44).contentShape(Rectangle())
                    }.accessibilityLabel("Undo").disabled(!history.canUndo)
                        .keyboardShortcut("z",modifiers:.command)
                    Button { step(true) } label: {
                        Image(systemName:"arrow.uturn.forward").frame(width:44,height:44).contentShape(Rectangle())
                    }.accessibilityLabel("Redo").disabled(!history.canRedo)
                        .keyboardShortcut("z",modifiers:[.command,.shift])
                }
                Button { mark = nil; sample = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("Clear preview")
            }
            .imageScale(.medium)
            .font(.system(size:18))
            .padding(.leading,12).padding(.trailing,4).frame(height:44)
                .background(palette.paper,ignoresSafeAreaEdges:[])
            Keys(board: draft, palette: palette, swapMode: section == 1, sizing: sizing && section == 1, editingSymbols:editingSymbols && section == 1, marked: mark, pick: { key in
                if sizing {
                    mark = key
                    if vertical == .compact { showControls = true }
                    return
                }
                if let first = mark { rearrange(first,key) }
                else { mark = key }
            }, exchange: rearrange, send: { bytes in
                if bytes == [127] { if !sample.isEmpty { sample.removeLast() }; return }
                let display = bytes.map { byte -> [UInt8] in
                    byte < 32 ? [94, byte + 64] : [byte]
                }.joined()
                sample = String((sample + String(decoding: Array(display), as: UTF8.self)).suffix(90))
            })
        }
    }

    @ViewBuilder private var profiles: some View {
        HStack {
            Menu {
                ForEach(boards.items) { item in
                    Button {
                        guard item.id != draft.id else { return }
                        if hasEdits { pendingAction = .switchTo(item) }
                        else { draft = item }
                    } label: {
                        if draft.id == item.id { Label(item.name, systemImage: "checkmark") }
                        else { Text(item.name) }
                    }
                }
            } label: {
                HStack { Text(draft.name).font(.title3.bold()); Image(systemName: "chevron.down").font(.caption.bold()) }
            }
            Spacer()
            Menu {
                Button("Everyday",systemImage:"plus") {
                    var fresh = Board.everyday()
                    if boards.items.contains(where:{ $0.name == fresh.name }) {
                        fresh.name = boards.duplicateName(for:fresh)
                    }
                    if hasEdits { pendingAction = .switchTo(fresh) }
                    else { draft = fresh }
                }
                Button("Import",systemImage:"square.and.arrow.down") { importing = true }
                Button("Export \(draft.name)",systemImage:"square.and.arrow.up") {
                    if draft.macros?.isEmpty == false { confirmExport = true }
                    else { prepareExport() }
                }
                Divider()
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    duplicate = true; newName = boards.duplicateName(for:draft); naming = true
                }
                Button("Rename", systemImage: "pencil") { duplicate = false; newName = draft.name; naming = true }
                Button("Delete", systemImage: "trash", role: .destructive) { removing = true }
                    .disabled(boards.items.count == 1 || !boards.items.contains { $0.id == draft.id })
            } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width:44,height:44).contentShape(Rectangle()) }
            .accessibilityLabel("Manage keyboards")
        }
    }

    var controls: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            profiles
            Picker("Edit", selection: $section) {
                if vertical == .compact || typeSize.isAccessibilitySize {
                    Image(systemName:"paintpalette").accessibilityLabel("Style").tag(0)
                    Image(systemName:"keyboard").accessibilityLabel("Layout").tag(1)
                    Image(systemName:"hand.tap").accessibilityLabel("Typing").tag(3)
                    Image(systemName:"bolt").accessibilityLabel("Shortcuts").tag(2)
                } else {
                    Text("Style").tag(0)
                    Text("Layout").tag(1)
                    Text("Typing").tag(3)
                    Text("Shortcuts").tag(2)
                }
            }.pickerStyle(.segmented)
            switch section {
            case 0:
                swatches
                Picker("Keycaps", selection: $draft.finish) {
                    ForEach(KeyFinish.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                }.pickerStyle(.segmented)
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment:.leading))
                    : AnyLayout(HStackLayout())
                layout {
                    Text("Corners")
                    Slider(value: $draft.radius, in: 2...18, step: 1, onEditingChanged:{ history.dragging($0,draft:draft) }).accessibilityLabel("Corner radius")
                    .onDisappear { history.dragging(false,draft:draft) }
                    Text(String(Int(draft.radius))).monospacedDigit().fixedSize().frame(minWidth:26)
                }
                layout {
                    Text("Key height")
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Picker("Key height", selection: $draft.height) {
                        ForEach(KeyHeight.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }.labelsHidden()
                }
                DisclosureGroup("Custom colours") { colourControls }
                Toggle("Show alternate symbols", isOn: $draft.hints)
            case 3:
                typing
            case 1:
                HStack {
                    Text("Base layout")
                    Spacer()
                    Picker("Base layout", selection: Binding(get: { draft.layout }, set: { draft.changeLayout($0); mark = nil })) {
                        ForEach(KeyboardLayout.allCases) { Text($0.rawValue).tag($0) }
                    }.labelsHidden()
                }
                Picker("Layout",selection:$editingSymbols) {
                    Text("Letters").tag(false)
                    Text("Symbols").tag(true)
                }.pickerStyle(.segmented).onChange(of:editingSymbols) { mark = nil }
                Picker("Tool",selection:$tool) {
                    Text("Swap keys").tag(0)
                    Text("Move").tag(2)
                    Text("Edit key").tag(1)
                }.pickerStyle(.segmented)
                if sizing {
                    keyControls
                } else if editingSymbols {
                    Button("Reset key positions") {
                        draft.alternates = nil
                        mark = nil
                    }.disabled(draft.alternates?.isEmpty != false)
                } else {
                    if draft.showsModifierRow && draft.canArrangeArrows {
                        ArrowOrderMenu(board:$draft).onChange(of:draft.topRowOrder) { mark = nil }
                    }
                    Button("Reset key positions") {
                        draft.edit(.reset,at:"0.0")
                        mark = nil
                    }.disabled(draft.customGrid == nil && draft.swaps.isEmpty && draft.topRowOrder == nil)
                }
                Toggle("Split on wide screens",isOn:Binding(get:{ draft.split == true },set:{ draft.split = $0 }))
                Text("Split opens a central gap on wider keyboards, including iPad.").font(.footnote).foregroundStyle(.secondary)
            default:
                KeyboardRowControls(board:$draft)
                Divider()
                HStack {
                    Text("Macros").font(.headline)
                    Spacer()
                    Button("Add macro",systemImage:"plus") { macro = KeyMacro() }
                }
                ForEach(draft.macros ?? []) { entry in
                    HStack {
                        Button { macro = entry } label: {
                            Label(entry.name,systemImage:entry.enter ? "return" : "text.cursor")
                        }
                        Spacer()
                        Button("Delete",systemImage:"trash",role:.destructive) {
                            draft.removeMacro(entry.id)
                        }.labelStyle(.iconOnly)
                    }
                }
                Divider()
                Button("Choose and arrange keys", systemImage: "slider.horizontal.3") { picking = true }
                Text("Swipe along this row for more keys. A caret means Control, so ^C interrupts a command.")
                    .font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button("Shell") { draft.extra = true; draft.shortcuts = Board.chords }
                    Button("Navigation") { draft.extra = true; draft.shortcuts = Board.navigation }
                    Button("Symbols") { draft.extra = true; draft.shortcuts = Board.punctuation.map(String.init) }
                }.buttonStyle(.bordered).font(.footnote)
            }
        }.padding()
    }

    private var typing: some View {
        VStack(alignment:.leading,spacing:13) {
            Text("Key repeat").font(.headline)
            Picker("Repeat rate",selection:Binding(get:{ draft.repeatRate ?? 14 },set:{ draft.repeatRate = $0 })) {
                Text("Off").tag(0)
                Text("Slow").tag(7)
                Text("Normal").tag(14)
                Text("Fast").tag(26)
            }.pickerStyle(.segmented)
            Stepper("Delay   \(draft.repeatDelay ?? 400) ms",value:Binding(get:{ draft.repeatDelay ?? 400 },set:{ draft.repeatDelay = $0 }),in:200...800,step:50)
                .disabled(draft.repeatRate == 0)
            Text("Hold a character, arrow, Space or Delete to repeat. Swipe up for alternate symbols. Holding for alternates takes priority when enabled.").font(.footnote).foregroundStyle(.secondary)
            Divider()
            Toggle("Lock Ctrl and Alt on double-tap",isOn:Binding(get:{ draft.sticky != false },set:{ draft.sticky = $0 }))
            Text("Tap a locked modifier once to release it. Double-tap Shift for capitals.").font(.footnote).foregroundStyle(.secondary)
            Toggle("Slide on Space to move cursor",isOn:Binding(get:{ draft.glide != false },set:{ draft.glide = $0 }))
            Picker("Cursor speed",selection:Binding(get:{ draft.glideStep ?? 14 },set:{ draft.glideStep = $0 })) {
                Text("Precise").tag(22)
                Text("Standard").tag(14)
                Text("Quick").tag(8)
            }.pickerStyle(.segmented).disabled(draft.glide == false)
            Toggle("Key previews",isOn:Binding(get:{ draft.previews == true },set:{ draft.previews = $0 }))
            Toggle("Hold for alternate symbol",isOn:Binding(get:{ draft.hold == true },set:{ draft.hold = $0 }))
            Toggle("Haptic feedback",isOn:$draft.haptics)
        }
    }

    @ScaledMetric(relativeTo:.caption) private var swatchWidth: CGFloat = 74

    var swatches: some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:min(170, max(74,swatchWidth))),spacing:9)],spacing:10) {
            ForEach(KeyColour.allCases,id:\.self) { colour in
                let paint = KeyPaint(colour,terminal:palette)
                let current = draft.colour == colour && (draft.colours ?? [:]).isEmpty
                Button { draft.colour = colour; draft.colours = nil } label: {
                    VStack(spacing:5) {
                        HStack(spacing:4) {
                            Text(verbatim:"Aa").font(draft.legendFont(15,weight:.medium))
                                .foregroundStyle(paint.text)
                                .frame(maxWidth:.infinity,maxHeight:.infinity)
                                .background(paint.cap,in:RoundedRectangle(cornerRadius:5))
                            Image(systemName:"return").font(.system(size:12,weight:.semibold))
                                .foregroundStyle(paint.accentInk)
                                .frame(maxWidth:.infinity,maxHeight:.infinity)
                                .background(paint.highlight,in:RoundedRectangle(cornerRadius:5))
                        }.padding(7).frame(height:47)
                        .background(paint.base,in:RoundedRectangle(cornerRadius:11,style:.continuous))
                        .overlay(RoundedRectangle(cornerRadius:11,style:.continuous)
                            .strokeBorder(current ? palette.tint : .secondary.opacity(0.25),lineWidth:current ? 2 : 0.5))
                        Text(LocalizedStringKey(colour.rawValue))
                            .font(.caption.weight(current ? .bold : .medium))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
                    }
                }.buttonStyle(.plain)
                .accessibilityLabel(LocalizedStringKey(colour.rawValue))
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }
}

private struct ShortcutList: View {
    let original: [String]
    @State private var items: [String]
    let apply: ([String]) -> Void

    init(items:[String], apply:@escaping ([String]) -> Void) {
        original = items
        _items = State(initialValue:items)
        self.apply = apply
    }

    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Drag to reorder") {
                    ForEach(items,id: \.self) { key in Text(key).font(.body.monospaced()) }
                        .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { items.remove(atOffsets: $0) }
                }
                Section("Add keys") {
                    ForEach(Board.available.filter { !items.contains($0) },id: \.self) { key in
                        Button { items.append(key) } label: { Label(key,systemImage:"plus.circle") }
                    }
                }
            }.environment(\.editMode, .constant(.active))
            .navigationTitle("Shortcut row").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) { Button("Done") { apply(items); dismiss() } }
            }
        }.interactiveDismissDisabled(items != original)
    }
}

extension KeyboardEditor {
    private var selectedKey: (slot:String,key:String,row:Int,column:Int)? {
        guard let mark else { return nil }
        let parts = mark.split(separator:".").compactMap { Int($0) }
        let rows = draft.rows(symbols:editingSymbols,shift:false)
        guard parts.count == 2, rows.indices.contains(parts[0]), rows[parts[0]].indices.contains(parts[1]) else { return nil }
        return (mark,rows[parts[0]][parts[1]],parts[0],parts[1])
    }

    @ViewBuilder private var keyControls: some View {
        if let selected = selectedKey {
            let slot = selected.slot
            if !editingSymbols {
                let normal = Board.weight(selected.key)
                let width = Binding<Double>(get:{ draft.widths?[slot] ?? normal },set:{ value in
                    var widths = draft.widths ?? [:]
                    widths[slot] = value == normal ? nil : value
                    draft.widths = widths
                })
                HStack {
                    Text("Width")
                    Slider(value:width,in:0.8...Board.maximumWeight,step:0.1, onEditingChanged:{ history.dragging($0,draft:draft) }).accessibilityLabel("Key width")
                        .onDisappear { history.dragging(false,draft:draft) }
                    Text("\(width.wrappedValue,specifier:"%.1f")×").monospacedDigit()
                }
                HStack {
                    Menu {
                        keyChoices(at:slot,newRow:false)
                    } label: { Label("Add keys",systemImage:"plus") }
                    .disabled(draft.rows(symbols:false,shift:false)[selected.row].count >= Board.rowLimit)
                    Spacer()
                    Button(role:.destructive) {
                        draft.edit(.remove,at:slot)
                        mark = nil
                    } label: { Label("Remove selected key",systemImage:"minus.circle") }
                    .disabled(draft.rows(symbols:false,shift:false)[selected.row].count == 1)
                }
                rowControls(slot:slot,row:selected.row)
            }
            if Board.isPrintable(selected.key) {
                let alt = draft.alternate(row:selected.row,column:selected.column) ?? selected.key
                let symbols = Board.punctuation.map(String.init) + "1234567890".map(String.init) +
                    (draft.layout == .azerty ? "éèàçù".map(String.init) : [])
                if horizontal == .regular {
                    let paint = KeyPaint(draft,terminal:palette)
                    Text("Alternate symbol").font(.headline)
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:48,maximum:66))],spacing:8) {
                        ForEach(symbols,id:\.self) { value in
                            Button { setAlternate(value,slot:slot) } label: {
                                Text(value).font(draft.legendFont(22))
                                    .foregroundStyle(value == alt ? paint.accentInk : paint.text)
                                    .frame(maxWidth:.infinity,minHeight:44)
                                    .background(value == alt ? paint.highlight : paint.cap,in:RoundedRectangle(cornerRadius:10))
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(value == alt ? .isSelected : [])
                        }
                    }.padding(12).background(paint.base,in:RoundedRectangle(cornerRadius:18))
                } else {
                    Menu {
                        ForEach(symbols,id:\.self) { value in
                            Button { setAlternate(value,slot:slot) } label: {
                                if value == alt { Label(value,systemImage:"checkmark") }
                                else { Text(verbatim:value) }
                            }.accessibilityAddTraits(value == alt ? .isSelected : [])
                        }
                    } label: {
                        HStack { Text("Alternate symbol"); Spacer(); Text(alt).font(draft.legendFont(20)); Image(systemName:"chevron.up.chevron.down") }
                    }
                }
            }
            Button("Reset this key") {
                if !editingSymbols { draft.widths?[slot] = nil }
                draft.alternates?[slot] = nil
            }
        } else if editingSymbols {
            Text("Tap a key to edit").foregroundStyle(.secondary)
        } else {
            Text("Select a key below to adjust its width. Letters and numbers also have a flick-up symbol.").foregroundStyle(.secondary)
        }
    }
    private func rowControls(slot:String,row:Int) -> some View {
        HStack(spacing:16) {
            Menu {
                Menu("Add key") { keyChoices(at:slot,newRow:true) }
                ForEach(draft.layout.rows(symbols:false,shift:false),id:\.self) { keys in
                    Button { mark = draft.edit(.addRow(keys),at:slot) } label: {
                        Text(verbatim:keys.joined(separator:" "))
                    }
                }
                Button("Navigation") { mark = draft.edit(.addRow(Board.movement),at:slot) }
                Button { mark = draft.edit(.addRow(Board.functions),at:slot) } label: { Text(verbatim:"F1–F12") }
            } label: { Label("Add row",systemImage:"plus.rectangle") }
            .disabled(draft.rowCount >= Board.maximumRows)
            Spacer(minLength:0)
            ForEach([-1,1],id:\.self) { delta in
                Button {
                    mark = draft.edit(.moveRow(row+delta),at:slot)
                } label: {
                    Image(systemName:delta < 0 ? "arrow.up" : "arrow.down")
                        .frame(minWidth:32,minHeight:44).contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Move") + Text(verbatim:delta < 0 ? " ↑" : " ↓"))
                .disabled(!(0..<draft.rowCount).contains(row+delta))
            }
            Button(role:.destructive) { removingRow = true } label: {
                Label("Remove row",systemImage:"minus.rectangle")
            }
            .disabled(draft.rowCount == 1)
            .confirmationDialog("Remove row",isPresented:$removingRow,titleVisibility:.visible) {
                Button("Remove row",role:.destructive) { mark = draft.edit(.removeRow,at:slot) }
                Button("Cancel",role:.cancel) {}
            } message: {
                Text(verbatim:draft.rows(symbols:false,shift:false)[row].joined(separator:"  "))
            }
        }
    }

    @ViewBuilder private func keyChoices(at slot:String,newRow:Bool) -> some View {
        Menu("Controls") { additions(Board.controls,at:slot,newRow:newRow) }
        Menu("Symbols") { additions(Board.punctuation.map(String.init),at:slot,newRow:newRow) }
        Menu("Letters") { additions(Board.characters,at:slot,newRow:newRow) }
        Menu("Navigation") { additions(Board.navigation,at:slot,newRow:newRow) }
        Menu("Shortcuts") { additions(Board.chords,at:slot,newRow:newRow) }
    }

    private func additions(_ keys:[String],at slot:String,newRow:Bool) -> some View {
        ForEach(keys,id:\.self) { key in
            Button { mark = draft.edit(newRow ? .addRow([key]) : .add(key),at:slot) } label: { keyLabel(key) }
        }
    }
    private func setAlternate(_ value:String,slot:String) {
        var items = draft.alternates ?? [:]
        items[slot] = value
        draft.alternates = items
    }
    private var colourControls: some View {
        let paint = KeyPaint(draft,terminal:palette)
        let inks = ["Base":paint.base,"Letters":paint.cap,"Controls":paint.modifier,
                    "Accent":paint.highlight,"Text":paint.text,"Hints":paint.secondary]
        return VStack {
            ForEach(["Base","Letters","Controls","Accent","Text","Hints"],id:\.self) { role in
                ColorPicker(LocalizedStringKey(role),selection:Binding(get:{ inks[role] ?? .white },set:{ value in
                    var colours = draft.colours ?? [:]
                    colours[role] = value.rgbNumber
                    draft.colours = colours
                }),supportsOpacity:false)
            }
            Button("Restore palette") { draft.colours = nil }
        }
    }
}

private struct MacroEditor: View {
    let original: KeyMacro
    @State private var item: KeyMacro
    let save: (KeyMacro) -> Void
    init(item:KeyMacro, save:@escaping (KeyMacro) -> Void) {
        original = item
        _item = State(initialValue:item)
        self.save = save
    }
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Key label",text:$item.name)
                    LiteralField(text:$item.text,placeholder:"git status",label:"Macro text")
                    Toggle("Variables",isOn:Binding(get:{ item.prompts == true },set:{ item.prompts = $0 ? true : nil }))
                    if item.prompts == true {
                        Text(verbatim:item.variables.isEmpty ? "echo {{name}}" :
                            item.variables.map { "{{" + $0 + "}}" }.joined(separator:"  "))
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Toggle("Send Return",isOn:$item.enter)
                } footer: {
                    Text("Use a label up to 16 characters and one line up to 2,048 bytes. Macros are saved in local preferences. Never include passwords or secrets.")
                }
                Text(item.enter ? "Moth asks before sending the text and Return." : "Tap to insert the text at the cursor.")
            }.navigationTitle("Keyboard macro").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Done") { save(item); dismiss() }.disabled(!item.valid)
                }
            }
        }.interactiveDismissDisabled(item != original)
    }
}

extension View {
    @ViewBuilder func keyboardDesigner<Editor: View>(presented: Binding<Bool>, @ViewBuilder editor: @escaping () -> Editor) -> some View {
        // Keep the draft and preview in one presentation across display changes.
        fullScreenCover(isPresented:presented,content:editor)
    }
}
