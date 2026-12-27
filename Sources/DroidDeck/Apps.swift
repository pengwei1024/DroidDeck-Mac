import SwiftUI
import UniformTypeIdentifiers

struct AppsView: View {
    @EnvironmentObject var s: Store
    @State private var apps: [InstalledApp] = []
    @State private var labels: [String:String]?
    @State private var refreshID = UUID()
    @State private var readingNames = false
    @State private var namesUnavailable = false
    @State private var query = ""
    @State private var stop = ""
    @State private var all = false
    @State private var loading = false
    @State private var apk: URL?
    var filtered: [InstalledApp] {
        let search = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return apps.filter { $0.matches(search) }
    }
    func refresh(reloadNames: Bool = true) {
        if reloadNames { labels = nil }
        refreshID = UUID()
    }
    private func load(_ request: UUID) async {
        let c = s.client
        loading = true
        readingNames = false
        namesUnavailable = false
        do {
            let text = try await c.text(["pm","list","packages","--user","current"] + (all ? [] : ["-3"]))
            guard !Task.isCancelled, request == refreshID, c.serial == s.selected else { return }
            apps = InstalledApp.list(text,labels:labels ?? [:])
            loading = false
            guard labels == nil, !apps.isEmpty else { return }
            readingNames = true
            let names = try? await c.appLabels()
            guard !Task.isCancelled, request == refreshID, c.serial == s.selected else { return }
            readingNames = false
            namesUnavailable = names?.isEmpty != false
            if let names, !names.isEmpty {
                labels = names
                apps = InstalledApp.list(text,labels:names)
            }
        } catch {
            guard !Task.isCancelled, request == refreshID, c.serial == s.selected else { return }
            loading = false
            s.error = error.localizedDescription
        }
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension:"apk") ?? .data]
        panel.prompt = "选择 APK"
        if panel.runModal() == .OK { apk = panel.url }
    }
    func launch(_ name: String) {
        s.perform("启动应用") { c in
            let result = try await c.text(["monkey","-p",name,"-c","android.intent.category.LAUNCHER","1"])
            guard result.contains("Events injected: 1") else { throw Failure("没有找到可启动的入口。\n" + result) }
            await s.foreground()
            s.toast("已发送启动请求")
        }
    }
    private func exportPackage(_ name: String) {
        s.exportPackage(name) { plan in
            let panel = NSSavePanel()
            let ext = plan.fileExtension
            panel.title = "导出安装包"
            panel.prompt = "导出"
            panel.nameFieldStringValue = "\(plan.package).\(ext)"
            panel.allowedContentTypes = [UTType(filenameExtension:ext) ?? .data]
            panel.canCreateDirectories = true
            panel.message = plan.paths.count > 1
                ? "此应用包含 \(plan.paths.count) 个 APK。将基础包和分包一起保存为 ZIP，不含用户数据。"
                : "保存设备上的原始 APK，不含用户数据。"
            return panel.runModal() == .OK ? panel.url : nil
        }
    }
    var body: some View {
        let rows = filtered
        VStack(spacing:16) {
            HStack(spacing:12) {
                Search(prompt:"搜索应用名称或包名",query:$query)
                Picker("",selection:$all) { Text("第三方").tag(false); Text("全部应用").tag(true) }
                    .labelsHidden().pickerStyle(.segmented).frame(width:162).disabled(loading).onChange(of:all){ _,_ in refresh(reloadNames:false) }
                Button { choose() } label:{ Label("安装 APK",systemImage:"plus") }.buttonStyle(ActionStyle(primary:true)).disabled(s.busy)
                IconButton("arrow.clockwise","刷新应用"){ refresh() }.disabled(loading)
            }
            VStack(spacing:0) {
                HStack {
                    Text("应用名称 / 包名 · \(rows.count)")
                    if readingNames {
                        ProgressView().controlSize(.mini)
                        Text("正在读取名称…").font(.caption)
                    } else if namesUnavailable {
                        Text("未能读取名称，已显示包名").font(.caption)
                    }
                    Spacer()
                    Text("应用操作").font(.system(size:12))
                }.foregroundColor(.muted).rowLine()
                if loading || (readingNames && rows.isEmpty) { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity) }
                else if rows.isEmpty { Empty(icon:"square.stack.3d.up",title:"未找到应用",hint:"可切换到全部应用，或调整搜索词。") }
                else {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(rows) { app in
                                let name = app.id
                                HStack(spacing:11) {
                                    BadgeIcon(icon:"square.stack.3d.up",color:.brand,size:32)
                                    VStack(alignment:.leading,spacing:3) {
                                        HStack(spacing:7) {
                                            if let label = app.label {
                                                Text(label).font(.system(size:14,weight:.semibold)).lineLimit(1).help(label)
                                            } else {
                                                Text(name).mono(13).lineLimit(1).truncationMode(.middle).help(name)
                                            }
                                            if name == s.activity?.package {
                                                Text("前台").foregroundColor(.mintText).font(.caption).fixedSize()
                                            }
                                        }
                                        if app.label != nil {
                                            Text(name).mono(12).foregroundColor(.muted).lineLimit(1).truncationMode(.middle).help(name)
                                        }
                                    }.textSelection(.enabled).frame(minHeight:55,alignment:.leading)
                                    Spacer()
                                    IconButton("doc.on.doc","复制包名"){ s.copy(name) }
                                    IconButton("play","启动应用"){ launch(name) }.disabled(s.busy)
                                    IconButton("stop","强制停止"){ stop = name }.disabled(s.busy)
                                    Button { exportPackage(name) } label: {
                                        Label("导出安装包",systemImage:"square.and.arrow.down")
                                    }.buttonStyle(TextAction()).fixedSize().disabled(s.busy)
                                    Button("私有目录"){ s.openFiles(name) }.buttonStyle(TextAction())
                                }.rowLine()
                            }
                        }
                    }
                }
            }.card()
        }.task(id:refreshID) { await load(refreshID) }
            .alert("强制停止应用？",isPresented:Binding(get:{!stop.isEmpty},set:{if !$0 { stop = "" }})) {
                Button("取消",role:.cancel){}
                Button("停止",role:.destructive) {
                    let name = stop
                    s.perform("正在停止应用") { c in
                        try await c.text(["am","force-stop",name])
                        await s.foreground()
                        s.toast("已停止 " + name)
                    }
                }
            } message: { Text((labels?[stop].map { $0 + "\n" } ?? "") + stop + "\n未保存的数据可能丢失。") }
            .alert("在当前设备安装 APK？",isPresented:Binding(get:{apk != nil},set:{if !$0 { apk = nil }})) {
                Button("取消",role:.cancel){}
                Button("安装") {
                    guard let file = apk else { return }
                    s.perform("正在安装 APK") { c in
                        let data = try await c.tools.run(["-s",c.serial,"install","-r",file.path],timeout:300)
                        let result = String(decoding:data,as:UTF8.self)
                        guard result.contains("Success") else { throw Failure(result) }
                        refresh(); s.toast("APK 安装成功")
                    }
                }
            } message: { Text((apk?.lastPathComponent ?? "") + "\n若存在同包名应用，将尝试覆盖安装并保留数据。") }
    }
}

