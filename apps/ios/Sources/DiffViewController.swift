import AmonhenKit
import CAmonhen
import QuickLook
import UIKit

/// 1 つのファイルの差分。行の番号（前・後）、追加・削除・hunk の見出しの地の色、変わった単語の強調、構文の色を
/// macOS と同じ色で付ける。差分は SSH 先から受け取るので裏で読み、構文の色は後から付ける。
final class DiffViewController: UITableViewController, UISearchResultsUpdating, UISearchBarDelegate {
    /// 行の stage の仕方（macOS の Settings > Diff & Merge > Staging lines。Settings の This App）。
    enum LineStaging: String { case select, bar }
    static let lineStagingKey = "lineStageStyle"
    static var lineStaging: LineStaging {
        UserDefaults.standard.string(forKey: lineStagingKey).flatMap(LineStaging.init) ?? .select
    }

    private let path: String
    private var label: String
    /// 差分の読み方（無視する空白と、変更の前後に出す行数。`.max` ならファイル全体）。
    struct Options {
        var whitespace: DiffWhitespace = .exact
        var context: UInt32 = 3
        /// 変更のない所（隙間）の開き方（キーは隙間の番号）。nil なら畳まない（前後の行数だけ）。
        var gaps: [Int: GapOpening]?
    }

    /// 変更のない所を畳み、隙間ごとに 20 行ずつ・すべて開けるようにする（macOS の Working Copy の差分と同じ）。
    /// 開く前に決める。読み込む関数は `Options.gaps` を渡すこと。
    var foldsGaps = false
    /// 開いたときにファイル全体を出す（Working Copy の All Files。macOS と同じ）。
    var startsWithWholeFile = false
    /// 読んだ後に一度だけ、その行を上に出す（複数のコミットの差分で、押したファイルの見出しへ）。
    var scrollToRow: ((FileDiff) -> Int?)?
    /// 隙間の行（hunk の見出しの代わり）と、その番号。
    private var gapOfRow: [Int: Int] = [:]
    private static let gapStep: UInt32 = 20

    private var load: (Options) throws -> FileDiff
    /// 空白を無視して読み直せるか（コミット・Working Copy の差分。Range Diff などはできない）。
    private var canIgnoreWhitespace: Bool
    /// 無視する空白と前後の行数（macOS と同じく覚えない。開くたびに「空白を区別」・3 行から）。
    private var options = Options()
    private var whitespace: DiffWhitespace { options.whitespace }
    private var diff: FileDiff?
    private var highlights: [Int: [Range<Int>]] = [:]
    private var syntax: [Int: [(range: Range<Int>, kind: UInt8)]] = [:]
    private var message: String?
    /// 行の番号の欄の幅（いちばん大きな番号の桁で決める）。
    private var gutterDigits = 1
    private static let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    /// 長い行を折り返すか（`DiffWrap`）。折り返さないときは、行の欄を横に動かす（番号の欄はそのまま）。
    private var wrapsLines = DiffWrap.on
    /// 折り返さないときの、行の欄の横の位置（見えている行すべてで同じ）。
    private var sideOffset: CGFloat = 0
    private var sidePan: UIPanGestureRecognizer?
    private var sideStart: CGFloat = 0
    private var sideMomentum: CADisplayLink?
    private var sideVelocity: CGFloat = 0
    /// 次に今の一致の行を描いたら、一致が見えるまで横に動かす。
    private var revealsFind = false

    /// Working Copy の差分の、hunk・行の操作（長押し）。`staged` なら Staged の側で Unstage だけ、そうでなければ
    /// Stage と Discard。`perform` は読んだ差分と行（変更の行）と、捨てるか。nil なら出さない（コミットの差分など）。
    struct RowActions {
        let staged: Bool
        let perform: (_ diff: WorkingFileDiff, _ rows: [Int], _ discard: Bool) -> Void
    }

    var rowActions: RowActions?
    /// HEAD と作業ツリーの 1 本の差分（All）で、`rows` 行目の変更を index に入れる・外す。行の頭のチェックと長押しで使う。
    var setStaged: ((_ diff: WorkingFileDiff, _ rows: [Int], _ staged: Bool) -> Void)?

    /// 見る側の切り替え（macOS の Working Copy の差分の Unstaged・Staged・All）。nil なら出さない。
    struct SideSwitch {
        var selected: Int
        let changed: (Int) -> Void
    }

    /// ⌥J・⌥K で次・前のファイルへ（Working Copy の一覧の並び）。nil なら何もしない。
    var onMoveFile: ((Int) -> Void)?
    /// 選べない差分で、前に J・K で出した変更のかたまり。
    private var blockCursor: Int?
    /// 読み直した後に、この行から後の最初の変更のかたまりを選ぶ（All で Space を押した後）。
    private var selectAfterReload: Int?
    /// 行の番号の欄のドラッグで選び始めた行。
    private var dragAnchor: Int?
    /// 変更のバー（行の左端）を押した。
    private weak var barTap: UITapGestureRecognizer?
    /// 行の番号の欄のドラッグで、指を置いた所。
    fileprivate var touchDown: CGPoint?

    var sideSwitch: SideSwitch? {
        didSet { if isViewLoaded { updateSideSwitch() } }
    }

    /// 見出しを替える（見る側を替えた）。
    func setLabel(_ text: String) {
        label = text
        navigationItem.prompt = text
    }
    /// ファイルの見出しのメニュー（macOS の差分のファイルの見出しの ⋯: Blame・File History・戻す・パスのコピー）。
    /// 開いた側が渡す。nil なら出さない。
    var fileMenu: (() -> [UIMenuElement])?
    /// hunk を AI で解説する（ファイルのパスと hunk の文字）。持ち主が渡す。nil なら出さない。
    var explainHunk: ((_ path: String, _ hunk: String) -> Void)?
    /// 縦に並べた差分の状態（`init(stacking:)`）。nil なら 1 つのファイルの差分。
    private(set) var stackedFiles: StackedFiles?
    /// 縦に並べた差分の、ファイルの見出しの長押しのメニュー（ファイルの番号）。
    var stackedFileMenu: ((Int) -> [UIMenuElement]?)?
    /// 上に留めるファイルの見出し（その見出しが上へ流れた後）。
    private lazy var stickyHeader: UIButton = makeStickyHeader()
    private var stickyFile: Int?
    private var stickyTitle: String?
    /// 差分の中を探す（コミットの差分のページ。macOS の詳細の Find）。開いたときの語。
    var initialFind: String?
    /// 探している語（空なら探していない）と、一致する行・今の一致の行。
    private var findText = ""
    private var findRows: [Int] = []
    private var currentFind: Int?
    /// 帯のふだんのボタン（探している間は件数・前・次に替える）。
    private var normalBarItems: [UIBarButtonItem]?
    /// 長押しのメニューを出している間（閉じ終わる前に表を読み直すと、UIKit が隠した元のセルが空白のまま
    /// 別の行に使われる）。その間に届いた差分は、閉じ終わってから出す。
    private var menuShown = false
    private var pending: (() -> Void)?
    /// 変更の前後の中身（裏のスレッドで呼ぶ）。あれば、バイナリの画像を比べて見せ、ほかのバイナリは Quick Look で
    /// 開けるようにする（macOS と同じ）。Working Copy の差分は差分から読むので要らない。
    var imageBlobs: (() -> (Data?, Data?))?
    /// Quick Look に渡している一時のファイル（閉じたら消す）。
    private var quickLook: QuickLookFile?
    /// SVG を絵で見せているか（行は出さない）。選びは macOS と同じ鍵で覚える（Text・Picture）。
    private var showsPicture = false
    private static let svgKey = "WorkingCopySVGView"
    /// 前後の中身を読めるか（SVG の絵）。
    private var blobSource: (() -> (Data?, Data?))? {
        imageBlobs ?? (diff as? WorkingFileDiff).map { d in { (d.blob(after: false), d.blob(after: true)) } }
    }
    /// SVG の Text・Picture を選ぶボタンを出すか（1 つのファイルの差分で、前後を読めるとき）。
    private var offersPicture: Bool { stackedFiles == nil && SVGPicture.isSVG(path) && blobSource != nil }
    /// Markdown の Diff・Preview を選ぶボタンを出すか。
    private var offersMarkdown: Bool { stackedFiles == nil && MarkdownBlock.isMarkdown(path) && blobSource != nil }
    private static let markdownKey = "WorkingCopyMarkdownView"
    /// Markdown を整形して見せるか（既定は整形。macOS と同じ鍵）。
    private static var markdownPreview: Bool { UserDefaults.standard.string(forKey: markdownKey) != "diff" }
    /// 整形した Markdown の中の画像を、リポジトリの根からのパスで読む（裏のスレッドで呼ぶ）。nil なら画像は代わりの文。
    var previewImage: ((String) -> Data?)?
    /// Android の VectorDrawable を絵にする（パス・中身・前の版か・引けない色・暗い外観か。裏のスレッドで呼ぶ）。
    /// nil なら絵にしない。
    var drawableSource: ((_ path: String, _ data: Data, _ before: Bool, _ fallback: String, _ dark: Bool) -> VectorDrawablePicture?)?
    /// 中身を見て VectorDrawable と分かったか（`.xml` は根が `<vector>` のときだけ絵にする）。
    private var isDrawable = false
    private var checkedDrawable = false
    private var offersDrawable: Bool { stackedFiles == nil && isDrawable && drawableSource != nil && blobSource != nil }
    private static let drawableKey = "WorkingCopyDrawableView"
    /// VectorDrawable を絵で見せるか（既定は絵。macOS と同じ鍵）。
    private static var drawablePreview: Bool { UserDefaults.standard.string(forKey: drawableKey) != "diff" }

    /// `load` は裏のスレッドで呼ぶ（SSH 先から差分を受け取る）。
    init(path: String, label: String, load: @escaping () throws -> FileDiff) {
        self.path = path
        self.label = label
        self.load = { _ in try load() }
        canIgnoreWhitespace = false
        super.init(style: .plain)
    }

    /// 空白の無視・前後の行数を変えて読み直せる差分。
    init(path: String, label: String, options load: @escaping (Options) throws -> FileDiff) {
        self.path = path
        self.label = label
        self.load = load
        canIgnoreWhitespace = true
        super.init(style: .plain)
    }

