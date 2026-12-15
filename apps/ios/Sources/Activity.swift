import AmonhenKit
import SwiftUI
import UIKit

/// 画面の速さの記録（読み直し・差分の読み込みなど）。項目ごとに直近の値を残す（macOS の PerformanceLog と同じ）。
/// アプリ全体のもの（iPad の窓をまたぐ）。Activity の Performance に出す。
enum PerformanceLog {
    private static let keep = 500
    private(set) static var samples: [String: [Double]] = [:]

    static func record(_ metric: String, ms: Double) {
        var values = samples[metric, default: []]
        values.append(ms)
        if values.count > keep { values.removeFirst(values.count - keep) }
        samples[metric] = values
    }
}

/// 内部の出来事（SSH 先のエンジンが知らせる変化と、それで読み直したもの、自動の fetch、切れたこと）。リポジトリの
/// 場所ごとに Activity の Events に出す（macOS の EventLog と同じ）。
enum EventLog {
    struct Event: Identifiable, Hashable {
        let id: Int
        let time: Date
        let repo: String
        let text: String
    }

    private static let keep = 500
    private static var next = 0
    private(set) static var events: [Event] = []

    static func add(repo: String, _ text: String) {
        next += 1
        events.append(Event(id: next, time: Date(), repo: repo, text: text))
        if events.count > keep { events.removeFirst(events.count - keep) }
    }
}

/// Activity（macOS の Window > Activity）: 実行した git とコマンド（Operations）、戻せる操作の記録（History）、
/// History のキャッシュ（Cache）、画面の速さ（Performance）、内部の出来事（Events）。iOS ではサイドバーのページで、このリポジトリのもの。git は SSH 先で動くので、
/// アプリの中の記録（コアのコマンド）に SSH 先のエンジンの記録（`remoteActivity`）を合わせる。
@Observable
final class ActivityModel {
    /// どの記録か（SSH 先の記録は、アプリの記録と番号が重なる）。
    struct Record: Identifiable, Hashable {
        let record: ActivityRecord
        let remote: Bool
        var id: String { (remote ? "r" : "l") + ":\(record.seq)" }
    }

    struct UndoEntry: Decodable, Hashable {
        let label: String
        let time: Double
    }

    struct CacheInfo: Decodable, Equatable {
        struct Writes: Decodable, Equatable {
            let count: UInt64
            let bytes: UInt64
            let lastBytes: UInt64
            let lastAt: Double?
        }
        let size: UInt64
        let writes: Writes
    }

    let repository: Repository
    let host: String?
    /// 開いた場所（Events を見分ける鍵）。
    let location: String
    var metrics: [(name: String, values: [Double])] = []
    var events: [EventLog.Event] = []
    var records: [Record] = []
    var undoEntries: [UndoEntry] = []
    var cache: CacheInfo?
    /// 選んだ記録（右の列に出す）。
    var onSelect: ((Record) -> Void)?
    /// 戻す（`count` 回の Undo）。
    var onUndo: ((Int) -> Void)?
    @ObservationIgnored private var loading = false
    /// 操作ログを読んだときの、SSH 先の記録の最後の番号（git が動いたら読み直す。操作ログを読むこと自体も記録に
    /// 残るので、毎回は読まない。macOS も操作を終えたときだけ読み直す）。
    @ObservationIgnored private var undoLogAt: UInt64?

    init(repository: Repository, host: String?, location: String) {
        self.repository = repository
        self.host = host
        self.location = location
    }

    /// 速さと出来事を写す（アプリの中の記録なので通信しない）。
    func refreshLocal() {
        let samples = PerformanceLog.samples.map { (name: $0.key, values: $0.value) }.sorted { $0.name < $1.name }
        if samples.map(\.name) != metrics.map(\.name) || zip(samples, metrics).contains(where: { $0.values != $1.values }) {
            metrics = samples
        }
        let mine = EventLog.events.filter { $0.repo == location }
        if mine != events { events = mine }
    }

    /// 記録とキャッシュを読み直す（開いている間、1 秒ごと。どちらも読むこと自体は記録に残らない）。操作ログは
    /// `undoLog` が true のときか、SSH 先で git が動いたときだけ読む。
    func refresh(undoLog force: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let repository = repository
        struct Records: Decodable { let records: [ActivityRecord] }
        let (remote, cache) = await Task.detached(priority: .utility) {
            ((try? repository.info(["op": "remoteActivity"], as: Records.self).records) ?? [],
             try? repository.info(["op": "historyCache"], as: CacheInfo.self))
        }.value
        let local = ActivityRecord.all().map { Record(record: $0, remote: false) }
        let all = (local + remote.map { Record(record: $0, remote: true) }).sorted { $0.record.started < $1.record.started }
        if all != records { records = all }
        if cache != self.cache { self.cache = cache }
        let last = remote.map(\.seq).max() ?? 0
        if force || last != undoLogAt {
            undoLogAt = last
            struct Log: Decodable { let entries: [UndoEntry] }
            let log = await Task.detached(priority: .utility) {
                (try? repository.info(["op": "undoLog"], as: Log.self).entries) ?? []
            }.value
            if log != undoEntries { undoEntries = log }
        }
    }

