// 카메라 뷰어 아이콘 그리기 → icon_1024.png
import AppKit
import CoreGraphics

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r / 255, g / 255, b / 255, a])!
}
func grad(_ cols: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: cols as CFArray, locations: locs)!
}
func rr(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }

// ── 1. 배경: macOS 아이콘 격자(824px 사각, 반경 185) + 그림자
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: c(0, 0, 0, 0.45))
ctx.addPath(rr(tile, 185)); ctx.setFillColor(c(20, 22, 30)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(rr(tile, 185)); ctx.clip()
// 깊은 남색 → 거의 검정 대각 그라데이션
ctx.drawLinearGradient(grad([c(44, 52, 78), c(22, 25, 36), c(10, 11, 16)], [0, 0.55, 1]),
                       start: CGPoint(x: 160, y: 924), end: CGPoint(x: 860, y: 100), options: [])
// 위쪽 은은한 하이라이트
ctx.drawRadialGradient(grad([c(120, 140, 200, 0.28), c(120, 140, 200, 0)], [0, 1]),
                       startCenter: CGPoint(x: 330, y: 900), startRadius: 0,
                       endCenter: CGPoint(x: 330, y: 900), endRadius: 560, options: [])
ctx.restoreGState()

// ── 2. 카메라 몸체
let body = CGRect(x: 196, y: 262, width: 632, height: 430)
let hump = CGRect(x: 392, y: 640, width: 240, height: 120)   // 펜타프리즘 부분
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: c(0, 0, 0, 0.6))
let bodyPath = CGMutablePath()
bodyPath.addPath(rr(body, 92))
bodyPath.addPath(rr(hump, 40))
ctx.addPath(bodyPath); ctx.setFillColor(c(40, 42, 48)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath); ctx.clip()
ctx.drawLinearGradient(grad([c(92, 96, 108), c(52, 55, 63), c(30, 32, 38)], [0, 0.45, 1]),
                       start: CGPoint(x: 512, y: 760), end: CGPoint(x: 512, y: 262), options: [])
// 가죽 질감 띠 (가운데 어두운 그립 영역)
ctx.setFillColor(c(18, 19, 23, 0.55))
ctx.fill(CGRect(x: 196, y: 330, width: 632, height: 250))
ctx.restoreGState()

