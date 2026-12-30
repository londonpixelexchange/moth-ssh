import Foundation

struct RemoteEntry:Identifiable {
    let name:String
    let directory:Bool
    var size:UInt64?
    var modified:Date?
    var id:Data { Data(name.utf8) }

    static let limit=8*1024*1024

    static func valid(_ name:String)->Bool {
        !name.utf8.contains(47) && name != "." && name != ".." && name.utf8.count <= 255 &&
        !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        !name.unicodeScalars.contains { $0.properties.isBidiControl ||
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }

    static func transferName(_ path:String)->String? {
        // Match the byte separators used by the SFTP client.
        guard (1...4096).contains(path.utf8.count) else { return nil }
        let parts=path.utf8.split(separator:47,omittingEmptySubsequences:false)
        guard let last=parts.last,!last.isEmpty else { return nil }
        for part in parts where !part.isEmpty && !part.elementsEqual(".".utf8) {
            guard valid(String(decoding:part,as:UTF8.self)) else { return nil }
        }
        let name=String(decoding:last,as:UTF8.self)
        return valid(name) ? name : nil
    }

    static func list(_ data:Data)->[RemoteEntry] {
        var seen=Set<Data>()
        return data.split(separator:UInt8(0)).compactMap { part -> RemoteEntry? in
            guard part.first == 100 || part.first == 102,
                  let name=String(data:part.dropFirst(),encoding:.utf8),valid(name),
                  seen.insert(Data(name.utf8)).inserted else { return nil }
            return RemoteEntry(name:name,directory:part.first == 100)
        }.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func details(_ data:Data) throws -> [RemoteEntry] {
        var rest=data[...], result=[RemoteEntry](), seen=Set<Data>()
        var rows=0
        while !rest.isEmpty {
            rows+=1
            guard rows<=4096,rest.count>=15,let kind=rest.first,kind==100 || kind==102 else {
                throw URLError(.cannotParseResponse)
            }
            let size=rest.dropFirst().prefix(8).reduce(UInt64(0)) { ($0<<8) | UInt64($1) }
            let seconds=rest.dropFirst(9).prefix(4).reduce(UInt32(0)) { ($0<<8) | UInt32($1) }
            rest=rest.dropFirst(13)
            guard let end=rest.prefix(256).firstIndex(of:0),end>rest.startIndex else {
                throw URLError(.cannotParseResponse)
            }
            let raw=rest[..<end]
            rest=rest[rest.index(after:end)...]
            guard let name=String(data:raw,encoding:.utf8),valid(name),seen.insert(raw).inserted else { continue }
            result.append(Self(name:name,directory:kind==100,size:kind==100 || size == .max ? nil : size,
                               modified:seconds==0 ? nil : Date(timeIntervalSince1970:Double(seconds))))
        }
        return result.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func canUpload(_ urls:[URL],to entries:[Self])->Bool {
        var names=Set(entries.map(\.id))
        return (1...32).contains(urls.count) && urls.allSatisfy {
            $0.isFileURL && valid($0.lastPathComponent) && names.insert(Data($0.lastPathComponent.utf8)).inserted
        }
    }

    var canSave:Bool {
        !directory && Self.valid(name) && name.utf8.first != 46 &&
        !name.utf8.contains(58) && (size ?? 0)<=UInt64(Self.limit)
    }

    static func batch(_ selection:Set<Data>,in entries:[Self])->[Self]? {
        guard (1...32).contains(selection.count) else {return nil}
        let files=entries.filter {selection.contains($0.id)}
        // Distinct remote names may refer to the same local file.
        var local=Set<String>()
        guard files.count==selection.count,files.allSatisfy({
            $0.canSave && local.insert($0.name.lowercased()).inserted
        }) else {return nil}
        return files
    }

    // Only explicit exports go in the Files-visible directory. Session
    // archives, credentials, sync metadata and caches stay outside it.
    static func saveCopy(_ data:Data,name:String,in directory:URL) throws {
        guard valid(name),name.utf8.first != 46,!name.utf8.contains(58),data.count<=limit else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let url=directory.appendingPathComponent(name,isDirectory:false)
        #if os(macOS)
        // The standalone host model tests run without an iOS data container.
        try data.write(to:url,options:.withoutOverwriting)
        #else
        try data.write(to:url,options:[.withoutOverwriting,.completeFileProtection])
        #endif
    }

    #if !MOTH_FILES
    static func read(_ url:URL) async throws -> Data {
        try await Task.detached(priority:.userInitiated) {
            try ImportFile.read(url,limit:RemoteEntry.limit)
        }.value
    }
    #endif
}

#if !MOTH_FILES
#if os(iOS) || os(visionOS)
import SwiftUI
import UniformTypeIdentifiers
import AppIntents

struct FileBrowser:View {
    @ObservedObject var wire:Wire
    let generation:UUID
    @Environment(\.dismiss) private var dismiss
    @State private var path=[String]()
    @State private var entries=[RemoteEntry]()
    @State private var work:Task<Void,Never>?
    @State private var failed=false
    @State private var failureItem=""
    @State private var modifying=false
    @State private var importing=false
    @State private var exporting=false
    @State private var download:KeyFile?
    @State private var uploads=[URL]()
    @State private var reviewing=false
    @State private var creating=false
    @State private var newFolder=""
    @State private var search=""
    @State private var transfer=""
    @State private var completed=0
    @State private var total=0
    @State private var selecting=false
    @State private var selection=Set<Data>()
    @State private var localCopies=[RemoteEntry]()
    @State private var confirming=false
    @State private var saved=false
    @State private var filename=""
    @State private var root=false

    private var folder:String { (root ? "/" : "./")+path.joined(separator:"/") }
    private func remote(_ name:String)->String { folder+(path.isEmpty ? "" : "/")+name }

    private func start(modifying:Bool=false,_ action:@escaping @MainActor () async throws -> Void) {
        guard work==nil else {return}
        self.modifying=modifying
        transfer=""
        completed=0
        total=0
        work=Task { @MainActor in
            do { try await action() }
            catch { if !Task.isCancelled { failureItem=transfer;failed=true } }
            if !Task.isCancelled { work=nil }
        }
    }

    private func refresh() {
        guard work==nil else {return}
        search=""
        selection=[]
        selecting=false
        entries=[]
        start { try await reload() }
    }

    private func reload() async throws {
        let data=try await wire.file(.details,path:folder,expected:generation)
        try Task.checkCancellation()
        entries=try RemoteEntry.details(data)
    }

    private func report(_ bytes:Int,_ length:Int) {
        completed=bytes
        total=length
    }

    private func upload(_ urls:[URL]) {
        start(modifying:true) {
            for (index,url) in urls.enumerated() {
                try Task.checkCancellation()
                transfer="\(index+1)/\(urls.count)  "+url.lastPathComponent
                report(0,0)
                do {
                    let content=try await RemoteEntry.read(url)
                    _=try await wire.file(.upload,path:remote(url.lastPathComponent),input:content,
                                          expected:generation,progress:report)
                } catch {
                    if !Task.isCancelled { try? await reload() }
                    throw error
                }
            }
            transfer=""
            try await reload()
        }
    }

    private func save(_ files:[RemoteEntry]) {
        start {
            for (index,file) in files.enumerated() {
                try Task.checkCancellation()
                transfer="\(index+1)/\(files.count)  "+file.name
                report(0,0)
                let data=try await wire.file(.download,path:remote(file.name),expected:generation,progress:report)
                try Task.checkCancellation()
                try await Task.detached {
                    try RemoteEntry.saveCopy(data,name:file.name,in:URL.documentsDirectory)
                }.value
                try Task.checkCancellation()
                selection.remove(file.id)
            }
            selecting=false
            filename=files.map(\.name).joined(separator:"\n")
            saved=true
        }
    }

    private func choose(_ entry:RemoteEntry) {
        if selecting {
            if !selection.insert(entry.id).inserted { selection.remove(entry.id) }
            return
        }
        if entry.directory { path.append(entry.name);refresh();return }
        start {
            transfer=entry.name
            let data=try await wire.file(.download,path:remote(entry.name),expected:generation,progress:report)
            try Task.checkCancellation()
            filename=entry.name
            download=KeyFile(data)
            exporting=true
        }
    }

    private var browserControls:some View {
        Section {
            Text(verbatim:wire.endpoint)
            HStack {
                Button { root.toggle();path=[];refresh() } label: {
                    Image(systemName:root ? "house" : "internaldrive")
                }.accessibilityLabel(Text(verbatim:root ? "~" : "/"))
                Text(verbatim:folder).font(.body.monospaced()).textSelection(.enabled)
                Spacer()
                Button { refresh() } label:{ Image(systemName:"arrow.clockwise") }
                    .accessibilityLabel(Text(verbatim:"SFTP"))
            }.buttonStyle(.borderless)
            if !path.isEmpty {
                Button { path.removeLast();refresh() } label:{Label { Text(verbatim:"..") } icon: { Image(systemName:"arrow.up") }}
            }
            Button("New folder",systemImage:"folder.badge.plus") { newFolder="";creating=true }
            Button("Upload",systemImage:"square.and.arrow.up") { importing=true }
        } footer:{ Text(verbatim:"SFTP · ≤ 8 MiB") }
    }

    var body:some View {
        NavigationStack {
            List {
                if selecting {
                    Section {
                        Button {
                            guard let batch=RemoteEntry.batch(selection,in:entries) else {failed=true;return}
                            localCopies=batch
                            confirming=true
                        } label:{
                            HStack {
                                Label("Save",systemImage:"internaldrive")
                                Spacer()
                                Text(verbatim:"Moth/ · "+String(selection.count)+"/32")
                            }
                        }.disabled(selection.isEmpty)
                    }
                } else {
                    browserControls
                }
                ForEach(entries.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) { entry in
                    Button { choose(entry) } label:{
                        HStack {
                            Image(systemName:entry.directory ? "folder" : "doc")
                            VStack(alignment:.leading,spacing:3) {
                                Text(verbatim:entry.name).foregroundStyle(.primary)
                                HStack {
                                    if let size=entry.size {
                                        Text(verbatim:ByteCountFormatter.string(fromByteCount:Int64(clamping:size),countStyle:.file))
                                    }
                                    if let date=entry.modified { Text(date,format:.dateTime.year().month().day().hour().minute()) }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selecting {
                                Image(systemName:selection.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                            } else { Image(systemName:entry.directory ? "chevron.right" : "arrow.down.circle") }
                        }
                    }
                    .accessibilityAddTraits(selection.contains(entry.id) ? .isSelected : [])
                    .disabled(selecting && (!entry.canSave || (selection.count>=32 && !selection.contains(entry.id))))
                    .contextMenu {
                        if !selecting && !entry.directory {
                            Button("Download",systemImage:"arrow.down.doc") { choose(entry) }
                            if entry.canSave { Button("Save",systemImage:"internaldrive") { localCopies=[entry];confirming=true } }
                        }
                    }
                }
            }.disabled(work != nil)
            .overlay {
                if work != nil {
                    VStack(spacing:12) {
                        if !transfer.isEmpty { Text(verbatim:transfer).lineLimit(2).truncationMode(.middle) }
                        if total>0 { ProgressView(value:Double(min(completed,total)),total:Double(total)) }
                        else { ProgressView() }
                        if completed>0 {
                            Text(verbatim:ByteCountFormatter.string(fromByteCount:Int64(completed),countStyle:.file))
                                .font(.caption.monospacedDigit())
                        }
                        Button("Stop") {
                            work?.cancel()
                            work=nil
                            // A cancelled batch may already have committed some files.
                            if modifying { refresh() }
                        }
                    }.padding().frame(maxWidth:280).background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
                }
            }
            .searchable(text:$search)
            .navigationTitle(Text(verbatim:"SFTP"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    if selecting { Button("Cancel") { selecting=false;selection=[] }.disabled(work != nil) }
                    else {
                        Button("Edit",systemImage:"checklist") { selecting=true }
                            .disabled(work != nil || !entries.contains(where:{$0.canSave}))
                    }
                }
                ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { refresh() }
        .onDisappear { work?.cancel();work=nil }
        .alert("New folder",isPresented:$creating) {
            TextField("Folder name",text:$newFolder).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save") {
                let name=newFolder
                start(modifying:true) {
                    transfer=name
                    _=try await wire.file(.createDirectory,path:remote(name),expected:generation)
                    try await reload()
                }
            }.disabled(!RemoteEntry.valid(newFolder) || entries.contains { $0.id==Data(newFolder.utf8) })
            Button("Cancel",role:.cancel) {}
        } message:{ Text(verbatim:wire.endpoint+"\n"+folder) }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data],allowsMultipleSelection:true) { result in
            do {
                let urls=try result.get()
                guard RemoteEntry.canUpload(urls,to:entries) else { failed=true;return }
                uploads=urls
                reviewing=true
            } catch { failed=true }
        }
        .sheet(isPresented:$reviewing,onDismiss:{ uploads=[] }) {
            NavigationStack {
                List {
                    Section {
                        ForEach(uploads.indices,id:\.self) { index in
                            Text(verbatim:uploads[index].lastPathComponent)
                        }
                    } header:{ Text(verbatim:wire.endpoint+"\n"+folder).textCase(nil) }
                }
                .navigationTitle("Upload")
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("Cancel") { reviewing=false } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("Upload") { reviewing=false;upload(uploads) }
                            .disabled(work != nil || wire.generation != generation)
                    }
                }
            }
        }
        .fileExporter(isPresented:$exporting,document:download,contentTypes:[.data],defaultFilename:filename) { result in
            download=nil
            if case .failure = result { failed=true }
        }
        .alert("Save",isPresented:$confirming) {
            Button("Save") { save(localCopies) }
            Button("Cancel",role:.cancel) {}
        } message:{ Text(verbatim:wire.endpoint+"\n"+folder+"\n→ Moth/\n"+localCopies.map(\.name).joined(separator:"\n")) }
        .alert(Text(verbatim:"✓ Moth"),isPresented:$saved) { Button("OK") {} } message:{ Text(verbatim:filename) }
        .alert("Couldn’t transfer the file.",isPresented:$failed) { Button("OK") { failureItem="" } } message:{ Text(verbatim:failureItem) }
    }
}

struct TransferFileIntent:AppIntent {
    static var title:LocalizedStringResource = "Transfer File"
    static var openAppWhenRun = true
    static var authenticationPolicy:IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title:"Host") var host:SavedServer
    @Parameter(title:"Remote path") var path:String
    @Parameter(title:"Upload") var upload:IntentFile?

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard let route=ShortcutRoute.active,let name=RemoteEntry.transferName(path)
        else { throw URLError(.badURL) }
        var input:Data?
        if let upload {
            guard RemoteEntry.valid(upload.filename) else {throw URLError(.badURL)}
            if let url=upload.fileURL {input=try await RemoteEntry.read(url)}
            else {input=upload.data}
            guard let input,input.count<=RemoteEntry.limit else {throw URLError(.dataLengthExceedsMaximum)}
        }
        let wire=try await route.approve(host:host.id,text:path,transfer:upload.map {
            .upload($0.filename)
        } ?? .download)
        let result=try await wire.file(input == nil ? .download : .upload,path:path,input:input ?? Data(),expected:wire.generation)
        return .result(value:IntentFile(data:input ?? result,filename:String(name),type:.data))
    }
}
#endif

#if DEBUG && targetEnvironment(simulator)
extension Wire {
    @MainActor func checkSessionTools(port:UInt16,marker:URL) async throws {
        for _ in 0..<200 where !ready { try await Task.sleep(for:.milliseconds(50)) }
        let epoch=generation
        let result=try await execute("fixture")
        guard result.stdout=="out",result.stderr=="warn",result.exitStatus==17 else {return}
        let sample=Data((0..<131072).map {UInt8(truncatingIfNeeded:$0)})
        _=try await file(.upload,path:"sample.bin",input:sample,expected:epoch)
        _=try await file(.createDirectory,path:"new",expected:epoch)
        let entries=try RemoteEntry.details(try await file(.details,path:".",expected:epoch))
        guard entries.contains(where:{$0.directory && $0.name=="new"}),
              entries.first(where:{$0.name=="sample.bin"})?.size==UInt64(sample.count) else {return}
        guard entries.contains(where:{$0.name=="sample.bin"}),
              try await file(.download,path:"sample.bin",expected:epoch)==sample else {return}
        forward(port,expected:epoch)
        for _ in 0..<120 where forwards.first?.local==0 { try await Task.sleep(for:.milliseconds(50)) }
        guard let item=forwards.first,item.local>0 else {return}
        defer {stopForward(item.id)}
        try Data(String(item.local).utf8).write(to:marker,options:.atomic)
        for _ in 0..<200 where FileManager.default.fileExists(atPath:marker.path) {
            try await Task.sleep(for:.milliseconds(50))
        }
    }
}
#endif

#endif
