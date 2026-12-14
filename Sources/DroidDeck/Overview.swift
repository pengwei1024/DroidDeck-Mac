import SwiftUI

struct Hero: View {
    @EnvironmentObject var s: Store
    private var title: String {
        if s.connectionError != nil { return "ADB 连接失败" }
        if let d = s.device { return d.ready ? d.model : d.status }
        return "连接 Android 设备"
    }
    private var subtitle: String {
        if s.connectionError != nil { return "请检查 ADB 服务是否可用，然后重新检测。" }
        if s.device?.state == "unauthorized" { return "请解锁手机，在设备上允许这台 Mac 进行 USB 调试。" }
        if s.device != nil { return "请重新连接数据线，检查设备上的调试授权。" }
        return "开启 USB 调试并接入数据线，或使用无线调试。"
    }
    var body: some View {
        ZStack(alignment:.leading) {
            LinearGradient(colors:[.adaptive(0xE9F0FF,0x222F51),.adaptive(0xE2EEFF,0x293E6A),.adaptive(0xD2DEFF,0x334786)],startPoint:.leading,endPoint:.trailing)
                .overlay(alignment:.trailing) { DeviceArt().offset(x:10) }
            VStack(alignment:.leading,spacing:11) {
                HStack(spacing:7) {
                    Circle().fill(s.ready ? Color.mintText : Color.brand).frame(width:7,height:7)
                    Text(s.device.map{ $0.transport + " · " + $0.status } ?? (s.connectionError == nil ? "等待连接" : "服务不可用"))
                        .font(.system(size:12,weight:.medium))
                }.foregroundColor(s.ready ? Color.mintText : Color.brand)
                Text(title).font(.system(size:26,weight:.bold)).lineLimit(1)
                if s.ready {
                    HStack(spacing:10) {
                        Text("Android \(s.info.release)"); Divider(); Text("API \(s.info.sdk)"); Divider()
                        Text(s.info.size); Divider(); Label(s.info.battery,systemImage:"battery.75")
                    }.foregroundColor(.ink.opacity(0.78)).frame(height:18).font(.system(size:13,weight:.medium))
                    HStack(spacing:5) {
                        Text(s.selected).mono().textSelection(.enabled)
                        IconButton("doc.on.doc","复制序列号") { s.copy(s.selected) }
                    }.foregroundColor(.muted)
                } else {
                    Text(subtitle).font(.system(size:13)).foregroundColor(.ink.opacity(0.74))
                    HStack(spacing:10) {
                        if s.connectionError != nil {
                            Button { Task { await s.scan(manual:true) } } label:{Label("重新检测",systemImage:"arrow.clockwise")}.buttonStyle(ActionStyle(primary:true))
                        } else {
                            Button { s.showConnect = true } label:{Label("无线连接",systemImage:"wifi")}.buttonStyle(ActionStyle(primary:true))
                        }
                        Button("连接指南"){ s.showGuide = true }.buttonStyle(ActionStyle())
                    }.padding(.top,6)
                }
            }.padding(.leading,28).padding(.trailing,245)
        }.frame(height:192).clipShape(RoundedRectangle(cornerRadius:18))
            .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(Color.brand.opacity(0.1)))
    }
}

struct Shortcut: View {
    var icon: String, title: String, hint: String, key: String, color: Color, enabled: Bool
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action:action) {
            HStack(spacing:12) {
                BadgeIcon(icon:icon,color:color,size:42)
                VStack(alignment:.leading,spacing:6) {
                    HStack(spacing:4) {
                        Text(title).font(.system(size:15,weight:.semibold))
                        Spacer(minLength:0)
                        Text("⇧⌘" + key).font(.system(size:11,weight:.medium)).foregroundColor(.muted)
                    }
                    Text(hint).font(.system(size:12)).foregroundColor(.muted).lineLimit(1)
                }
            }.padding(.horizontal,16).frame(maxWidth:.infinity).frame(height:87).card(14)
                .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(hover && enabled ? color.opacity(0.48) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }.help(enabled ? title : "请先连接设备，或等待当前操作完成")
            .disabled(!enabled)
    }
}

