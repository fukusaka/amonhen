// アプリのアイコンを描いて .icns にする。図柄はコードで持つ（色や形はここを直して作り直す）。
//   swift scripts/make-icon.swift [出力先のフォルダ]
//   swift scripts/make-icon.swift --windows [出力先のフォルダ]
//   swift scripts/make-icon.swift --gnome [出力先のフォルダ]
//   swift scripts/make-icon.swift --vscode [出力先のフォルダ]
//   swift scripts/make-icon.swift --ios [出力先のフォルダ]
// 出力: AppIcon.icns（正式版）・AppIcon-Snapshot.icns（snapshot 版。右下にオレンジの帯）・AppIcon.png（1024 px の見本）。
// --windows では Windows のアプリの AppIcon.ico（apps/windows/res）。--gnome では GTK4 のアプリの hicolor の
// アイコン（apps/gtk4/data/icons の <大きさ>x<大きさ>/apps/io.github.fukusaka.amonhen.png）。--vscode では VSCode 拡張の
// アイコン（apps/vscode/media/icon.png、256 px。拡張機能ビューに出る。絵は Windows と同じ枠で、VSCode は切り抜かずに
// そのまま描くので、枠いっぱいに影なしで描く）。--ios では iOS のアプリの AppIcon.png・AppIcon-Snapshot.png（apps/ios/Icons、
// 1024 px）。iOS は角を自分で丸めて切り抜くので、四角いっぱいに角を丸めず、影も透明もなしで描く。iOS の絵はホーム画面の
// 小さな大きさで読めるよう、同じ図柄を絞って描く（drawIOS）。
//
// 図柄: Amon Hen（見張りの座）にちなみ、夜の丘の稜線を git のレーン（分かれて合流する 2 本）で描き、
// 頂上の座に光る点（見る目）を置く。空には淡い北斗七星とカシオペヤ座、その間に光る星（北極星の役）。macOS のアイコンの枠（1024 の中の 824 の角の丸い四角）に合わせる。
// Windows では枠を広げ（Windows のアイコンは枠いっぱいに描き、影は付けない）、角の丸みを小さくし、小さい大きさ
// （32 px まで）では淡い星を描かない（点がにじむだけで、形が読みにくくなる）。GNOME では GNOME の作法の形
// （128 の格子の角丸の四角と、底の厚み）に収め、小さい大きさの星は Windows と同じ。
import AppKit

var arguments = Array(CommandLine.arguments.dropFirst())
let windows = arguments.first == "--windows"
let gnome = arguments.first == "--gnome"
let vscode = arguments.first == "--vscode"
let ios = arguments.first == "--ios"
if windows || gnome || vscode || ios { arguments.removeFirst() }
let outDir = URL(
    fileURLWithPath: arguments.first
        ?? (windows ? "apps/windows/res" : gnome ? "apps/gtk4/data/icons" : vscode ? "apps/vscode/media"
            : ios ? "apps/ios/Icons" : "apps/macos/Icons"))