    /// コミットの全ファイルを縦に並べた差分（macOS の詳細の、ファイルを見出しにした差分）。`index` 番目のファイルの
    /// 見出しから見せる。生成物は最初は畳み、見出しを押すと畳む・開く。今のファイルの見出しは上に留める。
    convenience init(stacking changes: CommitChanges, in repository: Repository, title: String, opening index: Int) {
        let files = StackedFiles(changes: changes, repository: repository, opening: index)
        self.init(path: title, label: L("%ld Changed Files", changes.items.count),
                  options: { try files.view($0) })
        stackedFiles = files
        scrollToRow = { diff in Self.fileHeaders(diff).dropFirst(index).first }
    }

    /// コミットの `index` 番目のファイル。
    convenience init(changes: CommitChanges, index: Int) {
        let item = changes.items[index]
        self.init(path: item.path, label: item.label, options: { options in
            options.whitespace == .exact && options.context == 3
                ? try changes.diff(at: index) : try changes.diff(at: index, context: options.context, whitespace: options.whitespace)
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = (path as NSString).lastPathComponent
        navigationItem.prompt = label
        tableView.register(DiffCell.self, forCellReuseIdentifier: "row")
        // テーマを変えたら描き直す。
        NotificationCenter.default.addObserver(forName: .syntaxThemeChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isViewLoaded { self.tableView.reloadData() } }
        }
        tableView.separatorStyle = .none
        // Working Copy の差分では、変更の行を押して選ぶ（いくつでも）。行の番号の欄のドラッグはその範囲を
        // stage・unstage する（macOS と同じ）。
        tableView.allowsMultipleSelection = true
        let drag = UIPanGestureRecognizer(target: self, action: #selector(gutterDragged(_:)))
        drag.delegate = self
        tableView.addGestureRecognizer(drag)
        tableView.panGestureRecognizer.require(toFail: drag)
        let barTap = UITapGestureRecognizer(target: self, action: #selector(barTapped(_:)))
        barTap.delegate = self
        tableView.addGestureRecognizer(barTap)
        self.barTap = barTap
        let sidePan = UIPanGestureRecognizer(target: self, action: #selector(sidePanned(_:)))
        sidePan.delegate = self
        tableView.addGestureRecognizer(sidePan)
        tableView.panGestureRecognizer.require(toFail: sidePan)
        self.sidePan = sidePan
        tableView.estimatedRowHeight = 18
        tableView.rowHeight = UITableView.automaticDimension
        if startsWithWholeFile { options.context = .max }
        if foldsGaps, options.gaps == nil { options.gaps = [:] }
        updateWhitespaceButton()
        if !canIgnoreWhitespace { setBarItems([wrapButton()]) }
        updateSideSwitch()
        if stackedFiles != nil { setUpFind() }
        start()
    }

    /// 表の上の Unstaged・Staged・All。
    private func updateSideSwitch() {
        guard let sideSwitch else {
            tableView.tableHeaderView = nil
            return
        }
        let control = (tableView.tableHeaderView?.subviews.first as? UISegmentedControl) ?? {
            let control = UISegmentedControl(items: ["Unstaged", "Staged", L("All")])
            control.addAction(UIAction { [weak self, weak control] _ in
                guard let self, let control else { return }
                self.sideSwitch?.selected = control.selectedSegmentIndex
                self.sideSwitch?.changed(control.selectedSegmentIndex)
            }, for: .valueChanged)
            let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 44))
            control.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(control)
            NSLayoutConstraint.activate([
                control.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
                control.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
                control.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            ])
            tableView.tableHeaderView = header
            return control
        }()
        control.selectedSegmentIndex = sideSwitch.selected
    }

    /// 帯の右のボタン。ファイルのメニューがあれば、いちばん右に ⋯ を置く。
    private func setBarItems(_ items: [UIBarButtonItem]) {
        var all: [UIBarButtonItem] = []
        if let fileMenu {
            let file = UIBarButtonItem(image: UIImage(systemName: "ellipsis"),
                                       menu: UIMenu(title: path, children: [UIDeferredMenuElement.uncached { done in done(fileMenu()) }]))
            file.accessibilityLabel = L("File")
            all.append(file)
        }
        var items = items
        if offersPicture { items.append(pictureButton()) }
        if offersMarkdown { items.append(markdownButton()) }
        if offersDrawable { items.append(drawableButton()) }
        normalBarItems = all + items
        if findText.isEmpty { navigationItem.rightBarButtonItems = all + items }
    }

    /// 無視する空白を選ぶボタン（macOS の差分の帯の WhitespacePopUp）。無視している間は色を付ける。
    private func updateWhitespaceButton() {
        guard canIgnoreWhitespace else { return }
        let modes = DiffWhitespace.allCases.map { mode in
            UIAction(title: Self.title(mode), subtitle: Self.detail(mode), state: mode == whitespace ? .on : .off) { [weak self] _ in
                guard let self, mode != whitespace else { return }
                options.whitespace = mode
                updateWhitespaceButton()
                start()
            }
        }
        let note = rowActions == nil ? [] : [UIAction(title: "Lines can’t be staged or discarded while whitespace is ignored",
                                                       attributes: .disabled) { _ in }]
        let button = UIBarButtonItem(image: UIImage(systemName: "space"),
                                     menu: UIMenu(title: L("Whitespace"), children: [UIMenu(options: .displayInline, children: modes)] + note))
        button.accessibilityLabel = L("Whitespace: %@", Self.title(whitespace))
        if whitespace != .exact {
            if #available(iOS 26.0, *) { button.style = .prominent } else { button.image = UIImage(systemName: "space")?.withTintColor(.tintColor) }
        }
        // 前後の行を広げる（20 行ずつ）・ファイル全体（macOS の hunk の見出しの ⇕ と Show Whole File）。畳む差分では
        // 隙間ごとに開くので、ファイル全体（すべての隙間を開く・畳む）だけ。
        let whole = foldsGaps ? showsWholeFile : self.options.context == .max
        let more = UIAction(title: "Show 20 More Lines", subtitle: whole ? nil : L("%ld lines around each change now", Int(self.options.context)),
                            image: UIImage(systemName: "arrow.up.and.down"), attributes: whole ? .disabled : []) { [weak self] _ in
            self?.setContext(min(UInt32.max - 1, (self?.options.context ?? 3) + 20))
        }
        let wholeFile = UIAction(title: L("Show Whole File"), image: UIImage(systemName: "doc.text"), state: whole ? .on : .off) { [weak self] _ in
            guard let self else { return }
            if foldsGaps { openAllGaps(!whole) } else { setContext(whole ? 3 : .max) }
        }
        // 縦に並べた差分では、次に開くコミットで先頭から開くファイルの数も（macOS の Settings > Diff & Merge）。
        let openFiles = stackedFiles == nil ? [] : [UIMenu(
            title: "Files to Open Together", subtitle: L("%ld from the top, when a commit’s diff opens", Int(DiffOpenFiles.count)),
            image: UIImage(systemName: "rectangle.stack"),
            children: DiffOpenFiles.choices.map { n in
                UIAction(title: "\(n)", state: n == DiffOpenFiles.count ? .on : .off) { [weak self] _ in
                    DiffOpenFiles.count = n
                    self?.updateWhitespaceButton()
                }
            })]
        let context = UIBarButtonItem(image: UIImage(systemName: "arrow.up.and.down.text.horizontal"),
                                      menu: UIMenu(children: (foldsGaps ? [wholeFile] : [more, wholeFile])
                                                       + [UIMenu(options: .displayInline, children: [wrapAction()] + openFiles)]))
        context.accessibilityLabel = "Context"
        setBarItems([button, context])
    }

    /// SVG の見せ方（macOS の帯の Text・Picture・Mobile）。`text`・`picture`・`mobile`（既定は絵）。
    private static var svgView: String {
        switch UserDefaults.standard.string(forKey: svgKey) {
        case "text": "text"
        case "mobile": "mobile"
        default: "picture"
        }
    }

    /// SVG の見せ方を選ぶボタン。選びは覚える。
    private func pictureButton() -> UIBarButtonItem {
        let current = Self.svgView
        let text = imageBlobs == nil && diff?.added == 0 && diff?.removed == 0 ? L("Text") : L("Diff")
        let choices = [
            ("text", text, "doc.plaintext", L("Show the SVG source")), ("picture", L("Picture"), "photo", L("Draw the SVG")),
            ("mobile", L("Mobile"), "iphone", L("Check for mobile: list what breaks on Android, iOS, Flutter and React Native")),
        ]
        let menu = UIMenu(title: "SVG", children: choices.map { key, title, image, subtitle in
            UIAction(title: title, subtitle: subtitle, image: UIImage(systemName: image), state: key == current ? .on : .off) {
                [weak self] _ in self?.setSVGView(key)
            }
        })
        let shown = choices.first { $0.0 == current }!
        let button = UIBarButtonItem(image: UIImage(systemName: shown.2), menu: menu)
        button.accessibilityLabel = shown.1
        return button
    }

    /// Markdown の見せ方（macOS の帯の Diff・Preview）を選ぶボタン。選びは覚える。
    private func markdownButton() -> UIBarButtonItem {
        let preview = Self.markdownPreview
        let text = imageBlobs == nil && diff?.added == 0 && diff?.removed == 0 ? L("Text") : L("Diff")
        let choices = [(false, text, "doc.plaintext", L("Show the Markdown source")), (true, L("Preview"), "doc.richtext", L("Show the Markdown formatted"))]
        let menu = UIMenu(title: "Markdown", children: choices.map { isPreview, title, image, subtitle in
            UIAction(title: title, subtitle: subtitle, image: UIImage(systemName: image), state: isPreview == preview ? .on : .off) {
                [weak self] _ in
                UserDefaults.standard.set(isPreview ? "preview" : "diff", forKey: Self.markdownKey)
                self?.refreshPreviewChoice()
            }
        })
        let shown = choices[preview ? 1 : 0]
        let button = UIBarButtonItem(image: UIImage(systemName: shown.2), menu: menu)
        button.accessibilityLabel = shown.1
        return button
    }

    /// VectorDrawable の見せ方（macOS の帯の Diff・Picture）を選ぶボタン。選びは覚える。
    private func drawableButton() -> UIBarButtonItem {
        let picture = Self.drawablePreview
        let text = imageBlobs == nil && diff?.added == 0 && diff?.removed == 0 ? L("Text") : L("Diff")
        let choices = [(false, text, "doc.plaintext", L("Show the XML source")), (true, L("Picture"), "photo", L("Draw the VectorDrawable"))]
        let menu = UIMenu(title: "VectorDrawable", children: choices.map { isPicture, title, image, subtitle in
            UIAction(title: title, subtitle: subtitle, image: UIImage(systemName: image), state: isPicture == picture ? .on : .off) {
                [weak self] _ in
                UserDefaults.standard.set(isPicture ? "picture" : "diff", forKey: Self.drawableKey)
                self?.refreshPreviewChoice()
            }
        })
        let shown = choices[picture ? 1 : 0]
        let button = UIBarButtonItem(image: UIImage(systemName: shown.2), menu: menu)
        button.accessibilityLabel = shown.1
        return button
    }

    /// `.xml` の中身を裏で見て、VectorDrawable なら帯にボタンを足し、絵を出す。
    private func checkDrawable(_ diff: FileDiff) {
        guard !checkedDrawable, stackedFiles == nil, drawableSource != nil, (path as NSString).pathExtension.lowercased() == "xml",
              let source = blobSource else { return }
        checkedDrawable = true
        let path = path
        DispatchQueue.global(qos: .userInitiated).async {
            let (before, after) = source()
            guard let shown = after ?? before, Repository.isVectorDrawable(path: path, data: shown) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                isDrawable = true
                refreshPreviewChoice()
            }
        }
    }

    private func refreshPreviewChoice() {
        if canIgnoreWhitespace { updateWhitespaceButton() } else { setBarItems([wrapButton()]) }
        if let diff { showImages(of: diff) }
    }

    private func setSVGView(_ key: String) {
        UserDefaults.standard.set(key, forKey: Self.svgKey)
        if canIgnoreWhitespace { updateWhitespaceButton() } else { setBarItems([wrapButton()]) }
        if let diff { showImages(of: diff) }
    }

    /// 「長い行を折り返す」（macOS の Wrap Long Lines。すべての差分・ファイルの中身・マージエディタで共通）。
    private func wrapAction() -> UIAction {
        UIAction(title: L("Wrap Long Lines"), image: UIImage(systemName: "arrow.turn.down.left"),
                 state: wrapsLines ? .on : .off) { [weak self] _ in self?.setWraps(!DiffWrap.on) }
    }

    /// 空白・前後の行のボタンがない差分（Range Diff・ファイルの中身など）の、折り返しのボタン。
    private func wrapButton() -> UIBarButtonItem {
        let button = UIBarButtonItem(image: UIImage(systemName: "arrow.turn.down.left"), primaryAction: UIAction { [weak self] _ in
            self?.setWraps(!DiffWrap.on)
        })
        button.accessibilityLabel = L("Wrap Long Lines")
        button.isSelected = wrapsLines
        return button
    }

    /// 折り返しを切り替える（ほかの開いている差分は、出てきたときに合わせる）。いちばん上の行を残す。
    private func setWraps(_ on: Bool) {
        DiffWrap.on = on
        applyWraps()
    }

    private func applyWraps() {
        guard wrapsLines != DiffWrap.on else { return }
        wrapsLines = DiffWrap.on
        stopSideMomentum()
        sideOffset = 0
        if canIgnoreWhitespace { updateWhitespaceButton() } else { setBarItems([wrapButton()]) }
        let top = tableView.indexPathsForVisibleRows?.first { path in
            tableView.rectForRow(at: path).maxY > tableView.contentOffset.y + tableView.adjustedContentInset.top
        }
        tableView.reloadData()
        if let top, top.row < tableView.numberOfRows(inSection: 0) {
            tableView.layoutIfNeeded()
            tableView.scrollToRow(at: top, at: .top, animated: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isViewLoaded, wrapsLines != DiffWrap.on { applyWraps() }
        wrapObserver = wrapObserver ?? NotificationCenter.default.addObserver(forName: DiffWrap.changed, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.applyWraps() }
        }
    }

    private var wrapObserver: NSObjectProtocol?

    // MARK: - 横に動かす（折り返さないとき）

    /// いちばん右まで動かせる量（見えている行のいちばん長い行で決める）。
    private var maxSideOffset: CGFloat {
        let widths = tableView.visibleCells.compactMap { cell -> CGFloat? in
            guard let cell = cell as? DiffCell, cell.line.numberOfLines == 1 else { return nil }
            return cell.line.intrinsicContentSize.width - cell.lineBox.bounds.width + 16
        }
        return max(0, widths.max() ?? 0)
    }

    private func setSideOffset(_ offset: CGFloat) {
        sideOffset = max(0, min(offset, maxSideOffset))
        for cell in tableView.visibleCells {
            guard let cell = cell as? DiffCell, cell.line.numberOfLines == 1 else { continue }
            cell.setSideOffset(sideOffset)
        }
    }

    @objc private func sidePanned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            stopSideMomentum()
            sideStart = sideOffset
        case .changed:
            setSideOffset(sideStart - pan.translation(in: tableView).x)
        case .ended:
            sideVelocity = -pan.velocity(in: tableView).x
            guard abs(sideVelocity) > 50 else { return }
            let link = CADisplayLink(target: self, selector: #selector(sideMomentumStep(_:)))
            link.add(to: .main, forMode: .common)
            sideMomentum = link
        default:
            break
        }
    }

    /// 指を離した後の惰性（UIScrollView の減速に近づける）。
    @objc private func sideMomentumStep(_ link: CADisplayLink) {
        let dt = CGFloat(link.targetTimestamp - link.timestamp)
        let before = sideOffset
        setSideOffset(sideOffset + sideVelocity * dt)
        sideVelocity *= pow(0.998, dt * 1000)
        if abs(sideVelocity) < 20 || sideOffset == before { stopSideMomentum() }
    }

    private func stopSideMomentum() {
        sideMomentum?.invalidate()
        sideMomentum = nil
    }

    /// 探して見つけた所が横に隠れていれば、見える所まで動かす。
    private func revealSideways(_ cell: DiffCell, range: NSRange) {
        guard !wrapsLines, let text = cell.line.attributedText, NSMaxRange(range) <= text.length else { return }
        let start = text.attributedSubstring(from: NSRange(location: 0, length: range.location)).size().width
        let end = text.attributedSubstring(from: NSRange(location: 0, length: NSMaxRange(range))).size().width
        let width = cell.lineBox.bounds.width
        if start < sideOffset { setSideOffset(max(0, start - 24)) } else if end > sideOffset + width { setSideOffset(end - width + 24) }
    }

    /// すべての隙間が開いているか。
    private var showsWholeFile: Bool {
        guard let diff, !gapOfRow.isEmpty else { return false }
        return diff.withRows { all in gapOfRow.keys.allSatisfy { all[$0].old_no == 0 } }
    }

    /// すべての隙間を開く（隙間の行は上に残し、そこから畳める）・すべて畳む。
    private func openAllGaps(_ open: Bool) {
        options.gaps = open ? Dictionary(uniqueKeysWithValues: gapOfRow.values.map { ($0, GapOpening(top: 0, bottom: .max)) }) : [:]
        start()
    }

    /// 隙間の行のメニュー（macOS の隙間の行のボタンと同じ）: 前の変更に続けて・次の変更の手前から 20 行、すべて、畳む。
    private func gapMenu(row: Int) -> UIMenu? {
        guard let diff, let gap = gapOfRow[row] else { return nil }
        let (hidden, shown) = diff.withRows { all in (Int(all[row].old_no), Int(all[row].new_no)) }
        // ファイルの頭・末尾の隙間か。
        let (leading, trailing) = diff.withRows { all -> (Bool, Bool) in
            (!all[..<row].contains(where: Self.isChange), !all[(row + 1)...].contains(where: Self.isChange))
        }
        var opening = options.gaps?[gap] ?? GapOpening()
        func grow(_ value: UInt32) -> UInt32 { value > .max - Self.gapStep ? .max : value + Self.gapStep }
        let set = { [weak self] (value: GapOpening?) in
            guard let self else { return }
            options.gaps?[gap] = value
            start()
        }
        var items: [UIAction] = []
        let step = Int(Self.gapStep)
        if hidden > step {
            if !leading {
                items.append(UIAction(title: L("%ld Lines Down", Int(step)), image: UIImage(systemName: "arrow.down")) { _ in
                    opening.top = grow(opening.top)
                    set(opening)
                })
            }
            if !trailing {
                items.append(UIAction(title: L("%ld Lines Up", Int(step)), image: UIImage(systemName: "arrow.up")) { _ in
                    opening.bottom = grow(opening.bottom)
                    set(opening)
                })
            }
        }
        if hidden > 0 {
            items.append(UIAction(title: L("All %ld Lines", Int(hidden)), image: UIImage(systemName: "arrow.up.and.down")) { _ in
                opening.bottom = .max
                set(opening)
            })
        }
        if shown > 0 {
            items.append(UIAction(title: L("Collapse"), image: UIImage(systemName: "arrow.down.and.line.horizontal.and.arrow.up")) { _ in
                set(nil)
            })
        }
        return items.isEmpty ? nil : UIMenu(children: items)
    }

    private func setContext(_ lines: UInt32) {
        options.context = lines
        updateWhitespaceButton()
        start()
    }

    static func title(_ mode: DiffWhitespace) -> String {
        switch mode {
        case .exact: L("Compare Whitespace")
        case .atEol: L("Ignore Whitespace at Line Ends")
        case .change: L("Ignore Changes in Whitespace")
        case .all: L("Ignore All Whitespace")
        }
    }

    private static func detail(_ mode: DiffWhitespace) -> String {
        switch mode {
        case .exact: L("Lines that differ only in whitespace are changes")
        case .atEol: "git diff --ignore-space-at-eol"
        case .change: "git diff -b"
        case .all: "git diff -w"
        }
    }

    /// 差分を読み直す（Working Copy で stage・破棄した後に、このページのまま）。
    func reload(_ load: @escaping () throws -> FileDiff) {
        self.load = { _ in try load() }
        guard isViewLoaded else { return }
        start()
    }

    /// 空白を無視して読み直せる差分で読み直す（選んでいる空白の無視はそのまま）。
    func reload(options load: @escaping (Options) throws -> FileDiff) {
        self.load = load
        guard isViewLoaded else { return }
        start()
    }

    /// 差分の代わりに `text` を出す（このファイルの、この側の変更がなくなった）。
    func clear(_ text: String) {
        if menuShown {
            pending = { [weak self] in self?.clear(text) }
            return
        }
        diff = nil
        message = text
        navigationItem.prompt = label
        if isViewLoaded { tableView.reloadData() }
    }

    private func start() {
        let started = CACurrentMediaTime()
        DispatchQueue.global(qos: .userInitiated).async { [load, options] in
            let result = Result { try load(options) }
            DispatchQueue.main.async { [self] in
                switch result {
                case let .success(diff):
                    PerformanceLog.record("Diff: load", ms: (CACurrentMediaTime() - started) * 1000)
                    if ProcessInfo.processInfo.environment["AMONHEN_MEASURE_SCROLL"] == "1" {
                        print(String(format: "diff: %d rows in %.1f ms", diff.rowCount, (CACurrentMediaTime() - started) * 1000))
                    }
                    show(diff)
                case let .failure(error):
                    message = (error as? AmonhenError)?.description ?? "\(error)"
                    tableView.reloadData()
                }
            }
        }
    }

    /// バイナリの画像なら、前後を比べる画面を表の後ろに出す（行はない）。そうでなければ外す。
    private func showImages(of diff: FileDiff) {
        let source = blobSource
        let svg = offersPicture && Self.svgView != "text"
        let mobile = svg && Self.svgView == "mobile"
        let markdown = offersMarkdown && Self.markdownPreview
        let drawable = offersDrawable && Self.drawablePreview
        if !markdown { leavePreviewFind() }
        guard (diff.isBinary && ImageCompareView.isImage(path)) || svg || markdown || drawable, let source else {
            if tableView.backgroundView is ImageCompareView || tableView.backgroundView is MobileCheckView
                || tableView.backgroundView is MarkdownPreviewView || tableView.backgroundView?.tag == Self.quickLookTag {
                tableView.backgroundView = nil
            }
            if showsPicture {
                showsPicture = false
                tableView.reloadData()
            }
            tableView.isScrollEnabled = true
            // 画像でないバイナリ: 「Binary file」の下に Quick Look（macOS の All Files の Quick Look と同じ）。
            if diff.isBinary, let source { showQuickLookButton(source) }
            return
        }
        if markdown { return showMarkdown(of: diff, source: source) }
        if drawable { return showDrawable(of: diff, source: source) }
        DispatchQueue.global(qos: .userInitiated).async {
            let (before, after) = source()
            DispatchQueue.main.async { [self] in
                guard self.diff === diff else { return }
                message = nil
                showsPicture = svg
                let top = tableView.tableHeaderView?.frame.height ?? 0
                // モバイルの確認は後の中身（消したファイルなら前）を見る。
                if mobile, let shown = after ?? before {
                    tableView.backgroundView = MobileCheckView(svg: shown, top: top)
                } else {
                    tableView.backgroundView = ImageCompareView(
                        before: before, after: after, top: top, decode: svg ? { SVGPicture.image($0) } : { UIImage(data: $0) })
                }
                tableView.isScrollEnabled = false
                tableView.reloadData()
            }
        }
    }

    private static let quickLookTag = 0x514c

    /// VectorDrawable を絵にして、前後を画像の比較で見せる（macOS の Picture）。色の参照はその版の資源から引き、
    /// 引けない色は今の外観の文字の色で描く。
    private func showDrawable(of diff: FileDiff, source: @escaping () -> (Data?, Data?)) {
        guard let draw = drawableSource else { return }
        let changed = !(diff.added == 0 && diff.removed == 0)
        let path = path
        let fallback = MarkdownPreviewView.hex(.label, traitCollection)
        let dark = traitCollection.userInterfaceStyle == .dark
        DispatchQueue.global(qos: .userInitiated).async {
            let (before, after) = source()
            let old = changed ? before.flatMap { draw(path, $0, true, fallback, dark) } : nil
            let new = after.flatMap { draw(path, $0, false, fallback, dark) } ?? (changed ? nil : before.flatMap { draw(path, $0, true, fallback, dark) })
            DispatchQueue.main.async { [self] in
                guard self.diff === diff, old != nil || new != nil else { return }
                message = nil
                showsPicture = true
                let view = ImageCompareView(
                    before: old?.svg, after: new?.svg, top: tableView.tableHeaderView?.frame.height ?? 0,
                    decode: { SVGPicture.image($0) }, notes: (new ?? old)?.notes ?? [])
                tableView.backgroundView = view
                tableView.isScrollEnabled = false
                tableView.reloadData()
            }
        }
    }

    /// 整形した Markdown を表の後ろに出す（macOS の Preview）。変えたファイルは、変わったブロックに印を付ける。
    private func showMarkdown(of diff: FileDiff, source: @escaping () -> (Data?, Data?)) {
        let changed = !(diff.added == 0 && diff.removed == 0)
        let (path, image) = (path, previewImage)
        DispatchQueue.global(qos: .userInitiated).async {
            let (before, after) = source()
            let text = { (data: Data?) in data.map { String(decoding: $0, as: UTF8.self) } }
            let reader: (@Sendable (String) -> Data?)? = image.map { read in { read($0) } }
            let entries: [MarkdownPreviewView.Entry] = changed
                ? MarkdownBlock.diff(before: text(before) ?? "", after: text(after) ?? "", timeZone: .current, path: path, image: reader)
                    .map { .init(block: $0.block, change: $0.change, before: $0.before) }
                : MarkdownBlock.parse(text(after ?? before) ?? "", timeZone: .current, path: path, image: reader)
                    .map { .init(block: $0, change: nil) }
            DispatchQueue.main.async { [self] in
                guard self.diff === diff else { return }
                message = nil
                showsPicture = true
                tableView.backgroundView = MarkdownPreviewView(
                    entries: entries, path: path, top: tableView.tableHeaderView?.frame.height ?? 0, image: image)
                tableView.isScrollEnabled = false
                tableView.reloadData()
                // 整形した Markdown の中を探す（macOS の Preview の Find）。
                if navigationItem.searchController == nil { setUpFind(placeholder: "Find in Preview") }
                if !findText.isEmpty { refreshFind(scroll: false) }
            }
        }
    }

    private func showQuickLookButton(_ source: @escaping () -> (Data?, Data?)) {
        message = nil
        let label = UILabel()
        label.text = L("Binary file")
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .secondaryLabel
        let button = UIButton(configuration: .bordered(), primaryAction: UIAction(title: L("Quick Look"), image: UIImage(systemName: "eye")) {
            [weak self] _ in self?.openQuickLook(source)
        })
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView()
        container.tag = Self.quickLookTag
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        tableView.backgroundView = container
        tableView.reloadData()
    }

    /// 中身（後のものがなければ前のもの）を一時のファイルに書いて Quick Look で開く。名前はファイルの名前のまま
    /// （Quick Look は拡張子で種類を決める）。
    private func openQuickLook(_ source: @escaping () -> (Data?, Data?)) {
        let name = (path as NSString).lastPathComponent
        DispatchQueue.global(qos: .userInitiated).async {
            let (before, after) = source()
            DispatchQueue.main.async { [self] in
                guard let data = after ?? before else {
                    return alert("Couldn’t Read the File", "The file’s contents couldn’t be read.")
                }
                do {
                    let file = try QuickLookFile(data: data, name: name)
                    quickLook = file
                    let preview = QLPreviewController()
                    preview.dataSource = file
                    preview.delegate = file
                    file.onDismiss = { [weak self] in self?.quickLook = nil }
                    present(preview, animated: true)
                } catch {
                    alert("Couldn’t Open the File", "\(error)")
                }
            }
        }
    }

    private func alert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func show(_ diff: FileDiff) {
        if menuShown {
            pending = { [weak self] in self?.show(diff) }
            return
        }
        self.diff = diff
        message = nil
        syntax = [:]
        if diff.isBinary { message = L("Binary file") }
        showImages(of: diff)
        var byRow: [Int: [Range<Int>]] = [:]
        diff.withHighlights { all in
            for h in all where h.start < h.end { byRow[Int(h.row), default: []].append(Int(h.start)..<Int(h.end)) }
        }
        highlights = byRow
        let largest = diff.withRows { rows in rows.reduce(0) { max($0, Int($1.old_no), Int($1.new_no)) } }
        gutterDigits = max(1, String(largest).count)
        gapOfRow = !foldsGaps ? [:] : diff.withRows { all in
            let hunks = all.indices.filter { all[$0].kind == UInt8(AmonhenDiffRow_HUNK) }
            return Dictionary(uniqueKeysWithValues: hunks.enumerated().map { ($1, $0) })
        }
        updateWhitespaceButton()
        if !canIgnoreWhitespace, offersPicture || offersMarkdown || offersDrawable { setBarItems([wrapButton()]) }
        checkDrawable(diff)
        navigationItem.prompt = diff.added == 0 && diff.removed == 0 ? label : "\(label)  +\(diff.added) −\(diff.removed)"
        if stackedFiles != nil {
            let totals = stackedFiles?.totals ?? (added: 0, removed: 0)
            navigationItem.prompt = "\(label)  +\(totals.added) −\(totals.removed)"
        }
        fileHeaderRows = stackedFiles == nil && stackedFileMenu == nil ? [] : Self.fileHeaders(diff)
        tableView.reloadData()
        if let scroll = scrollToRow, let row = scroll(diff), row < diff.rowCount {
            scrollToRow = nil
            tableView.layoutIfNeeded()
            tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .top, animated: false)
        }
        if !findText.isEmpty { refreshFind(scroll: scrollToRow == nil && keepOffset == nil) }
        if let keepOffset {
            self.keepOffset = nil
            tableView.layoutIfNeeded()
            let maxY = max(-tableView.adjustedContentInset.top,
                           tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom)
            tableView.setContentOffset(CGPoint(x: keepOffset.x, y: min(keepOffset.y, maxY)), animated: false)
        }
        updateStickyHeader()
        if let from = selectAfterReload {
            selectAfterReload = nil
            if let next = changeBlocks.firstIndex(where: { $0.lowerBound >= from }) { selectBlock(next) }
        }
        // ファイル全体の解析は時間がかかることがあるので、色なしで出した後に裏で求めて描き直す（macOS と同じ）。
        DispatchQueue.global(qos: .utility).async {
            let spans = diff.syntax()
            var byRow: [Int: [(range: Range<Int>, kind: UInt8)]] = [:]
            spans?.withSpans { all in
                for s in all where s.start < s.end {
                    byRow[Int(s.row), default: []].append((Int(s.start)..<Int(s.end), s.kind))
                }
            }
            DispatchQueue.main.async { [self] in
                guard self.diff === diff, !byRow.isEmpty else { return }
                syntax = byRow
                for path in tableView.indexPathsForVisibleRows ?? [] {
                    (tableView.cellForRow(at: path) as? DiffCell).map { configure($0, row: path.row) }
                }
            }
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if message != nil { return 1 }
        if showsPicture { return 0 }
        return diff?.rowCount ?? 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath) as! DiffCell
        if let message {
            cell.setWraps(true, offset: 0)
            cell.gutter.text = nil
            cell.line.attributedText = NSAttributedString(
                string: message, attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.secondaryLabel])
            cell.backgroundColor = .clear
            cell.pill.isHidden = true
            cell.onCheck = nil
            cell.bar.isHidden = true
            cell.setHunkButtons(stage: nil, discard: nil)
            return cell
        }
        configure(cell, row: indexPath.row)
        return cell
    }

    // MARK: - 行の選択・キー

    /// 行を選んで stage・unstage できる差分か（Working Copy の差分で、空白を区別しているとき）。
    private var selectsLines: Bool {
        guard whitespace == .exact, message == nil, let diff = diff as? WorkingFileDiff, !diff.isBinary else { return false }
        return diff.isCombined ? setStaged != nil : rowActions != nil
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        // 縦に並べた差分では、ファイルの見出しを押すと畳む・開く。
        if stackedFiles != nil, let file = fileHeaderRows.firstIndex(of: indexPath.row) {
            toggleFile(file)
            return nil
        }
        guard selectsLines, let diff, diff.withRows({ Self.isChange($0[indexPath.row]) }) else { return nil }
        return indexPath
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        becomeFirstResponder()
        refreshHunkRows()
    }

    override func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        refreshHunkRows()
    }

    /// 見えている hunk の見出しのボタンを、選んでいる行に合わせて付け直す（Stage Hunk ↔ Stage Lines）。
    private func refreshHunkRows() {
        guard let diff else { return }
        for path in tableView.indexPathsForVisibleRows ?? [] where diff.withRows({ $0[path.row].kind == UInt8(AmonhenDiffRow_HUNK) }) {
            (tableView.cellForRow(at: path) as? DiffCell).map { configure($0, row: path.row) }
        }
    }

    /// hunk の見出しのボタン: その hunk の変更の行（選んでいればその行）を Stage・Unstage・Discard する。
    private func hunkButtons(row: Int) -> (stage: (String, () -> Void), discard: (String, () -> Void)?)? {
        guard Self.lineStaging == .select, selectsLines, let diff = diff as? WorkingFileDiff else { return nil }
        let changes = hunkChanges(below: row)
        guard !changes.isEmpty else { return nil }
        let picked = selectedChangeRows.filter { changes.contains($0) }
        let rows = picked.isEmpty ? changes : picked
        let noun = picked.isEmpty ? "Hunk" : "Lines"
        if diff.isCombined {
            let staged = rows.allSatisfy { diff.isStaged(row: $0) }
            return (("\(staged ? "Unstage" : "Stage") \(noun)", { [weak self] in self?.stage(rows, selectNext: false) }), nil)
        }
        guard let rowActions else { return nil }
        let stage = ("\(rowActions.staged ? "Unstage" : "Stage") \(noun)", { rowActions.perform(diff, rows, false) })
        return (stage, rowActions.staged ? nil : (L("Discard %@", noun), { rowActions.perform(diff, rows, true) }))
    }

    /// 変更のバー（行の左端）を押した: その変更のかたまりを stage・unstage する。
    @objc private func barTapped(_ gesture: UITapGestureRecognizer) {
        guard let row = tableView.indexPathForRow(at: gesture.location(in: tableView))?.row,
              let block = changeBlocks.first(where: { $0.contains(row) }) else { return }
        stage(Array(block), selectNext: false)
    }

    /// 選んでいる変更の行。
    private var selectedChangeRows: [Int] {
        (tableView.indexPathsForSelectedRows ?? []).map(\.row).sorted()
    }

    private func clearSelection() {
        for path in tableView.indexPathsForSelectedRows ?? [] { tableView.deselectRow(at: path, animated: false) }
    }

    /// `rows` を stage・unstage する。All ではすべて入っていれば外し、そうでなければ入れる。Unstaged では入れ、
    /// Staged では外す。`selectNext` なら（All で）読み直した後に次の変更のかたまりを選ぶ。
    @discardableResult
    private func stage(_ rows: [Int], selectNext: Bool) -> Bool {
        guard !rows.isEmpty, selectsLines, let diff = diff as? WorkingFileDiff else { return false }
        if diff.isCombined, let setStaged {
            let staged = rows.allSatisfy { diff.isStaged(row: $0) }
            selectAfterReload = selectNext ? (rows.last ?? 0) + 1 : nil
            setStaged(diff, rows, !staged)
        } else if let rowActions {
            rowActions.perform(diff, rows, false)
        }
        return true
    }

    /// 続いた追加・削除の行のかたまり。
    private var changeBlocks: [Range<Int>] {
        diff?.withRows { all in
            var blocks: [Range<Int>] = []
            var i = 0
            while i < all.count {
                guard Self.isChange(all[i]) else { i += 1; continue }
                let start = i
                while i < all.count, Self.isChange(all[i]) { i += 1 }
                blocks.append(start..<i)
            }
            return blocks
        } ?? []
    }

    /// `index` 番目の変更のかたまりを（選べるなら）選び、見えるところへスクロールする。
    private func selectBlock(_ index: Int) {
        let blocks = changeBlocks
        guard blocks.indices.contains(index) else { return }
        blockCursor = index
        let block = blocks[index]
        tableView.scrollToRow(at: IndexPath(row: max(0, block.lowerBound - 1), section: 0), at: .top, animated: true)
        guard selectsLines else { return }
        clearSelection()
        for row in block { tableView.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none) }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 1 列（iPhone）では差分が前にあるので、キーは差分へ。iPad の 3 列では、押すまで一覧のまま。
        if traitCollection.horizontalSizeClass == .compact { becomeFirstResponder() }
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = [
            UIKeyCommand(title: "Next Change", action: #selector(nextBlock), input: "j"),
            UIKeyCommand(title: "Previous Change", action: #selector(previousBlock), input: "k"),
        ]
        if onMoveFile != nil {
            commands += [
                UIKeyCommand(title: "Next File", action: #selector(nextFile), input: "j", modifierFlags: .alternate),
                UIKeyCommand(title: "Previous File", action: #selector(previousFile), input: "k", modifierFlags: .alternate),
            ]
        }
        let space = UIKeyCommand(title: "Stage or Unstage Lines", action: #selector(stageSelection), input: " ")
        space.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + commands + [space]
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(stageSelection) { return selectsLines && !selectedChangeRows.isEmpty }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func nextBlock() { moveBlock(by: 1) }
    @objc private func previousBlock() { moveBlock(by: -1) }
    @objc private func nextFile() { onMoveFile?(1) }
    @objc private func previousFile() { onMoveFile?(-1) }

    @objc private func stageSelection() { stage(selectedChangeRows, selectNext: true) }

    /// J・K: 選んでいるかたまりの次・前。選んでいなければ、見えている一番上から（J はそこ以降、K はそれより前）。
    private func moveBlock(by step: Int) {
        let blocks = changeBlocks
        guard !blocks.isEmpty else { return }
        let target: Int
        if let first = selectedChangeRows.first, let current = blocks.firstIndex(where: { $0.contains(first) }) {
            target = current + step
        } else if !selectsLines, let blockCursor {
            target = blockCursor + step
        } else {
            let top = tableView.indexPathsForVisibleRows?.first?.row ?? 0
            target = step > 0 ? (blocks.firstIndex { $0.lowerBound >= top } ?? blocks.count) : (blocks.lastIndex { $0.lowerBound < top } ?? -1)
        }
        selectBlock(target)
    }

    /// 行の番号の欄のドラッグ: なぞった範囲の変更の行を選び、離したら stage・unstage する。
    @objc private func gutterDragged(_ gesture: UIPanGestureRecognizer) {
        let row = tableView.indexPathForRow(at: gesture.location(in: tableView))?.row
        switch gesture.state {
        case .began:
            // 動いたと分かるまでに少し進むので、指を置いた所から数える。
            dragAnchor = touchDown.flatMap { tableView.indexPathForRow(at: $0)?.row } ?? row
            becomeFirstResponder()
            fallthrough
        case .changed:
            guard let anchor = dragAnchor, let row, let diff else { return }
            let range = min(anchor, row)...max(anchor, row)
            let rows = diff.withRows { all in range.filter { Self.isChange(all[$0]) } }
            clearSelection()
            for row in rows { tableView.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none) }
            refreshHunkRows()
        case .ended:
            dragAnchor = nil
            let rows = selectedChangeRows
            clearSelection()
            stage(rows, selectNext: false)
        default:
            dragAnchor = nil
            clearSelection()
        }
    }

    // MARK: - 縦に並べた差分（ファイルの見出し）

    /// ファイルの見出しの行（ファイルの順）。
    private var fileHeaderRows: [Int] = []

    static func fileHeaders(_ diff: FileDiff) -> [Int] {
        diff.withRows { rows in rows.indices.filter { rows[$0].kind == UInt8(AmonhenDiffRow_FILE) } }
    }

    /// `file` を畳む・開く。開いたら、その見出しを上に出す（畳んだら、見出しが見えるように）。
    private func toggleFile(_ file: Int) {
        guard let stackedFiles, stackedFiles.collapsed.indices.contains(file) else { return }
        stackedFiles.collapsed[file].toggle()
        let headerVisible = tableView.indexPathsForVisibleRows?.contains { $0.row == fileHeaderRows[file] } ?? false
        scrollToRow = headerVisible ? nil : { diff in Self.fileHeaders(diff).dropFirst(file).first }
        // 見出しが見えているなら、その位置のまま読み直す。
        let offset = tableView.contentOffset
        let keep = headerVisible
        start()
        if keep { keepOffset = offset }
    }

    /// 読み直した後に戻す位置（見出しを押して畳む・開いたとき）。
    private var keepOffset: CGPoint?

    /// ファイルの見出しの頭の ▸・▾。
    static func disclosure(_ folded: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let config = UIImage.SymbolConfiguration(font: UIFont.monospacedSystemFont(ofSize: 10, weight: .semibold))
        if let image = UIImage(systemName: folded ? "chevron.right" : "chevron.down", withConfiguration: config)?
            .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal) {
            // ▸ と ▾ で幅が違うと名前がずれるので、同じ幅の枠の中央に置く。
            let box = CGSize(width: 12, height: image.size.height)
            let boxed = UIGraphicsImageRenderer(size: box).image { _ in
                image.draw(at: CGPoint(x: (box.width - image.size.width) / 2, y: 0))
            }
            out.append(NSAttributedString(attachment: NSTextAttachment(image: boxed)))
        }
        out.append(NSAttributedString(string: " ", attributes: [.font: font]))
        return out
    }

    private func makeStickyHeader() -> UIButton {
        var config = UIButton.Configuration.plain()
        config.titleLineBreakMode = .byTruncatingHead
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 12)
        // 見出しの行と同じ色（下の行が透けないよう、地を敷く）。
        let fill = UIView()
        fill.backgroundColor = .systemBackground
        let tint = UIView()
        tint.backgroundColor = .secondarySystemFill
        tint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        fill.addSubview(tint)
        config.background.customView = fill
        config.background.cornerRadius = 0
        config.cornerStyle = .fixed
        config.baseForegroundColor = .label
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self, let file = stickyFile else { return }
            toggleFile(file)
        })
        button.contentHorizontalAlignment = .leading
        button.isHidden = true
        button.layer.zPosition = 10
        button.accessibilityHint = "Folds this file"
        tableView.addSubview(button)
        return button
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateStickyHeader()
    }

    /// 上に留める見出し: いちばん上に見えている行のファイルの見出しが、上へ流れていれば出す。
    private func updateStickyHeader() {
        guard stackedFiles != nil, let diff, message == nil, !fileHeaderRows.isEmpty else {
            if stackedFiles != nil { stickyHeader.isHidden = true }
            return
        }
        let top = tableView.contentOffset.y + tableView.adjustedContentInset.top
        guard let row = tableView.indexPathForRow(at: CGPoint(x: 1, y: top + 1))?.row,
              let file = fileHeaderRows.lastIndex(where: { $0 <= row }) else {
            stickyHeader.isHidden = true
            return
        }
        // その見出しの行がまだ見えて（上端に掛かって）いれば留めない。
        let headerFrame = tableView.rectForRow(at: IndexPath(row: fileHeaderRows[file], section: 0))
        if headerFrame.minY >= top - 1 {
            stickyHeader.isHidden = true
            return
        }
        stickyFile = file
        let title = diff.text(row: fileHeaderRows[file])
        if stickyTitle != title {
            var config = stickyHeader.configuration
            let text = NSMutableAttributedString(attributedString: Self.disclosure(false))
            text.append(NSAttributedString(string: title, attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: UIColor.label,
            ]))
            config?.attributedTitle = AttributedString(text)
            stickyTitle = title
            stickyHeader.configuration = config
        }
        // 次のファイルの見出しが来たら押し上げる。
        var y = top
        if file + 1 < fileHeaderRows.count {
            let next = tableView.rectForRow(at: IndexPath(row: fileHeaderRows[file + 1], section: 0))
            y = min(top, next.minY - headerFrame.height)
        }
        stickyHeader.frame = CGRect(x: 0, y: y, width: tableView.bounds.width, height: headerFrame.height)
        stickyHeader.isHidden = false
        tableView.bringSubviewToFront(stickyHeader)
    }

    // MARK: - 差分の中を探す

    private var markdownPreview: MarkdownPreviewView? { tableView.backgroundView as? MarkdownPreviewView }

    /// 整形した Markdown から離れたら、その Find をしまう（縦に並べた差分の Find はそのまま）。
    private func leavePreviewFind() {
        guard stackedFiles == nil, navigationItem.searchController != nil else { return }
        navigationItem.searchController = nil
        findText = ""
        currentFind = nil
        updateFindButtons()
    }

    private func setUpFind(placeholder: String = "Find in Diff") {
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = placeholder
        search.searchBar.autocapitalizationType = .none
        search.searchBar.delegate = self
        search.hidesNavigationBarDuringPresentation = false
        if let initialFind, !initialFind.isEmpty {
            search.searchBar.text = initialFind
            findText = initialFind
        }
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != findText else { return }
        findText = text
        currentFind = nil
        refreshFind(scroll: true)
    }

    /// Return で次の一致へ。
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        stepFind(forward: true)
    }

    /// 一致する行を数え直して色を付け直す。`scroll` なら最初の一致（今の一致があればそれ）へ送る。畳んだファイルは探さない。
    private func refreshFind(scroll: Bool) {
        if let preview = markdownPreview {
            preview.find(findText, scroll: scroll)
            return updateFindButtons()
        }
        guard let diff, message == nil, !findText.isEmpty else {
            findRows = []
            currentFind = nil
            tableView.reloadData()
            return updateFindButtons()
        }
        let query = findText
        findRows = (0..<diff.rowCount).filter { row in
            diff.text(row: row).range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        if let current = currentFind, !findRows.contains(current) { currentFind = nil }
        if currentFind == nil, scroll {
            let top = tableView.indexPathsForVisibleRows?.first?.row ?? 0
            currentFind = findRows.first { $0 >= top } ?? findRows.first
        }
        tableView.reloadData()
        updateFindButtons()
        revealsFind = scroll
        if scroll, let currentFind { tableView.scrollToRow(at: IndexPath(row: currentFind, section: 0), at: .middle, animated: true) }
    }

    /// 次（`forward`）か前の一致の行へ送る。端では反対の端へ回る。
    private func stepFind(forward: Bool) {
        if let preview = markdownPreview {
            preview.stepFind(forward: forward)
            return updateFindButtons()
        }
        guard !findRows.isEmpty else { return }
        let next: Int
        if let current = currentFind {
            next = forward ? (findRows.first { $0 > current } ?? findRows[0]) : (findRows.last { $0 < current } ?? findRows[findRows.count - 1])
        } else {
            next = forward ? findRows[0] : findRows[findRows.count - 1]
        }
        let old = currentFind
        currentFind = next
        revealsFind = true
        tableView.reloadRows(at: [old, next].compactMap { $0 }.map { IndexPath(row: $0, section: 0) }, with: .none)
        tableView.scrollToRow(at: IndexPath(row: next, section: 0), at: .middle, animated: true)
        updateFindButtons()
    }

    /// 探している間の帯のボタン: 何件目か・前・次（ふだんのボタンの代わり）。
    private func updateFindButtons() {
        guard !findText.isEmpty else {
            navigationItem.rightBarButtonItems = normalBarItems
            return
        }
        let up = UIBarButtonItem(image: UIImage(systemName: "chevron.up"), primaryAction: UIAction { [weak self] _ in self?.stepFind(forward: false) })
        up.accessibilityLabel = "Previous Match"
        let down = UIBarButtonItem(image: UIImage(systemName: "chevron.down"), primaryAction: UIAction { [weak self] _ in self?.stepFind(forward: true) })
        down.accessibilityLabel = "Next Match"
        let total = markdownPreview?.findCount ?? findRows.count
        up.isEnabled = total > 0
        down.isEnabled = total > 0
        let position = markdownPreview.map(\.findCurrent) ?? currentFind.flatMap { findRows.firstIndex(of: $0) }
        let count = UIBarButtonItem(title: total == 0 ? L("Not Found") : position.map { L("%ld of %ld", $0 + 1, total) } ?? L("%ld Found", total))
        count.isEnabled = false
        navigationItem.rightBarButtonItems = [down, up, count]
    }

    // MARK: - hunk・行の操作

    override func tableView(
        _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
        // 縦に並べた差分の、ファイルの見出しの長押し: Blame・File History・戻す・パスのコピー（Working Copy で選んだ
        // ファイルなら、そのファイルの差分を開く・パスのコピー）。
        if stackedFiles != nil || stackedFileMenu != nil, let file = fileHeaderRows.firstIndex(of: indexPath.row),
           let items = stackedFileMenu?(file), !items.isEmpty {
            return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: items) })
        }
        let row = indexPath.row
        var menus = stagingMenus(row: row)
        // その hunk を AI で解説（macOS の差分の右クリック > AI: Explain This Hunk）。
        if let header = hunkHeader(of: row), canExplainHunk {
            menus.append(UIMenu(options: .displayInline, children: [
                UIAction(title: L("AI: Explain This Hunk"), image: UIImage(systemName: "sparkles")) { [weak self] _ in
                    self?.explainHunk(header: header)
                },
            ]))
        }
        guard !menus.isEmpty else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: menus) })
    }

    /// 長押しの、hunk・行の stage・unstage・破棄（Working Copy の差分だけ）。
    private func stagingMenus(row: Int) -> [UIMenuElement] {
        // 空白を無視している間は、行ごとに stage・破棄しない（macOS と同じ。見えている行と index がずれる）。
        guard whitespace == .exact, message == nil, let diff = diff as? WorkingFileDiff, !diff.isBinary else { return [] }
        if diff.isCombined { return combinedMenu(diff, row: row) }
        guard let rowActions else { return [] }
        // macOS の右クリックと同じ並び: その hunk、その行。
        func items(_ rows: [Int], _ noun: String) -> UIMenu {
            let run = { (discard: Bool) in rowActions.perform(diff, rows, discard) }
            if rowActions.staged {
                return UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Unstage %@", noun), image: UIImage(systemName: "minus.circle")) { _ in run(false) },
                ])
            }
            // 捨てるのは、macOS と同じく確かめない（Undo で戻せる）。
            return UIMenu(options: .displayInline, children: [
                UIAction(title: L("Stage %@", noun), image: UIImage(systemName: "plus.circle")) { _ in run(false) },
                UIAction(title: L("Discard %@", noun), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in run(true) },
            ])
        }
        var menus: [UIMenu] = []
        let selected = selectedChangeRows
        if selected.count > 1, selected.contains(row) { menus.append(items(selected, L("%ld lines", selected.count))) }
        if let header = hunkHeader(of: row) {
            let changes = hunkChanges(below: header)
            if !changes.isEmpty { menus.append(items(changes, "Hunk")) }
        }
        if diff.withRows({ Self.isChange($0[row]) }) { menus.append(items([row], L("This Line"))) }
        return menus
    }

    override func tableView(
        _ tableView: UITableView, willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        menuShown = true
    }

    override func tableView(
        _ tableView: UITableView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let done = { [self] in
            menuShown = false
            let pending = self.pending
            self.pending = nil
            pending?()
        }
        if let animator { animator.addCompletion(done) } else { done() }
    }

    /// All の差分の長押し: その hunk・その行を、すべて入っていれば Unstage、そうでなければ Stage する。
    private func combinedMenu(_ diff: WorkingFileDiff, row: Int) -> [UIMenuElement] {
        guard let setStaged else { return [] }
        func item(_ rows: [Int], _ noun: String) -> UIAction {
            let staged = rows.allSatisfy { diff.isStaged(row: $0) }
            return UIAction(title: "\(staged ? "Unstage" : "Stage") \(noun)",
                            image: UIImage(systemName: staged ? "minus.circle" : "plus.circle")) { _ in setStaged(diff, rows, !staged) }
        }
        var items: [UIAction] = []
        let selected = selectedChangeRows
        if selected.count > 1, selected.contains(row) { items.append(item(selected, L("%ld lines", selected.count))) }
        if let header = hunkHeader(of: row) {
            let changes = hunkChanges(below: header)
            if !changes.isEmpty { items.append(item(changes, "Hunk")) }
        }
        if diff.withRows({ Self.isChange($0[row]) }) { items.append(item([row], L("This Line"))) }
        return items.isEmpty ? [] : [UIMenu(options: .displayInline, children: items)]
    }

    // MARK: - AI

    /// hunk の見出しに ✨ を出し、長押しに AI の解説を入れるか（持ち主が受け付け、AI を選んでいる）。
    private var canExplainHunk: Bool { explainHunk != nil && AssistSettings.assistant != .none && message == nil }

    /// `header` 行目の hunk を、unified diff 風の文字にして持ち主に渡す（ファイルのパスと）。
    private func explainHunk(header: Int) {
        guard let diff, let explainHunk else { return }
        var path = self.path
        var text = ""
        diff.withRows { all in
            // 縦に並べた差分では、上のファイルの見出しがそのファイル。
            if let file = (0..<header).last(where: { all[$0].kind == UInt8(AmonhenDiffRow_FILE) }) { path = diff.text(row: file) }
            text = diff.text(row: header) + "\n"
            var i = header + 1
            while i < all.count, all[i].kind != UInt8(AmonhenDiffRow_HUNK), all[i].kind != UInt8(AmonhenDiffRow_FILE) {
                let prefix = switch all[i].kind {
                case UInt8(AmonhenDiffRow_ADDED): "+"
                case UInt8(AmonhenDiffRow_REMOVED): "-"
                default: " "
                }
                text += prefix + diff.text(row: i) + "\n"
                if text.utf8.count > DiffText.limit { break }
                i += 1
            }
        }
        explainHunk(path, text)
    }

    /// All の差分の行の頭のチェック: 変更の行は入っているか、hunk の見出しはその hunk のすべて・一部・なし。
    private func check(row: Int, kind: UInt8) -> (image: String, rows: [Int], staged: Bool)? {
        guard let diff = diff as? WorkingFileDiff, diff.isCombined, whitespace == .exact else { return nil }
        let rows: [Int]
        if kind == UInt8(AmonhenDiffRow_HUNK) {
            rows = hunkChanges(below: row)
        } else if kind == UInt8(AmonhenDiffRow_ADDED) || kind == UInt8(AmonhenDiffRow_REMOVED) {
            rows = [row]
        } else {
            return nil
        }
        guard !rows.isEmpty else { return nil }
        let count = rows.filter { diff.isStaged(row: $0) }.count
        let image = count == rows.count ? "checkmark.square.fill" : count == 0 ? "square" : "minus.square.fill"
        return (image, rows, count == rows.count)
    }

    private static func isChange(_ kind: UInt8) -> Bool {
        kind == UInt8(AmonhenDiffRow_ADDED) || kind == UInt8(AmonhenDiffRow_REMOVED)
    }

    private static func isChange(_ row: AmonhenDiffRow) -> Bool {
        row.kind == UInt8(AmonhenDiffRow_ADDED) || row.kind == UInt8(AmonhenDiffRow_REMOVED)
    }

    /// `row` 行目を含む hunk の見出し。なければ nil。
    private func hunkHeader(of row: Int) -> Int? {
        diff?.withRows { all in
            var i = row
            while i >= 0, all[i].kind != UInt8(AmonhenDiffRow_HUNK) { i -= 1 }
            return i >= 0 ? i : nil
        }
    }

    /// `header` の hunk の変更の行。
    private func hunkChanges(below header: Int) -> [Int] {
        diff?.withRows { all in
            var out: [Int] = []
            var i = header + 1
            while i < all.count, all[i].kind != UInt8(AmonhenDiffRow_HUNK) {
                if Self.isChange(all[i]) { out.append(i) }
                i += 1
            }
            return out
        } ?? []
    }

    private func configure(_ cell: DiffCell, row: Int) {
        guard let diff else { return }
        let (kind, oldNo, newNo) = diff.withRows { ($0[row].kind, $0[row].old_no, $0[row].new_no) }
        let text = diff.text(row: row)
        let number = { (n: UInt32) in n == 0 ? String(repeating: " ", count: self.gutterDigits)
            : String(repeating: " ", count: self.gutterDigits - String(n).count) + String(n) }
        let isHunk = kind == UInt8(AmonhenDiffRow_HUNK)
        // 複数のコミットの差分の、ファイルの見出しの行（番号の欄は追加・削除の数なので出さない）。
        let isFile = kind == UInt8(AmonhenDiffRow_FILE)
        let numbers = isHunk || isFile ? "" : "\(number(oldNo)) \(number(newNo))"
        // All の差分では、番号の欄の頭に stage しているかのチェック（押すと入れる・外す）。
        if (diff as? WorkingFileDiff)?.isCombined == true, whitespace == .exact {
            let gutter = NSMutableAttributedString()
            let check = check(row: row, kind: kind)
            let symbol = UIImage(systemName: check?.image ?? "square",
                                 withConfiguration: UIImage.SymbolConfiguration(font: Self.font))?
                .withTintColor(check == nil ? .clear : .tintColor, renderingMode: .alwaysOriginal)
            if let symbol { gutter.append(NSAttributedString(attachment: NSTextAttachment(image: symbol))) }
            gutter.append(NSAttributedString(string: " " + numbers))
            cell.gutter.attributedText = gutter
            cell.onCheck = check.map { check in { [weak self] in
                guard let self, let diff = self.diff as? WorkingFileDiff else { return }
                setStaged?(diff, check.rows, !check.staged)
            } }
        } else {
            cell.gutter.text = isHunk || isFile ? nil : numbers
            // 変更のバーの仕方では、行の番号を押すとその行を stage・unstage する（macOS と同じ）。
            cell.onCheck = Self.lineStaging == .bar && selectsLines && Self.isChange(kind) ? { [weak self] in
                self?.stage([row], selectNext: false)
            } : nil
        }
        cell.bar.isHidden = !(Self.lineStaging == .bar && selectsLines && Self.isChange(kind))
        let buttons = isHunk ? hunkButtons(row: row) : nil
        cell.setHunkButtons(stage: buttons?.stage, discard: buttons?.discard)
        cell.onExplain = isHunk && canExplainHunk ? { [weak self] in self?.explainHunk(header: row) } : nil
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: isFile ? UIFont.monospacedSystemFont(ofSize: 12, weight: .semibold) : Self.font,
            .foregroundColor: isHunk ? UIColor.secondaryLabel : UIColor.label,
        ])
        let length = (text as NSString).length
        for span in syntax[row] ?? [] where span.range.upperBound <= length {
            attributed.addAttribute(.foregroundColor, value: SyntaxPalette.color(span.kind),
                                    range: NSRange(location: span.range.lowerBound, length: span.range.count))
        }
        let word: UIColor? = switch kind {
        case UInt8(AmonhenDiffRow_ADDED): DiffPalette.addedWord
        case UInt8(AmonhenDiffRow_REMOVED): DiffPalette.removedWord
        default: nil
        }
        if let word {
            for range in highlights[row] ?? [] where range.upperBound <= length {
                attributed.addAttribute(.backgroundColor, value: word, range: NSRange(location: range.lowerBound, length: range.count))
            }
        }
        // 縦に並べた差分のファイルの見出しには、畳んでいるか（押すと畳む・開く）。
        if isFile, let stackedFiles, let file = fileHeaderRows.firstIndex(of: row) {
            let folded = stackedFiles.collapsed.indices.contains(file) && stackedFiles.collapsed[file]
            attributed.insert(Self.disclosure(folded), at: 0)
        }
        var firstFound: NSRange?
        if !findText.isEmpty, findRows.contains(row) {
            var range = text.startIndex..<text.endIndex
            let offset = attributed.length - length
            while let found = text.range(of: findText, options: [.caseInsensitive, .diacriticInsensitive], range: range) {
                let r = NSRange(found, in: text)
                attributed.addAttribute(.backgroundColor, value: row == currentFind ? UIColor.systemOrange : UIColor.systemYellow.withAlphaComponent(0.5),
                                        range: NSRange(location: r.location + offset, length: r.length))
                if firstFound == nil { firstFound = NSRange(location: r.location + offset, length: r.length) }
                range = found.upperBound..<text.endIndex
            }
        }
        cell.line.attributedText = attributed
        // ファイルの見出しは横に動かさない（名前を隠さない）。
        cell.setWraps(wrapsLines || isFile, offset: sideOffset)
        if revealsFind, row == currentFind, let firstFound {
            revealsFind = false
            DispatchQueue.main.async { [weak self, weak cell] in
                guard let self, let cell else { return }
                revealSideways(cell, range: firstFound)
            }
        }
        // 隙間の行: 左に関数名、右に隠している・見せている行の数（押すと開く・畳むメニュー）。
        if gapOfRow[row] != nil {
            let title = oldNo > 0 ? "⋯  " + L("%ld unchanged lines", Int(oldNo)) : newNo > 0 ? L("%ld unchanged lines shown", Int(newNo)) : ""
            cell.pill.configuration?.title = title
            cell.pill.menu = gapMenu(row: row)
            cell.pill.isHidden = title.isEmpty || cell.pill.menu == nil
        } else {
            cell.pill.isHidden = true
        }
        cell.backgroundColor = switch kind {
        case UInt8(AmonhenDiffRow_ADDED): DiffPalette.added
        case UInt8(AmonhenDiffRow_REMOVED): DiffPalette.removed
        case UInt8(AmonhenDiffRow_HUNK): DiffPalette.hunk
        case UInt8(AmonhenDiffRow_FILE): .secondarySystemFill
        default: .clear
        }
    }
}

