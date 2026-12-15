import AmonhenKit
import UIKit

/// AI の会話の出し方（設定 > AI と、欄のメニューで選ぶ。アプリの設定。macOS と同じ）。狭い画面（iPhone）では
/// どちらでもシートに出す。
enum AssistantLayout: String, CaseIterable {
    /// 窓の右の列（iOS 26 の UISplitViewController のインスペクタの列）。
    case column
    /// 中身の上に浮くカード（動かせる・大きさを変えられる・たためる）。
    case card

    var title: String { self == .column ? L("Right Column") : L("Floating Card") }
}

extension Notification.Name {
    /// AI の会話の出し方が変わった。
    static let assistantLayoutChanged = Notification.Name("assistantLayoutChanged")
}

extension AssistSettings {
    static var layout: AssistantLayout {
        get { UserDefaults.standard.string(forKey: "assistantLayout").flatMap(AssistantLayout.init) ?? .column }
        set {
            guard newValue != layout else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: "assistantLayout")
            NotificationCenter.default.post(name: .assistantLayoutChanged, object: nil)
        }
    }
}

/// リポジトリの画面の AI の欄（macOS の AssistantDock）。会話をいくつか持ち（会話のメニューで切り替える）、1 つを
/// 見せる。広い画面では右の列か浮くカード、狭い画面ではシートに出す。会話はリポジトリごとに端末に残す。
@MainActor final class AssistantDock: NSObject, UIAdaptivePresentationControllerDelegate {
    /// 1 つの欄に持つ会話の数（古いものから外す。残すのも同じ数）。
    private static let keep = AssistantStore.keep

    private weak var host: RepositoryViewController?
    private let repository: Repository
    private let location: String
    private let pane = AssistantPaneViewController()
    private lazy var navigation: UINavigationController = {
        let navigation = UINavigationController(rootViewController: pane)
        navigation.presentationController?.delegate = self
        return navigation
    }()
    private(set) var chats: [AssistantViewController] = []
    private(set) var current: AssistantViewController?
    private var loadedSaved = false
    /// 今どこに出しているか（nil なら隠している）。
    private enum Placement { case column, card, sheet }
    private var placement: Placement?
    /// 浮くカード（画面の上に重ねる）と、たたんだ札。
    private var card: AssistantCard?
    private var pill: UIButton?
    /// 「＋」で添えられるもの（画面が今選んでいるコミットなど）。
    var attachmentSources: (() -> [AssistantAttachmentSource])?

