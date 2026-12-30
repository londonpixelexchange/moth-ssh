import Foundation

struct BellGate {
    let interval: TimeInterval
    private var last: TimeInterval?
    init(interval:TimeInterval = 0.2) { self.interval = interval }
    mutating func accept(_ now:TimeInterval) -> Bool {
        if let last, now - last < interval { return false }
        last = now
        return true
    }
}

struct BellCounter {
    private(set) var value = 0
    mutating func receive(_ bells:Int) {
        value += min(max(0,bells),Int(Int32.max)-value)
    }
    mutating func clear() { value = 0 }
}

#if os(iOS) || os(visionOS)
import AVFAudio
import SwiftUI
import UserNotifications

@MainActor final class BellService: ObservableObject {
    static let shared = BellService()
    static let sounds: [URL] = (Bundle.main.urls(forResourcesWithExtension:"wav",subdirectory:"Bell Sounds") ?? [])
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    @Published private(set) var denied = false
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey:"bell.badge")
    @Published private(set) var count = BellCounter()
    private var writingBadge = false
    private var gate = BellGate()
    private var flashGate = BellGate(interval:0.65)
    func allowFlash() -> Bool { flashGate.accept(ProcessInfo.processInfo.systemUptime) }
    private var player: AVAudioPlayer?
    private let preferences = UserDefaults.standard
    var visual: Bool { preferences.object(forKey:"bell.visual") as? Bool ?? true }

    func ring(_ amount:Int) {
        if enabled {
            count.receive(amount)
            writeBadge()
        }
        if preferences.bool(forKey:"bell.audible"), gate.accept(ProcessInfo.processInfo.systemUptime) {
            play()
        }
    }

    func play() {
        let name = preferences.string(forKey:"bell.sound") ?? "Droplet"
        guard let url = Self.sounds.first(where:{ $0.deletingPathExtension().lastPathComponent == name }) else { return }
        play(url)
    }

    func play(_ url:URL) {
        player?.stop()
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient)
            if player?.url != url { player = try AVAudioPlayer(contentsOf:url) }
            player?.volume = Float(preferences.object(forKey:"bell.volume") as? Double ?? 0.5)
            player?.currentTime = 0
            player?.play()
        } catch { player = nil }
    }

    func setBadge(_ on:Bool) async {
        if on {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.badge])
            await checkPermission()
        }
        enabled = on && !denied
        preferences.set(enabled,forKey:"bell.badge")
        if !on { clearBadge() }
    }

    func checkPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        denied = settings.authorizationStatus != .notDetermined && settings.badgeSetting != .enabled
    }

    func clearBadge() {
        guard enabled || count.value > 0 else { return }
        count.clear()
        writeBadge()
    }

    // Only one system write in flight. A burst or a foreground reset replaces
    // the next value without letting an older completion restore a stale badge.
    private func writeBadge() {
        guard !writingBadge else { return }
        writingBadge = true
        Task {
            defer { writingBadge = false }
            var sent: Int
            repeat {
                sent = count.value
                do { try await UNUserNotificationCenter.current().setBadgeCount(sent) }
                catch { await checkPermission(); return }
            } while sent != count.value
        }
    }
}

// Draw in the originating window so the flash includes the tab strip, keyboard
// and safe areas, even when the preview is presented in a sheet.
private struct BellFlash: UIViewRepresentable {
    let pulse: Int
    let tint: SwiftUI.Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Coordinator {
        var previous: Int
        init(_ pulse:Int) { previous = pulse }
    }

    func makeCoordinator() -> Coordinator { Coordinator(pulse) }
    func makeUIView(context:Context) -> UIView {
        let anchor = UIView()
        anchor.isUserInteractionEnabled = false
        return anchor
    }

