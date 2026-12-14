import SwiftUI

extension Color {
    init(hex: Int) {
        self.init(.sRGB, red:Double((hex >> 16) & 255)/255, green:Double((hex >> 8) & 255)/255, blue:Double(hex & 255)/255)
    }
    static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name:nil) { appearance in
            NSColor(Color(hex: appearance.bestMatch(from:[.darkAqua, .aqua]) == .darkAqua ? dark : light))
        })
    }
    static let ink = adaptive(0x19223A,0xEEF1FF)
    static let muted = adaptive(0x68748B,0xA4AEC3)
    static let line = adaptive(0xE2E7F0,0x363D51)
    static let canvas = adaptive(0xF7F9FC,0x151825)
    static let panel = adaptive(0xFFFFFF,0x202536)
    static let sidebar = adaptive(0xEEF2F8,0x1B1F2E)
    static let brand = adaptive(0x365DE8,0x859FFF)
    static let accentBlue = Color(hex:0x365DE8)
    static let mintText = adaptive(0x008669,0x4AD9B2)
    static let ruby = adaptive(0xE34360,0xFF7890)
    static let violet = adaptive(0x7A52D5,0xAE94FF)
}

extension View {
    func card(_ radius: CGFloat = 16) -> some View {
        self.background(RoundedRectangle(cornerRadius:radius).fill(Color.panel))
            .overlay(RoundedRectangle(cornerRadius:radius).strokeBorder(Color.line, lineWidth:1))
            .shadow(color: .black.opacity(0.018), radius:4,y:2)
    }
    func field() -> some View {
        self.textFieldStyle(.plain).padding(.horizontal,11).frame(height:34).card(9)
    }
    func heading() -> some View { font(.system(size:16, weight:.semibold)).foregroundColor(.ink) }
    func mono(_ size: CGFloat = 12) -> some View { font(.system(size:size,design:.monospaced)) }
    func rowLine() -> some View {
        padding(.horizontal,16).frame(minHeight:44).overlay(alignment:.bottom){ Rectangle().fill(Color.line).frame(height:0.6) }
    }
}

struct ActionStyle: ButtonStyle {
    var primary = false
    var danger = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:13,weight:.medium)).lineLimit(1)
            .padding(.horizontal,13).frame(height:34)
            .foregroundColor(primary ? .white : (danger ? .ruby : .ink))
            .background(RoundedRectangle(cornerRadius:9).fill(primary ? (danger ? Color.ruby : Color.accentBlue) : Color.panel))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(primary ? Color.clear : Color.line))
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.51)
    }
}

struct IconButton: View {
    var icon: String
    var tip: String
    var action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) var enabled
    init(_ icon: String, _ tip: String, action: @escaping () -> Void) {
        self.icon = icon; self.tip = tip; self.action = action
    }
    var body: some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:14,weight:.medium)).frame(width:29,height:29)
                .foregroundColor(hover && enabled ? .brand : .muted)
                .background(hover && enabled ? Color.brand.opacity(0.09) : .clear, in:RoundedRectangle(cornerRadius:7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover{ hover = $0 }.help(tip).accessibilityLabel(tip)
    }
}

struct Search: View {
    var prompt: String
    @Binding var query: String
    var body: some View {
        HStack(spacing:8) {
            Image(systemName:"magnifyingglass").foregroundColor(.muted)
            TextField(prompt,text:$query)
            if !query.isEmpty { IconButton("xmark.circle.fill","清空"){ query = "" } }
        }.field()
    }
}