struct LogsView: View {
    @EnvironmentObject var s: Store
    @State private var level = "I"
    @State private var query = ""
    @State private var message = ""
    @State private var logs: [String] = []
    @State private var auto = false
    @State private var loading = false
    var visible: [String] { logs.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) } }
    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let lines = try await s.client.text(["logcat","-d","-t","800","-v","threadtime","*:"+level])
            logs = lines.components(separatedBy:.newlines).filter{ !$0.isEmpty && !$0.hasPrefix("---------") }.reversed()
            message = ""
        } catch { message = error.localizedDescription; auto = false }
    }
    func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "logcat.txt"
        let data = visible.reversed().joined(separator:"\n")
        if panel.runModal() == .OK, let file = panel.url {
            do { try data.write(to:file,atomically:true,encoding:.utf8); s.toast("日志已导出",file:file) }
            catch { s.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:13) {
                Search(prompt:"查找日志内容、PID、标签",query:$query)
                Picker("",selection:$level) {
                    ForEach(["Verbose","Debug","Info","Warn","Error","Fatal"],id:\.self) { name in Text(name).tag(String(name.prefix(1))) }
                }.labelsHidden().frame(width:100).disabled(loading).onChange(of:level){ _,_ in Task{ await load() } }
                Toggle("自动刷新",isOn:$auto).toggleStyle(.switch).controlSize(.small)
                IconButton("arrow.clockwise","刷新"){ Task { await load() } }.disabled(loading)
                Button("导出日志"){ export() }.buttonStyle(ActionStyle()).disabled(visible.isEmpty)
            }
            Text("Logcat  ·  最近 800 条记录中所选级别及以上的日志，最新在前。导出时按时间正序保存。").foregroundColor(.muted).font(.system(size:12))
            if !message.isEmpty { Empty(icon:"exclamationmark.triangle",title:"未能读取日志",hint:message).card() }
            else if visible.isEmpty { Empty(icon:"terminal",title:loading ? "读取中…" : "暂无匹配日志",hint:"").card() }
            else {
                let rows = visible
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) {
                        ForEach(rows.indices,id:\.self) { i in
                            let line = rows[i]
                            Text(line).mono(12).textSelection(.enabled)
                                .foregroundColor(line.contains(" E ") || line.contains(" F ") ? .ruby : (line.contains(" W ") ? .orange : .ink))
                                .padding(.vertical,6).padding(.horizontal,13).frame(maxWidth:.infinity,alignment:.leading)
                                .background(i%2 == 0 ? Color.sidebar.opacity(0.6) : Color.clear)
                                .contextMenu { Button("复制此行"){ s.copy(line) } }
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius:12)).card(12)
            }
        }.task {
            await load()
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(2)) } catch { break }
                if auto { await load() }
            }
        }
    }
}