    /// 走っている操作を取り消す（SSH 先の記録なら SSH 先のエンジンに頼む）。
    func cancel(_ record: Record) {
        let seq = record.record.seq
        guard record.remote else {
            ActivityRecord.cancel(seq: seq)
            return
        }
        let repository = repository
        Task.detached { _ = try? repository.run(["op": "cancelActivity", "seq": seq, "remote": true]) }
    }

    /// 記録をそのまま JSON で（macOS の Export JSON… と同じ形。SSH 先の記録には `host` を付ける）。
    func exportJSON() -> String {
        struct Out: Encodable {
            let seq: UInt64, kind: String, repo: String, label: String, started: UInt64
            let duration: Double?, ok: Bool?, error: String?, host: String?
        }
        let out = records.map {
            Out(seq: $0.record.seq, kind: $0.record.kind, repo: $0.record.repo, label: $0.record.label,
                started: $0.record.started, duration: $0.record.duration, ok: $0.record.ok, error: $0.record.error,
                host: $0.remote ? host : nil)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        return (try? encoder.encode(out)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }
}

private let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

private func ms(_ value: Double) -> String { value < 10 ? String(format: "%.2f", value) : String(format: "%.0f", value) }

private func bytes(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }

struct ActivityView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case operations = "Operations"
        case history = "History"
        case cache = "Cache"
        case performance = "Performance"
        case events = "Events"
        var id: String { rawValue }
    }

    let model: ActivityModel
    @State private var tab = Tab.operations
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var kind = "all"
    @State private var failuresOnly = false
    @State private var filter = ""
    @State private var selection: String?

