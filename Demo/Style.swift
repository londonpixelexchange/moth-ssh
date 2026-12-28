import SwiftUI
import SwiftTerm

extension UIColor {
    convenience init(rgb: Int) {
        self.init(red: CGFloat(rgb >> 16 & 255) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

struct Palette: Decodable, Identifiable {
    let id, title: String
    let foreground, background, accent: Int
    let light: Bool
    let ansi: [Int]

    static let all: [Palette] = {
        guard let url = Bundle.main.url(forResource: "Themes", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([Palette].self, from: data),
              !items.isEmpty, items.allSatisfy({ $0.ansi.count == 16 })
        else { preconditionFailure("Missing terminal palettes") }
        return items
    }()

    static func named(_ id: String, dark: Bool) -> Palette {
        let name = id == "system" ? (dark ? "moth-dark" : "moth-light") : id
        return all.first { $0.id == name } ?? all[0]
    }
    var paper: SwiftUI.Color { SwiftUI.Color(UIColor(rgb: background)) }
    var text: SwiftUI.Color { SwiftUI.Color(UIColor(rgb: foreground)) }
    var tint: SwiftUI.Color { SwiftUI.Color(UIColor(rgb: accent)) }
    var keys: SwiftUI.Color { text.opacity(light ? 0.09 : 0.16) }

    func apply(_ terminal: TerminalView) {
        terminal.nativeBackgroundColor = UIColor(rgb: background)
        terminal.backgroundColor = UIColor(rgb: background)
        terminal.layer.backgroundColor = UIColor(rgb: background).cgColor
        terminal.nativeForegroundColor = UIColor(rgb: foreground)
        terminal.caretColor = UIColor(rgb: accent)
        terminal.selectedTextBackgroundColor = UIColor(rgb: accent).withAlphaComponent(0.32)
        terminal.keyboardAppearance = light ? .light : .dark
        terminal.installColors(ansi.map { n in
            SwiftTerm.Color(red: UInt16(n >> 16 & 255) * 257, green: UInt16(n >> 8 & 255) * 257,
                            blue: UInt16(n & 255) * 257)
        })
    }
}

enum Cursor: String, CaseIterable {
    case block = "Block", bar = "Bar", underline = "Underline"
    func style(blink: Bool) -> CursorStyle {
        switch self {
        case .block: return blink ? .blinkBlock : .steadyBlock
        case .bar: return blink ? .blinkBar : .steadyBar
        case .underline: return blink ? .blinkUnderline : .steadyUnderline
        }
    }
}

struct Preferences: View {
    @AppStorage(ScrollbackLimit.key) private var scrollback = ScrollbackLimit.standard
    @State private var editingBoard = false
    @AppStorage("privacy.hideSwitcher") private var hideSwitcher = false
    @AppStorage("session.keepEnded") private var keepEnded = false
    @AppStorage("session.restore") private var restore = true
    @Environment(\.dismiss) var dismiss
    @AppStorage("appearance.palette") var selected = "moth-dark"
    @AppStorage("appearance.size") var size = 14
    @AppStorage("terminal.family") var family = TerminalFamily.wumpus
    @AppStorage("appearance.cursor") var cursor = Cursor.block
    @EnvironmentObject var boards: Boards
    @AppStorage("terminal.defaultPolicy") var policy = 0
    @State private var filter = 0
    var tabTheme: Binding<String>? = nil
    var tabKeyboard: Binding<UUID?>? = nil
    private static let privacyPolicy: String = {
        guard let url = Bundle.main.url(forResource:"Privacy",withExtension:"txt"),
              let text = try? String(contentsOf:url,encoding:.utf8) else {
            return "https://getmoth.dev/ssh/privacy/"
        }
        return text
    }()
    private var themeSelection: Binding<String> { tabTheme ?? $selected }
    let palette: Palette
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    preview
                    NavigationLink {
                        ScrollView {
                            Text(verbatim:Self.privacyPolicy)
                                .frame(maxWidth:650,alignment:.leading)
                                .textSelection(.enabled)
                                .padding()
                        }
                        .navigationTitle("Privacy policy")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label("Privacy policy",systemImage:"hand.raised")
                            .frame(minHeight:44)
                    }
                    NavigationLink {
                        AppIconPicker()
                    } label: {
                        Label("App icon",systemImage:"app.dashed")
                    }
                    NavigationLink {
                        BellSettings()
                    } label: {
                        Label("Bell",systemImage:"bell")
                    }
                    controls
                    NavigationLink {
                        SoftwareNotices()
                    } label: {
                        Label("Software licences",systemImage:"doc.text")
                    }
                    Toggle("Restore tabs on launch",isOn:$restore)
                    Text("Reopen connection details without passwords, terminal output or initial commands. Sign in again to resume.").font(.footnote)
                    Toggle("Keep tabs open after shell exit",isOn:$keepEnded)
                    Toggle("Hide content in the app switcher",isOn:$hideSwitcher)
                    Text("Themes").font(.title2.bold())
                    Picker("Appearance", selection: $filter) {
                        Text("All").tag(0)
                        Text("Dark").tag(1)
                        Text("Light").tag(2)
                    }.pickerStyle(.segmented)
                    if tabTheme != nil {
                        themeOption("Default", id:"")
                    }
                    themeOption("Follow system appearance", id:"system")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155))], spacing: 12) {
                        ForEach(Palette.all.filter { filter == 0 || $0.light == (filter == 2) }) { item in
                            Button { themeSelection.wrappedValue = item.id } label: { tile(item) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim:item.title))
                                .accessibilityAddTraits(themeSelection.wrappedValue == item.id ? .isSelected : [])
                        }
                    }
                }.padding()
            }
            .background(palette.paper.ignoresSafeArea())
            .foregroundStyle(palette.text)
            .tint(palette.tint)
            .navigationTitle("Appearance & input").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.tint(.primary) }
        }
    }

    private func themeOption(_ name: LocalizedStringKey, id: String) -> some View {
        let current = themeSelection.wrappedValue == id
        return Button { themeSelection.wrappedValue = id } label: {
            Label(name,systemImage:current ? "checkmark.circle.fill" : "circle")
                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
        }.accessibilityAddTraits(current ? .isSelected : [])
    }
    var preview: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(family.rawValue).font(.caption.weight(.medium)).foregroundStyle(palette.tint)
            Text("$ git status --short").foregroundStyle(palette.text)
            Text(" M  Sources/Main.swift").foregroundStyle(SwiftUI.Color(UIColor(rgb: palette.ansi[3])))
            Text(" A  Tests/Input.swift").foregroundStyle(SwiftUI.Color(UIColor(rgb: palette.ansi[2])))
        }.font(family.preview(CGFloat(size)))
            .lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity, alignment: .leading)
            .padding().background(palette.paper, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(palette.text.opacity(0.2)))
    }

    private func settingRow<Value: View>(_ title: Text, @ViewBuilder value: () -> Value) -> some View {
        ViewThatFits(in:.horizontal) {
            HStack {
                title.fixedSize(horizontal:true,vertical:false)
                Spacer()
                value().fixedSize(horizontal:true,vertical:false)
            }
            VStack(alignment:.leading,spacing:6) {
                title
                value()
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal:false,vertical:true)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
    }

    var controls: some View {
        VStack(spacing: 9) {
            NavigationLink {
                TerminalFontPicker(palette:palette)
            } label: {
                HStack {
                    settingRow(Text("Terminal font")) { Text(verbatim:family.rawValue) }
                    Image(systemName:"chevron.right").accessibilityHidden(true)
                }
            }
            Divider()
            Stepper("Font size   \(size) pt", value: $size, in: 10...26)
            Divider()
            LabeledContent("Scrollback lines") {
                Picker("Scrollback lines",selection:Binding(
                    get:{ ScrollbackLimit.validated(scrollback) },
                    set:{ scrollback = $0 }
                )) {
                    ForEach(ScrollbackLimit.choices,id:\.self) { lines in
                        if lines == 0 { Text("Off").tag(lines) }
                        else if lines == ScrollbackLimit.unlimited { Text("Unlimited").tag(lines) }
                        else { Text(lines,format:.number).tag(lines) }
                    }
                }.labelsHidden().pickerStyle(.menu)
            }
            Divider()
            NavigationLink {
                CursorEditor(palette:palette)
            } label: {
                HStack {
                    settingRow(Text("Cursor")) { Text(LocalizedStringKey(cursor.rawValue)) }
                    Image(systemName:"chevron.right").accessibilityHidden(true)
                }
            }
            Divider()
            if let tabKeyboard {
                LabeledContent("Keyboard") {
                    Picker("Keyboard",selection:tabKeyboard) {
                        Text("Default").tag(UUID?.none)
                        ForEach(boards.items) { item in Text(verbatim:item.name).tag(Optional(item.id)) }
                    }.pickerStyle(.menu).labelsHidden()
                }
            }
            Button(LocalizedStringKey(tabKeyboard == nil ? "Keyboards" : "Customise keyboard")) {
                editingBoard = true
            }.keyboardDesigner(presented:$editingBoard) {
                KeyboardEditor(draft:boards.profile(for:tabKeyboard?.wrappedValue),palette:palette,tabKeyboard:tabKeyboard)
            }
            Divider()
            settingRow(Text("New connections")) {
                Picker("Default security", selection: $policy) {
                    Text("Automatic").tag(0)
                    Text("PQ exchange").tag(1)
                    Text("PQ authentication").tag(2)
                }.labelsHidden()
            }
        }.padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
    }

    func tile(_ p: Palette) -> some View {
        let current = themeSelection.wrappedValue == p.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(p.title).lineLimit(1).minimumScaleFactor(0.6).font(.subheadline.bold())
                Spacer(minLength: 2)
                if current { Image(systemName: "checkmark.circle.fill").foregroundStyle(p.tint) }
            }
            Text("$ ls -la").font(family.preview(14)).foregroundStyle(p.tint)
            HStack(spacing: 3) {
                ForEach(1...7, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3).fill(SwiftUI.Color(UIColor(rgb: p.ansi[i]))).frame(height: 12)
                }
            }
        }.padding(12).foregroundStyle(p.text).background(p.paper, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(current ? p.tint : p.text.opacity(0.18), lineWidth: current ? 2 : 1))
    }
}