/// 差分の 1 行。左に前・後の行の番号、右に折り返した行の中身。
final class DiffCell: UITableViewCell {
    let gutter = UILabel()
    let line = UILabel()
    /// 行の欄（折り返さないときは、はみ出た所を切る。文字は `line.transform` で横に動かす）。
    let lineBox = LineBox()
    private var lineTrailing: NSLayoutConstraint!

    /// 揃える基準の行は中の文字（番号の欄と合わせる）。
    final class LineBox: UIView {
        weak var label: UIView?
        override var forFirstBaselineLayout: UIView { label ?? self }
        override var forLastBaselineLayout: UIView { label ?? self }
    }

    /// 折り返さないときの横の位置。並べ直しで消えないよう、`layoutSubviews` でも当てる。
    private(set) var sideOffset: CGFloat = 0

    func setWraps(_ wraps: Bool, offset: CGFloat) {
        line.numberOfLines = wraps ? 0 : 1
        line.lineBreakMode = wraps ? .byCharWrapping : .byClipping
        lineTrailing.isActive = wraps
        setSideOffset(wraps ? 0 : offset)
    }

    func setSideOffset(_ offset: CGFloat) {
        sideOffset = offset
        line.transform = offset == 0 ? .identity : CGAffineTransform(translationX: -offset, y: 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let transform = sideOffset == 0 ? CGAffineTransform.identity : CGAffineTransform(translationX: -sideOffset, y: 0)
        if line.transform != transform { line.transform = transform }
    }
    /// 隙間の行の、隠している行の数（押すと開く・畳むメニュー）。
    let pill = UIButton(configuration: .gray())
    /// All の差分の、行の番号の欄の頭のチェックを押した。
    var onCheck: (() -> Void)?
    /// 変更のバー（行の左端の細い線）。
    let bar = UIView()
    private weak var checkTap: UITapGestureRecognizer?
    /// hunk の見出しの Stage Hunk・Discard Hunk（行を選んでいれば Lines）。
    private let hunkStage = UIButton(configuration: .borderless())
    private let hunkDiscard = UIButton(configuration: .borderless())
    private var stageAction: (() -> Void)?
    private var discardAction: (() -> Void)?
    /// hunk の見出しの ✨（AI で解説。macOS では見出しにマウスが乗ると出る）。
    private let explain = UIButton(configuration: .borderless())
    var onExplain: (() -> Void)? {
        didSet { explain.isHidden = onExplain == nil }
    }

    @objc private func checkTapped() { onCheck?() }

    /// 行の番号の欄は、押して何かするとき（All のチェック・変更のバーの仕方）だけ受け取る。ほかは行を選ぶ。
    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if gesture === checkTap { return onCheck != nil }
        return super.gestureRecognizerShouldBegin(gesture)
    }