    init(host: RepositoryViewController, repository: Repository, location: String) {
        self.host = host
        self.repository = repository
        self.location = location
        super.init()
        pane.dock = self
        NotificationCenter.default.addObserver(forName: .assistantLayoutChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
    }

    // MARK: - 見つける・1 つで出す

    /// `presenter` を含むリポジトリの画面の欄（なければ nil: Repositories の画面の設定など）。
    static func find(from presenter: UIViewController) -> AssistantDock? {
        var vc: UIViewController? = presenter
        while let v = vc {
            if let host = v as? RepositoryViewController { return host.assistant }
            vc = v.parent ?? v.presentingViewController
        }
        return nil
    }

    /// 会話を 1 つだけ窓に出す（リポジトリの画面の外、またはその上に重ねた画面から）。
    static func presentAlone(_ chat: AssistantViewController, from presenter: UIViewController) {
        var top = presenter
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        let navigation = UINavigationController(rootViewController: chat)
        navigation.modalPresentationStyle = .formSheet
        chat.showsCloseButton { [weak navigation] in
            chat.cancel()
            navigation?.dismiss(animated: true) { navigation?.setViewControllers([], animated: false) }
        }
        let used = chat.onUsed
        chat.onUsed = { [weak navigation] chat in
            used?(chat)
            navigation?.dismiss(animated: true) { navigation?.setViewControllers([], animated: false) }
        }
        top.present(navigation, animated: true)
    }

    // MARK: - 会話

    /// ✨ の会話を足して見せる。リポジトリの画面に重ねた画面（マージエディタなど）からなら、その上に窓で出す
    /// （欄にも入れて残す）。
    func add(_ chat: AssistantViewController, from presenter: UIViewController) {
        loadSavedIfNeeded()
        hook(chat)
        chats.append(chat)
        trim()
        if let host, host.presentedViewController != nil, !isInDock(presenter) {
            Self.presentAlone(chat, from: presenter)
            return
        }
        select(chat)
        show()
    }

    /// `presenter` が欄そのもの（シートで出した欄）の中か。
    private func isInDock(_ presenter: UIViewController) -> Bool {
        var vc: UIViewController? = presenter
        while let v = vc {
            if v === navigation { return true }
            vc = v.parent
        }
        return false
    }

    /// 会話を欄につなぐ（使い終えた・名前が変わった・答えが出そろった・添えられるもの）。
    private func hook(_ chat: AssistantViewController) {
        chat.onUsed = { [weak self] chat in self?.remove(chat) }
        chat.onTitleChange = { [weak self] _ in self?.pane.update() }
        chat.onSave = { [weak self] chat in self?.save(chat) }
        chat.attachmentSources = { [weak self] in self?.attachmentSources?() ?? [] }
    }

    private func save(_ chat: AssistantViewController) {
        guard let snapshot = chat.snapshot() else { return }
        AssistantStore.save(snapshot, in: location)
        pane.update()
    }

    /// 残した会話を読み、欄に並べる（新しいものを今の会話にする）。
    private func loadSavedIfNeeded() {
        guard !loadedSaved else { return }
        loadedSaved = true
        let saved = AssistantStore.load(location).map { AssistantViewController(saved: $0, repository: repository) }
        guard !saved.isEmpty else { return }
        saved.forEach(hook)
        chats.insert(contentsOf: saved, at: 0)
        if current == nil, let last = chats.last { select(last) }
    }

    /// 多すぎれば古いものから外す（残したものは消さない。残すほうも同じ数で切る）。
    private func trim() {
        while chats.count > Self.keep, let oldest = chats.first(where: { $0 !== current && !$0.running }) {
            chats.removeAll { $0 === oldest }
        }
    }

    /// 新しい会話（空）を始める。今の会話がまだ空なら、それに入る。
    func newConversation() {
        loadSavedIfNeeded()
        if let current, current.isBlank {
            show()
            current.focusInput()
            return
        }
        let chat = AssistantViewController(blankIn: repository)
        hook(chat)
        chats.append(chat)
        trim()
        select(chat)
        show()
        chat.focusInput()
    }

    func select(_ chat: AssistantViewController) {
        current = chat
        pane.show(chat)
    }

    /// 会話を外す（「使う」を押した・閉じた）。残したものも消す。残りがなければ欄を閉じる。
    func remove(_ chat: AssistantViewController) {
        chat.cancel()
        chats.removeAll { $0 === chat }
        AssistantStore.remove(chat.id, in: location)
        if current === chat {
            current = chats.last
            pane.show(current)
        }
        if chats.isEmpty { hide() }
    }

    // MARK: - 出す・隠す

    var isShown: Bool { placement != nil || pill != nil }

    func toggle() {
        if isShown { hide() } else { show() }
    }

    /// 欄を出す（カードをたたんでいれば開く）。会話がなければ新しい会話を始める。
    func show() {
        loadSavedIfNeeded()
        if chats.isEmpty {
            let chat = AssistantViewController(blankIn: repository)
            hook(chat)
            chats.append(chat)
            select(chat)
        } else if current == nil, let last = chats.last {
            select(last)
        }
        guard let host else { return }
        let wanted = wantedPlacement
        if placement == wanted { return }
        if placement != nil { hide() }
        removePill()
        switch wanted {
        case .column:
            if #available(iOS 26.0, *) {
                if host.viewController(for: .inspector) !== navigation { host.setViewController(navigation, for: .inspector) }
                host.show(.inspector)
            }
        case .card:
            showCard(in: host)
        case .sheet:
            var top: UIViewController = host
            while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
            navigation.modalPresentationStyle = .pageSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            navigation.sheetPresentationController?.prefersGrabberVisible = true
            navigation.presentationController?.delegate = self
            top.present(navigation, animated: true)
        }
        placement = wanted
        pane.update()
    }

    func hide() {
        removePill()
        guard let host, let shown = placement else { return }
        placement = nil
        switch shown {
        case .column:
            if #available(iOS 26.0, *) { host.hide(.inspector) }
        case .card:
            removeCard()
        case .sheet:
            navigation.dismiss(animated: true)
        }
    }

    /// 出し方: 狭い画面はシート（iOS 26 の右の列は、狭い画面ではそれ自身がシートで出る）。右の列は iOS 26 から。
    private var wantedPlacement: Placement {
        let compact = host?.traitCollection.horizontalSizeClass == .compact
        switch AssistSettings.layout {
        case .column:
            if #available(iOS 26.0, *) { return .column }
            return .sheet
        case .card:
            return compact ? .sheet : .card
        }
    }

    /// 出し方の設定が変わった・画面の幅が変わった: 出していれば、新しい出し方で出し直す。
    func relayout() {
        guard placement != nil, placement != wantedPlacement else { return }
        let collapsed = pill != nil
        hide()
        if #available(iOS 26.0, *), AssistSettings.layout != .column, let host, host.viewController(for: .inspector) === navigation {
            host.setViewController(nil, for: .inspector)
        }
        if !collapsed { show() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if placement == .sheet { placement = nil }
    }

