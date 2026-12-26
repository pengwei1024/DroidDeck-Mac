import SwiftUI
import QuickLook

struct FilesView: View {
    @EnvironmentObject private var s: Store
    @ObservedObject var browser: FileBrowser
    @State private var dropping = false
    @State private var edit: FileEdit?
    @State private var deleting: [Entry] = []
    @FocusState private var finding: Bool

    private var path: Path? { browser.path }
    private var shared: Bool { !browser.isPrivate }
    private var canWrite: Bool { browser.writable && !s.busy }
    private var selected: [Entry] { browser.selected }
    private var usable: Bool { !selected.isEmpty && !selected.contains(where:\.link) && !s.busy && !browser.loading }

    var body: some View {
        VStack(spacing:14) {
            storage
            toolbar
            VStack(spacing:0) {
                navigation
                Divider()
                content
                Divider()
                footer
            }.frame(maxWidth:.infinity,maxHeight:.infinity).clipShape(RoundedRectangle(cornerRadius:15)).card()
            .overlay {
                if dropping && canWrite {
                    RoundedRectangle(cornerRadius:15).fill(Color.brand.opacity(0.09))
                        .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(Color.brand,style:StrokeStyle(lineWidth:2,dash:[6])))
                        .overlay { Label("上传到 " + (path?.displayPath ?? ""), systemImage:"arrow.up.to.line")
                            .padding(14).card(10).padding().lineLimit(1).truncationMode(.middle) }
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for:URL.self) { urls,_ in
                guard canWrite, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
                browser.upload(urls,s)
                return true
            } isTargeted: { dropping = $0 }
        }
        .onAppear { browser.checkClipboard(); browser.refresh(s.client) }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in browser.checkClipboard() }
        .onDisappear { browser.clearPreview() }
        .quickLookPreview($browser.preview)
        .onChange(of:browser.preview) { _,url in if url == nil { browser.clearPreview() } }
        .sheet(item:$edit) { item in
            FileEditor(edit:item,browser:browser)
        }
        .alert(deleting.count == 1 ? "从设备永久删除此项？" : "从设备永久删除 \(deleting.count) 项？",
               isPresented:Binding(get:{!deleting.isEmpty},set:{if !$0 { deleting = [] }}),presenting:deleting) { items in
            Button("取消",role:.cancel){}
            Button("永久删除",role:.destructive) { browser.remove(items,s) }
        } message: { items in
            Text("\(s.device?.model ?? "") · \(path?.displayPath ?? "")\n" +
                 items.prefix(4).map(\.id).joined(separator:"\n") +
                 (items.count > 4 ? "\n…" : "") + "\n文件夹中的内容也将删除，操作无法撤销。")
        }
    }

    private var storage: some View {
        HStack(spacing:12) {
            Picker("位置",selection:Binding(get:{browser.isPrivate},set:{ value in
                if value {
                    browser.setPrivate(browser.package.isEmpty ? (s.activity?.package ?? "") : browser.package)
                    browser.refresh(s.client)
                } else { browser.resumeShared(s.client) }
            })) {
                Text("共享存储").tag(false)
                Text("应用私有目录").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width:220)
            if shared {
                if browser.volumes.count > 1 || path?.root != "/sdcard" {
                    Menu {
                        ForEach(browser.volumes) { volume in
                            Button(volume.name) { browser.go(Path(root:volume.id),s.client) }
                        }
                    } label: {
                        Label(browser.volume?.name ?? "选择存储",systemImage:"sdcard")
                    }.frame(maxWidth:180)
                } else {
                    Label("内部存储",systemImage:"internaldrive").foregroundColor(.muted)
                }
                Spacer(minLength:0)
                if let volume = browser.volume, let free = volume.free, let total = volume.total, total > 0 {
                    ViewThatFits {
                        HStack(spacing:12) {
                            ProgressView(value:1 - min(1,Double(free)/Double(total))).frame(width:78).controlSize(.small)
                            Text("可用 \(bytes(free)) / \(bytes(total))")
                        }
                        Text("可用 \(bytes(free))")
                    }.font(.system(size:12)).foregroundColor(.muted)
                }
            } else {
                TextField("输入可调试包名",text:$browser.package).field()
                    .onSubmit { openPackage() }
                Button("当前应用") {
                    Task {
                        await s.foreground(manual:true)
                        if let current = s.activity?.package { browser.package = current; openPackage() }
                    }
                }.buttonStyle(ActionStyle())
                Button("打开"){ openPackage() }.buttonStyle(ActionStyle(primary:true)).disabled(!Path.validPackage(browser.package))
            }
        }.frame(height:34)
    }

    private var toolbar: some View {
        HStack(spacing:9) {
            if shared {
                Button { chooseUpload() } label: { Label("上传",systemImage:"arrow.up.to.line") }
                    .buttonStyle(ActionStyle(primary:true)).disabled(!canWrite).help("上传文件或文件夹到当前目录")
            }
            Button { act(.download,selected) } label: {
                Label(shared ? "下载" : "导出",systemImage:"arrow.down.to.line")
            }.buttonStyle(ActionStyle(primary:!shared))
                .disabled(!usable || (!shared && selected.count != 1)).help("保存到 Mac")
            if shared {
                IconButton("folder.badge.plus","新建文件夹  ⇧⌘N") { edit = .create }
                    .keyboardShortcut("n",modifiers:[.command,.shift]).disabled(!canWrite)
                IconButton("pencil","重命名") { act(.rename,selected) }.disabled(!usable || selected.count != 1)
                IconButton("trash","删除所选项目  ⌘⌫") { act(.delete,selected) }.disabled(!usable)
            }
            Menu {
                Button("快速查看") { act(.preview,selected) }.disabled(!usable || selected.count != 1 || selected.first?.folder == true)
                Button("复制完整路径") { act(.copyPath,selected) }.disabled(selected.isEmpty)
                if shared {
                    Divider()
                    Button("复制") { act(.copy,selected) }.disabled(!usable)
                    Button("剪切") { act(.cut,selected) }.disabled(!usable)
                    Button("粘贴到当前目录") { act(.paste,[]) }.disabled(!canWrite)
                    Divider()
                    Button("前往文件夹…") { edit = .jump }.keyboardShortcut("g",modifiers:[.shift,.command])
                }
                Toggle("显示隐藏文件",isOn:$browser.showHidden).keyboardShortcut(".",modifiers:[.shift,.command])
            } label: { Image(systemName:"ellipsis.circle").font(.system(size:16)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多文件操作")
            Spacer(minLength:0)
            if shared { shortcuts }
            Search(prompt:"搜索此目录",query:$browser.query).frame(width:164).focused($finding)
                .background { Button("查找"){ finding = true }.keyboardShortcut("f").hidden() }
        }.frame(height:34)
    }

    private var shortcuts: some View {
        Menu {
            if let root = path?.root {
                Button("存储根目录") { browser.go(Path(root:root),s.client) }
                Divider()
                ForEach(["Download","DCIM","Pictures","Movies","Music","Documents","Android"],id:\.self) { name in
                    Button(name) { browser.go(Path(components:[name],root:root),s.client) }
                        .disabled(browser.topFolders[root]?.contains(name) == false)
                }
            }
            Divider()
            Button("前往文件夹…") { edit = .jump }
        } label: { Label("常用目录",systemImage:"star") }.fixedSize()
    }

    private var navigation: some View {
        HStack(spacing:2) {
            IconButton("chevron.left","后退") { browser.step(back:true,s.client) }
                .keyboardShortcut("[").disabled(!browser.canBack)
            IconButton("chevron.right","前进") { browser.step(back:false,s.client) }
                .keyboardShortcut("]").disabled(!browser.canForward)
            IconButton("arrow.up","上一级  ⌘↑") { act(.up,[]) }.disabled(path?.components.isEmpty != false)
            Divider().frame(height:16).padding(.horizontal,6)
            if let path {
                breadcrumb(path,0)
                if path.components.count > 3 {
                    Menu("…") {
                        ForEach(1...(path.components.count - 2),id:\.self) { index in
                            Button(path.components[index-1]) { ancestor(path,index) }
                        }
                    }.fixedSize().menuStyle(.borderlessButton).menuIndicator(.hidden)
                }
                ForEach(Array(path.components.indices.suffix(path.components.count > 3 ? 2 : 3)),id:\.self) { index in
                    Image(systemName:"chevron.right").font(.system(size:9,weight:.medium)).foregroundColor(.muted)
                    breadcrumb(path,index+1)
                }
                Spacer(minLength:0)
                IconButton("doc.on.doc","复制当前路径"){ s.copy(path.displayPath) }
                IconButton("arrow.clockwise","刷新目录和存储空间"){ browser.refresh(s.client) }.disabled(browser.loading)
            } else { Text("应用私有目录").foregroundColor(.muted); Spacer() }
        }.padding(.horizontal,10).frame(height:48)
    }

    private func breadcrumb(_ path: Path, _ count: Int) -> some View {
        Button { ancestor(path,count) } label: {
            Text(count == 0 ? path.package ?? path.root : path.components[count-1])
                .font(.system(size:13,weight:count == path.components.count ? .semibold : .regular))
                .foregroundColor(count == path.components.count ? .ink : .brand)
                .lineLimit(1).truncationMode(.middle).padding(.horizontal,5).frame(height:28)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(path.displayPath)
    }

    @ViewBuilder private var content: some View {
        if path == nil {
            Empty(icon:"folder.badge.gearshape",title:"选择调试应用",hint:"输入包名，或从「应用管理」打开私有目录。")
        } else if !browser.message.isEmpty {
            VStack {
                Empty(icon:"lock",title:"无法读取目录",hint:browser.message)
                Button("重新读取"){ browser.refresh(s.client) }.buttonStyle(ActionStyle()).padding(.bottom,22)
            }
        } else if let path {
            let visible = browser.visible
            FileTable(entries:visible,selection:$browser.selection,isPrivate:browser.isPrivate,
                      busy:s.busy || browser.loading,canPaste:browser.writable,action:act,
                      drop:{ urls,folder in browser.upload(urls,s,to:folder) }) { item,url,done in
                browser.promise(item,path:path,url:url,store:s,done:done)
            }.overlay {
                if browser.loading && visible.isEmpty {
                    ProgressView("正在读取目录…")
                } else if visible.isEmpty {
                    Empty(icon:browser.query.isEmpty ? "folder" : "magnifyingglass",
                          title:!browser.query.isEmpty ? "未找到匹配项" : (browser.entries.isEmpty ? "目录为空" : "只有隐藏文件"),
                          hint:!browser.query.isEmpty ? "更换关键词或清空搜索。" :
                            (browser.entries.isEmpty ? (shared ? "从 Finder 拖入文件或文件夹即可上传。" : "") : "在更多操作中打开「显示隐藏文件」。"))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if let progress = browser.progress {
            HStack(spacing:12) {
                Text("\(progress.index+1) / \(progress.count)").monospacedDigit()
                Text(progress.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
                ProgressView(value:progress.overall).frame(width:136).controlSize(.small)
                Text(progress.overall.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                Button(progress.cancelled ? "取消中…" : "取消"){ browser.cancel() }.disabled(progress.cancelled).buttonStyle(TextAction())
            }.padding(.horizontal,16).frame(height:44)
        } else {
            HStack(spacing:8) {
                if browser.loading { ProgressView().controlSize(.small) }
                if selected.isEmpty {
                    Text("\(browser.visible.count) 项")
                } else {
                    Text("已选 \(selected.count) 项")
                    if selected.allSatisfy({ !$0.folder && !$0.link }) {
                        Text("·  " + bytes(selected.reduce(0) { $0 + $1.size }))
                    }
                }
                Spacer()
                if shared, let clip = browser.clipboard {
                    Button("\(clip.move ? "移动" : "复制") \(clip.items.count) 项到这里"){ act(.paste,[]) }
                        .buttonStyle(TextAction()).disabled(!canWrite)
                    IconButton("xmark","取消粘贴"){ browser.clearClipboard() }
                } else if shared {
                    Text("与 Finder 双向拖放  ·  空格预览  ·  同名保留两份").lineLimit(1)
                } else {
                    Text("run-as 只读  ·  文件夹导出为 TAR").lineLimit(1)
                }
            }.font(.system(size:12)).foregroundColor(.muted).padding(.horizontal,16).frame(height:40)
        }
    }

    private func bytes(_ n: Int64) -> String { n == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount:n,countStyle:.file) }
    private func ancestor(_ path: Path, _ count: Int) {
        var target = path
        target.components = Array(path.components.prefix(count))
        browser.go(target,s.client)
    }
    private func openPackage() {
        guard Path.validPackage(browser.package) else { return }
        browser.setPrivate(browser.package)
        browser.refresh(s.client)
    }
    private func chooseUpload() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "上传"
        panel.message = "上传到 " + (path?.displayPath ?? "")
        if panel.runModal() == .OK { browser.upload(panel.urls,s) }
    }
    private func save(_ path: Path, _ items: [Entry]) {
        guard let item = items.first else { return }
        if path.package != nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = item.id + (item.folder ? ".tar" : "")
            panel.prompt = "导出"
            panel.canCreateDirectories = true
            if panel.runModal() == .OK, let url = panel.url, s.files === browser {
                s.perform("正在导出文件") { c in
                    try await c.export(path,item,to:url)
                    s.toast("导出完成",file:url)
                }
            }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "下载到这里"
            panel.message = "下载 \(items.count) 项到 Mac，同名项目将自动保留两份。"
            panel.directoryURL = FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first
            if panel.runModal() == .OK, let directory = panel.url { browser.download(items,into:directory,store:s) }
        }
    }
    private func act(_ action: FileAction, _ items: [Entry]) {
        guard var path, s.files === browser else { return }
        switch action {
        case .open,.preview:
            guard let item = items.first, !item.link else { return }
            if item.folder { path.components.append(item.id); browser.go(path,s.client) }
            else { browser.quickLook(item,store:s) }
        case .up: if !path.components.isEmpty { ancestor(path,path.components.count-1) }
        case .refresh: browser.refresh(s.client)
        case .download: save(path,items)
        case .newFolder: edit = .create
        case .rename: if let item = items.first { edit = .rename(item) }
        case .delete: deleting = items
        case .copy,.cut: browser.copy(items,move:action == .cut,store:s)
        case .paste: browser.paste(s)
        case .copyPath: s.copy(items.map { path.displayPath + "/" + $0.id }.joined(separator:"\n"))
        }
    }
}

private enum FileEdit: Identifiable {
    case create, rename(Entry), jump
    var id: String {
        switch self {
        case .create: return "新建文件夹"
        case .rename: return "重命名"
        case .jump: return "前往文件夹"
        }
    }
    var entry: Entry? { if case .rename(let item) = self { return item }; return nil }
    var isJump: Bool { if case .jump = self { return true }; return false }
}

private struct FileEditor: View {
    let edit: FileEdit
    @ObservedObject var browser: FileBrowser
    @EnvironmentObject private var s: Store
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @FocusState private var focused: Bool

    private var destination: Path? {
        var value = input
        if value == "/storage/emulated/0" || value.hasPrefix("/storage/emulated/0/") {
            value = "/sdcard" + value.dropFirst("/storage/emulated/0".count)
        }
        guard let volume = browser.volumes.first(where: { value == $0.id || value.hasPrefix($0.id + "/") }) else { return nil }
        let parts = value.dropFirst(volume.id.count).split(separator:"/").map(String.init)
        return parts.allSatisfy(Path.valid) ? Path(components:parts,root:volume.id) : nil
    }
    private var error: String? {
        if edit.isJump { return destination == nil ? "请填写 /sdcard 或已挂载 SD 卡下的完整目录路径。" : nil }
        if !Path.valid(input) || input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || input.utf8.count > 255 {
            return "名称不能为空、包含斜杠或超过 255 字节。"
        }
        if input != edit.entry?.id && browser.entries.contains(where:{ $0.id.lowercased() == input.lowercased() }) {
            return "该目录已有同名项目。"
        }
        return nil
    }

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text(edit.id).font(.title2.bold())
            Text(browser.path?.displayPath ?? "").mono().foregroundColor(.muted).lineLimit(1).truncationMode(.middle)
            TextField(edit.isJump ? "目录路径" : "名称",text:$input).field().focused($focused)
            if let error, !input.isEmpty { Text(error).foregroundColor(.ruby) }
            HStack {
                Spacer()
                Button("取消"){ dismiss() }.keyboardShortcut(.cancelAction)
                Button(edit.isJump ? "前往" : "确定") {
                    if edit.isJump, let destination { browser.go(destination,s.client) }
                    else { browser.saveName(input,original:edit.entry,store:s) }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(error != nil || input == edit.entry?.id || (!edit.isJump && s.busy))
            }
        }.padding(24).frame(width:430).onAppear {
            input = edit.isJump ? (browser.path?.displayPath ?? "/sdcard") + "/" : (edit.entry?.id ?? "")
            focused = true
        }
    }
}
