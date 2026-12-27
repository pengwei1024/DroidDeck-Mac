import SwiftUI
import UniformTypeIdentifiers

struct GuideView: View {
    @EnvironmentObject var s: Store
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text("通过 USB 连接").font(.title2.bold())
            ForEach(Array(["在手机「关于手机」中连续轻点版本号 7 次，启用开发者选项。","进入开发者选项，开启「USB 调试」，用可传输数据的 USB 线连接 Mac。","解锁手机，确认这台电脑的调试授权。连接成功后可在窗口右上方切换设备。"].enumerated()),id:\.offset) { i,t in
                HStack(alignment:.top,spacing:12) {
                    Text("\(i+1)").bold().foregroundColor(.brand).frame(width:23,height:23).background(Color.brand.opacity(0.12),in:Circle())
                    Text(t).fixedSize(horizontal:false,vertical:true).lineSpacing(5).padding(.top,2)
                }
            }
            if let error = s.connectionError {
                ScrollView { Text(error).mono().textSelection(.enabled) }.frame(height:90)
            }
            HStack {
                Text("应用已内置 ADB 和 scrcpy。").foregroundColor(.muted)
                Spacer()
                Button("完成"){ dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width:465)
    }
}

struct ConnectView: View {
    @EnvironmentObject var s: Store
    @Environment(\.dismiss) var dismiss
    @State private var form = WirelessForm()
    @State private var services = WirelessServices()
    @State private var discoveryID = UUID()
    @State private var searching = true
    @State private var message = ""
    @State private var waiting = false
    @FocusState private var editingPort: Bool

