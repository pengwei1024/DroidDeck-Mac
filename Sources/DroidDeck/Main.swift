import SwiftUI

@main
struct DroidDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject var store = Store()
    var body: some Scene {
        Window("DroidDeck", id:"main") {
            Root().environmentObject(store).onAppear {
                delegate.store = store
                store.start()
                NSApp.activate(ignoringOtherApps:true)
            }
        }.windowStyle(.hiddenTitleBar).defaultSize(width:1100,height:740)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing:.appSettings) {
                Button("偏好设置…") { store.page = .settings }.keyboardShortcut(",")
            }
            CommandMenu("设备") {
                Button("刷新设备") { Task { await store.scan(manual:true) } }.keyboardShortcut("r")
                Button("无线连接…") { store.showConnect = true }.keyboardShortcut("k")
                Divider()
                Button("保存截图") { store.screenshot() }.keyboardShortcut("s",modifiers:[.command,.shift]).disabled(!store.ready || store.busy)
                Button(store.recorder == nil ? "开始录屏" : "停止录屏") { store.toggle(true) }
                    .keyboardShortcut("r",modifiers:[.command,.shift]).disabled((!store.ready && store.recorder == nil) || store.finishing)
                Button(store.mirror == nil ? "开始投屏" : "结束投屏") { store.toggle(false) }
                    .keyboardShortcut("m",modifiers:[.command,.shift]).disabled((!store.ready && store.mirror == nil) || store.closingMirror)
            }
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: Store?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        if store.busy {
            let panel = NSAlert()
            panel.messageText = "操作进行中，请完成后再退出"
            panel.informativeText = store.operation ?? ""
            panel.runModal()
            return .terminateCancel
        }
        store.shutdown()
        func stopping() -> Bool { store.recorder != nil || store.mirror != nil || store.mcp.isTouching || store.mcp.isRunningADB }
        guard stopping() else { return .terminateNow }
        Task {
            for _ in 0..<100 where stopping() {
                try? await Task.sleep(for:.milliseconds(100))
            }
            sender.reply(toApplicationShouldTerminate:true)
        }
        return .terminateLater
    }
}

struct Root: View {
    @EnvironmentObject var s: Store
    var body: some View {
        HStack(spacing:0) {
            Sidebar()
            Rectangle().fill(Color.line).frame(width:1)
            VStack(spacing:0) {
                HStack(spacing:12) {
                    Text(s.page.rawValue).font(.system(size:24,weight:.bold))
                    Spacer()
                    if let operation = s.operation { ProgressView().controlSize(.small); Text(operation).foregroundColor(.muted).lineLimit(1) }
                    if s.exportingAPK {
                        IconButton("xmark.circle","取消导出安装包") { s.cancelAPKExport() }
                    }
                    if let start = s.recordingSince {
                        Button { s.toggle(true) } label: {
                            HStack { Image(systemName:"stop.circle.fill"); Text(start,style:.timer).monospacedDigit().fixedSize() }.foregroundColor(.ruby)
                        }.buttonStyle(.plain).disabled(s.finishing).help("停止录屏")
                    }
                    if s.mirror != nil {
                        IconButton("rectangle.slash","结束投屏"){ s.toggle(false) }.disabled(s.closingMirror)
                    }
                    DevicePicker()
                    IconButton("arrow.clockwise","刷新设备  ⌘R") { Task { await s.scan(manual:true) } }.disabled(s.scanning)
                }.frame(height:78)
                Group {
                    if !s.ready && ![.home,.media,.mcp,.settings].contains(s.page) {
                        VStack(spacing:0) {
                            Hero()
                            Empty(icon:s.page.icon,title:"连接设备后可使用\(s.page.rawValue)",hint:"连接完成后，此页面会自动加载。")
                        }
                    } else {
                        switch s.page {
                        case .home: Overview()
                        case .media: MediaView()
                        case .apps: AppsView().id(s.selected)
                        case .files: FilesView(browser:s.files).id(s.selected)
                        case .props: PropertiesView().id(s.selected)
                        case .logs: LogsView().id(s.selected)
                        case .mcp: MCPCatalogView()
                        case .settings: SettingsView()
                        }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            }.padding(.horizontal,28).padding(.bottom,24).padding(.top,9).background(Color.canvas)
        }.ignoresSafeArea().frame(minWidth:970,minHeight:680)
            .foregroundColor(.ink).tint(.brand)
            .overlay(alignment:.bottom) {
                if let n = s.notice {
                    HStack(spacing:12) {
                        Image(systemName:"checkmark.circle.fill").foregroundColor(.mintText)
                        Text(n.message).lineLimit(1).truncationMode(.middle)
                        if let url = n.file {
                            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]); s.notice = nil }.buttonStyle(TextAction())
                        }
                        IconButton("xmark","关闭") { s.notice = nil }
                    }.padding(.vertical,7).padding(.horizontal,14).card(12).shadow(color:.black.opacity(0.13),radius:12,y:4).padding(.bottom,20).padding(.horizontal,24)
                }
            }
            .sheet(isPresented:$s.showConnect) { ConnectView() }
            .sheet(isPresented:$s.showGuide) { GuideView() }
            .alert("未能完成操作",isPresented:Binding(get:{s.error != nil},set:{ if !$0 { s.error = nil } })) {
                Button("知道了",role:.cancel) {}
            } message: { Text(s.error ?? "") }
    }
}

