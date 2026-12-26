import SwiftUI

struct MCPIndicator: View {
    @ObservedObject var service: MCPService
    var body: some View {
        HStack(spacing:9) {
            Circle().fill(service.port != nil ? Color.mintText : (service.failure == nil ? .muted : .ruby))
                .frame(width:7,height:7)
            Text("MCP").fontWeight(.medium)
            Text(service.status).lineLimit(1).foregroundColor(.muted)
            if service.port != nil && service.shellEnabled {
                Image(systemName:"terminal.fill").foregroundColor(.muted).help("已允许本机程序执行 ADB Shell 命令")
            }
        }.font(.system(size:12)).frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct MCPSettings: View {
    @EnvironmentObject private var store: Store
    @ObservedObject var service: MCPService
    @State private var editing = false
    @State private var port = ""
    var valid: Bool { (UInt16(port) ?? 0) >= 1024 }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:18) {
                Label("UIAutomator2",systemImage:"point.3.connected.trianglepath.dotted").heading()
                MCPIndicator(service:service)
                Button { store.page = .mcp } label: {
                    Label("能力列表", systemImage:"list.bullet.rectangle")
                }.buttonStyle(TextAction()).fixedSize()
                Button("更改端口…") {
                    let saved = UserDefaults.standard.integer(forKey:"mcpPort")
                    port = String(service.port.map(Int.init) ?? (saved > 0 ? saved : Int(MCPService.defaultPort)))
                    editing = true
                }.buttonStyle(TextAction())
                Button(service.port == nil ? "启动服务" : "暂停服务") {
                    if service.port == nil { service.start(store:store) } else { service.stop() }
                }.buttonStyle(ActionStyle()).disabled(service.starting)
            }
            if let url = service.endpoint {
                HStack(spacing:10) {
                    Text("Streamable HTTP").foregroundColor(.muted)
                    Text(url).mono().textSelection(.enabled)
                    Spacer()
                    Button("复制地址") { store.copy(url) }.buttonStyle(TextAction())
                    Menu("复制配置") {
                        Button("MCP 客户端 · JSON") {
                            store.copy(#"{"mcpServers":{"uiautomator2":{"type":"http","url":"\#(url)"}}}"#)
                        }
                        Button("Codex · TOML") {
                            store.copy("[mcp_servers.uiautomator2]\nurl = \"\(url)\"")
                        }
                    }.fixedSize()
                }.padding(12).background(Color.sidebar,in:RoundedRectangle(cornerRadius:10))
            }
            if let error = service.failure {
                Text(error).foregroundColor(.ruby).textSelection(.enabled)
            }
            MCPShellToggle(service:service)
            if service.watcherCount > 0 {
                HStack {
                    Label("已启用 \(service.watcherCount) 个界面监听，弹窗规则可自动点击控件。", systemImage:"eye")
                    Spacer()
                    Button("停止全部监听") { service.stopWatchers() }.buttonStyle(TextAction())
                }
            }
            Text("随 DroidDeck 打开，退出时关闭。本机程序无需密钥即可读取屏幕并操作当前设备。手机端代理按需启动，空闲 15 秒后关闭。切换设备会清除监听。请在可信网络中使用。")
                .foregroundColor(.muted).fixedSize(horizontal:false,vertical:true).lineSpacing(4)
        }.padding(22).card().sheet(isPresented:$editing) {
            VStack(alignment:.leading,spacing:16) {
                Text("MCP 本机端口").font(.title2.bold())
                TextField("1024 – 65535",text:$port).field()
                Text("应用后会重新启动服务，请同步更新客户端连接地址。").foregroundColor(.muted)
                HStack {
                    Button("恢复默认") { port = String(MCPService.defaultPort) }.buttonStyle(TextAction())
                    Spacer()
                    Button("取消"){ editing = false }.keyboardShortcut(.cancelAction)
                    Button("应用"){
                        guard let number = UInt16(port), valid else { return }
                        UserDefaults.standard.set(Int(number),forKey:"mcpPort")
                        service.stop()
                        service.start(store:store)
                        editing = false
                    }.keyboardShortcut(.defaultAction).disabled(!valid)
                }
            }.padding(24).frame(width:400)
        }
    }
}

struct MCPShellToggle: View {
    @ObservedObject var service: MCPService
    var body: some View {
        HStack(spacing:12) {
            Image(systemName:"terminal").font(.system(size:18)).foregroundColor(.muted)
            VStack(alignment:.leading,spacing:4) {
                Text("ADB Shell").fontWeight(.semibold)
                Text("开启后，本机程序可通过 MCP 在当前设备上执行命令，包括修改设置和删除文件。")
                    .font(.system(size:12)).foregroundColor(.muted).fixedSize(horizontal:false,vertical:true)
            }
            Spacer()
            Toggle("ADB Shell",isOn:$service.shellEnabled).toggleStyle(.switch).labelsHidden()
        }
    }
}