// 몸체 윗면 광택 테두리
ctx.saveGState()
ctx.addPath(rr(body.insetBy(dx: 3, dy: 3), 89)); ctx.setStrokeColor(c(255, 255, 255, 0.10)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

// 셔터 버튼 (노랑 포인트)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 6, color: c(0, 0, 0, 0.5))
let shutter = CGRect(x: 250, y: 690, width: 110, height: 34)
ctx.addPath(rr(shutter, 17)); ctx.setFillColor(c(255, 196, 46)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(rr(shutter, 17)); ctx.clip()
ctx.drawLinearGradient(grad([c(255, 228, 120), c(240, 160, 20)], [0, 1]),
                       start: CGPoint(x: 0, y: 724), end: CGPoint(x: 0, y: 690), options: [])
ctx.restoreGState()

// 뷰파인더 작은 창
ctx.addPath(rr(CGRect(x: 690, y: 612, width: 84, height: 46), 14)); ctx.setFillColor(c(12, 14, 20)); ctx.fillPath()
ctx.addPath(rr(CGRect(x: 698, y: 636, width: 40, height: 14), 7)); ctx.setFillColor(c(255, 255, 255, 0.18)); ctx.fillPath()

// ── 3. 렌즈 (겹겹의 링 + 유리 반사)
let center = CGPoint(x: 512, y: 470)
func disk(_ r: CGFloat) -> CGRect { CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2) }

// 바깥 링 (금속)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: c(0, 0, 0, 0.65))
ctx.addEllipse(in: disk(205)); ctx.setFillColor(c(60, 62, 70)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: disk(205)); ctx.clip()
ctx.drawLinearGradient(grad([c(180, 184, 196), c(80, 83, 92), c(36, 38, 44), c(120, 124, 136)], [0, 0.35, 0.7, 1]),
                       start: CGPoint(x: 330, y: 680), end: CGPoint(x: 700, y: 260), options: [])
ctx.restoreGState()
// 홈 링
ctx.addEllipse(in: disk(178)); ctx.setFillColor(c(16, 17, 21)); ctx.fillPath()
// 노란 포인트 링 (얇게)
ctx.addEllipse(in: disk(168)); ctx.setStrokeColor(c(255, 196, 46, 0.9)); ctx.setLineWidth(5); ctx.strokePath()
// 안쪽 경통
ctx.saveGState()
ctx.addEllipse(in: disk(156)); ctx.clip()
ctx.drawRadialGradient(grad([c(40, 44, 56), c(14, 15, 20)], [0, 1]),
                       startCenter: center, startRadius: 0, endCenter: center, endRadius: 156, options: [])
ctx.restoreGState()
// 유리 (짙은 청보라 → 시안 반사)
ctx.saveGState()
ctx.addEllipse(in: disk(122)); ctx.clip()
ctx.drawRadialGradient(grad([c(70, 170, 255), c(60, 70, 190), c(28, 18, 70), c(6, 6, 16)], [0, 0.35, 0.7, 1]),
                       startCenter: CGPoint(x: center.x + 30, y: center.y - 36), startRadius: 0,
                       endCenter: center, endRadius: 122, options: [])
// 보라·초록 코팅 반사
ctx.drawRadialGradient(grad([c(140, 255, 190, 0.55), c(140, 255, 190, 0)], [0, 1]),
                       startCenter: CGPoint(x: center.x - 52, y: center.y - 50), startRadius: 0,
                       endCenter: CGPoint(x: center.x - 52, y: center.y - 50), endRadius: 70, options: [])
ctx.drawRadialGradient(grad([c(255, 120, 220, 0.45), c(255, 120, 220, 0)], [0, 1]),
                       startCenter: CGPoint(x: center.x + 60, y: center.y + 20), startRadius: 0,
                       endCenter: CGPoint(x: center.x + 60, y: center.y + 20), endRadius: 60, options: [])
ctx.restoreGState()
// 조리개 안쪽 동공
ctx.addEllipse(in: disk(40)); ctx.setFillColor(c(4, 4, 10, 0.85)); ctx.fillPath()
// 유리 하이라이트 (큰 호 + 작은 점)
ctx.saveGState()
ctx.addEllipse(in: disk(122)); ctx.clip()
let hl = CGMutablePath()
hl.addEllipse(in: CGRect(x: center.x - 100, y: center.y + 18, width: 150, height: 92))
ctx.addPath(hl)
ctx.clip()
ctx.drawLinearGradient(grad([c(255, 255, 255, 0.32), c(255, 255, 255, 0)], [0, 1]),
                       start: CGPoint(x: 0, y: center.y + 110), end: CGPoint(x: 0, y: center.y + 18), options: [])
ctx.restoreGState()
ctx.addEllipse(in: CGRect(x: center.x + 44, y: center.y - 66, width: 26, height: 26)); ctx.setFillColor(c(255, 255, 255, 0.75)); ctx.fillPath()

// ── 4. Wi-Fi 표시 (오른쪽 위, 노란 호 3개)
let wc = CGPoint(x: 748, y: 772)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 18, color: c(255, 196, 46, 0.55))
ctx.setStrokeColor(c(255, 204, 64)); ctx.setLineCap(.round)
for (i, r) in [CGFloat(38), 74, 110].enumerated() {
    ctx.setLineWidth(i == 0 ? 0 : 22)
    if i == 0 { continue }
    ctx.addArc(center: wc, radius: r, startAngle: .pi * 0.25, endAngle: .pi * 0.75, clockwise: false)
    ctx.strokePath()
}
ctx.addEllipse(in: CGRect(x: wc.x - 17, y: wc.y - 17, width: 34, height: 34)); ctx.setFillColor(c(255, 204, 64)); ctx.fillPath()
ctx.restoreGState()

// 저장
let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("saved \(out)")