struct Empty: View {
    let icon: String, title: String, hint: String
    var body: some View {
        VStack(spacing:12) {
            Image(systemName:icon).font(.system(size:30)).foregroundColor(.brand)
                .frame(width:66,height:66).background(Color.brand.opacity(0.08),in:Circle())
            Text(title).heading()
            Text(hint).foregroundColor(.muted).multilineTextAlignment(.center).lineSpacing(4).textSelection(.enabled)
        }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

struct BadgeIcon: View {
    let icon: String, color: Color
    var size: CGFloat = 40
    var body: some View {
        Image(systemName:icon).font(.system(size:size*0.47,weight:.medium)).foregroundColor(color)
            .frame(width:size,height:size).background(color.opacity(0.105),in:RoundedRectangle(cornerRadius:size*0.3))
    }
}

// Original vector artwork, scaled and clipped inside the device header.
struct DeviceArt: View {
    var body: some View {
        ZStack {
            Canvas { ctx, size in
                for x in stride(from: 0, to: Int(size.width), by:14) {
                    for y in stride(from: 0, to:Int(size.height), by:14) {
                        ctx.fill(SwiftUI.Path(ellipseIn:CGRect(x:CGFloat(x),y:CGFloat(y),width:1.6,height:1.6)), with:.color(.brand.opacity(0.15)))
                    }
                }
            }.mask(LinearGradient(colors:[.clear,.black,.black],startPoint:.leading,endPoint:.trailing))
            ForEach([180,240,306],id:\.self) { d in
                Circle().stroke(.white.opacity(0.52),lineWidth:1.4).frame(width:CGFloat(d),height:CGFloat(d))
            }
            ZStack {
                RoundedRectangle(cornerRadius:25).fill(LinearGradient(colors:[Color(hex:0x98B8EC),Color(hex:0x323E6D),Color(hex:0x8A9EC9)],startPoint:.top,endPoint:.bottom)).offset(x:4,y:3)
                RoundedRectangle(cornerRadius:25).fill(Color(hex:0x162449)).overlay(RoundedRectangle(cornerRadius:25).strokeBorder(.white.opacity(0.6),lineWidth:1.5))
                Canvas { c, s in
                    let end = CGPoint(x:s.width,y:s.height)
                    c.fill(SwiftUI.Path(CGRect(origin:.zero,size:s)),with:.linearGradient(.init(colors:[Color(hex:0x71E9EF),Color(hex:0x4194F9),Color(hex:0x3741D8)]),startPoint:.zero,endPoint:end))
                    for (i,palette) in [[0xC1F5FF,0x547AFF],[0x6599FF,0x364DE1],[0x5246E9,0x2027AA]].enumerated() {
                        let shift = CGFloat(i)*32
                        var p = SwiftUI.Path()
                        p.move(to:CGPoint(x:0,y:120+shift))
                        p.addCurve(to:CGPoint(x:s.width,y:40+shift),control1:CGPoint(x:96,y:136+shift),control2:CGPoint(x:65,y:66+shift))
                        p.addLine(to:end); p.addLine(to:CGPoint(x:0,y:end.y)); p.closeSubpath()
                        c.fill(p,with:.linearGradient(.init(colors:palette.map(Color.init(hex:))),startPoint:CGPoint(x:110,y:30+shift),endPoint:CGPoint(x:22,y:160+shift)))
                    }
                    var head = SwiftUI.Path()
                    head.move(to:CGPoint(x:29,y:87))
                    head.addCurve(to:CGPoint(x:81,y:87),control1:CGPoint(x:31,y:56),control2:CGPoint(x:79,y:56))
                    head.closeSubpath()
                    c.fill(head,with:.color(.white))
                    for x in [43.0,67.0] {
                        c.fill(SwiftUI.Path(ellipseIn:CGRect(x:x-2,y:76,width:4.2,height:4.2)),with:.color(Color(hex:0x519BF8)))
                        var a = SwiftUI.Path()
                        a.move(to:CGPoint(x:x,y:70)); a.addLine(to:CGPoint(x:x+(x<55 ? -7:7),y:58))
                        c.stroke(a,with:.color(.white),style:StrokeStyle(lineWidth:2.4,lineCap:.round))
                    }
                }.clipShape(RoundedRectangle(cornerRadius:20)).padding(5)
                Circle().fill(Color(hex:0x132042)).frame(width:7,height:7).offset(y:-101)
                Capsule().fill(Color(hex:0x576691)).frame(width:3,height:32).offset(x:64,y:-44)
                Capsule().fill(Color(hex:0x576691)).frame(width:3,height:18).offset(x:64,y:-11)
            }.frame(width:120,height:232).rotationEffect(.degrees(14)).offset(y:39).shadow(color:Color(hex:0x244ED1).opacity(0.30),radius:16,x:8,y:14)
            ForEach(0..<3) { i in
                Image(systemName:["wifi","chevron.left.forwardslash.chevron.right","bolt.fill"][i])
                    .font(.system(size:[16,18,13][i],weight:.bold)).foregroundColor([Color.brand,.violet,.mintText][i])
                    .frame(width:[40,46,30][i],height:[40,46,30][i]).background(Color.panel,in:RoundedRectangle(cornerRadius:12))
                    .shadow(color:Color(hex:0x4167A8).opacity(0.15),radius:8,y:5)
                    .rotationEffect(.degrees([-10,9,-8][i])).offset(x:[-86,88,-106][i],y:[-40,25,42][i])
            }
        }.frame(width:330,height:200).accessibilityHidden(true)
    }
}

struct TextAction: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundColor(enabled ? .brand : .muted)
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.65)
            .contentShape(Rectangle())
    }
}