extension CursorPaint {
    func apply(_ view: TerminalView, shape: Cursor, animate: Bool, palette: Palette) {
        let colours = stops.map { UIColor(rgb:$0) }
        view.caretColor = colours.first ?? UIColor(rgb:palette.accent)
        view.caretTextColor = UIColor(rgb:palette.background)
        view.configureCaret(animation:animate ? mode.lowercased() : "noblink",period:period,
                            radius:shape == .block ? radius : 0,thickness:thickness,colors:colours,angle:angle)
    }
}

struct CursorDemo: UIViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("terminal.family") var family = TerminalFamily.wumpus
    let palette: Palette
    let paint: CursorPaint
    let shape: Cursor
    let blink: Bool
    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame:CGRect(x:0,y:0,width:340,height:84))
        view.isUserInteractionEnabled = false
        view.caretViewTracksFocus = false
        TerminalFonts.apply(to:view,size:25,family:family)
        palette.apply(view)
        view.feed(text:" $ ls -la ")
        return view
    }
    func updateUIView(_ view:TerminalView,context:Context) {
        paint.apply(view,shape:shape,animate:blink && !reduceMotion,palette:palette)
        view.getTerminal().setCursorStyle(shape.style(blink:blink))
    }
}

struct CursorEditor: View {
    let palette: Palette
    @AppStorage("appearance.cursor") var cursor = Cursor.block
    @AppStorage("appearance.blink") var blink = true
    @AppStorage("cursor.paint") var data = Data()
    @State private var paint = CursorPaint()
    var body: some View {
        VStack(spacing:0) {
            CursorDemo(palette:palette,paint:paint,shape:cursor,blink:blink)
                .frame(height:68).clipShape(RoundedRectangle(cornerRadius:12)).padding(.horizontal)
            Form {
                Section("Shape") {
                    Picker("Shape",selection:$cursor) {
                        ForEach(Cursor.allCases,id:\.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }.pickerStyle(.segmented)
                    if cursor == .block {
                        Stepper("Corners   \(paint.radius,specifier:"%.2f") pt",value:$paint.radius,in:0...16,step:0.25)
                    } else {
                        Stepper("Thickness   \(paint.thickness,specifier:"%.2f") pt",value:$paint.thickness,in:0.5...8,step:0.25)
                    }
                }
                Section("Animation") {
                    Picker("Animation",selection:Binding(get:{ blink ? paint.mode : "Steady" }, set:{
                        blink = $0 != "Steady"
                        if blink { paint.mode = $0 }
                    })) {
                        ForEach(["Breathe","Blink","Steady"],id:\.self) { Text(LocalizedStringKey($0)) }
                    }.pickerStyle(.segmented)
                    if blink {
                        Stepper("Cycle   \(paint.period,specifier:"%.1f") s",value:$paint.period,in:0.2...5,step:0.1)
                    }
                }
                Section("Colour") {
                    Picker("Paint",selection:Binding(get:{ paint.kind },set:{ count in
                        paint.select(count,accent:palette.accent,secondary:palette.ansi[6])
                    })) {
                        Text("Theme").tag(0)
                        Text("Solid").tag(1)
                        Text("Gradient").tag(2)
                    }.pickerStyle(.segmented)
                    ForEach(paint.stops.indices,id:\.self) { i in
                        ColorPicker("Colour \(i+1)",selection:Binding(get:{
                            SwiftUI.Color(UIColor(rgb:paint.stops.indices.contains(i) ? paint.stops[i] : palette.accent))
                        },set:{ if paint.stops.indices.contains(i) { paint.stops[i] = $0.rgbNumber } }),supportsOpacity:false)
                    }
                    if paint.stops.count >= 2 {
                        Stepper("Stops   \(paint.stops.count)",onIncrement:{
                            if paint.stops.count < 6 { paint.stops.append(palette.ansi[paint.stops.count]) }
                        },onDecrement:{ if paint.stops.count > 2 { paint.stops.removeLast() } })
                        HStack {
                            Text("Angle   \(Int(paint.angle))°")
                            Slider(value:$paint.angle,in:0...360,step:1)
                        }
                    }
                }
                Button("Reset cursor") { paint = CursorPaint(); blink = true; cursor = .block }
            }
        }.onAppear { paint = CursorPaint.read(data) }
            .onChange(of:paint) { if let saved = try? JSONEncoder().encode(paint) { data = saved } }
            .navigationTitle("Cursor").navigationBarTitleDisplayMode(.inline)
    }
}

struct TerminalFontPicker: View {
    let palette: Palette
    @AppStorage("terminal.family") var selected = TerminalFamily.wumpus
    private let notices = ["JetBrainsMono-LICENSE","IBM-Plex-Mono-LICENSE","Monaspace-LICENSE"]
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:9) {
                ForEach(TerminalFamily.allCases,id:\.self) { family in
                    let active = selected == family
                    Button { selected = family } label: {
                        VStack(alignment:.leading,spacing:6) {
                            HStack {
                                Text(family.rawValue).font(.subheadline.weight(.semibold))
                                Spacer()
                                if active { Image(systemName:"checkmark.circle.fill") }
                            }.foregroundStyle(active ? palette.tint : palette.text.opacity(0.8))
                            Text("$ ssh dev@host  0O 1Il  {a_b}")
                                .font(family.preview(17)).lineLimit(1).minimumScaleFactor(0.65)
                                .foregroundStyle(palette.text)
                        }.padding(.horizontal,14).padding(.vertical,11)
                            .background(active ? palette.tint.opacity(0.12) : palette.text.opacity(0.06),in:RoundedRectangle(cornerRadius:15))
                            .overlay(RoundedRectangle(cornerRadius:15).stroke(active ? palette.tint : .clear,lineWidth:1.5))
                    }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                }
                NavigationLink {
                    List {
                        ForEach(notices,id:\.self) { file in
                            if let url = Bundle.main.url(forResource:file,withExtension:"txt",subdirectory:"Fonts"),
                               let notice = try? String(contentsOf:url,encoding:.utf8) {
                                Section(file.replacingOccurrences(of:"-LICENSE",with:"")) {
                                    Text(verbatim:notice).font(.footnote).textSelection(.enabled)
                                }
                            }
                        }
                    }.navigationTitle("Font licences")
                } label: {
                    Label("Open Font Licences",systemImage:"doc.text").font(.footnote).padding(.vertical,10)
                }
            }.padding()
        }.background(palette.paper.ignoresSafeArea()).tint(palette.tint)
            .navigationTitle("Terminal font").navigationBarTitleDisplayMode(.inline)
    }
}

