import SwiftUI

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