    private func connect() {
        guard !waiting, let target = form.target else { return }
        waiting = true
        message = ""
        let pair = form.pairing, secret = form.code
        Task {
            defer { waiting = false }
            do {
                let raw = try await s.tools.run([pair ? "pair":"connect",target],timeout:30,
                                                input:pair ? Data((secret+"\n").utf8) : nil)
                let reply = String(decoding:raw,as:UTF8.self)
                if pair {
                    guard reply.localizedCaseInsensitiveContains("successfully paired") else { throw Failure(reply) }
                    form.paired()
                    message = "配对成功，可直接使用自动识别的连接端口。"
                    discoveryID = UUID()
                } else {
                    guard reply.lowercased().contains("connected to") else { throw Failure(reply) }
                    await s.scan()
                    if !s.locked && s.selected != target && s.devices.contains(where:{$0.id == target && $0.ready}) { s.change(target) }
                    dismiss()
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func discover() async {
        while !Task.isCancelled {
            if !waiting {
                s.refreshAddress()
                let found = try? await s.tools.wirelessServices()
                guard !Task.isCancelled else { return }
                if !waiting {
                    services = found ?? WirelessServices()
                    form.discover(services,device:s.wirelessAddress)
                    searching = false
                }
            }
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
        }
    }

    private var suggestion: some View {
        HStack(spacing:10) {
            if let address = s.wirelessAddress {
                Image(systemName:"wifi").foregroundColor(.mintText)
                Text(s.device?.model ?? "当前设备").lineLimit(1).truncationMode(.middle)
                Text(address.host).mono(12).textSelection(.enabled)
                Spacer(minLength:0)
                if form.host != address.host {
                    Button("使用此地址") {
                        form.suggest(address,explicit:true)
                    }.buttonStyle(TextAction()).fixedSize()
                }
            } else if s.readingAddress && form.host.isEmpty {
                ProgressView().controlSize(.small)
                Text("正在读取手机的 Wi-Fi 地址…")
            } else {
                Image(systemName:"keyboard")
                Text("输入手机 IP 后自动查找端口")
                Spacer(minLength:0)
                if !s.canReadAddress, let last = s.lastWirelessAddress, form.host != last.host {
                    Button("填入上次 IP") {
                        form.suggest(WirelessEndpoint(host:last.host,port:nil),explicit:true)
                    }.buttonStyle(TextAction()).fixedSize().help(last.host)
                }
            }
            IconButton("arrow.clockwise","立即重新获取地址和端口") {
                searching = true
                discoveryID = UUID()
            }
        }.font(.system(size:12)).foregroundColor(.muted).frame(maxWidth:.infinity,minHeight:30,alignment:.leading)
            .padding(.horizontal,11).padding(.vertical,6).background(Color.sidebar,in:RoundedRectangle(cornerRadius:10))
    }

    @ViewBuilder private var portStatus: some View {
        if form.hasManualPort {
            Button("恢复自动获取端口") {
                form.discover(services,device:s.wirelessAddress,reset:true)
                discoveryID = UUID()
            }.buttonStyle(TextAction())
        } else if !form.port.isEmpty {
            Label(form.pairing ? "已自动获取配对端口" : "已自动获取连接端口",systemImage:"checkmark.circle.fill")
                .foregroundColor(.mintText)
        } else if form.validAddress {
            if let device = s.wirelessAddress, device.host == form.host, device.wirelessEnabled == false {
                Text("手机未开启无线调试。请在开发者选项中开启，端口会自动填入。")
            } else if searching {
                Text("正在查找端口…")
            } else {
                Text(form.pairing ? "等待手机广播配对端口，也可手动输入弹窗内的端口。"
                     : "暂未发现端口，正在自动重试。也可输入手机「无线调试」主页上的端口。")
            }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("无线调试").font(.title2.bold())
            Picker("",selection:Binding(get:{ form.pairing },set:{
                form.pairing = $0
                form.code = ""
                message = ""
            })) { Text("连接设备").tag(false); Text("首次配对").tag(true) }
                .labelsHidden().pickerStyle(.segmented)
            suggestion
            HStack(alignment:.top,spacing:12) {
                VStack(alignment:.leading,spacing:7) {
                    Text("手机 IP 地址").fontWeight(.medium)
                    TextField("输入 IP 或粘贴 IP:端口",text:Binding(get:{ form.host },set:{
                        if form.setHost($0) { editingPort = true }
                    })).field()
                }
                VStack(alignment:.leading,spacing:7) {
                    Text(form.pairing ? "配对端口" : "连接端口").fontWeight(.medium)
                    TextField("自动获取",text:Binding(get:{ form.port },set:{ form.setPort($0) }))
                        .focused($editingPort).field()
                }.frame(width:124)
            }
            if form.pairing { SecureField("6 位配对码",text:$form.code).field() }
            portStatus.foregroundColor(.muted).font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
            Text(form.pairing ? "在手机「无线调试」里点「使用配对码配对设备」，保持弹窗打开，输入六位配对码。"
                 : "让手机和 Mac 连接同一网络。首次使用无线调试请先配对。旧版 ADB 若已启用 TCP 模式，可手动填入 5555。")
                .foregroundColor(.muted).fixedSize(horizontal:false,vertical:true).lineSpacing(4)
            if !message.isEmpty { Text(message).textSelection(.enabled).lineLimit(6) }
            HStack {
                if waiting { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消"){ dismiss() }.keyboardShortcut(.cancelAction)
                Button(form.pairing ? "配对" : "连接"){ connect() }.keyboardShortcut(.defaultAction).disabled(form.target == nil)
            }
        }.disabled(waiting).interactiveDismissDisabled(waiting).padding(26).frame(width:462)
            .task(id:discoveryID) { await discover() }
            .onChange(of:s.wirelessAddress,initial:true) { _, address in
                guard !waiting else { return }
                form.suggest(address)
                form.discover(services,device:address)
            }
            .onChange(of:form.host) { _,_ in form.discover(services,device:s.wirelessAddress) }
    }
}

struct SettingsView: View {
    @EnvironmentObject var s: Store
    @AppStorage("maxSize") private var limit = 0
    @AppStorage("sound") private var sound = false
    @AppStorage("awake") private var awake = false
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                MCPSettings(service:s.mcp)
                VStack(alignment:.leading,spacing:16) {
                    Label("保存位置",systemImage:"folder").heading()
                    HStack {
                        Text(s.folder).mono().textSelection(.enabled).lineLimit(2)
                        Spacer()
                        Button("更改目录"){s.selectFolder()}.buttonStyle(ActionStyle()).disabled(s.recorder != nil)
                        IconButton("arrow.up.right.square","打开目录"){ s.showFolder() }
                    }
                    Text("截图和录屏按时间自动命名。更改目录后，原有文件将保留在原位置。").foregroundColor(.muted)
                }.padding(22).card()
                VStack(alignment:.leading,spacing:17) {
                    Label("投屏与录屏",systemImage:"rectangle.on.rectangle").heading()
                    HStack {
                        Text("视频最长边"); Spacer()
                        Picker("",selection:$limit) {
                            Text("原始分辨率").tag(0)
                            ForEach([2560,1920,1280,960],id:\.self) { Text("\($0) px").tag($0) }
                        }.labelsHidden().frame(width:170)
                    }
                    Divider()
                    Toggle("录制设备内部声音（需系统支持）",isOn:$sound).toggleStyle(.switch)
                    Toggle("USB 投屏时保持设备唤醒",isOn:$awake).toggleStyle(.switch)
                    Text("下次启动投屏或录屏时生效。投屏默认静音，关闭自动剪贴板同步。").foregroundColor(.muted)
                }.padding(22).card()
                HStack(spacing:14) {
                    BrandIcon().frame(width:52,height:52)
                    VStack(alignment:.leading,spacing:5) {
                        Text("DroidDeck  \(MCPService.appVersion)").heading()
                        Text("Apple Silicon    ·    ADB    ·    scrcpy 5.1").foregroundColor(.muted)
                    }
                    Spacer()
                    Button("连接指南"){ s.showGuide = true }.buttonStyle(ActionStyle())
                    Menu("开源许可") {
                        Button("scrcpy"){ NSWorkspace.shared.open(s.tools.assets.appendingPathComponent("LICENSE.txt")) }
                        Button("UIAutomator2"){ NSWorkspace.shared.open(s.tools.assets.deletingLastPathComponent().appendingPathComponent("uiautomator2/LICENSE.txt")) }
                    }.fixedSize()
                }.padding(18).card()
            }
        }
    }
}

struct MediaView: View {
    @EnvironmentObject var s: Store
    @State private var filter = ""
    var items: [URL] { s.media.filter { filter.isEmpty || $0.pathExtension == filter } }
    var body: some View {
        VStack(spacing:18) {
            Shortcuts()
            HStack {
                Picker("",selection:$filter) { Text("全部").tag(""); Text("截图").tag("png"); Text("视频").tag("mp4") }
                    .labelsHidden().pickerStyle(.segmented).frame(width:210)
                Spacer()
                Button { s.showFolder() } label: { Label("打开保存目录",systemImage:"folder") }.buttonStyle(ActionStyle())
                IconButton("arrow.clockwise","刷新"){ s.loadMedia() }
            }
            if items.isEmpty {
                Empty(icon:"photo.on.rectangle",title:"暂无媒体文件",hint:"新保存的截图和录屏会显示在这里。\n\(s.folder)").card()
            } else {
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:205),spacing:14)],spacing:14) {
                        ForEach(items,id:\.self) { url in MediaTile(url:url) }
                    }
                }
            }
        }.onAppear { s.loadMedia() }
    }
}