private struct SoftwareNotices: View {
    struct Notice: Decodable {
        let components: String
        let text: String
    }
    @State private var entries: [Notice] = []
    var body: some View {
        List(entries.indices,id:\.self) { index in
            let item = entries[index]
            NavigationLink {
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        Text(verbatim:item.components).font(.headline)
                        Text(verbatim:item.text).font(.footnote).textSelection(.enabled)
                    }.frame(maxWidth:.infinity,alignment:.leading).padding()
                }
            } label: {
                Text(verbatim:item.components).lineLimit(3)
            }
        }
        .navigationTitle("Software licences")
        .task {
            guard entries.isEmpty, let url = Bundle.main.url(forResource:"SoftwareNotices",withExtension:"json"),
                  let bytes = try? Data(contentsOf:url) else { return }
            entries = (try? JSONDecoder().decode([Notice].self,from:bytes)) ?? []
        }
    }
}

private struct AppIconPicker: View {
    private enum Icon: String, CaseIterable {
        case original = "Moth", frost = "MothFrost", midnight = "MothMidnight"
        case indigo = "MothIndigo", copper = "MothCopper", forest = "MothForest"
        case plum = "MothPlum", ocean = "MothOcean"

        case coral = "MothCoral"
        case amber = "MothAmber"
        case leaf = "MothLeaf"
        case lagoon = "MothLagoon"
        case violet = "MothViolet"
        case rose = "MothRose"
        case cloud = "MothCloud", cloudLight = "MothCloudLight"
        case moss = "MothMoss", mossLight = "MothMossLight"
        case sky = "MothSky", skyLight = "MothSkyLight"
        case orchid = "MothOrchid", orchidLight = "MothOrchidLight"