struct Sidebar: View {
    @EnvironmentObject var s: Store
    @State private var hover: Page?
    func item(_ p: Page) -> some View {
        let active = p == s.page
        return Button { s.page = p } label: {
            HStack(spacing:12) {
                Image(systemName:p.icon).font(.system(size:16,weight:.medium)).frame(width:21)
                Text(p.rawValue).font(.system(size:14,weight:active ? .semibold : .regular))
                Spacer()
                if p == .media && !s.media.isEmpty {
                    Text("\(s.media.count)").font(.system(size:11,weight:.medium)).foregroundColor(.muted)
                }
                if p == .mcp {
                    Text("\(MCPService.tools.count)").font(.system(size:11,weight:.medium)).foregroundColor(.muted)
                }
            }.padding(.horizontal,13).frame(height:41)
                .foregroundColor(active ? Color.brand : .ink.opacity(0.84))
                .background(active ? Color.brand.opacity(0.11) : (hover == p ? Color.muted.opacity(0.08) : .clear),in:RoundedRectangle(cornerRadius:10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { inside in hover = inside ? p : nil }
    }
    func group(_ title: String) -> some View {
        Text(title).font(.system(size:11,weight:.medium)).foregroundColor(.muted).padding(.leading,15).padding(.bottom,4)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:8) {
                BrandIcon().frame(width:44,height:44)
                Text("DroidDeck").font(.system(size:20,weight:.bold,design:.rounded))
            }.padding(.leading,4).padding(.bottom,29)
            group("工作区")
            item(.home); item(.media); item(.apps)
            group("调试工具").padding(.top,23)
            item(.files); item(.props); item(.logs); item(.mcp)
            Spacer()
            Button { s.page = .settings } label: {
                MCPIndicator(service:s.mcp).padding(.horizontal,16).frame(height:30).contentShape(Rectangle())
            }.buttonStyle(.plain).help("查看 UIAutomator2 MCP 服务")
            item(.settings)
            Divider().padding(.horizontal,9).padding(.vertical,9)
            Button { s.showConnect = true } label: {
                HStack(spacing:10) {
                    Image(systemName:"wifi").font(.system(size:15))
                    Text("无线连接").font(.system(size:13))
                    Spacer()
                    Text("⌘K").font(.system(size:12)).foregroundColor(.muted)
                }.contentShape(Rectangle()).padding(.horizontal,15).frame(height:34)
            }.buttonStyle(.plain)
        }.padding(.horizontal,14).padding(.top,45).padding(.bottom,22).frame(width:202).background(Color.sidebar)
    }
}