struct MediaTile: View {
    var url: URL
    @State private var thumbnail: NSImage?
    var body: some View {
        VStack(spacing:0) {
            Button { NSWorkspace.shared.open(url) } label: {
                ZStack {
                    Color.sidebar
                    if let thumbnail { Image(nsImage:thumbnail).resizable().scaledToFit() }
                    if url.pathExtension == "mp4" {
                        Image(systemName:"play.circle.fill").font(.system(size:36)).symbolRenderingMode(.palette).foregroundStyle(.white,.black.opacity(0.5))
                    }
                }.frame(height:148).contentShape(Rectangle())
            }.buttonStyle(.plain)
            HStack {
                Text(url.lastPathComponent.replacingOccurrences(of:"DroidDeck-",with:"")).mono(11).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
                IconButton("folder","在 Finder 中显示"){ NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }.padding(8)
        }.clipShape(RoundedRectangle(cornerRadius:14)).card(14).task(id:url) {
            if let cg = await Thumbnail.make(url) { thumbnail = NSImage(cgImage:cg,size:.zero) }
        }
    }
}

import AVFoundation
enum Thumbnail {
    static func make(_ file: URL) async -> CGImage? {
        if file.pathExtension == "mp4" {
            let generator = AVAssetImageGenerator(asset:AVURLAsset(url:file))
            generator.maximumSize = CGSize(width:600,height:500)
            generator.appliesPreferredTrackTransform = true
            if let frame = try? await generator.image(at:.zero) { return frame.image }
        } else if let src = CGImageSourceCreateWithURL(file as CFURL,nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(src,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:640] as CFDictionary) {
            return image
        }
        return nil
    }
}
