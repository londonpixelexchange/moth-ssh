import SwiftUI
import ImageIO

extension ServerBadge {
    var ink: Color? { foreground.map { Color(UIColor(rgb:$0)) } }
    var paper: Color? { background.map { Color(UIColor(rgb:$0)) } }
    static let types = [
        ("Linux","\u{f17c}"), ("Debian","\u{f306}"),
        ("Server","server.rack"), ("Cloud","cloud.fill"),
        ("Storage","externaldrive.fill"), ("Router","wifi.router.fill"), ("Database","cylinder.fill"), ("VM","cpu"),
        ("Laptop","laptopcomputer"), ("Desktop","desktopcomputer"), ("Web","globe"), ("Git","\u{f1d3}")
    ]
    static let colours: [(String,Color)] = [
        ("Sky",Color(red:0.18,green:0.58,blue:1)), ("Indigo",.indigo), ("Violet",.purple), ("Rose",.pink),
        ("Coral",.red), ("Amber",.orange), ("Leaf",.green), ("Lagoon",.teal), ("Slate",.gray)
    ]
    static let schemes = [
        (0xFFBF38,0xF05D23), (0xFF557C,0xA8004A),
        (0x9899FF,0x4F42CF), (0x51C4FF,0x535AF2),
        (0x5ADCAF,0x007066), (0xA5D942,0x1E863C), (0xDE81FF,0x8131D0), (0xFFAB48,0xD73E55),
        (0x7F9DFF,0x3C478A), (0x34C5CB,0x096088), (0x48DEC0,0x2753C6), (0xFF8759,0xCC293E)
    ]
    // Keep older profiles and backups intact while rendering retired badges.
    var displayType: String {
        switch type {
        case "Windows", "macOS": "Desktop"
        case "Ubuntu", "Fedora", "Arch", "FreeBSD": "Server"
        case "Docker": "Cloud"
        case "Pi": "VM"
        default: type
        }
    }
    var scheme: (Int,Int) {
        guard let index = Self.types.firstIndex(where: { $0.0 == displayType }) else {
            // Preserve the default blue gradient of custom images and symbols.
            return (0x50D7FF,0x2454EE)
        }
        return Self.schemes[index]
    }
    var tint: Color { Self.colours.indices.contains(colour) ? Self.colours[colour].1 : Color(UIColor(rgb:scheme.0)) }
    var defaultInk: Color {
        if let ink { return ink }
        if variant != 0 { return tint }
        return clear == true ? .primary : .white
    }
    var deep: Color { colour < 0 ? Color(UIColor(rgb:scheme.1)) : tint }

}

struct BadgeView: View {
    var badge: ServerBadge
    var size: CGFloat = 42
    var shortcutInitial: String? = nil
    var body: some View {
        let tint = badge.paper ?? badge.tint
        let mode = badge.variant
        let symbol = badge.type == "Symbol" ? (Symbols.approved(badge.symbol) ?? "server.rack") : ServerBadge.types.first { $0.0 == badge.displayType }?.1 ?? "server.rack"
        ZStack {
            if badge.type == "Custom", let data = badge.image, let photo = UIImage(data: data) {
                Image(uiImage: photo).resizable().scaledToFill()
                if mode == 2 { tint.opacity(0.6).blendMode(.color) }
            } else {
                if badge.clear == true { Color.clear }
                else if let paper = badge.paper { paper }
                else if mode == 0 { LinearGradient(colors:[tint,badge.deep],startPoint:.topLeading,endPoint:.bottomTrailing) }
                else { tint.opacity(mode == 1 ? 0.2 : 0.08) }
                Group {
                    if let shortcutInitial {
                        Text(verbatim:shortcutInitial).font(.system(size:size * 0.58,weight:.bold,design:.rounded))
                            .lineLimit(1).minimumScaleFactor(0.4)
                    } else if badge.type != "Symbol", symbol.count == 1 {
                        Text(symbol).font(.custom(TerminalFonts.symbolName, size: size * 0.65))
                    } else {
                        Image(systemName:symbol).resizable().scaledToFit().frame(width:size * 0.56,height:size * 0.56)
                    }
                }.foregroundStyle(badge.defaultInk)
            }
        }
        .frame(width: size,height: size)
        .compositingGroup()
        .clipShape(shape)
        .overlay(shape.strokeBorder(badge.clear == true ? .clear : badge.type == "Custom" || mode == 2 ? tint : .white.opacity(0.18), lineWidth: size * 0.035))
        .accessibilityLabel(LocalizedStringKey(badge.displayType))
    }
    var shape: RoundedRectangle {
        let factor: CGFloat = switch badge.outline {
        case "Circle": 0.5
        case "Square": 0
        case "Rounded": 0.26
        case "Soft": 0.12
        default: badge.variant == 1 ? 0.5 : 0.26
        }
        return RoundedRectangle(cornerRadius:size * factor, style: .continuous)
    }
}