/// 枠いっぱいに影なしで描く（Windows と VSCode）。
let fullBleed = windows || vscode

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// 1024 の座標（左上が原点）で描く。`stars` が false なら淡い星を描かない。
func draw(_ ctx: CGContext, snapshot: Bool, stars: Bool = true) {
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)
    if gnome {
        drawGnome(ctx, stars: stars)
        return
    }
    if ios {
        drawIOS(ctx, snapshot: snapshot)
        return
    }
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    if fullBleed {
        // 枠（100〜924）を 1024 の中の 16〜1008 に広げる。
        let scale: CGFloat = 992 / 824
        ctx.translateBy(x: 16 - 100 * scale, y: 16 - 100 * scale)
        ctx.scaleBy(x: scale, y: scale)
    }
    let radius: CGFloat = fullBleed ? 130 : 185
    let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // 影（アイコンの枠の外に薄く）。Windows と VSCode では付けない。
    ctx.saveGState()
    if !fullBleed {
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: color(0x000000, 0.22))
    }
    ctx.addPath(shape)
    ctx.setFillColor(color(0x0B1022))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    scene(ctx, stars: stars)

    // snapshot 版: 右下の角にオレンジの帯。
    if snapshot {
        ctx.saveGState()
        ctx.translateBy(x: 760, y: 760)
        ctx.rotate(by: -.pi / 4)
        ctx.setFillColor(color(0xFF8A3D))
        ctx.fill(CGRect(x: -330, y: -46, width: 660, height: 92))
        let text = NSAttributedString(string: "SNAPSHOT", attributes: [
            .font: NSFont.systemFont(ofSize: 50, weight: .heavy), .foregroundColor: NSColor.white,
        ])
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        // 文字は上下を戻して描く（座標を上下反転しているため）。
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = CGPoint(x: -width / 2, y: -17)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
    ctx.restoreGState()
}