    func setHunkButtons(stage: (String, () -> Void)?, discard: (String, () -> Void)?) {
        hunkStage.configuration?.title = stage?.0
        hunkStage.isHidden = stage == nil
        stageAction = stage?.1
        hunkDiscard.configuration?.title = discard?.0
        hunkDiscard.isHidden = discard == nil
        discardAction = discard?.1
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        gutter.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        gutter.textColor = .tertiaryLabel
        gutter.setContentHuggingPriority(.required, for: .horizontal)
        gutter.setContentCompressionResistancePriority(.required, for: .horizontal)
        line.numberOfLines = 0
        line.lineBreakMode = .byCharWrapping
        pill.configuration?.buttonSize = .mini
        pill.configuration?.cornerStyle = .capsule
        pill.configuration?.titleLineBreakMode = .byClipping
        pill.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = .preferredFont(forTextStyle: .caption1)
            return attributes
        }
        pill.showsMenuAsPrimaryAction = true
        pill.isHidden = true
        pill.setContentHuggingPriority(.required, for: .horizontal)
        pill.setContentCompressionResistancePriority(.required, for: .horizontal)
        let selected = UIView()
        selected.backgroundColor = UIColor.tintColor.withAlphaComponent(0.28)
        selectedBackgroundView = selected
        gutter.isUserInteractionEnabled = true
        let checkTap = UITapGestureRecognizer(target: self, action: #selector(checkTapped))
        checkTap.delegate = self
        self.checkTap = checkTap
        gutter.addGestureRecognizer(checkTap)
        for (button, discard) in [(hunkStage, false), (hunkDiscard, true)] {
            button.configuration?.buttonSize = .mini
            button.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)
            button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
                var attributes = $0
                attributes.font = .preferredFont(forTextStyle: .caption1)
                return attributes
            }
            if discard { button.tintColor = .systemRed }
            button.isHidden = true
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.addAction(UIAction { [weak self] _ in (discard ? self?.discardAction : self?.stageAction)?() }, for: .primaryActionTriggered)
        }
        explain.configuration?.image = UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1))
        explain.configuration?.buttonSize = .mini
        explain.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)
        explain.accessibilityLabel = L("Explain")
        explain.isHidden = true
        explain.setContentHuggingPriority(.required, for: .horizontal)
        explain.setContentCompressionResistancePriority(.required, for: .horizontal)
        explain.addAction(UIAction { [weak self] _ in self?.onExplain?() }, for: .primaryActionTriggered)
        bar.backgroundColor = UIColor.tintColor.withAlphaComponent(0.7)
        bar.layer.cornerRadius = 1.5
        bar.isHidden = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            bar.widthAnchor.constraint(equalToConstant: 3),
            bar.topAnchor.constraint(equalTo: contentView.topAnchor),
            bar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        lineBox.clipsToBounds = true
        lineBox.label = line
        lineBox.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
        lineBox.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        line.translatesAutoresizingMaskIntoConstraints = false
        lineBox.addSubview(line)
        lineTrailing = line.trailingAnchor.constraint(equalTo: lineBox.trailingAnchor)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: lineBox.leadingAnchor),
            line.topAnchor.constraint(equalTo: lineBox.topAnchor),
            line.bottomAnchor.constraint(equalTo: lineBox.bottomAnchor),
            lineTrailing,
        ])
        let stack = UIStackView(arrangedSubviews: [gutter, lineBox, hunkStage, hunkDiscard, explain, pill])
        stack.spacing = 8
        stack.alignment = .firstBaseline
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

