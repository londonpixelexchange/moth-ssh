import WidgetKit
import ActivityKit
import SwiftUI
import AppIntents
import ImageIO
import UIKit

struct FavouriteConfiguration:WidgetConfigurationIntent {
    static var title:LocalizedStringResource = "Favourite"
    @Parameter(title:"Theme") var theme:WidgetTheme?
    @Parameter(title:"Name") var name:String?
    @Parameter(title:"Favourites") var additional:[String]?
}

struct FavouriteEntry:TimelineEntry {
    var date=Date()
    var theme = WidgetTheme.standard
    var name=""
    var additional:[String]=[]
    var names:[String] {
        var result=[name]
        for item in additional where !item.isEmpty && !result.contains(item) {
            result.append(item)
            if result.count == 3 { break }
        }
        return result
    }
}

struct Favourites:AppIntentTimelineProvider {
    func placeholder(in context:Context)->FavouriteEntry { FavouriteEntry() }
    func snapshot(for configuration:FavouriteConfiguration,in context:Context) async -> FavouriteEntry {
        func valid(_ value:String) -> String {
            value.count <= 128 && !value.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) ? value : ""
        }
        return FavouriteEntry(theme:configuration.theme ?? .standard,name:valid(configuration.name ?? ""),
                              additional:(configuration.additional ?? []).prefix(2).map(valid))
    }
    func timeline(for configuration:FavouriteConfiguration,in context:Context) async -> Timeline<FavouriteEntry> {
        Timeline(entries:[await snapshot(for:configuration,in:context)],policy:.never)
    }
}

struct WidgetTheme: AppEntity, Decodable {
    let id: String
    let title: String
    let foreground: Int
    let background: Int
    let accent: Int
    let light: Bool

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Theme"
    static let defaultQuery = Themes()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title:"\(title)") }

    struct Themes: EntityQuery {
        func entities(for identifiers:[String]) async throws -> [WidgetTheme] {
            identifiers.compactMap { id in all.first { $0.id == id } }
        }
        func suggestedEntities() async throws -> [WidgetTheme] { all }
        func defaultResult() async -> WidgetTheme? { standard }
    }

    static let all: [WidgetTheme] = {
        guard let url = Bundle.main.url(forResource:"Themes",withExtension:"json"),
              let data = try? Data(contentsOf:url),
              let themes = try? JSONDecoder().decode([WidgetTheme].self,from:data)
        else { return [] }
        return themes
    }()
    static let standard = all.first { $0.id == "moth-dark" } ??
        WidgetTheme(id:"moth-dark",title:"Moth Dark",foreground:0xe6e2da,background:0x171922,accent:0xb8b2e8,light:false)
    static func named(_ id:String?) -> WidgetTheme { all.first { $0.id == id } ?? standard }

    private func colour(_ rgb:Int) -> Color {
        Color(red:Double(rgb >> 16 & 255)/255,green:Double(rgb >> 8 & 255)/255,blue:Double(rgb & 255)/255)
    }
    var paper:Color { colour(background) }
    var text:Color { colour(foreground) }
    var prompt:Color { colour(accent) }
}

private struct MothMark: View {
    // WidgetKit archives the bitmap. Decode only the resolution needed at 3x.
    private static let painting: UIImage? = {
        guard let url = Bundle.main.url(forResource:"moth-mono",withExtension:"png"),
              let source = CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
        let options: [CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceThumbnailMaxPixelSize:540
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else { return nil }
        return UIImage(cgImage:image,scale:3,orientation:.up)
    }()

    var body:some View {
        Group {
            if let image = Self.painting {
                Image(uiImage:image).renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName:"terminal").font(.largeTitle)
            }
        }.accessibilityHidden(true)
    }
}

struct FavouriteFace:View {
    let names:[String]
    let medium:Bool
    let theme:WidgetTheme
    @Environment(\.widgetRenderingMode) private var mode

    private func caption(_ name:String) -> some View {
        HStack(spacing:7) {
            Image(systemName:"chevron.right").font(.caption.bold())
                .foregroundStyle(theme.prompt).widgetAccentable().accessibilityHidden(true)
            Group {
                if name.isEmpty { Text("Favourites") }
                else { Text(verbatim:name).privacySensitive() }
            }.font(.system(.headline,design:.monospaced)).lineLimit(1)
                .truncationMode(.middle).minimumScaleFactor(0.78)
        }
    }

    var body:some View {
        HStack(spacing:12) {
            VStack(spacing:4) {
                GeometryReader { bounds in
                    let size = min(bounds.size.height * 1.39, bounds.size.width * 1.65)
                    MothMark()
                        .frame(width:size,height:size)
                        .position(x:bounds.size.width/2,y:bounds.size.height*0.43)
                }
                if medium { Text(verbatim:"Moth SSH").font(.headline).lineLimit(1).minimumScaleFactor(0.7) }
                else { caption(names.first ?? "") }
            }
            .frame(maxWidth:medium ? 98 : .infinity)
            if medium {
                VStack(spacing:0) {
                    ForEach(names,id:\.self) { name in
                        if name != names.first { Rectangle().fill(.primary.opacity(0.12)).frame(height:0.5) }
                        Link(destination:FavouriteLink.url(name)) {
                            caption(name)
                                .padding(.horizontal,8)
                                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
                                .contentShape(Rectangle())
                        }
                    }
                }
            }
        }.foregroundStyle(mode == .fullColor ? theme.text : Color.primary)
    }
}