/// 夜空・丘・レーン・座を、macOS の枠（100〜924）の座標で描く。切り抜きは呼ぶ側で。
func scene(_ ctx: CGContext, stars: Bool) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // 夜空: 上が藍、下が濃紺。
    let sky = CGGradient(colorsSpace: space, colors: [color(0x2A3766), color(0x0B1022)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

    // 北斗七星（物語では「ヴァラールの鎌」）とカシオペヤ座。実際の位置（赤経を時、赤緯を度）を、天の北極を中心に
    // 見上げた向き（東が左）で写す。北極星を頂上の星に、Dubhe を左上の決めた位置に合わせて回し、縮める。
    // 北斗七星の指極星の先に北極星、北極星を挟んだ反対側にカシオペヤ座が来る（実際の夜空と同じ）。淡い点だけ。
    typealias Star = (ra: CGFloat, dec: CGFloat, mag: CGFloat)
    let dipper: [Star] = [
        (11.062, 61.75, 1.8), (11.031, 56.38, 2.4), (11.897, 53.69, 2.4), (12.257, 57.03, 3.3),
        (12.900, 55.96, 1.8), (13.399, 54.93, 2.2), (13.792, 49.31, 1.9),
    ]
    let cassiopeia: [Star] = [(0.153, 59.15, 2.3), (0.675, 56.54, 2.2), (0.945, 60.72, 2.4), (1.430, 60.24, 2.7), (1.907, 63.67, 3.4)]
    func project(_ ra: CGFloat, _ dec: CGFloat) -> CGPoint {
        let r = 90 - dec, a = ra * 15 * CGFloat.pi / 180
        return CGPoint(x: -r * sin(a), y: r * cos(a))
    }
    let polaris = CGPoint(x: 512, y: 300)
    let dubheAt = CGPoint(x: 287, y: 427)
    let pole = project(2.530, 89.26), dubhe = project(dipper[0].ra, dipper[0].dec)
    let from = CGPoint(x: dubhe.x - pole.x, y: dubhe.y - pole.y)
    let to = CGPoint(x: dubheAt.x - polaris.x, y: dubheAt.y - polaris.y)
    let scale = hypot(to.x, to.y) / hypot(from.x, from.y)
    let turn = atan2(to.y, to.x) - atan2(from.y, from.x)
    // 星座とすぐ分かるほどまとまらないよう、位置を少しずらし、まわりにも淡い星を散らす（種を決めた乱数）。
    var seed: UInt64 = 0x5EED_A40F
    func random() -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat(seed >> 33) / CGFloat(1 << 31)
    }
    func dot(_ at: CGPoint, _ mag: CGFloat) {
        // 明るい星ほど少し大きく濃く。
        let r: CGFloat = 6.2 - mag
        ctx.setFillColor(color(0xFFFFFF, 0.5 - mag * 0.08))
        ctx.fillEllipse(in: CGRect(x: at.x - r, y: at.y - r, width: r * 2, height: r * 2))
    }
    for star in dipper + cassiopeia where stars {
        let p = project(star.ra, star.dec)
        let dx = (p.x - pole.x) * scale, dy = (p.y - pole.y) * scale
        let at = CGPoint(
            x: polaris.x + dx * cos(turn) - dy * sin(turn) + (random() - 0.5) * 36,
            y: polaris.y + dx * sin(turn) + dy * cos(turn) + (random() - 0.5) * 36)
        dot(at, star.mag + random() * 0.6)
    }
    // まわりの星: 空の上半分に散らす。頂上の星の近くと、枠の角の外は避ける。
    var placed = 0
    while stars, placed < 14 {
        let at = CGPoint(x: 140 + random() * 744, y: 130 + random() * 380)
        if hypot(at.x - polaris.x, at.y - polaris.y) < 130 { continue }
        let corner = CGPoint(x: at.x < 512 ? 285 : 739, y: 285)
        if at.y < 285, (at.x < 285 || at.x > 739), hypot(at.x - corner.x, at.y - corner.y) > 165 { continue }
        dot(at, 2.6 + random() * 1.4)
        placed += 1
    }

    // 頂上の後ろの光。
    let glow = CGGradient(
        colorsSpace: space, colors: [color(0xFFC94D, 0.5), color(0xE8A23A, 0.18), color(0xE8A23A, 0)] as CFArray, locations: [0, 0.45, 1])!
    ctx.drawRadialGradient(glow, startCenter: polaris, startRadius: 0,
                           endCenter: polaris, endRadius: 280, options: [])

    // 奥の丘（薄く）。
    let back = CGMutablePath()
    back.move(to: CGPoint(x: 100, y: 640))
    back.addQuadCurve(to: CGPoint(x: 330, y: 560), control: CGPoint(x: 220, y: 570))
    back.addQuadCurve(to: CGPoint(x: 560, y: 650), control: CGPoint(x: 450, y: 560))
    back.addLine(to: CGPoint(x: 560, y: 924))
    back.addLine(to: CGPoint(x: 100, y: 924))
    back.closeSubpath()
    ctx.addPath(back)
    ctx.setFillColor(color(0x26315A, 0.8))
    ctx.fillPath()

    // 手前の丘: 稜線は頂上の座（平らなところ）を挟んで左右に下りる。
    let ridge: [CGPoint] = [
        CGPoint(x: 100, y: 790), CGPoint(x: 290, y: 640), CGPoint(x: 420, y: 520), CGPoint(x: 512, y: 470),
        CGPoint(x: 610, y: 525), CGPoint(x: 760, y: 615), CGPoint(x: 924, y: 700),
    ]
    let hill = CGMutablePath()
    hill.move(to: ridge[0])
    for p in ridge.dropFirst() { hill.addLine(to: p) }
    hill.addLine(to: CGPoint(x: 924, y: 924))
    hill.addLine(to: CGPoint(x: 100, y: 924))
    hill.closeSubpath()
    ctx.saveGState()
    ctx.addPath(hill)
    ctx.clip()
    let ground = CGGradient(colorsSpace: space, colors: [color(0x34437A), color(0x111833)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(ground, start: CGPoint(x: 512, y: 470), end: CGPoint(x: 512, y: 924), options: [])
    ctx.restoreGState()

    // レーン: 稜線に沿う本流（青）と、途中で分かれて下を回り、また合流する枝（緑）。
    let main = ridge.map { CGPoint(x: $0.x, y: $0.y + 4) }
    let branchA = CGPoint(x: 290, y: 644), branchB = CGPoint(x: 760, y: 619)
    let branch = CGMutablePath()
    branch.move(to: branchA)
    branch.addCurve(to: CGPoint(x: 520, y: 690), control1: CGPoint(x: 340, y: 720), control2: CGPoint(x: 430, y: 700))
    branch.addCurve(to: branchB, control1: CGPoint(x: 620, y: 680), control2: CGPoint(x: 720, y: 690))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addPath(branch)
    ctx.setStrokeColor(color(0x5FD38D))
    ctx.setLineWidth(24)
    ctx.strokePath()
    let mainPath = CGMutablePath()
    mainPath.addLines(between: main)
    ctx.addPath(mainPath)
    ctx.setStrokeColor(color(0x6FB6FF))
    ctx.setLineWidth(26)
    ctx.strokePath()

    // コミットの点（地の色の縁取りで線から浮かせる）。
    func node(_ p: CGPoint, _ fill: CGColor, radius: CGFloat = 30) {
        ctx.setFillColor(color(0x141B36))
        ctx.fillEllipse(in: CGRect(x: p.x - radius - 9, y: p.y - radius - 9, width: (radius + 9) * 2, height: (radius + 9) * 2))
        ctx.setFillColor(fill)
        ctx.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
    }
    node(branchA, color(0x6FB6FF))
    node(CGPoint(x: 420, y: 524), color(0x6FB6FF))
    node(CGPoint(x: 610, y: 529), color(0x6FB6FF))
    node(branchB, color(0x6FB6FF))
    node(CGPoint(x: 430, y: 697), color(0x5FD38D), radius: 26)
    node(CGPoint(x: 620, y: 681), color(0x5FD38D), radius: 26)

    // 頂上の座: 光る大きな点（見る目）と、その上の四方に光る星。
    node(CGPoint(x: 512, y: 474), color(0xFFE08A), radius: 40)
    ctx.setFillColor(color(0xFFF6D8))
    ctx.fillEllipse(in: CGRect(x: 512 - 16, y: 474 - 16, width: 32, height: 32))
    let star = CGMutablePath()
    let c = polaris, long: CGFloat = 78, short: CGFloat = 16
    for i in 0..<8 {
        // ほんのわずか（3°）傾ける。
        let angle = CGFloat(i) * .pi / 4 - .pi / 2 + 3 * .pi / 180
        let r = i % 2 == 0 ? long : short
        let p = CGPoint(x: c.x + cos(angle) * r, y: c.y + sin(angle) * r)
        if i == 0 { star.move(to: p) } else { star.addLine(to: p) }
    }
    star.closeSubpath()
    ctx.addPath(star)
    ctx.setFillColor(color(0xFFE9A8))
    ctx.fillPath()
}

/// iOS のアイコン: ホーム画面の小さな大きさ（40〜60pt）で読めるよう、同じ図柄を絞って描く。稜線を 2 本のレーン
/// （本流が山の形、枝が下を回って合流）と点 4 つにし、線を太く、星を大きくする。淡い星座は描かない（にじむだけ）。
/// 四角いっぱいに描き、角は iOS が丸める。レーンと丘は端の外まで延ばす。
func drawIOS(_ ctx: CGContext, snapshot: Bool) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let sky = CGGradient(colorsSpace: space, colors: [color(0x33427A), color(0x0B1022)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 512, y: 0), end: CGPoint(x: 512, y: 1024), options: [])

    // 本流の折れ線（頂上で折れ、左右の下の端の外へ）。丘はこの線の下を塗る。
    let summit = CGPoint(x: 512, y: 450)
    let ends = (CGPoint(x: -60, y: 990), CGPoint(x: 1084, y: 990))
    let hill = CGMutablePath()
    hill.addLines(between: [ends.0, summit, ends.1, CGPoint(x: 1084, y: 1084), CGPoint(x: -60, y: 1084)])
    hill.closeSubpath()
    ctx.saveGState()
    ctx.addPath(hill)
    ctx.clip()
    let ground = CGGradient(colorsSpace: space, colors: [color(0x2E3C70), color(0x111833)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(ground, start: summit, end: CGPoint(x: 512, y: 1024), options: [])
    ctx.restoreGState()

    // 星の光と、淡い星を少しだけ。
    let star = CGPoint(x: 512, y: 245)
    let glow = CGGradient(colorsSpace: space, colors: [color(0xFFD98A, 0.45), color(0xFFD98A, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: star, startRadius: 0, endCenter: star, endRadius: 300, options: [])
    for (x, y, r) in [(CGFloat(250), CGFloat(215), CGFloat(8)), (780, 185, 7), (830, 345, 6), (190, 385, 6)] {
        ctx.setFillColor(color(0xFFFFFF, 0.55))
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    // レーン: 枝（緑）が本流の左の点で分かれ、下を回って右の点で合流する。
    let a = CGPoint(x: 330, y: 620), b = CGPoint(x: 694, y: 620), low = CGPoint(x: 512, y: 745)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let branch = CGMutablePath()
    branch.move(to: a)
    branch.addCurve(to: low, control1: CGPoint(x: 375, y: 730), control2: CGPoint(x: 440, y: 745))
    branch.addCurve(to: b, control1: CGPoint(x: 584, y: 745), control2: CGPoint(x: 649, y: 730))
    ctx.addPath(branch)
    ctx.setStrokeColor(color(0x5FD38D))
    ctx.setLineWidth(40)
    ctx.strokePath()
    let main = CGMutablePath()
    main.addLines(between: [ends.0, summit, ends.1])
    ctx.addPath(main)
    ctx.setStrokeColor(color(0x6FB6FF))
    ctx.setLineWidth(44)
    ctx.strokePath()

    func node(_ p: CGPoint, _ fill: CGColor, radius: CGFloat) {
        ctx.setFillColor(color(0x101733))
        ctx.fillEllipse(in: CGRect(x: p.x - radius - 14, y: p.y - radius - 14, width: (radius + 14) * 2, height: (radius + 14) * 2))
        ctx.setFillColor(fill)
        ctx.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
    }
    node(a, color(0x6FB6FF), radius: 42)
    node(b, color(0x6FB6FF), radius: 42)
    node(low, color(0x5FD38D), radius: 38)
    // 頂上の座: 光る大きな点（見る目）と白い芯。
    node(summit, color(0xFFD66B), radius: 62)
    ctx.setFillColor(color(0xFFF6D8))
    ctx.fillEllipse(in: CGRect(x: summit.x - 24, y: summit.y - 24, width: 48, height: 48))

    // 四方に光る星。
    let shape = CGMutablePath()
    for i in 0..<8 {
        let angle = CGFloat(i) * .pi / 4 - .pi / 2 + 3 * .pi / 180
        let r: CGFloat = i % 2 == 0 ? 120 : 26
        let p = CGPoint(x: star.x + cos(angle) * r, y: star.y + sin(angle) * r)
        if i == 0 { shape.move(to: p) } else { shape.addLine(to: p) }
    }
    shape.closeSubpath()
    ctx.addPath(shape)
    ctx.setFillColor(color(0xFFE9A8))
    ctx.fillPath()

    // snapshot 版: 右下の角に細い帯（角の丸みで切れない位置）。
    if snapshot {
        ctx.saveGState()
        ctx.translateBy(x: 838, y: 838)
        ctx.rotate(by: -.pi / 4)
        ctx.setFillColor(color(0xFF8A3D))
        ctx.fill(CGRect(x: -300, y: -38, width: 600, height: 76))
        let text = NSAttributedString(string: "SNAPSHOT", attributes: [
            .font: NSFont.systemFont(ofSize: 40, weight: .heavy), .foregroundColor: NSColor.white,
        ])
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = CGPoint(x: -width / 2, y: -14)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

/// GNOME（GTK4）のアイコン: 128 の格子（1024 では 8 倍）の角丸の四角（104、角の丸み 8）。影は付けず、面の下に
/// 厚み（4 の縁、面の色を暗くした色）を見せる（GNOME のアイコンの作法）。
func drawGnome(_ ctx: CGContext, stars: Bool) {
    let lip: CGFloat = 32
    let face = CGRect(x: 96, y: 96 - lip / 2, width: 832, height: 832)
    func shape(_ rect: CGRect) -> CGPath { CGPath(roundedRect: rect, cornerWidth: 64, cornerHeight: 64, transform: nil) }
    ctx.addPath(shape(face.offsetBy(dx: 0, dy: lip)))
    ctx.setFillColor(color(0x05081A))
    ctx.fillPath()
    // 絵は macOS の枠（100〜924）を面の大きさに縮めて描き、面の形で切り抜く。
    ctx.saveGState()
    ctx.addPath(shape(face))
    ctx.clip()
    let scale = face.width / 824
    ctx.translateBy(x: face.minX - 100 * scale, y: face.minY - 100 * scale)
    ctx.scaleBy(x: scale, y: scale)
    scene(ctx, stars: stars)
    ctx.restoreGState()
}

func png(size: Int, snapshot: Bool) -> Data {
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (ios ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue)!
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    draw(ctx, snapshot: snapshot, stars: !(windows || gnome) || size > 32)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
if gnome {
    // hicolor のテーマの形（<大きさ>x<大きさ>/apps/<アプリ ID>.png）。install.sh がそのまま写す。
    for size in [16, 24, 32, 48, 64, 128, 256, 512] {
        let dir = outDir.appendingPathComponent("\(size)x\(size)/apps")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try png(size: size, snapshot: false).write(to: dir.appendingPathComponent("io.github.fukusaka.amonhen.png"))
    }
    print("出力: \(outDir.path)")
    exit(0)
}
if vscode {
    try png(size: 256, snapshot: false).write(to: outDir.appendingPathComponent("icon.png"))
    print("出力: \(outDir.path)")
    exit(0)
}
if ios {
    for (name, snapshot) in [("AppIcon", false), ("AppIcon-Snapshot", true)] {
        try png(size: 1024, snapshot: snapshot).write(to: outDir.appendingPathComponent("\(name).png"))
    }
    print("出力: \(outDir.path)")
    exit(0)
}
if windows {
    // .ico: 大きさごとの PNG を並べる（Windows Vista から、どの大きさも PNG で入れられる）。タスクバー・Alt+Tab・
    // エクスプローラーの表示の大きさと、その 125〜200% の倍率の分。
    let sizes = [16, 20, 24, 32, 40, 48, 64, 96, 256]
    let images = sizes.map { png(size: $0, snapshot: false) }
    var ico = Data()
    func u16(_ v: Int) { ico.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
    func u32(_ v: Int) { u16(v & 0xffff); u16(v >> 16) }
    u16(0); u16(1); u16(sizes.count)
    var offset = 6 + 16 * sizes.count
    for (size, image) in zip(sizes, images) {
        // 256 は 0 と書く。
        ico.append(contentsOf: [UInt8(size & 0xff), UInt8(size & 0xff), 0, 0])
        u16(1); u16(32); u32(image.count); u32(offset)
        offset += image.count
    }
    for image in images { ico.append(image) }
    try ico.write(to: outDir.appendingPathComponent("AppIcon.ico"))
    print("出力: \(outDir.path)")
    exit(0)
}
for (name, snapshot) in [("AppIcon", false), ("AppIcon-Snapshot", true)] {
    let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).iconset")
    try? FileManager.default.removeItem(at: iconset)
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try png(size: base, snapshot: snapshot).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
        try png(size: base * 2, snapshot: snapshot).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconset.path, "-o", outDir.appendingPathComponent("\(name).icns").path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("iconutil が失敗した") }
    try png(size: 1024, snapshot: snapshot).write(to: outDir.appendingPathComponent("\(name).png"))
}
print("出力: \(outDir.path)")