    // MARK: - 浮くカード

    private func showCard(in host: RepositoryViewController) {
        if #available(iOS 26.0, *), host.viewController(for: .inspector) === navigation {
            host.hide(.inspector)
            host.setViewController(nil, for: .inspector)
        }
        let card = AssistantCard(frame: cardFrame(in: host.view))
        host.addChild(navigation)
        card.embed(navigation.view)
        host.view.addSubview(card)
        navigation.didMove(toParent: host)
        card.onMoved = { [weak self] frame in self?.rememberCard(frame) }
        self.card = card
    }

    private func removeCard() {
        guard let card else { return }
        navigation.willMove(toParent: nil)
        navigation.view.removeFromSuperview()
        navigation.removeFromParent()
        card.removeFromSuperview()
        self.card = nil
    }

    /// カードをたたんで札にする（札を押すと開く）。
    func collapseCard() {
        guard let host, placement == .card else { return }
        hide()
        var config = UIButton.Configuration.borderedProminent()
        config.image = UIImage(systemName: "sparkles")
        config.title = "AI"
        config.imagePadding = 4
        config.cornerStyle = .capsule
        let pill = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.show() })
        pill.accessibilityLabel = L("Show AI")
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = 0.2
        pill.layer.shadowRadius = 8
        pill.layer.shadowOffset = CGSize(width: 0, height: 2)
        pill.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.trailingAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            pill.bottomAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
        ])
        self.pill = pill
    }

    private func removePill() {
        pill?.removeFromSuperview()
        pill = nil
    }

    /// カードの場所と大きさ（画面の右下からのずれと大きさを覚える。画面に収める）。
    private func cardFrame(in view: UIView) -> CGRect {
        let bounds = view.bounds.inset(by: view.safeAreaInsets).insetBy(dx: 12, dy: 12)
        let defaults = UserDefaults.standard
        var size = CGSize(width: defaults.double(forKey: "assistantCardWidth"), height: defaults.double(forKey: "assistantCardHeight"))
        if size.width < 300 || size.height < 300 { size = CGSize(width: 400, height: 560) }
        size.width = min(size.width, bounds.width)
        size.height = min(size.height, bounds.height)
        let right = defaults.object(forKey: "assistantCardRight") as? Double ?? 0
        let bottom = defaults.object(forKey: "assistantCardBottom") as? Double ?? 0
        var frame = CGRect(x: bounds.maxX - right - size.width, y: bounds.maxY - bottom - size.height, width: size.width, height: size.height)
        frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - size.width)
        frame.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - size.height)
        return frame
    }

    private func rememberCard(_ frame: CGRect) {
        guard let view = host?.view else { return }
        let bounds = view.bounds.inset(by: view.safeAreaInsets).insetBy(dx: 12, dy: 12)
        let defaults = UserDefaults.standard
        defaults.set(Double(frame.width), forKey: "assistantCardWidth")
        defaults.set(Double(frame.height), forKey: "assistantCardHeight")
        defaults.set(Double(max(0, bounds.maxX - frame.maxX)), forKey: "assistantCardRight")
        defaults.set(Double(max(0, bounds.maxY - frame.maxY)), forKey: "assistantCardBottom")
    }

    var isCard: Bool { placement == .card }
}