        var artwork: String {
            switch self {
            case .original: "moth-night"
            case .frost: "moth-frost"
            default: "moth-mono"
            }
        }
        static let previews: [String:UIImage] = {
            var images = [String:UIImage]()
            for variant in allCases where images[variant.artwork] == nil {
                guard let url = Bundle.main.url(forResource:variant.artwork,withExtension:"png"),
                      let image = UIImage(contentsOfFile:url.path) else { continue }
                images[variant.artwork] = image.preparingThumbnail(of:CGSize(width:180,height:180)) ?? image
            }
            return images
        }()
        private func color(_ rgb:Int) -> SwiftUI.Color {
            SwiftUI.Color(red:Double(rgb >> 16)/255,green:Double((rgb >> 8) & 255)/255,blue:Double(rgb & 255)/255)
        }
        var ink: LinearGradient? {
            let stops: [Int] = switch self {
            case .coral: [0xFF6356]
            case .amber: [0xFFB337]
            case .leaf: [0x91EF52]
            case .lagoon: [0x2DE7CC]
            case .violet: [0x9554FF]
            case .rose: [0xFF4FA6]
            case .orchidLight: [0xDA1969, 0x5224C0]
            case .skyLight: [0x00A492, 0x3032CD]
            case .mossLight: [0xAD7600, 0x007C51]
            case .cloudLight: [0xD92B48, 0x007DA4]
            case .cloud: [0xFF6064, 0x67EAFF]
            case .moss: [0xFFEF47, 0x00BB89]
            case .sky: [0x32FFCC, 0x2842FF]
            case .orchid: [0xFF479B, 0x693AFF]
            default: []
            }
            return stops.isEmpty ? nil : LinearGradient(colors:stops.map(color),startPoint:UnitPoint(x:0.5,y:0.22),endPoint:UnitPoint(x:0.5,y:0.75))
        }
        var paper: LinearGradient {
            let stops: [Int] = switch self {
            case .original, .frost: [0x1D1B19]
            case .midnight: [0x090B17]
            case .indigo: [0x473890]
            case .copper: [0x984426]
            case .forest: [0x15483E]
            case .plum: [0x6D2A53]
            case .ocean: [0x175E86]
            case .cloud: [0x19191B]
            case .cloudLight: [0xF7F5F2]
            case .moss: [0x19191B]
            case .mossLight: [0xF7F5F2]
            case .sky: [0x19191B]
            case .skyLight: [0xF7F5F2]
            case .orchid: [0x19191B]
            case .orchidLight: [0xF7F5F2]
            case .coral: [0x392225, 0x251E20, 0x19191B]
            case .amber: [0x362B1D, 0x25221D, 0x19191B]
            case .leaf: [0x233523, 0x1E251D, 0x19191B]
            case .lagoon: [0x17363B, 0x182529, 0x19191B]
            case .violet: [0x292139, 0x211E28, 0x19191B]
            case .rose: [0x382033, 0x271C24, 0x19191B]
            }
            return LinearGradient(colors:stops.map(color),startPoint:.top,endPoint:.bottom)
        }
        var alternate: String? { self == .original ? nil : rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .original: "Default"
            case .frost: "Frost"
            case .midnight: "Midnight"
            case .indigo: "Indigo"
            case .copper: "Copper"
            case .forest: "Forest"
            case .plum: "Plum"
            case .ocean: "Ocean"
            case .coral: "Coral"
            case .amber: "Amber"
            case .leaf: "Leaf"
            case .lagoon: "Lagoon"
            case .violet: "Violet"
            case .rose: "Rose"
            case .cloud, .cloudLight: "Cloud"
            case .moss, .mossLight: "Moss"
            case .sky, .skyLight: "Sky"
            case .orchid, .orchidLight: "Orchid"
            }
        }
    }

    @State private var presses = LogoPresses()
    @State private var flight = false
    @State private var selected = UIApplication.shared.alternateIconName
    @State private var changing = false
    @State private var failed = false

    var body: some View {
        List(Icon.allCases,id:\.self) { icon in
            Button { choose(icon) } label: {
                HStack(spacing:16) {
                    Image(uiImage:Icon.previews[icon.artwork] ?? UIImage())
                        .renderingMode(icon.ink == nil ? .original : .template)
                        .resizable().foregroundStyle(icon.ink ?? LinearGradient(colors:[SwiftUI.Color.white],startPoint:.top,endPoint:.bottom)).frame(width:52,height:52).background(icon.paper)
                        .clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
                        .accessibilityHidden(true)
                    Text(icon.title).foregroundStyle(.primary)
                    if icon.rawValue.hasSuffix("Light") { Text("Light").foregroundStyle(.secondary) }
                    Spacer()
                    if icon.alternate == selected {
                        Image(systemName:"checkmark").font(.body.bold()).foregroundStyle(.tint)
                    }
                }.padding(.vertical,4).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityAddTraits(icon.alternate == selected ? .isSelected : [])
            .disabled(changing || !UIApplication.shared.supportsAlternateIcons)
        }
        .navigationTitle("App icon")
        .fullScreenCover(isPresented:$flight) {
            if let logo = Icon.previews["moth-mono"] {
                NightFlight(logo:logo)
            } else {
                SwiftUI.Color.black.onAppear { flight = false }
            }
        }
        .alert("Could not change the app icon. Try again.",isPresented:$failed) {
            Button("OK") {}
        }
    }

    private func choose(_ icon:Icon) {
        guard !changing else { return }
        if selected == icon.alternate {
            if presses.tap(at:ProcessInfo.processInfo.systemUptime) { flight = true }
            return
        }
        presses = LogoPresses()
        changing = true
        Task { @MainActor in
            defer { changing = false }
            do {
                try await UIApplication.shared.setAlternateIconName(icon.alternate)
                selected = UIApplication.shared.alternateIconName
            } catch { failed = true }
        }
    }
}