extension DiffViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchDown = touch.location(in: tableView)
        return true
    }

    /// 行の番号の欄で始めたドラッグだけを受け取る（ほかはスクロール）。
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if gesture === sidePan {
            // 折り返さないとき、横に指を動かしたら行の欄を横に動かす。
            guard !wrapsLines, let pan = gesture as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: tableView)
            return abs(velocity.x) > abs(velocity.y)
        }
        guard gesture !== tableView.panGestureRecognizer, selectsLines else { return false }
        if gesture === barTap {
            // 変更のバーの仕方で、変更の行の左端（行の番号の手前）を押したときだけ。
            let point = gesture.location(in: tableView)
            guard Self.lineStaging == .bar, point.x < tableView.layoutMargins.left,
                  let row = tableView.indexPathForRow(at: point)?.row, let diff else { return false }
            return diff.withRows { Self.isChange($0[row]) }
        }
        // hunk の見出しの欄は空なので、見えている行でいちばん広い欄まで。
        let edge = tableView.visibleCells.compactMap { ($0 as? DiffCell).map { $0.gutter.convert($0.gutter.bounds, to: tableView).maxX } }.max()
        guard let edge else { return false }
        return gesture.location(in: tableView).x <= edge + 4
    }
}


/// コミットの全ファイルを縦に並べた差分の状態（`DiffViewController(stacking:)`）。読むのは裏のスレッドで、1 つずつ。
final class StackedFiles: @unchecked Sendable {
    private let changes: CommitChanges
    private let repository: Repository
    private let opening: Int
    private let lock = NSLock()
    private var stacked: StackedDiff?
    private var whitespace: DiffWhitespace = .exact
    private var context: UInt32 = 3
    /// 今の前後の行数で取り直したファイル（3 行のときは使わない）。
    private var widened: Set<Int> = []
    /// 畳んでいるファイル。最初は生成物（開いたファイルは除く。macOS と同じ）。画面のスレッドで変える。
    var collapsed: [Bool] = []
    private(set) var totals: (added: Int, removed: Int) = (0, 0)