    var body: some View {
        List(selection: $selection) {
            Section {
                // iPhone の幅では 5 つの名前が切れるので、メニューで選ぶ。
                if sizeClass == .compact {
                    Picker("Show", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                } else {
                    Picker("Show", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            switch tab {
            case .operations: operations
            case .history: history
            case .cache: cacheSection
            case .performance: performance
            case .events: eventsSection
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .automatic), prompt: L("Filter"))
        .toolbar {
            if tab == .operations {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Kind", selection: $kind) {
                            Text("All").tag("all")
                            Text("git").tag("git")
                            Text("Commands").tag("command")
                        }
                        Toggle(L("Failures Only"), isOn: $failuresOnly)
                        Divider()
                        ShareLink(item: ActivityExport(text: model.exportJSON()),
                                  preview: SharePreview("amonhen-activity.json")) {
                            Label("Export JSON…", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Label("Options", systemImage: kind == "all" && !failuresOnly
                            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                }
            }
        }
        .onChange(of: tab) { _, tab in
            if tab == .history { Task { await model.refresh(undoLog: true) } }
        }
        .onChange(of: selection) { _, id in
            guard let id, let record = model.records.first(where: { $0.id == id }) else { return }
            model.onSelect?(record)
        }
        .task {
            while !Task.isCancelled {
                model.refreshLocal()
                await model.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var shown: [ActivityModel.Record] {
        model.records.reversed().filter {
            (kind == "all" || $0.record.kind == kind) && (!failuresOnly || $0.record.ok == false)
                && (filter.isEmpty || $0.record.label.localizedCaseInsensitiveContains(filter))
        }
    }

    @ViewBuilder private var operations: some View {
        Section {
            ForEach(shown) { r in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(r.record.ok == nil ? "●" : r.record.ok! ? "✓" : "✗")
                        .foregroundStyle(r.record.ok == nil ? .orange : r.record.ok! ? .green : .red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.record.label).lineLimit(2).truncationMode(.middle)
                        HStack(spacing: 6) {
                            Text(timeFormatter.string(from: Date(timeIntervalSince1970: Double(r.record.started) / 1000)))
                            Text(r.remote ? (model.host ?? "SSH host") : "This app")
                            Text(r.record.duration.map { "\(ms($0)) ms" } ?? "…")
                            if r.record.ok == nil, let progress = r.record.progress { Text(progress).lineLimit(1) }
                        }
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if r.record.ok == nil, r.record.cancellable {
                        Spacer()
                        Button(L("Cancel Operation")) { model.cancel(r) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
                .tag(r.id)
            }
        } footer: {
            Text("git runs and core commands, newest first, up to 1,000 each in this app and on the SSH host (git runs there). ● means running; fetch, pull, push and clone show their progress and can be canceled.")
        }
    }

    @ViewBuilder private var history: some View {
        Section {
            if model.undoEntries.isEmpty {
                Text("Nothing to Undo").foregroundStyle(.secondary)
            }
            ForEach(Array(model.undoEntries.enumerated()), id: \.offset) { i, entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.label)
                        Text(timeFormatter.string(from: Date(timeIntervalSince1970: entry.time / 1000)))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(i == 0 ? "Undo" : L("Undo to Here")) { model.onUndo?(i + 1) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
        } footer: {
            Text("Operations you can Undo (newest first). It stops where another tool has moved a ref.")
        }
    }

    @ViewBuilder private var cacheSection: some View {
        Section {
            if let cache = model.cache {
                LabeledContent("Size", value: bytes(cache.size))
                LabeledContent("Writes", value: "\(cache.writes.count)")
                LabeledContent("Written", value: bytes(cache.writes.bytes))
                LabeledContent("Last Write", value: cache.writes.lastAt.map {
                    "\(bytes(cache.writes.lastBytes)) · \(timeFormatter.string(from: Date(timeIntervalSince1970: $0 / 1000)))"
                } ?? "—")
            } else {
                Text("No History cache").foregroundStyle(.secondary)
            }
        } header: {
            Text("History Cache")
        } footer: {
            Text("What this repository’s History cache wrote since the app opened it. It writes only what changed.")
        }
    }

    @ViewBuilder private var performance: some View {
        Section {
            if model.metrics.isEmpty {
                Text("Nothing measured yet").foregroundStyle(.secondary)
            }
            ForEach(model.metrics.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }, id: \.name) { metric in
                let sorted = metric.values.sorted()
                let q = { (p: Double) in sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
                VStack(alignment: .leading, spacing: 2) {
                    Text(metric.name)
                    HStack(spacing: 10) {
                        Text("\(sorted.count)×")
                        Text("p50 \(ms(q(0.5)))")
                        Text("p95 \(ms(q(0.95)))").foregroundStyle(q(0.95) > 16.7 ? .orange : .secondary)
                        Text(L("max %@", ms(sorted.last ?? 0)))
                        Text(L("last %@", ms(metric.values.last ?? 0)))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Milliseconds, the last 500 of each since the app started. Orange when p95 exceeds twice a frame (16.7 ms).")
        }
    }

    @ViewBuilder private var eventsSection: some View {
        Section {
            let shown = model.events.reversed().filter { filter.isEmpty || $0.text.localizedCaseInsensitiveContains(filter) }
            if shown.isEmpty {
                Text("No events yet").foregroundStyle(.secondary)
            }
            ForEach(shown) { event in
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.text)
                    Text(timeFormatter.string(from: event.time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Change notices from the SSH host and the reloads they cause (newest first, up to 500).")
        }
    }
}

/// 書き出す JSON（共有のシートでファイルとして渡す）。
struct ActivityExport: Transferable {
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { export in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("amonhen-activity.json")
            try Data(export.text.utf8).write(to: url)
            return SentTransferredFile(url)
        }
    }
}

/// 選んだ記録の中身（右の列）: リポジトリ・命令・エラーか git の出力。
struct ActivityRecordView: View {
    let record: ActivityModel.Record
    let host: String?

    var body: some View {
        List {
            Section {
                LabeledContent("Result", value: record.record.ok == nil ? "Running" : record.record.ok! ? "Succeeded" : L("Failed"))
                LabeledContent("Where", value: record.remote ? (host ?? "SSH host") : "This app")
                LabeledContent("Started", value: timeFormatter.string(from: Date(timeIntervalSince1970: Double(record.record.started) / 1000)))
                LabeledContent("Duration", value: record.record.duration.map { "\(ms($0)) ms" } ?? "…")
                if !record.record.repo.isEmpty { LabeledContent("Repository", value: record.record.repo) }
            }
            Section(L("Command")) {
                Text(record.record.label).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            }
            if let error = record.record.error {
                Section("Error") {
                    Text(error).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                }
            }
            if let output = record.record.output, !output.isEmpty {
                Section("Output") {
                    Text(output).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Operation")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension RepositoryActions {
    /// 操作ログの新しいほうから `count` 個を戻す（macOS の Undo・Undo to Here）。先に確かめる。
    func undo(count: Int, label: String) {
        let title = count == 1 ? L("Undo “%@”?", "\(label)") : L("Undo the last %ld operations?", Int(count))
        let alert = UIAlertController(title: title, message: L("Returns HEAD and the branches to where they were."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Undo"), style: .destructive) { [weak self] _ in
            self?.perform(Array(repeating: ["op": "undo"], count: count), failure: L("Couldn’t Undo"))
        })
        host?.present(alert, animated: true)
    }
}