    func updateUIView(_ anchor:UIView, context:Context) {
        guard context.coordinator.previous != pulse else { return }
        context.coordinator.previous = pulse
        guard let window = anchor.window, window.windowScene?.activationState == .foregroundActive,
              BellService.shared.allowFlash() else { return }
        let wash = UIView(frame:window.bounds)
        wash.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        wash.isUserInteractionEnabled = false
        wash.accessibilityElementsHidden = true
        wash.backgroundColor = UIColor(tint)
        wash.alpha = reduceMotion ? 0.09 : 0.18
        window.addSubview(wash)
        UIView.animate(withDuration:reduceMotion ? 0.36 : 0.24, delay:0.09,
                       options:[.curveEaseOut,.allowUserInteraction]) {
            wash.alpha = 0
        } completion: { _ in wash.removeFromSuperview() }
    }
}

struct BellEffect: View {
    let pulse: Int
    let tint: SwiftUI.Color
    var current = true
    @AppStorage("bell.flash") private var flash = false

    var body: some View {
        if current {
            if flash { BellFlash(pulse:pulse,tint:tint).allowsHitTesting(false) }
            else { BellBorder(pulse:pulse,tint:tint) }
        }
    }
}

private struct BellBorder: View {
    let pulse: Int
    let tint: SwiftUI.Color
    @State private var lit = false
    @State private var initialPulse: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius:8,style:.continuous)
            .strokeBorder(tint,lineWidth:3).padding(2)
            .opacity(lit ? 1 : 0)
            .allowsHitTesting(false).accessibilityHidden(true)
            .task(id:pulse) {
                guard initialPulse != nil else { initialPulse = pulse; return }
                lit = true
                do { try await Task.sleep(for:.milliseconds(reduceMotion ? 400 : 120)) }
                catch { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) { lit = false }
            }
    }
}

private struct BellSoundPicker: View {
    @Binding var selection: String

    var body: some View {
        List(BellService.sounds,id:\.self) { url in
            let name = url.deletingPathExtension().lastPathComponent
            let selected = selection == name
            HStack(spacing:8) {
                Button { selection = name } label: {
                    HStack {
                        Text(verbatim:name)
                        Spacer(minLength:4)
                        if selected {
                            Image(systemName:"checkmark").foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }.frame(minHeight:44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                Button { BellService.shared.play(url) } label: {
                    Image(systemName:"play.circle").font(.title2)
                        .frame(width:44,height:44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Preview Bell")
                .accessibilityValue(Text(verbatim:name))
            }
        }
        .navigationTitle("Bell sound")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BellSettings: View {
    @AppStorage("bell.flash") private var flash = false
    @AppStorage("bell.visual") private var visual = true
    @AppStorage("bell.audible") private var audible = false
    @AppStorage("bell.sound") private var sound = "Droplet"
    @AppStorage("bell.volume") private var volume = 0.5
    @ObservedObject private var service = BellService.shared
    @Environment(\.scenePhase) private var phase
    @State private var preview = 0
    @State private var requesting = false
    var body: some View {
        Form {
            Section {
                Toggle("Visual",isOn:$visual)
                if visual {
                    Picker("Style",selection:$flash) {
                        Text("Border").tag(false)
                        Text("Full-screen flash").tag(true)
                    }
                }
                Toggle("Sound",isOn:$audible)
                if audible {
                    NavigationLink {
                        BellSoundPicker(selection:$sound)
                    } label: {
                        LabeledContent("Bell sound") { Text(verbatim:sound) }
                    }
                    LabeledContent("Volume") {
                        Slider(value:$volume,in:0...1).accessibilityLabel("Volume")
                    }
                }
                Button("Preview Bell",systemImage:"bell") {
                    if visual { preview &+= 1 }
                    if audible { service.play() }
                }.disabled(!visual && !audible)
            }
            Section {
                Toggle("Count bells on the app icon",isOn:Binding(get:{ service.enabled && !service.denied },set:{ on in
                    requesting = true
                    Task {
                        await service.setBadge(on)
                        requesting = false
                    }
                })).disabled(requesting)
                if service.denied {
                    Button("Open Settings") {
                        if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                if service.enabled {
                    Button { service.clearBadge() } label: {
                        LabeledContent("Clear Bell Badge") { Text(verbatim:String(service.count.value)) }
                    }
                }
            }
        }
        .navigationTitle("Bell")
        .overlay { BellEffect(pulse:preview,tint:.accentColor) }
        .task(id:phase) { if phase == .active { await service.checkPermission() } }
    }
}
#endif