struct BadgePicker: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var badge: ServerBadge
    @State private var importing = false
    @State private var problem = false
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 14) {
                    ForEach(0..<3) { i in
                        var copy = badge
                        let _ = copy.variant = i
                        Button { badge.variant = i } label: {
                            BadgeView(badge: copy,size: 66).padding(6)
                                .overlay(RoundedRectangle(cornerRadius:22).stroke(i == badge.variant ? Color.accentColor : .clear,lineWidth:2))
                        }.accessibilityLabel(Text("\(NSLocalizedString(badge.displayType,comment:"")) variant \(i + 1)"))
                            .accessibilityAddTraits(i == badge.variant ? .isSelected : [])
                    }
                }
                Text(badge.type == "Symbol" ? Symbols.approved(badge.symbol) ?? String(localized:"Symbol") : NSLocalizedString(badge.displayType,comment:"")).font(.headline)
                ViewThatFits(in:.horizontal) {
                    swatches(columns:10)
                    swatches(columns:5)
                    swatches(columns:2)
                }
                customise
                Divider()
                LazyVGrid(columns:[GridItem(.adaptive(minimum:textSize.isAccessibilitySize ? 135 : 66))],spacing:14) {
                    ForEach(ServerBadge.types.indices,id:\.self) { i in
                        let name = ServerBadge.types[i].0
                        Button { badge.type = name; badge.colour = -1; badge.background = nil; badge.clear = nil; badge.foreground = nil; badge.variant = 0; badge.outline = nil } label: {
                            VStack {
                                BadgeView(badge:ServerBadge(type:name,variant:badge.variant))
                                (name == "Git" ? Text(verbatim:"Git™") : Text(LocalizedStringKey(name))).font(.caption).lineLimit(textSize.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.75)
                            }.foregroundStyle(name == badge.displayType ? Color.accentColor : .primary)
                        }.accessibilityLabel(LocalizedStringKey(name))
                            .accessibilityAddTraits(name == badge.displayType ? .isSelected : [])
                    }
                }
                if badge.image != nil && badge.type != "Custom" {
                    Button("Use previous image") { badge.type = "Custom" }
                }
            }.padding()
        }.navigationTitle("Server icon").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented:$importing, allowedContentTypes:[.image]) { result in
            guard let url = try? result.get() else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 20_000_000,
                  let source = CGImageSourceCreateWithURL(url as CFURL,nil),
                  let img = CGImageSourceCreateThumbnailAtIndex(source,0,[
                    kCGImageSourceCreateThumbnailFromImageAlways:true,
                    kCGImageSourceCreateThumbnailWithTransform:true,
                    kCGImageSourceThumbnailMaxPixelSize:160
                  ] as CFDictionary), let data = UIImage(cgImage:img).pngData() else { problem = true; return }
            badge.image = data
            badge.type = "Custom"
        }
        .alert("Choose an image up to 20 MB",isPresented:$problem) { Button("OK") {} }
    }
}

extension Color {
    var rgbNumber: Int {
        let rgb = resolve(in: EnvironmentValues())
        func byte(_ n: Float) -> Int { Int((min(1,max(0,n))*255).rounded()) }
        return (byte(rgb.red) << 16) | (byte(rgb.green) << 8) | byte(rgb.blue)
    }
}

struct Symbols: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Binding var badge: ServerBadge
    @Environment(\.dismiss) var dismiss
    @State private var search = ""
    static let names: [String] = {
        guard let path = Bundle.main.url(forResource:"Symbols",withExtension:"txt"),
              let text = try? String(contentsOf:path,encoding:.utf8) else { return [] }
        return text.split(separator:"\n").map(String.init)
    }()
    private static let catalogue = Set(names)
    static func approved(_ name:String?) -> String? {
        guard let name, catalogue.contains(name), UIImage(systemName:name) != nil else { return nil }
        return name
    }
    var results: [String] {
        SymbolSearch(search).results(in:Self.names) { UIImage(systemName:$0) != nil }
    }
    var body: some View {
        let matches = results
        return ScrollView {
            if matches.isEmpty {
                ContentUnavailableView("No matches",systemImage:"magnifyingglass")
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:textSize.isAccessibilitySize ? 140 : 74))],spacing:18) {
                ForEach(matches,id:\.self) { name in
                    if let icon = UIImage(systemName:name) {
                        let selected = badge.type == "Symbol" && badge.symbol == name
                        Button {
                            badge.type = "Symbol"
                            badge.symbol = name
                            dismiss()
                        } label: {
                            VStack {
                                Image(uiImage:icon).renderingMode(.template).resizable().scaledToFit().frame(width:32,height:32)
                                Text(verbatim:name).font(.caption2).lineLimit(textSize.isAccessibilitySize ? nil : 2)
                                    .frame(minHeight:31).fixedSize(horizontal:false,vertical:true)
                            }.foregroundStyle(Color(uiColor:.label))
                                .frame(maxWidth:.infinity).padding(.vertical,6)
                                .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:12))
                                .overlay {
                                    if selected {
                                        RoundedRectangle(cornerRadius:12).strokeBorder(Color(uiColor:.label),lineWidth:2)
                                    }
                                }
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(Text(verbatim:name))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }.padding()
        }.navigationTitle("SF Symbols").searchable(text:$search,prompt:"Search or enter a symbol name")
            .textInputAutocapitalization(.never).autocorrectionDisabled()
    }
}

