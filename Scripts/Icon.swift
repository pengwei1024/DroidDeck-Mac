import CoreGraphics
import ImageIO
import Foundation

let dir = URL(fileURLWithPath: ".build/DroidDeck.iconset")
try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
for base in [16,32,128,256,512] {
    for times in 1...2 {
        let n = base * times
        let rgb = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data:nil,width:n,height:n,bitsPerComponent:8,bytesPerRow:0,space:rgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let scale = CGFloat(n)/1024
        ctx.scaleBy(x:scale,y:scale)
        func rounded(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ r: CGFloat) -> CGPath {
            CGPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerWidth:r,cornerHeight:r,transform:nil)
        }
        func fill(_ shape: CGPath,_ color: CGColor) {
            ctx.addPath(shape);ctx.setFillColor(color);ctx.fillPath()
        }
        let square = rounded(95,95,834,834,190)
        ctx.saveGState()
        ctx.setShadow(offset:CGSize(width:0,height:-15*scale),blur:28*scale,color:CGColor(gray:0,alpha:0.25))
        fill(square, CGColor(gray:0.18,alpha:1))
        ctx.restoreGState()
        ctx.addPath(square);ctx.clip()
        let grad = CGGradient(colorsSpace:rgb,colors:[CGColor(red:0.20,green:0.79,blue:1,alpha:1),CGColor(red:0.18,green:0.39,blue:0.98,alpha:1),CGColor(red:0.22,green:0.17,blue:0.78,alpha:1)] as CFArray,locations:[0,0.55,1])!
        ctx.drawLinearGradient(grad,start:CGPoint(x:100,y:932),end:CGPoint(x:830,y:70),options:[.drawsAfterEndLocation,.drawsBeforeStartLocation])
        ctx.translateBy(x:511,y:510)
        ctx.rotate(by:-0.33)
        fill(rounded(-227,-252,324,529,70),CGColor(red:0.38,green:1,blue:0.93,alpha:0.91))
        ctx.rotate(by:0.33)
        ctx.setShadow(offset:CGSize(width:0,height:-10*scale),blur:14*scale,color:CGColor(gray:0,alpha:0.18))
        fill(rounded(-134,-279,367,555,80),CGColor(gray:1,alpha:1))
        ctx.setShadow(offset:.zero,blur:0,color:nil)
        fill(rounded(-86,-231,271,458,38),CGColor(red:0.14,green:0.30,blue:0.82,alpha:1))
        fill(rounded(-3,-201,105,14,7),CGColor(gray:1,alpha:1))
        ctx.setStrokeColor(CGColor(gray:1,alpha:1));ctx.setLineWidth(33);ctx.setLineCap(.round);ctx.setLineJoin(.round)
        ctx.move(to:CGPoint(x:-22,y:60));ctx.addLine(to:CGPoint(x:38,y:2));ctx.addLine(to:CGPoint(x:-22,y:-53))
        ctx.move(to:CGPoint(x:70,y:-53));ctx.addLine(to:CGPoint(x:130,y:-53));ctx.strokePath()
        let file = dir.appendingPathComponent("icon_\(base)x\(base)\(times == 1 ? "" : "@2x").png")
        let dest = CGImageDestinationCreateWithURL(file as CFURL,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(dest,ctx.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}

func block(_ type: String, _ data: Data) -> Data {
    var length = UInt32(data.count + 8).bigEndian
    return Data(type.utf8) + Data(bytes:&length,count:4) + data
}
var payload = Data()
for (size, codes) in [(16,["icp4","ic11"]),(32,["icp5","ic12"]),(128,["ic07","ic13"]),(256,["ic08","ic14"]),(512,["ic09","ic10"])] {
    for (idx, code) in codes.enumerated() {
        let name = "icon_\(size)x\(size)\(idx == 0 ? "" : "@2x").png"
        payload += block(code,try Data(contentsOf:dir.appendingPathComponent(name)))
    }
}
try block("icns",payload).write(to:URL(fileURLWithPath:".build/DroidDeck.icns"))