    init(changes: CommitChanges, repository: Repository, opening: Int) {
        self.changes = changes
        self.repository = repository
        self.opening = opening
    }

    func view(_ options: DiffViewController.Options) throws -> FileDiff {
        lock.lock()
        defer { lock.unlock() }
        if stacked == nil || options.whitespace != whitespace {
            let fresh = try changes.stacked(whitespace: options.whitespace)
            if stacked == nil {
                // 先頭から「一度に開いて並べるファイル」の数だけ開く（macOS と同じ。変更が多いファイルと生成物は
                // 畳む）。押したファイルはいつも開く。
                let sizes = fresh.view(collapsed: [Bool](repeating: true, count: fresh.count)).withRows { rows in
                    rows.filter { $0.kind == UInt8(AmonhenDiffRow_FILE) }.map { Int($0.old_no) + Int($0.new_no) }
                }
                let limit = DiffOpenFiles.count
                let folded = (0..<fresh.count).map { file in
                    file != opening && (fresh.isGenerated(file) || file >= limit
                        || (file < sizes.count && sizes[file] > DiffOpenFiles.collapseAbove))
                }
                DispatchQueue.main.sync { if collapsed.isEmpty { collapsed = folded } }
            }
            stacked = fresh
            whitespace = options.whitespace
            widened = []
            context = 3
        }
        let stacked = self.stacked!
        let folded = DispatchQueue.main.sync { collapsed }
        let isFolded = { (file: Int) in folded.indices.contains(file) && folded[file] }
        let open = (0..<stacked.count).filter { !isFolded($0) }
        // ファイルの多いコミットで、まだ差分を取っていないものを取る。
        if let pending = stacked.pending(open) {
            try pending.load(in: repository) {}
            _ = stacked.fill(pending)
        }
        if options.context != context {
            context = options.context
            widened = []
        }
        if context != 3 {
            for file in open where !widened.contains(file) {
                try stacked.setContext(file, context, in: repository)
                widened.insert(file)
            }
        }
        let t = stacked.totals
        totals = (t.added, t.removed)
        return stacked.view(collapsed: (0..<stacked.count).map(isFolded))
    }
}