struct CompactToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.easeOut(duration:0.16)) { configuration.isOn.toggle() } } label: {
            HStack(spacing:8) {
                configuration.label.font(.system(size:12)).foregroundColor(.muted)
                Capsule().fill(configuration.isOn ? Color.accentBlue : Color.muted.opacity(0.4))
                    .frame(width:29,height:17)
                    .overlay(alignment:configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).padding(2)
                    }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct BrandIcon: View {
    static let icon: NSImage = {
        guard let url = Bundle.main.url(forResource:"DroidDeck",withExtension:"icns"),
              let image = NSImage(contentsOf:url) else { return NSApplication.shared.applicationIconImage }
        return image
    }()
    var body: some View { Image(nsImage:Self.icon).resizable() }
}

struct DevicePicker: View {
    @EnvironmentObject var s: Store
    @State private var expanded = false
    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing:8) {
                Circle().fill(s.ready ? Color.mintText : .muted).frame(width:7,height:7)
                Text(s.device?.model ?? "未连接设备").lineLimit(1).truncationMode(.middle)
                Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold)).foregroundColor(.muted)
            }.padding(.horizontal,12).frame(height:32).card(9).contentShape(Rectangle())
        }.buttonStyle(.plain).frame(maxWidth:215,alignment:.trailing).help("切换设备")
            .popover(isPresented:$expanded,arrowEdge:.bottom) {
                VStack(alignment:.leading,spacing:12) {
                    Text(s.devices.isEmpty ? "暂无可用设备" : "已发现的设备").heading()
                    if s.locked { Text("当前操作结束后可切换设备。").foregroundColor(.muted) }
                    ForEach(s.devices) { d in
                        Button {
                            expanded = false
                            if d != s.device { s.change(d.id) }
                        } label: {
                            HStack {
                                BadgeIcon(icon:d.wireless ? "wifi" : "iphone",color:d.ready ? .brand : .muted,size:32)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(d.model).fontWeight(.medium)
                                    Text(d.id + " · " + d.status).mono(11).foregroundColor(.muted).lineLimit(2)
                                }
                                Spacer()
                                if d == s.device { Image(systemName:"checkmark").foregroundColor(.brand) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(s.locked)
                    }
                    Divider()
                    HStack {
                        Button("无线连接…"){ expanded = false; s.showConnect = true }.buttonStyle(TextAction())
                        Spacer()
                        Button("连接指南"){ expanded = false; s.showGuide = true }.buttonStyle(TextAction())
                    }
                }.padding(18).frame(width:290)
            }
    }
}
