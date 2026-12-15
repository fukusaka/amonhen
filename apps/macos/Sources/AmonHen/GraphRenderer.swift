import AmonhenKit
import CAmonhen
import Metal
import QuartzCore

/// History のグラフを Metal で描く。点・線・曲線を四角形のインスタンスにし、形は fragment
/// シェーダーの SDF（境界までの距離）で描いて、解析的にアンチエイリアスする。描画命令は 1 回。
final class GraphRenderer {
    nonisolated struct Instance {
        var a: SIMD2<Float>
        var b: SIMD2<Float>
        /// 線は太さ、点は半径。
        var width: Float
        var color: UInt32
        var kind: UInt32
        /// 不透明度（詰めたレーンの線は薄くする）。
        var alpha: Float = 1

        static let line: UInt32 = 0
        static let circle: UInt32 = 1
        static let curve: UInt32 = 2
        /// 太さ 1.8 の輪（外の半径が `width`）。
        static let ring: UInt32 = 3
    }

    nonisolated struct Uniforms {
        var viewport: SIMD2<Float>
        var scale: Float
        var pad: Float = 0
        /// 線を描かない円（HEAD の輪の中。中心と半径、半径 0 なら無し）。
        var hole: SIMD4<Float> = .zero
    }

    struct Metrics {
        /// History の行の高さ（件名と、作者・日時の 2 行）。
        var rowHeight: Float = 38
        var laneWidth: Float = 14
        var leftInset: Float = 10
        var nodeRadius: Float = 4
        /// merge の点の半径（合流は線でも分かるので、ほかの点より小さくする）。
        var mergeRadius: Float = 3
        /// HEAD の輪の外の半径（中を抜くので、ほかの点よりひとまわり大きくする）。
        var headRadius: Float = 5.2
        var lineWidth: Float = 1.6
        var firstParentWidth: Float = 2.4
        /// 線だけのレーンの幅（魚眼で詰めたとき）。入りきらなければ 0 まで詰めて、薄い帯にする。
        var thinLaneWidth: Float = 3
        var minLaneWidth: Float = 7
        var minThinLaneWidth: Float = 0
        /// グラフの列の幅の上限。見えているレーンがこれに収まらなければ魚眼で詰める。
        var maxWidth: Float = 120
        /// 右端のレーンと文字との間の余白。
        var rightInset: Float = 4
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var buffers: [MTLBuffer] = []
    private var bufferIndex = 0
    private var instances: [Instance] = []
    /// 強調する祖先。描く History と同じものから求めたときだけ使う。
    var lineage: Lineage?
    /// 祖先を描く行まで求め終わっていない（FE は求め終わるまで描き直す）。
    private(set) var lineagePending = false
    /// 1 フレームに伸ばす祖先の行数（linux で中央値 約 2 ms、最大 約 4 ms）。
    private static let lineageRowsPerFrame = 150_000
    /// shallow clone の境界のコミットの行と、それを求めた History（History が替われば求め直す）。
    private weak var boundaryHistory: History?
    private var boundaryRows: Set<Int> = []
    /// 祖先でない点と線の不透明度。
    private let dimmedAlpha: Float = 0.18
    var metrics = Metrics()
    /// HEAD のコミット（20 バイト。点を輪で描く）。
    var head: Data?
    /// 描く行にある HEAD の輪の、線を描かない円（`Uniforms.hole`）。
    private var hole: SIMD4<Float> = .zero
    /// 描いたフレームと、描き先を取れずに飛ばしたフレームの数。
    private(set) var drawnFrames = 0
    private(set) var skippedFrames = 0