extension BadgePicker {
    private func swatches(columns:Int) -> some View {
        let count = ServerBadge.colours.count + 1
        return LazyVGrid(columns:Array(repeating:GridItem(.fixed(44),spacing:4),count:columns),spacing:2) {
            ForEach(-1..<(count - 1), id:\.self) { i in
                let selected = badge.colour == i && badge.paper == nil
                Button {
                    badge.colour = i
                    badge.background = nil
                    badge.clear = nil
                } label: {
                    ZStack {
                        if i < 0 {
                            Circle().fill(AngularGradient(colors:[.red,.yellow,.green,.blue,.purple,.red],center:.center))
                        } else {
                            Circle().fill(ServerBadge.colours[i].1)
                        }
                        if selected {
                            Image(systemName:"checkmark").font(.system(size:16,weight:.bold))
                                .foregroundStyle(.white).shadow(color:.black.opacity(0.7),radius:2)
                        }
                    }
                    .frame(width:34,height:34)
                    .frame(width:44,height:44).contentShape(Rectangle())
                }
                .accessibilityLabel(i < 0 ? Text("Original colours") : Text(LocalizedStringKey(ServerBadge.colours[i].0)))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.frame(width:CGFloat(columns * 48 - 4))
    }

    var customise: some View {
        VStack(spacing:12) {
            if badge.type != "Custom" {
                VStack(spacing:12) {
                    ColorPicker("Foreground",selection:Binding(get:{
                        badge.defaultInk
                    },set:{ badge.foreground = $0.rgbNumber }),supportsOpacity:false)
                    ColorPicker("Background",selection:Binding(get:{ badge.paper ?? badge.tint },set:{ badge.background = $0.rgbNumber; badge.clear = false }),supportsOpacity:false)
                }.font(.subheadline)
            }
            LabeledContent("Shape") {
                Picker("Shape",selection:Binding(get:{ badge.outline ?? "Auto" },set:{ badge.outline = $0 })) {
                    ForEach(["Auto","Rounded","Soft","Circle","Square"],id:\.self) { Text(LocalizedStringKey($0)) }
                }.pickerStyle(.menu).labelsHidden()
            }
            VStack(spacing:12) {
                if badge.type != "Custom" {
                    Toggle("Transparent",isOn:Binding(get:{ badge.clear == true },set:{ badge.clear = $0 }))
                }
                Button("Reset style") {
                    badge.colour = -1
                    badge.background = nil
                    badge.foreground = nil
                    badge.clear = nil
                    badge.outline = nil
                    badge.variant = 0
                }
            }.font(.subheadline)
            let actions = textSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            actions {
                NavigationLink { Symbols(badge:$badge) } label: { Label("SF Symbols",systemImage:"square.grid.3x3") }
                Button("From Files",systemImage:"photo") { importing = true }
            }.buttonStyle(.bordered)
        }
    }
}

struct HomeShortcut: View {
    let host: Host
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    @State private var file: KeyFile?
    // Shortcuts use the server initial instead of exporting system or brand glyphs.
    private func shortcutIcon(_ size:CGFloat) -> some View {
        let name = host.address.label.isEmpty ? host.address.host : host.address.label
        let initial = name.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "M"
        return BadgeView(badge:host.badge ?? ServerBadge(),size:size,shortcutInitial:initial)
            .background(Color(UIColor(rgb:0x131621))).environment(\.colorScheme,.dark)
    }
    @State private var export = false
    @State private var failed = false
    var body: some View {
        NavigationStack {
            List {
                HStack {
                    shortcutIcon(64)
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:host.address.title).bold()
                        Text(verbatim:host.shortcutDetail).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Section("In Shortcuts") {
                    Text("1. Create a shortcut and add Moth’s Open SSH Host action.")
                    Text("2. Choose \(host.address.title) and name the shortcut.")
                    Text("3. Open Details and tap Add to Home Screen. Tap the icon and choose the saved image from Files.")
                }
                Button("Save icon to Files",systemImage:"square.and.arrow.down") {
                    let view = shortcutIcon(512)
                    guard let data = ImageRenderer(content:view).uiImage?.pngData() else { failed = true; return }
                    file = KeyFile(data)
                    export = true
                }
                Button("Open Shortcuts",systemImage:"arrow.up.forward.app") {
                    openURL(URL(string:"shortcuts://create-shortcut")!) { if !$0 { failed = true } }
                }
                if let command = host.address.initialCommand, !command.isEmpty {
                    LabeledContent("Initial command") {
                        Text(verbatim:command).font(.body.monospaced()).lineLimit(2)
                    }
                }
            }.navigationTitle("Add to Home Screen").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
                .fileExporter(isPresented:$export,document:file,contentType:.png,defaultFilename:"Server.png") {
                    if case .failure = $0 { failed = true }
                }
                .alert("Could not complete this step",isPresented:$failed) { Button("OK") {} }
        }
    }
}