struct FavouriteWidget:Widget {
    var body:some WidgetConfiguration {
        AppIntentConfiguration(kind:"MothFavourite",intent:FavouriteConfiguration.self,provider:Favourites()) { entry in
            FavouriteContent(entry:entry)
        }
        .configurationDisplayName("Favourites")
        .description("Open SSH Host")
        .supportedFamilies([.systemSmall,.systemMedium,.accessoryRectangular])
    }
}

struct FavouriteContent:View {
    let entry:FavouriteEntry
    @Environment(\.widgetFamily) var family
    var body:some View {
        Group {
            if family == .accessoryRectangular {
                HStack {
                    Image(systemName:"terminal").widgetAccentable()
                    if entry.name.isEmpty { Text("Favourites") }
                    else { Text(verbatim:entry.name).privacySensitive().lineLimit(2) }
                }.font(.headline.monospaced())
            } else {
                FavouriteFace(names:entry.names,medium:family == .systemMedium,theme:entry.theme)
            }
        }
        .containerBackground(for:.widget) {
            if family != .accessoryRectangular { entry.theme.paper }
        }
        .widgetURL(FavouriteLink.url(entry.name))
    }
}

struct CommandFace:View {
    let start:Date
    let state:CommandClock.ContentState
    let stale:Bool
    var title:String?
    var theme:WidgetTheme = .standard

    var tint:Color {
        if state.finished {
            if state.failed {
                return theme.light ? Color(red:0.62,green:0.07,blue:0.13) : .orange
            }
            return theme.light ? Color(red:0.02,green:0.38,blue:0.25) : .mint
        }
        return stale ? theme.text.opacity(0.8) : theme.prompt
    }
    var symbol:String { state.finished ? (state.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill") :
        stale ? "clock.badge.questionmark" : "terminal.fill" }

    @ViewBuilder var timer:some View {
        if let end=state.ended {
            Text(verbatim:Duration.seconds(max(0,end.timeIntervalSince(start))).formatted(.time(pattern:end.timeIntervalSince(start) >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        } else { Text(start,style:.timer).monospacedDigit() }
    }

    var body:some View {
        HStack(spacing:14) {
            ZStack {
                if state.finished || stale {
                    Image(systemName:symbol).font(.title).foregroundStyle(tint)
                } else {
                    MothMark().frame(width:80,height:80)
                }
            }
            .frame(width:48,height:54).accessibilityHidden(!state.failed)
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    if state.finished { Text("Command finished") }
                    else if stale { Text("Output unavailable") }
                    else if let title { Text(verbatim:title).lineLimit(2).privacySensitive() }
                    else { Text("Command running") }
                    Spacer(minLength:4)
                    if let value=state.percent,!stale && !state.finished {
                        Text(verbatim:"\(value)%").monospacedDigit().foregroundStyle(tint)
                    }
                    if let code=state.exit,state.failed { Text(verbatim:"↳ \(code)").foregroundStyle(tint) }
                }.font(.subheadline.weight(.semibold))
                timer.font(.system(.title2,design:.monospaced,weight:.semibold)).foregroundStyle(tint)
                if let value=state.percent,!stale && !state.finished {
                    GeometryReader { bar in
                        Capsule().fill(tint.opacity(0.2))
                            .overlay(alignment:.leading) {
                                Capsule().fill(tint)
                                    .frame(width:bar.size.width * CGFloat(min(100,max(0,value))) / 100)
                            }
                    }.frame(height:4).accessibilityHidden(true)
                }
            }
        }.padding(16).foregroundStyle(theme.text)
    }
}

struct CommandWidget:Widget {
    var body:some WidgetConfiguration {
        ActivityConfiguration(for:CommandClock.self) { context in
            let theme = WidgetTheme.named(context.attributes.themeID)
            CommandFace(start:context.attributes.started,state:context.state,stale:context.isStale,title:context.attributes.title,theme:theme)
                .background(theme.light ? theme.paper : Color.clear)
                .activityBackgroundTint(theme.paper)
                .activitySystemActionForegroundColor(theme.text)
        } dynamicIsland: { context in
            let theme = WidgetTheme.named(context.attributes.themeID)
            let face=CommandFace(start:context.attributes.started,state:context.state,stale:context.isStale,title:context.attributes.title,theme:theme.light ? .standard : theme)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.center) { face }
            } compactLeading: {
                Image(systemName:face.symbol).foregroundStyle(face.tint)
            } compactTrailing: {
                if let value=context.state.percent,!context.isStale && !context.state.finished {
                    Text(verbatim:"\(value)%").font(.caption.monospacedDigit()).foregroundStyle(face.tint)
                } else { face.timer.frame(width:54).minimumScaleFactor(0.6) }
            } minimal: { Image(systemName:face.symbol).foregroundStyle(face.tint) }
            .keylineTint(face.tint)
        }
    }
}

@main struct MothWidgets:WidgetBundle {
    var body:some Widget { FavouriteWidget(); CommandWidget() }
}