    /// 色は `color % palette.count` で選ぶ。0 は幹線。
    var palette: [SIMD4<Float>] = [
        [0.30, 0.55, 0.95, 1], [0.93, 0.45, 0.30, 1], [0.35, 0.75, 0.45, 1], [0.75, 0.45, 0.85, 1],
        [0.95, 0.70, 0.25, 1], [0.30, 0.75, 0.80, 1], [0.90, 0.40, 0.60, 1], [0.60, 0.60, 0.65, 1],
    ]

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return nil
        }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "graph_vertex")
            desc.fragmentFunction = library.makeFunction(name: "graph_fragment")
            let color = desc.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("Metal のパイプラインを作れない: \(error)")
            return nil
        }
    }

    // MARK: - レーンの横位置（魚眼）

    /// 今描いているレーンの位置と、向かっている位置（コアが見えている範囲から決める）。
    private var currentX: [Float] = []
    private var targetX: [Float] = []
    /// グラフの列の幅（見えているレーンの分だけ取る）。位置と同じく、今の幅と向かっている幅。
    private var currentWidth: Float = 0
    private var targetWidth: Float = 0
    private var targetKey: (history: ObjectIdentifier, rows: Range<Int>)?
    private var lastAdvance: CFTimeInterval = 0
    /// レーンの位置や列の幅がまだ動いている（FE は止まるまで描き直す）。
    private(set) var isAnimating = false

    func laneX(_ lane: UInt16) -> Float {
        let i = Int(lane)
        let x = i < currentX.count ? currentX[i] : Float(i) * metrics.laneWidth + metrics.laneWidth / 2
        return metrics.leftInset - metrics.laneWidth / 2 + x
    }

    /// 今のグラフの列の幅（ポイント。文字の位置がにじまないように整数にする）。
    var columnWidth: Float { currentWidth.rounded() }

    /// 最後に描いた行ごとの、グラフの右端（列の左端から。その行の点と、その行を通る線のいちばん右）。
    /// FE は行の文字をここのすぐ右から始める（行ごとに左端が違う）。
    private var rowExtents: [Float] = []
    private var extentRows: Range<Int> = 0..<0

    /// 点を描かない行（ドラッグしている行を空ける）。
    var hiddenRow: Int?

    func rightExtent(row: Int) -> Float? {
        extentRows.contains(row) ? rowExtents[row - extentRows.lowerBound] : nil
    }

    /// `scrollY` から `height` の高さに見える行（上下に少し余裕をとる）。
    private func visibleRows(history: History, scrollY: Float, height: Float) -> Range<Int> {
        let rowHeight = metrics.rowHeight
        let first = max(0, Int(scrollY / rowHeight) - 1)
        let last = min(history.rowCount, Int((scrollY + height) / rowHeight) + 2)
        return first..<max(first, last)
    }

    /// 描く前に呼ぶ。見える範囲に合わせてレーンの位置と列の幅を少しずつ近づけ、今の列の幅を返す。
    func prepareLanes(history: History, scrollY: Float, height: Float) -> Float {
        let rows = visibleRows(history: history, scrollY: scrollY, height: height)
        if !rows.isEmpty { retargetLanes(history: history, rows: rows) }
        advanceLanes()
        return columnWidth
    }

    /// 見えている行 `rows` に合わせて、レーンの向かう位置と列の向かう幅を決める。
    private func retargetLanes(history: History, rows: Range<Int>) {
        // 少し先の行まで含めて決め、スクロールで点が入ってくる直前に広げ始める。
        let margin = 4
        // History を差し替えた直後は、見えている行が新しい History の外のことがある（下端を超えないようにする）。
        let upper = min(history.rowCount, rows.upperBound + margin)
        let window = min(max(0, rows.lowerBound - margin), upper)..<upper
        let historyChanged = targetKey?.history != ObjectIdentifier(history)
        guard targetKey == nil || historyChanged || targetKey!.rows != window else { return }
        let slack = (metrics.leftInset - metrics.laneWidth / 2) + metrics.rightInset
        let m = AmonhenLaneMetrics(
            full: metrics.laneWidth, thin: metrics.thinLaneWidth, min_full: metrics.minLaneWidth,
            min_thin: metrics.minThinLaneWidth, available: metrics.maxWidth - slack)
        let total = history.lanePositions(rows: window, metrics: m, into: &targetX)
        // 幹線の分は必ず取る（レーンが 0 本の History でも列を消さない）。
        targetWidth = min(metrics.maxWidth, slack + max(total, metrics.laneWidth))
        targetKey = (ObjectIdentifier(history), window)
        // 別の History に替わったときは、動かさずにその位置から始める。
        if historyChanged || currentX.count != targetX.count {
            currentX = targetX
            currentWidth = targetWidth
        } else {
            isAnimating = true
        }
    }

    /// レーンの位置と列の幅を、向かっている先へ少し進める。
    private func advanceLanes() {
        let now = CACurrentMediaTime()
        let dt = min(Float(now - lastAdvance), 0.05)
        lastAdvance = now
        // 約 0.15 秒で近づく指数的な動き。
        let k = min(1, dt * 18)
        var moving = false
        for i in currentX.indices {
            let d = targetX[i] - currentX[i]
            if abs(d) < 0.05 {
                currentX[i] = targetX[i]
            } else {
                currentX[i] += d * k
                moving = true
            }
        }
        // 列は、広がるときはレーンと同じ速さで（点が列からはみ出ないように）、狭まるときはゆっくり
        // （スクロール中にレーンの数が行き来しても、文字が左右に揺れないように）。
        let d = targetWidth - currentWidth
        if abs(d) < 0.05 {
            currentWidth = targetWidth
        } else {
            currentWidth += d * (d > 0 ? k : min(1, dt * 4))
            moving = true
        }
        isAnimating = moving
    }

    /// アニメーションせずに、向かっている位置と幅にそろえる（画像に描くとき）。
    private func settleLanes() {
        currentX = targetX
        currentWidth = targetWidth
        isAnimating = false
    }

    func rowY(_ row: UInt32, scrollY: Float) -> Float {
        (Float(row) + 0.5) * metrics.rowHeight - scrollY
    }

    /// `scrollY` だけスクロールした位置から見える範囲を `layer` に描く。
    func draw(
        history: History, layer: CAMetalLayer, scrollY: Float,
        onCompleted: (@Sendable (_ gpuEnd: CFTimeInterval) -> Void)? = nil,
        onPresented: (@Sendable (CFTimeInterval) -> Void)?
    ) {
        let size = layer.bounds.size
        guard size.width > 0, size.height > 0, let drawable = layer.nextDrawable(),
              let commands = queue.makeCommandBuffer() else {
            skippedFrames += 1
            return
        }
        drawnFrames += 1
        encode(history: history, into: drawable.texture, size: size, scale: Float(layer.contentsScale),
               scrollY: scrollY, animate: true, commands: commands)
        #if os(macOS)
        // iOS の SDK には表示した時刻の知らせがない（計測だけに使う）。
        if let onPresented {
            drawable.addPresentedHandler { onPresented($0.presentedTime) }
        }
        #endif
        if let onCompleted {
            commands.addCompletedHandler { onCompleted($0.gpuEndTime) }
        }
        if layer.presentsWithTransaction {
            // 表のスクロールと同じ Core Animation のトランザクションで表示する（ずれを出さない）。
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        } else {
            commands.present(drawable)
            commands.commit()
        }
    }

    /// 描画のスレッドに渡す 1 枚を組み立てる（メインスレッド）。インスタンスの列まではここで作り、描き先への
    /// 命令は描画のスレッドが作る。
    func job(
        history: History, layer: CAMetalLayer, scrollY: Float,
        onCompleted: (@Sendable (_ gpuEnd: CFTimeInterval) -> Void)? = nil,
        onPresented: (@Sendable (CFTimeInterval) -> Void)?
    ) -> HistoryRenderThread.Job {
        let size = layer.bounds.size
        let rows = visibleRows(history: history, scrollY: scrollY, height: Float(size.height))
        instances.removeAll(keepingCapacity: true)
        hole = .zero
        if !rows.isEmpty {
            FrameProfile.measure("graph: lane positions") { retargetLanes(history: history, rows: rows) }
            buildInstances(history: history, rows: rows, scrollY: scrollY, wholeLineage: false)
        }
        drawnFrames += 1
        let uniforms = Uniforms(
            viewport: [Float(size.width), Float(size.height)], scale: Float(layer.contentsScale), hole: hole)
        return HistoryRenderThread.Job(
            layer: layer, size: size,
            encode: Self.encoder(instances: instances, uniforms: uniforms, palette: palette, pipeline: pipeline,
                                 device: device, layer: layer),
            onPresented: onPresented, onCompleted: onCompleted)
    }

    /// 描画のスレッドで、組み立てた列を描き先に描く命令を作る。
    nonisolated private static func encoder(
        instances: [Instance], uniforms: Uniforms, palette: [SIMD4<Float>], pipeline: MTLRenderPipelineState,
        device: MTLDevice, layer: CAMetalLayer
    ) -> (MTLTexture, MTLCommandBuffer, HistoryRenderThread) -> Void {
        nonisolated(unsafe) let pipeline = pipeline, device = device, layer = layer
        return { texture, commands, thread in
            var uniforms = uniforms
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            if !instances.isEmpty {
                let buffer = thread.buffer(
                    for: layer, length: max(instances.count, 256) * MemoryLayout<Instance>.stride, device: device)
                instances.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(buffer, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBuffer(buffer, offset: 0, index: 0)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
                palette.withUnsafeBytes {
                    encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2)
                }
                var paletteCount = UInt32(palette.count)
                encoder.setFragmentBytes(&paletteCount, length: 4, index: 3)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
            }
            encoder.endEncoding()
        }
    }

    /// 画面に出さずに描いて画像にする（`--snapshot` で見た目を確かめるため）。
    func image(history: History, size: CGSize, scale: CGFloat, scrollY: Float) -> CGImage? {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard width > 0, height > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc), let commands = queue.makeCommandBuffer() else {
            return nil
        }
        encode(history: history, into: texture, size: size, scale: Float(scale), scrollY: scrollY, animate: false,
               commands: commands)
        commands.commit()
        commands.waitUntilCompleted()

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return nil }
        return context.makeImage()
    }

    private func encode(
        history: History, into texture: MTLTexture, size: CGSize, scale: Float, scrollY: Float, animate: Bool,
        commands: MTLCommandBuffer
    ) {
        let rows = visibleRows(history: history, scrollY: scrollY, height: Float(size.height))
        instances.removeAll(keepingCapacity: true)
        hole = .zero
        if !rows.isEmpty {
            // 位置は FE が描く前に `prepareLanes` で進めている（同じ範囲なら、ここでは何もしない）。
            FrameProfile.measure("graph: lane positions") {
                retargetLanes(history: history, rows: rows)
                if !animate { settleLanes() }
            }
            buildInstances(history: history, rows: rows, scrollY: scrollY, wholeLineage: !animate)
        }

        var uniforms = Uniforms(viewport: [Float(size.width), Float(size.height)], scale: scale, hole: hole)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !instances.isEmpty {
            let buffer = instanceBuffer(count: instances.count)
            instances.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBuffer(buffer, offset: 0, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            palette.withUnsafeBytes {
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2)
            }
            var paletteCount = UInt32(palette.count)
            encoder.setFragmentBytes(&paletteCount, length: 4, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
        }
        encoder.endEncoding()
    }

    /// レーンの今の幅（隣のレーンとの間隔）。
    private func laneSpacing(_ lane: UInt16) -> Float {
        let i = Int(lane)
        guard i < currentX.count else { return metrics.laneWidth }
        let left = i > 0 ? currentX[i] - currentX[i - 1] : metrics.laneWidth
        let right = i + 1 < currentX.count ? currentX[i + 1] - currentX[i] : metrics.laneWidth
        return min(left, right)
    }

    /// `wholeLineage` なら、祖先を描く行まで一度に求める（画像に描くときは次のフレームがない）。
    private func buildInstances(history: History, rows: Range<Int>, scrollY: Float, wholeLineage: Bool) {
        let m = metrics
        let edgeIndices = FrameProfile.measure("graph: edge indices (FFI)") { history.edgeIndices(in: rows) }
        // 祖先は描く行まで求める（スクロールしたら続きから）。遠くへ飛んだときは 1 フレームに伸ばす行数を抑え
        // （linux の端まで一度に伸ばすと 19 ms かかる）、描く行まで届くまでは強調せずに描いて、次のフレームで続ける。
        let requested = self.lineage.flatMap { $0.history === history ? $0 : nil }
        FrameProfile.measure("graph: lineage") { requested?.extend(to: rows.upperBound, atMost: wholeLineage ? .max : Self.lineageRowsPerFrame) }
        let lineage = requested.flatMap { $0.end >= rows.upperBound ? $0 : nil }
        lineagePending = requested != nil && lineage == nil
        // 行ごとの右端。幹線の点の分は必ず取る。
        rowExtents = [Float](repeating: laneX(0) + m.nodeRadius, count: rows.count)
        extentRows = rows
        history.withEdges { edges in
            for i in edgeIndices {
                let e = edges[Int(i)]
                let a = SIMD2(laneX(e.lane_start), rowY(e.row_start, scrollY: scrollY))
                let b = SIMD2(laneX(e.lane_end), rowY(e.row_end, scrollY: scrollY))
                // 線は 2 つのレーンの間に収まる（曲線もその間）。通る行の右端を広げる。
                let lower = max(Int(e.row_start), rows.lowerBound), upper = min(Int(e.row_end), rows.upperBound - 1)
                if lower <= upper {
                    let right = max(a.x, b.x) + m.firstParentWidth / 2
                    for r in lower...upper where rowExtents[r - rows.lowerBound] < right {
                        rowExtents[r - rows.lowerBound] = right
                    }
                }
                // 祖先を強調するときは、光らない線（や縦線の光らない上の部分）を薄くする。
                var dimmed = false
                if let lineage {
                    if let from = lineage.litFrom(edge: Int(i)) {
                        if from > e.row_start, e.lane_start == e.lane_end {
                            let mid = SIMD2(a.x, rowY(from, scrollY: scrollY))
                            appendEdge(e, a, mid, alpha: dimmedAlpha)
                            appendEdge(e, mid, b, alpha: 1)
                            continue
                        }
                    } else {
                        dimmed = true
                    }
                }
                appendEdge(e, a, b, alpha: dimmed ? dimmedAlpha : 1)
            }
        }
        if boundaryHistory !== history {
            boundaryHistory = history
            boundaryRows = Set(history.boundaryRows())
        }
        // HEAD の行は描く行の中だけで探す（全体の索引を作らせない。描く行は数十行）。
        let headRow = head.flatMap { head in rows.first { history.commitID(row: $0) == head } }
        history.withNodes { nodes in
            for n in nodes[rows] where n.flags & UInt16(AmonhenNode_PENDING) == 0 {
                let p = SIMD2(laneX(n.lane), rowY(n.row, scrollY: scrollY))
                let i = Int(n.row) - rows.lowerBound
                let isHead = headRow == Int(n.row)
                let radius = isHead ? m.headRadius : n.flags & UInt16(AmonhenNode_MERGE) != 0 ? m.mergeRadius : m.nodeRadius
                if i >= 0, i < rowExtents.count { rowExtents[i] = max(rowExtents[i], p.x + radius) }
                // ドラッグしている行は点を描かない（行を空ける。通る線はそのまま）。
                if Int(n.row) == hiddenRow { continue }
                let alpha: Float = lineage.map { $0.contains(row: Int(n.row)) ? 1 : dimmedAlpha } ?? 1
                // 輪の中とすぐ外には線を描かない（線が輪に触れずに止まる）。
                if isHead { hole = [p.x, p.y, radius + 0.4, 0] }
                instances.append(Instance(
                    a: p, b: p, width: radius, color: UInt32(n.color), kind: isHead ? Instance.ring : Instance.circle,
                    alpha: alpha))
                if boundaryRows.contains(Int(n.row)) { appendUnfetchedStub(below: p, color: UInt32(n.color), alpha: alpha) }
            }
        }
    }

    /// shallow clone の境界のコミットの点から下へ、短い点線を描く（親はあるが取得していない）。行の下半分に収める。
    private func appendUnfetchedStub(below p: SIMD2<Float>, color: UInt32, alpha: Float) {
        let m = metrics
        var y = m.nodeRadius + 3.5
        while y <= m.rowHeight / 2 + 1 {
            instances.append(Instance(
                a: [p.x, p.y + y], b: [p.x, p.y + y], width: 1.1, color: color, kind: Instance.circle, alpha: alpha * 0.8))
            y += 4
        }
    }

    /// 線 1 本（またはその一部）を `a` から `b` まで描く。`alpha` は祖先の強調による不透明度。
    private func appendEdge(_ e: AmonhenEdge, _ a: SIMD2<Float>, _ b: SIMD2<Float>, alpha lineageAlpha: Float) {
        let m = metrics
        let firstParent = e.kind & UInt16(AmonhenEdge_FIRST_PARENT) != 0
        var width = firstParent ? m.firstParentWidth : m.lineWidth
        var alpha: Float = 1
        // 詰めたレーンの線は、間隔に合わせて細く薄くし、点を隠さない帯にする。
        let spacing = max(laneSpacing(e.lane_start), laneSpacing(e.lane_end))
        if spacing < m.laneWidth / 2 {
            width = min(width, max(0.6, spacing * 0.8))
            alpha = 0.45
        }
        instances.append(Instance(
            a: a, b: b, width: width, color: UInt32(e.color),
            kind: e.lane_start == e.lane_end ? Instance.line : Instance.curve, alpha: alpha * lineageAlpha))
    }

    /// 3 つを順に使い回す（GPU が前のフレームを読んでいる間に書き換えないため）。
    private func instanceBuffer(count: Int) -> MTLBuffer {
        let length = max(count, 256) * MemoryLayout<Instance>.stride
        if buffers.count < 3 {
            buffers.append(device.makeBuffer(length: length, options: .storageModeShared)!)
        }
        bufferIndex = (bufferIndex + 1) % buffers.count
        if buffers[bufferIndex].length < length {
            buffers[bufferIndex] = device.makeBuffer(length: length * 2, options: .storageModeShared)!
        }
        return buffers[bufferIndex]
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Instance { float2 a; float2 b; float width; uint color; uint kind; float alpha; };
    struct Uniforms { float2 viewport; float scale; float pad; float4 hole; };
    struct VOut { float4 position [[position]]; float2 p; uint instance [[flat]]; };

    vertex VOut graph_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                             const device Instance *instances [[buffer(0)]],
                             constant Uniforms &u [[buffer(1)]]) {
        Instance i = instances[iid];
        float pad = i.width + 2.0;
        float2 lo = min(i.a, i.b) - pad;
        float2 hi = max(i.a, i.b) + pad;
        float2 corner = float2((vid & 1) ? hi.x : lo.x, (vid & 2) ? hi.y : lo.y);
        float2 ndc = corner / u.viewport * 2.0 - 1.0;
        VOut o;
        o.position = float4(ndc.x, -ndc.y, 0, 1);
        o.p = corner;
        o.instance = iid;
        return o;
    }

    static float segment(float2 p, float2 a, float2 b) {
        float2 pa = p - a, ba = b - a;
        float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-4), 0.0, 1.0);
        return length(pa - ba * h);
    }

    fragment float4 graph_fragment(VOut in [[stage_in]],
                                   const device Instance *instances [[buffer(0)]],
                                   constant Uniforms &u [[buffer(1)]],
                                   constant float4 *palette [[buffer(2)]],
                                   constant uint &paletteCount [[buffer(3)]]) {
        Instance i = instances[in.instance];
        float d;
        if (i.kind == 1 || i.kind == 4) {
            d = length(in.p - i.a) - i.width;
        } else if (i.kind == 3) {
            d = abs(length(in.p - i.a) - (i.width - 0.9)) - 0.9;
        } else if (i.kind == 0) {
            d = segment(in.p, i.a, i.b) - i.width * 0.5;
        } else {
            // 縦向きの接線を持つ 3 次ベジェ曲線を、折れ線で近似した距離。
            float my = (i.a.y + i.b.y) * 0.5;
            float2 p1 = float2(i.a.x, my), p2 = float2(i.b.x, my);
            float2 prev = i.a;
            d = 1e9;
            for (int k = 1; k <= 12; k++) {
                float t = float(k) / 12.0, s = 1.0 - t;
                float2 q = s * s * s * i.a + 3.0 * s * s * t * p1 + 3.0 * s * t * t * p2 + t * t * t * i.b;
                d = min(d, segment(in.p, prev, q));
                prev = q;
            }
            d -= i.width * 0.5;
        }
        float alpha = clamp(0.5 - d * u.scale, 0.0, 1.0) * i.alpha;
        if ((i.kind == 0 || i.kind == 2) && u.hole.z > 0.0) {
            // HEAD の輪の中の線は描かない。
            alpha *= clamp(0.5 + (length(in.p - u.hole.xy) - u.hole.z) * u.scale, 0.0, 1.0);
        }
        float4 c = palette[i.color % paletteCount];
        return float4(c.rgb * alpha, alpha);
    }
    """
}