struct Shortcuts: View {
    @EnvironmentObject var s: Store
    var body: some View {
        HStack(spacing:14) {
            Shortcut(icon:"camera.fill",title:"保存截图",hint:"PNG 原始分辨率",key:"S",color:.brand,enabled:s.ready && !s.busy) { s.screenshot() }
            Shortcut(icon:s.recorder == nil ? "record.circle" : "stop.circle.fill",title:s.recorder == nil ? "开始录屏" : "停止录屏",hint:s.finishing ? "正在保存…" : "MP4 保存到本机",key:"R",color:.ruby,enabled:(s.ready || s.recorder != nil) && !s.finishing) { s.toggle(true) }
            Shortcut(icon:"rectangle.on.rectangle",title:s.mirror == nil ? "交互投屏" : "结束投屏",hint:"scrcpy 键鼠控制",key:"M",color:.violet,enabled:(s.ready || s.mirror != nil) && !s.closingMirror) { s.toggle(false) }
        }
    }
}

struct Overview: View {
    @EnvironmentObject var s: Store
    var body: some View {
        VStack(spacing:20) {
            Hero()
            VStack(spacing:12) {
                HStack {
                    Text("快捷操作").heading()
                    Spacer()
                    Button { s.showFolder() } label: {Label("打开保存目录",systemImage:"folder")}.buttonStyle(TextAction())
                }
                Shortcuts()
            }
            HStack(alignment:.top,spacing:16) {
                Foreground()
                Keys().frame(minWidth:246,idealWidth:288,maxWidth:308)
            }.frame(minHeight:202,maxHeight:258)
            Spacer(minLength:0)
        }
    }
}

struct Foreground: View {
    @EnvironmentObject var s: Store
    func field(_ title: String, _ value: String?) -> some View {
        VStack(alignment:.leading,spacing:1) {
            Text(title).font(.system(size:12,weight:.medium)).foregroundColor(.muted)
            HStack(spacing:2) {
                Text(value ?? "—").mono(13).truncationMode(.middle).lineLimit(1).textSelection(.enabled).help(value ?? "")
                Spacer(minLength:3)
                IconButton("doc.on.doc","复制 " + title){ if let value { s.copy(value) } }.disabled(value == nil)
            }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                Text("前台应用").heading()
                Spacer()
                Toggle("自动刷新",isOn:$s.following).toggleStyle(CompactToggle())
                IconButton("arrow.clockwise","刷新 Activity"){ Task { await s.foreground(manual:true) } }.disabled(!s.ready || s.querying)
            }
            Spacer(minLength:0)
            field("包名",s.activity?.package)
            field("Activity",s.activity?.name)
            Spacer(minLength:0)
            Divider()
            HStack {
                Button { if let a = s.activity { s.openFiles(a.package) } } label: {
                    Label("浏览私有目录",systemImage:"folder.badge.gearshape")
                }.buttonStyle(TextAction()).disabled(s.activity == nil)
                Spacer()
                Text("仅限 Debug 包").font(.system(size:11)).foregroundColor(.muted)
            }.padding(.top,5)
        }.padding(.horizontal,20).padding(.vertical,15).frame(maxWidth:.infinity,maxHeight:.infinity).card()
    }
}

struct Keys: View {
    @EnvironmentObject var s: Store
    let keys = [("chevron.left","返回","BACK"),("circle","主页","HOME"),("square.on.square","最近任务","APP_SWITCH"),("speaker.minus","音量减","VOLUME_DOWN"),("speaker.plus","音量加","VOLUME_UP"),("power","电源","POWER")]
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack { Text("设备按键").heading(); Spacer(); Image(systemName:"gamecontroller").foregroundColor(.muted) }.frame(height:29)
            Grid(horizontalSpacing:8,verticalSpacing:9) {
                ForEach(0..<2,id:\.self) { row in
                    GridRow {
                        ForEach(0..<3,id:\.self) { col in
                            let key = keys[row*3+col]
                            Button { s.key(key.2) } label: {
                                VStack(spacing:6) {
                                    Image(systemName:key.0).font(.system(size:16,weight:.medium)).frame(height:20)
                                    Text(key.1).font(.system(size:11)).foregroundColor(.muted)
                                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                                    .background(Color.canvas,in:RoundedRectangle(cornerRadius:10)).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!s.ready || s.busy)
                        }
                    }
                }
            }
        }.padding(.horizontal,18).padding(.top,15).padding(.bottom,18).frame(maxWidth:.infinity,maxHeight:.infinity).card()
    }
}