/// 欄の中身: 今の会話を見せ、上のバーに会話の名前・会話のメニュー・新しい会話・閉じる（カードならたたむ）を出す。
final class AssistantPaneViewController: UIViewController {
    weak var dock: AssistantDock?
    private var shown: AssistantViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        if let shown { embed(shown) }
        update()
    }

    func show(_ chat: AssistantViewController?) {
        guard chat !== shown else { return update() }
        if let shown {
            shown.willMove(toParent: nil)
            shown.view.removeFromSuperview()
            shown.removeFromParent()
        }
        shown = chat
        if let chat, isViewLoaded { embed(chat) }
        update()
    }

    private func embed(_ chat: AssistantViewController) {
        // 1 つで窓に出していたもの（マージエディタから）は、その窓から外して入れる。
        if let navigation = chat.navigationController, navigation.parent == nil, navigation !== self.navigationController {
            navigation.setViewControllers([], animated: false)
        }
        addChild(chat)
        chat.view.frame = view.bounds
        chat.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(chat.view)
        chat.didMove(toParent: self)
    }

    /// バーの名前とボタンを今の状態に合わせる。
    func update() {
        title = shown?.title ?? "AI"
        guard let dock else { return }
        let conversations = UIBarButtonItem(image: UIImage(systemName: "clock.arrow.circlepath"), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] provide in provide(self?.conversationsMenu() ?? []) },
        ]))
        conversations.accessibilityLabel = L("Conversations")
        navigationItem.leftBarButtonItems = [conversations]
        let new = UIBarButtonItem(image: UIImage(systemName: "square.and.pencil"), primaryAction: UIAction { [weak dock] _ in
            dock?.newConversation()
        })
        new.accessibilityLabel = L("New Conversation")
        let close: UIBarButtonItem
        if dock.isCard {
            close = UIBarButtonItem(image: UIImage(systemName: "chevron.down"), primaryAction: UIAction { [weak dock] _ in dock?.collapseCard() })
            close.accessibilityLabel = L("Collapse")
        } else {
            close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak dock] _ in dock?.hide() })
        }
        navigationItem.rightBarButtonItems = [close, new]
    }

    /// 会話のメニュー: 会話（新しい順、今のものに印）、新しい会話、今の会話を閉じる、出し方。
    private func conversationsMenu() -> [UIMenuElement] {
        guard let dock else { return [] }
        let list = dock.chats.reversed().map { chat in
            UIAction(title: chat.title ?? "", subtitle: Self.time.localizedString(for: chat.started, relativeTo: Date()),
                     state: chat === dock.current ? .on : .off) { [weak dock] _ in dock?.select(chat) }
        }
        var items: [UIMenuElement] = [
            UIMenu(title: L("Conversations"), options: .displayInline, children: list),
            UIMenu(options: .displayInline, children: [
                UIAction(title: L("New Conversation"), image: UIImage(systemName: "square.and.pencil")) { [weak dock] _ in dock?.newConversation() },
                UIAction(title: L("Close Conversation"), image: UIImage(systemName: "xmark"), attributes: dock.current == nil ? .disabled : .destructive) { [weak dock] _ in
                    if let current = dock?.current { dock?.remove(current) }
                },
            ]),
        ]
        if traitCollection.userInterfaceIdiom == .pad {
            items.append(UIMenu(title: L("Show conversations in"), options: .displayInline, children: AssistantLayout.allCases.map { layout in
                UIAction(title: layout.title, state: AssistSettings.layout == layout ? .on : .off) { _ in AssistSettings.layout = layout }
            }))
        }
        return items
    }

    private static let time: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()
}

/// 浮くカード: 影の付いた角の丸い入れ物。上のバーを引いて動かし、右下の角を引いて大きさを変える。
final class AssistantCard: UIView {
    var onMoved: ((CGRect) -> Void)?
    private let content = UIView()
    private let grip = UIImageView(image: UIImage(systemName: "arrow.down.right.and.arrow.up.left"))
    private var start = CGRect.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 6)
        content.frame = bounds
        content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.layer.cornerRadius = 16
        content.layer.cornerCurve = .continuous
        content.clipsToBounds = true
        content.layer.borderWidth = 1 / UIScreen.main.scale
        content.layer.borderColor = UIColor.separator.cgColor
        addSubview(content)
        // 右下の角の大きさを変える取っ手。
        grip.image = UIImage(systemName: "line.diagonal")
        grip.tintColor = .tertiaryLabel
        grip.isUserInteractionEnabled = true
        grip.contentMode = .center
        grip.frame = CGRect(x: bounds.width - 28, y: bounds.height - 28, width: 28, height: 28)
        grip.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        grip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resize(_:))))
        addSubview(grip)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 欄（ナビゲーション）の画面を入れる。上のバーを引くとカードが動く。
    func embed(_ view: UIView) {
        view.frame = content.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.addSubview(view)
        bringSubviewToFront(grip)
        let bar = (view.subviews.first { $0 is UINavigationBar }) ?? view
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.cancelsTouchesInView = false
        bar.addGestureRecognizer(pan)
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        switch pan.state {
        case .began: start = frame
        case .changed:
            let t = pan.translation(in: parent)
            frame = clamp(start.offsetBy(dx: t.x, dy: t.y), in: parent)
        case .ended, .cancelled: onMoved?(frame)
        default: break
        }
    }

    @objc private func resize(_ pan: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        switch pan.state {
        case .began: start = frame
        case .changed:
            let t = pan.translation(in: parent)
            var f = start
            f.size.width = max(300, start.width + t.x)
            f.size.height = max(300, start.height + t.y)
            frame = clamp(f, in: parent)
        case .ended, .cancelled: onMoved?(frame)
        default: break
        }
    }

    private func clamp(_ frame: CGRect, in parent: UIView) -> CGRect {
        let bounds = parent.bounds.inset(by: parent.safeAreaInsets)
        var f = frame
        f.size.width = min(f.width, bounds.width)
        f.size.height = min(f.height, bounds.height)
        f.origin.x = min(max(f.minX, bounds.minX), bounds.maxX - f.width)
        f.origin.y = min(max(f.minY, bounds.minY), bounds.maxY - f.height)
        return f
    }
}
