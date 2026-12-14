import SwiftUI

struct FilesView: View {
    @EnvironmentObject var s: Store
    @State private var isPrivate = true
    @State private var input = ""
    @State private var path: Path?
    @State private var entries: [Entry] = []
    @State private var message = ""
    @State private var loading = false
    @State private var search = ""
    @State private var request = UUID()
    var filtered: [Entry] { entries.filter{ search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) } }
    func reset() { request = UUID(); path = nil; entries = []; message = ""; search = ""; loading = false }
    func load(_ location: Path) {
        let client = s.client
        reset()
        let token = request
        path = location; loading = true
        Task {
            defer { if token == request { loading = false } }
            do {
                let result = try await client.list(location)
                if token == request { entries = result }
            } catch { if token == request { message = error.localizedDescription } }
        }
    }
    func save(_ item: Entry) {
        guard let path else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.id + (item.folder ? ".tar" : "")
        panel.prompt = "导出"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            s.perform("正在导出文件") { c in
                try await c.export(path,item,to:url)
                s.toast("导出完成",file:url)
            }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack(spacing:12) {
                Picker("",selection:$isPrivate) {
                    Text("应用私有目录").tag(true); Text("共享存储").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width:222)
                    .onChange(of:isPrivate) { _,v in reset(); if !v { load(Path()) } }
                Spacer()
                if isPrivate {
                    TextField("输入可调试包名",text:$input).field()
                        .onSubmit { if Path.validPackage(input) { load(Path(package:input)) } }
                        .onChange(of:input){ _,value in if path?.package != value { reset() } }
                    Button("当前应用"){
                        Task {
                            await s.foreground(manual:true)
                            if let current = s.activity?.package { input = current; load(Path(package:current)) }
                        }
                    }.buttonStyle(ActionStyle())
                    Button("打开"){ load(Path(package:input)) }.buttonStyle(ActionStyle(primary:true)).disabled(!Path.validPackage(input))
                }
            }
            Text(isPrivate ? "通过 run-as 读取可调试应用的文件。单个文件按原格式导出，文件夹导出为 TAR。" : "浏览 /sdcard 中可读取的文件。可在 DCIM 或 Movies 中选择已有的视频并导出到 Mac。")
                .font(.system(size:12)).foregroundColor(.muted)
            VStack(spacing:0) {
                HStack(spacing:6) {
                    IconButton("chevron.left","上一级") {
                        if var p = path, !p.components.isEmpty { p.components.removeLast(); load(p) }
                    }.disabled(path?.components.isEmpty ?? true)
                    IconButton("house","根目录"){ if let p = path { load(Path(package:p.package)) } }.disabled(path == nil)
                    Text(([isPrivate ? (path?.package ?? "应用目录") : "/sdcard"] + (path?.components ?? [])).joined(separator:"/"))
                        .mono().lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Search(prompt:"搜索此目录",query:$search).frame(width:165)
                    IconButton("arrow.clockwise","刷新"){ if let p = path { load(p) } }.disabled(path == nil || loading)
                }.padding(12)
                Divider()
                if loading { ProgressView("正在读取目录…").frame(maxWidth:.infinity,maxHeight:.infinity) }
                else if path == nil { Empty(icon:"folder.badge.gearshape",title:"选择调试应用",hint:"输入包名，或从「应用管理」打开私有目录。") }
                else if !message.isEmpty { Empty(icon:"lock",title:"无法读取目录",hint:message) }
                else if filtered.isEmpty { Empty(icon:"folder",title:search.isEmpty ? "目录为空" : "未找到匹配项",hint:"") }
                else {
                    HStack {
                        Text("名称"); Spacer(); Text("大小").frame(width:90,alignment:.trailing)
                        Text("修改时间").frame(width:145); Text("导出").frame(width:32)
                    }.font(.system(size:12)).foregroundColor(.muted).rowLine()
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(filtered) { item in
                                HStack {
                                    Button {
                                        if var p = path, item.folder { p.components.append(item.id); load(p) }
                                        else if !item.link { save(item) }
                                    } label: {
                                        HStack {
                                            Image(systemName:item.folder ? "folder.fill" : (item.link ? "link":"doc")).foregroundColor(item.folder ? .brand : .muted)
                                            Text(item.id).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).disabled(item.link).help(item.id)
                                    Text(item.folder || item.link ? "—" : ByteCountFormatter.string(fromByteCount:item.size,countStyle:.file)).frame(width:90,alignment:.trailing)
                                    Text(item.date?.formatted(date:.numeric,time:.shortened) ?? "—").frame(width:145).foregroundColor(.muted)
                                    IconButton("square.and.arrow.down",item.folder ? "导出 TAR" : "导出文件"){ save(item) }.frame(width:32).disabled(s.busy || item.link)
                                }.rowLine().contextMenu {
                                    Button("复制名称"){ s.copy(item.id) }
                                    Button("导出到 Mac…"){ save(item) }.disabled(item.link || s.busy)
                                }
                            }
                        }
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).card()
        }.onAppear {
            input = s.package.isEmpty ? (s.activity?.package ?? "") : s.package
            if !input.isEmpty { load(Path(package:input)) }
        }
    }
}