private struct NightFlight:View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var start = ProcessInfo.processInfo.systemUptime
    @GestureState private var light:CGPoint?
    private let particles:[Spark]
    private static let glyphs = Array(".:-+*#%MWx/\\|01{}[]<>")
    private struct Spark {
        let x,y,angle,radius,delay,depth,speed:Double
        let glyph:Int
    }

    init(logo:UIImage) {
        // Read the bundled transparent logo once, retaining its texture as glyph intensity.
        let n = 54
        var pixels = [UInt8](repeating:0,count:n*n*4)
        pixels.withUnsafeMutableBytes { bytes in
            guard let image = logo.cgImage,
                  let context = CGContext(data:bytes.baseAddress,width:n,height:n,bitsPerComponent:8,
                    bytesPerRow:n*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.interpolationQuality = .high
            context.draw(image,in:CGRect(x:0,y:0,width:n,height:n))
        }
        let mask = (0..<(n*n)).map { pixels[4*$0+3] }
        particles = mask.indices.compactMap { i -> Spark? in
            guard mask[i] > 12 else { return nil }
            let x = Double(i%n)/Double(n-1)-0.5
            let y = Double(i/n)/Double(n-1)-0.5
            let seed = Double((i*7919)%1009)/1009
            return Spark(x:x,y:y,angle:Double(i)*2.39996,radius:0.09+0.72*seed,
                         delay:y*0.65+seed,depth:Double(mask[i])/255,
                         speed:0.72+Double((i*233)%103)/73,glyph:i%Self.glyphs.count)
        }
    }

    var body:some View {
        ZStack(alignment:.topTrailing) {
            TimelineView(.animation(minimumInterval:1/40.0,paused:reduced)) { _ in
                let elapsed = ProcessInfo.processInfo.systemUptime-start
                Canvas { context,size in
                    draw(&context,size:size,time:reduced ? 0 : elapsed)
                }
            }
            .background(SwiftUI.Color(red:0.025,green:0.024,blue:0.04))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).updating($light) { drag,point,_ in point = drag.location })
            .ignoresSafeArea()
            .accessibilityLabel(Text(verbatim:"Moth"))
            Button { dismiss() } label: {
                Image(systemName:"xmark").frame(width:44,height:44).foregroundStyle(.white.opacity(0.7))
            }.accessibilityLabel("Close").padding(12)
        }
        .onChange(of:phase) { if phase == .background { dismiss() } }
        .task {
            do { try await Task.sleep(for:.seconds(reduced ? 5 : 12)) } catch { return }
            dismiss()
        }
    }

    private func draw(_ context:inout GraphicsContext,size:CGSize,time:Double) {
        let side = min(size.width,size.height)
        let centre = CGPoint(x:size.width/2,y:size.height/2)
        let lamp = reduced ? centre : light ?? CGPoint(x:centre.x+side*0.17*sin(time*1.6),y:centre.y+side*0.27*cos(time*1.2))
        func ease(_ t:Double) -> Double {
            let u = min(1,max(0,t))
            return u*u*(3-2*u)
        }
        let glow = ease((time-1)/2)*(1-ease((time-8)/2))
        let gold = SwiftUI.Color(red:1,green:0.81,blue:0.55)
        context.fill(Path(CGRect(origin:.zero,size:size)),with:.radialGradient(
            Gradient(colors:[gold.opacity(glow*0.34),SwiftUI.Color.indigo.opacity(0.12),.clear]),
            center:lamp,startRadius:0,endRadius:side*0.8))
        let letters = Self.glyphs.map { character in
            context.resolve(Text(verbatim:String(character)).font(.system(size:side/44,weight:.medium,design:.monospaced)))
        }
        for p in particles {
            let flight = ease((time-1.25-p.delay)/2.2)*(1-ease((time-7.2-p.delay)/2.3))
            let a = p.angle+time*p.speed+0.24*sin(4*time+p.angle)
            let r = side*p.radius*(0.86+0.14*sin(time*3+p.angle))
            let flutter = reduced ? 1 : 1-0.13*pow(sin(time*3.6+p.y),2)
            let x = (centre.x+side*p.x*1.22*flutter)*(1-flight)+(lamp.x+r*cos(a))*flight
            let y = (centre.y+side*p.y*1.22)*(1-flight)+(lamp.y+r*sin(a)*1.2)*flight
            var glyph = letters[p.glyph]
            let ink = p.radius < 0.38 ? gold : SwiftUI.Color(red:0.75,green:0.77,blue:1)
            glyph.shading = .color(ink.opacity((0.3+0.7*p.depth)*(1-flight*0.32)))
            context.draw(glyph,at:CGPoint(x:x,y:y))
        }
    }
}