/// コミットの差分で、先頭から開いて並べるファイルの数（この端末。macOS の Files to open together と同じキー
/// `diffOpenFiles`・同じ選択肢）。残りは見出しだけで、押すと開く。
enum DiffOpenFiles {
    static let choices = [5, 10, 20, 50, 100]
    /// これより多く変わったファイルは、数の内でも畳んでおく（macOS と同じ）。
    static let collapseAbove = 1000
    static var count: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: "diffOpenFiles")
            return choices.contains(value) ? value : 20
        }
        set { UserDefaults.standard.set(newValue, forKey: "diffOpenFiles") }
    }
}

/// 差分の長い行を折り返すか（この端末。macOS と同じキー `wrapDiffLines`）。iPhone・iPad では折り返すのを既定にする。
enum DiffWrap {
    static var on: Bool {
        get { UserDefaults.standard.object(forKey: "wrapDiffLines") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "wrapDiffLines")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 切り替えた（メニューバーの Wrap Long Lines から。出ている差分・マージエディタがすぐ合わせる）。
    static let changed = Notification.Name("AMHDiffWrapChanged")
}

/// Quick Look に渡す一時のファイル。閉じたら消す。
final class QuickLookFile: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    private let folder: URL
    let url: URL
    var onDismiss: (() -> Void)?

    init(data: Data, name: String) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("quicklook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent(name.isEmpty ? "file" : name)
        try data.write(to: url)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    func previewControllerDidDismiss(_ controller: QLPreviewController) { onDismiss?() }
}