struct PropertiesView: View {
    @EnvironmentObject var s: Store
    @State private var properties: [Property] = []
    @State private var query = ""
    @State private var editing: Property?
    @State private var loading = false
    @State private var filter = 0
    var filtered: [Property] {
        properties.filter { item in
            (filter == 0 || (filter == 1 && item.id.hasPrefix("debug.")) || (filter == 2 && item.id.hasPrefix("persist.")) || (filter == 3 && item.readOnly)) &&
            (query.isEmpty || item.id.localizedCaseInsensitiveContains(query) || item.value.localizedCaseInsensitiveContains(query))
        }
    }
    func refresh() {
        let client = s.client
        loading = true
        Task {
            defer { loading = false }
            do { properties = try await client.properties() }
            catch { s.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:12) {
                Search(prompt:"搜索属性名或值",query:$query)
                Picker("",selection:$filter) {
                    Text("全部").tag(0); Text("debug.*").tag(1); Text("persist.*").tag(2); Text("ro.*").tag(3)
                }.labelsHidden().frame(width:117)
                Button { editing = Property(id:"",value:"") } label:{ Label("设置属性",systemImage:"plus") }.buttonStyle(ActionStyle(primary:true)).disabled(s.busy)
                IconButton("arrow.clockwise","刷新属性"){ refresh() }.disabled(loading)
            }
            Text("通过 getprop 读取，setprop 写入后回读验证。ro.* 只读，其他属性受设备系统权限限制。").font(.system(size:12)).foregroundColor(.muted)
            VStack(spacing:0) {
                HStack {
                    Text("属性名 · \(filtered.count)").frame(maxWidth:.infinity,alignment:.leading)
                    Text("属性值").frame(maxWidth:.infinity,alignment:.leading)
                    Text("操作").frame(width:70)
                }.foregroundColor(.muted).rowLine()
                if loading { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity) }
                else if filtered.isEmpty { Empty(icon:"magnifyingglass",title:"未找到属性",hint:"试试其他关键字或筛选条件。") }
                else {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(filtered) { property in
                                HStack {
                                    Text(property.id).mono().lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading).help(property.id).textSelection(.enabled)
                                    Text(property.value).mono().lineLimit(1).frame(maxWidth:.infinity,alignment:.leading).help(property.value).textSelection(.enabled)
                                    HStack {
                                        IconButton("doc.on.doc","复制值"){ s.copy(property.value) }
                                        IconButton(property.readOnly ? "lock" : "pencil",property.readOnly ? "只读" : "编辑"){ editing = property }.disabled(property.readOnly || s.busy)
                                    }.frame(width:70)
                                }.rowLine().contextMenu {
                                    Button("复制属性名"){ s.copy(property.id) }
                                    Button("复制值"){ s.copy(property.value) }
                                }
                            }
                        }
                    }
                }
            }.card()
        }.onAppear { refresh() }.sheet(item:$editing) { p in
            EditProperty(property:p,properties:properties) { refresh() }
        }
    }
}

struct EditProperty: View {
    let property: Property, properties: [Property]
    var done: () -> Void
    @EnvironmentObject var s: Store
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var value = ""
    @State private var message = ""
    @State private var confirming = false
    var original: String? { properties.first{ $0.id == name }?.value }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text("设置系统属性").font(.title2.bold())
            TextField("属性名，例如 debug.example",text:$name).field().disabled(!property.id.isEmpty)
            Text("原值  " + (original ?? "未设置")).mono().textSelection(.enabled).lineLimit(4)
            TextField("新的属性值",text:$value).field()
            Text("修改可能影响系统或应用行为。persist.* 可能在重启后保留。").foregroundColor(.muted)
            if !message.isEmpty { Text(message).foregroundColor(.ruby).textSelection(.enabled) }
            HStack { Spacer()
                Button("取消"){ dismiss() }.keyboardShortcut(.cancelAction)
                Button("写入…"){ confirming = true }.disabled(!Client.writable(name,value) || original == value || (original == nil && value.isEmpty))
            }
        }.padding(25).frame(width:470).disabled(s.busy).interactiveDismissDisabled(s.busy)
            .onAppear { name = property.id; value = property.value }
            .alert("确认写入当前设备？",isPresented:$confirming) {
                Button("取消",role:.cancel){}
                Button("确认写入") {
                    s.perform("写入属性") { c in
                        do {
                            try await c.set(name,value:value)
                            dismiss(); done(); s.toast("属性已写入并验证")
                        } catch { message = error.localizedDescription }
                    }
                }
            } message: { Text("\(s.device?.model ?? "")\n\(name) = \(value)") }
    }
}
