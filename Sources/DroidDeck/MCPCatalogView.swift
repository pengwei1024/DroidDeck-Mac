import SwiftUI

private extension MCPCatalog.Category {
    var icon: String {
        switch self {
        case .device: return "iphone"
        case .elements: return "scope"
        case .touch: return "hand.tap"
        case .scroll: return "arrow.up.arrow.down"
        case .input: return "keyboard"
        case .system: return "switch.2"
        case .watch: return "eye"
        case .adb: return "terminal"
        }
    }
}

struct MCPCatalogView: View {
    @EnvironmentObject private var store: Store
    @State private var query = ""
    @State private var category: MCPCatalog.Category?
    @State private var readOnly = false
    @State private var selection: String?
    @FocusState private var searching: Bool

    var body: some View {
        let matches = MCPCatalog.results(query:query,category:category,readOnly:readOnly)
        let current = matches.first(where:{ $0.id == selection }) ?? matches.first
        VStack(spacing:16) {
            HStack(spacing:14) {
                Search(prompt:"搜索工具、中文说明或参数",query:$query).focused($searching)
                Picker("能力分类",selection:$category) {
                    Text("全部分类").tag(nil as MCPCatalog.Category?)
                    ForEach(MCPCatalog.Category.allCases,id:\.self) { group in
                        Text(group.rawValue).tag(Optional(group))
                    }
                }.labelsHidden().frame(width:115)
                Toggle("仅只读",isOn:$readOnly).toggleStyle(.checkbox).fixedSize()
                Button { store.page = .settings } label: {
                    Label("服务设置",systemImage:"gearshape")
                }.buttonStyle(ActionStyle())
            }
            Group {
                if let current {
                    HStack(spacing:0) {
                        toolList(matches, current:current.id).frame(width:248)
                        Rectangle().fill(Color.line).frame(width:1)
                        MCPToolDetail(entry:current).id(current.id)
                    }
                } else {
                    VStack(spacing:12) {
                        Image(systemName:"magnifyingglass").font(.system(size:30)).foregroundColor(.muted)
                        Text("没有匹配的工具").heading()
                        Button("清除搜索和筛选") {
                            query = ""
                            category = nil
                            readOnly = false
                        }.buttonStyle(TextAction())
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }.clipShape(RoundedRectangle(cornerRadius:15)).card()
        }
        .onKeyPress(.init("f"), phases:.down) { key in
            guard key.modifiers == .command else { return .ignored }
            searching = true
            return .handled
        }
    }

    private func toolList(_ results: [MCPCatalog.Entry], current: String) -> some View {
        let groups = Dictionary(grouping:results,by:\.category)
        return VStack(spacing:0) {
            HStack {
                Text("工具列表").font(.system(size:13,weight:.semibold))
                Spacer()
                Text("\(results.count) 个工具").font(.system(size:12)).foregroundColor(.muted)
            }.padding(.horizontal,16).frame(height:44)
            Divider()
            ScrollViewReader { proxy in
                List(selection:Binding<String?>(get:{ current },set:{ selection = $0 })) {
                    ForEach(MCPCatalog.Category.allCases,id:\.self) { group in
                        if let items = groups[group] {
                            Section {
                                ForEach(items) { entry in
                                    VStack(alignment:.leading,spacing:4) {
                                        Text(entry.guide.title).font(.system(size:13,weight:.medium))
                                        Text(entry.id).mono(11).opacity(0.76).lineLimit(1)
                                    }
                                    .frame(maxWidth:.infinity,alignment:.leading)
                                    .padding(.leading,6).padding(.vertical,5).contentShape(Rectangle())
                                    .tag(entry.id).listRowSeparator(.hidden)
                                }
                            } header: {
                                HStack(spacing:6) {
                                    Image(systemName:group.icon)
                                    Text(group.rawValue)
                                    Spacer()
                                    Text("\(items.count)").monospacedDigit()
                                }.font(.system(size:11,weight:.medium)).foregroundColor(.muted).padding(.leading,6)
                            }
                        }
                    }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .onChange(of:results.map(\.id)) { _,_ in proxy.scrollTo(current,anchor:.top) }
            }
        }
    }
}

private struct MCPToolDetail: View {
    @EnvironmentObject private var store: Store
    let entry: MCPCatalog.Entry

    var body: some View {
        let tool = entry.tool
        ScrollView {
            VStack(alignment:.leading,spacing:17) {
                HStack(spacing:12) {
                    BadgeIcon(icon:entry.category.icon,color:.brand,size:44)
                    VStack(alignment:.leading,spacing:2) {
                        Text(entry.guide.title).font(.system(size:18,weight:.semibold))
                        HStack(spacing:4) {
                            Text(entry.id).mono(12).foregroundColor(.brand).textSelection(.enabled)
                            IconButton("doc.on.doc","复制工具名") { store.copy(entry.id) }
                        }
                    }
                    Spacer(minLength:2)
                    let color = tool.readOnly ? Color.mintText : .violet
                    Text(tool.readOnly ? "只读" : "操作")
                        .font(.system(size:11,weight:.medium)).foregroundColor(color)
                        .padding(.horizontal,9).padding(.vertical,4)
                        .background(color.opacity(0.10),in:Capsule())
                }
                Text(entry.guide.summary).lineSpacing(4).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                if case .adb(let permission) = tool.group {
                    MCPPermissionRow(service:store.mcp,permission:permission)
                        .padding(14).background(Color.sidebar,in:RoundedRectangle(cornerRadius:10))
                }
                Divider()
                HStack {
                    Text("调用示例").fontWeight(.semibold)
                    Text("tools/call").mono(11).foregroundColor(.muted)
                    Spacer()
                    Button { store.copy(entry.example) } label: {
                        Label("复制示例",systemImage:"doc.on.doc")
                    }.buttonStyle(TextAction())
                }
                Text(entry.example).mono(12).lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true).padding(14)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .background(Color.canvas,in:RoundedRectangle(cornerRadius:10))
                HStack {
                    Text("输入参数").fontWeight(.semibold)
                    Text("\(tool.fields.count)").foregroundColor(.muted)
                    Spacer()
                    if !tool.fields.isEmpty {
                        Button("复制 Schema") { store.copy(MCPCatalog.json(tool.inputSchema)) }.buttonStyle(TextAction())
                    }
                }
                if tool.fields.isEmpty {
                    Text("此工具无需传入参数。").foregroundColor(.muted)
                } else {
                    if entry.category == .elements || entry.id == "scroll_to" {
                        Text(entry.id == "scroll_to" ? "请提供目标控件的原生选择条件。" : "请提供控件选择条件。XPath 不能与原生条件混用。")
                            .font(.system(size:12)).foregroundColor(.muted)
                    }
                    VStack(spacing:0) {
                        ForEach(entry.parameters,id:\.self) { name in
                            if let field = tool.fields[name] {
                                Divider()
                                parameter(name,field)
                            }
                        }
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(22)
        }.frame(maxWidth:.infinity)
    }

    private func parameter(_ name: String, _ field: MCPService.Object) -> some View {
        let constraint = MCPCatalog.constraints(field)
        let required = entry.tool.required.contains(name)
        return VStack(alignment:.leading,spacing:6) {
            HStack(spacing:9) {
                Text(name).mono(12).textSelection(.enabled)
                Text(MCPCatalog.fieldType(field)).foregroundColor(.muted)
                Spacer()
                Text(required ? "必填" : "可选").foregroundColor(required ? .brand : .muted)
            }
            if !constraint.isEmpty {
                Text(constraint).foregroundColor(.muted).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            } else if name == "serial" {
                Text("指定设备序列号，须与当前所选设备一致。").foregroundColor(.muted)
            }
        }.font(.system(size:12)).padding(.vertical,10)
    }
}
