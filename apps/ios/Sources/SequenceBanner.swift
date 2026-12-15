import AmonhenKit
import UIKit

/// merge・rebase・cherry-pick・revert の途中なら、窓の下に色の付いた帯を出す（macOS のツールバーの下の帯と同じ
/// 中身）。1 行目に何をどこへしている途中か（何番目か）、2 行目にどこで・なぜ止まっていて次に何をすればよいか。
/// コンフリクトが残っていれば Working Copy へのボタン、なければ Continue を強調する。どの画面でも見えるように、
/// 分割の窓の下に置き、そのぶん中身の safe area を縮める。
final class SequenceBanner: UIView {
    private let title = UILabel()
    private let detail = UILabel()
    private let workingCopy = UIButton(configuration: .plain())
    private let continueButton = UIButton(configuration: .filled())
    private let skip = UIButton(configuration: .gray())
    /// 当たらなかったパッチを 3-way で当て直す（git am で 3-way なしで止まったとき）。
    private let retry = UIButton(configuration: .filled())
    private let abort = UIButton(configuration: .gray())
    /// マーカーの残っていないコンフリクトのファイルを解決済みにする（macOS の Mark N Without Markers Resolved）。
    private let markResolved = UIButton(configuration: .tinted())
    /// SSH 先とのつながりが切れたとき、同じ場所を開き直す（macOS のツールバーの下の Reconnect）。
    private let reconnect = UIButton(configuration: .filled())
    private let icon = UIImageView()
    private let tint = UIView()
    private var withoutMarkers: [String] = []
    /// 帯の中身（この下は home indicator の余白で、色だけ敷く）。
    let content = UIStackView()
    /// 中身の下の余白（窓の下の端の home indicator の分。窓の safe area から入れる）。
    private var bottomSpace: NSLayoutConstraint!
    /// 窓の safe area（下は home indicator、左右は横向きのノッチ）。帯自身の safe area は中身を縮めた分を含んで
    /// 互いに決め合うので使わず、窓のものを入れてもらう。
    var windowInsets: UIEdgeInsets = .zero {
        didSet {
            guard windowInsets != oldValue else { return }
            bottomSpace.constant = windowInsets.bottom
            content.directionalLayoutMargins = NSDirectionalEdgeInsets(
                top: 10, leading: 16 + windowInsets.left, bottom: 10, trailing: 16 + windowInsets.right)
        }
    }

    var onWorkingCopy: (() -> Void)?
    var onContinue: (() -> Void)?
    var onSkip: (() -> Void)?
    var onRetryThreeWay: (() -> Void)?
    var onAbort: (() -> Void)?
    var onMarkResolved: (([String]) -> Void)?
    var onReconnect: (() -> Void)?
    /// つながりが切れたことを出している（途中の操作の帯より先に出す。切れていては続けられない）。
    private(set) var disconnected = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 下の History などが透けないように、地の色の上に色を敷く。
        backgroundColor = .systemBackground
        tint.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.14)
        let separator = UIView()
        separator.backgroundColor = .separator
        icon.image = UIImage(systemName: "arrow.triangle.merge")
        icon.tintColor = .systemOrange
        icon.preferredSymbolConfiguration = .init(pointSize: 18)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        title.font = .preferredFont(forTextStyle: .subheadline).bold
        title.numberOfLines = 2
        detail.font = .preferredFont(forTextStyle: .footnote)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        let texts = UIStackView(arrangedSubviews: [title, detail])
        texts.axis = .vertical
        texts.spacing = 2
        let top = UIStackView(arrangedSubviews: [icon, texts])
        top.alignment = .top
        top.spacing = 10
        for (button, name, action) in [
            (workingCopy, "Working Copy", #selector(openWorkingCopy)), (continueButton, "Continue", #selector(continueSequence)),
            (skip, "Skip", #selector(skipStep)), (abort, "Abort", #selector(abortSequence)),
            (retry, "Retry 3-Way", #selector(retryThreeWay)), (markResolved, "", #selector(markWithoutMarkersResolved)),
            (reconnect, L("Reconnect"), #selector(reconnectRepository)),
        ] {
            button.configuration?.title = name
            button.configuration?.buttonSize = .small
            button.addTarget(self, action: action, for: .touchUpInside)
            // 構成のボタンは題を折り返すので、1 行に（空きは間の伸びる部品が取る）。
            button.configuration?.titleLineBreakMode = .byClipping
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        abort.configuration?.baseForegroundColor = .systemRed
        let gap = UIView()
        gap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        gap.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reconnect.isHidden = true
        let buttons = UIStackView(arrangedSubviews: [workingCopy, retry, gap, continueButton, skip, abort, reconnect])
        buttons.spacing = 8
        content.axis = .vertical
        // 帯の高さは中身で決める（中身を伸ばさない）。
        content.setContentHuggingPriority(.required, for: .vertical)
        content.spacing = 8
        // iPhone の幅ではほかのボタンと 1 行に収まらないので、出すときは自分の行に。
        let markRow = UIStackView(arrangedSubviews: [markResolved, UIView()])
        content.addArrangedSubview(top)
        content.addArrangedSubview(markRow)
        content.addArrangedSubview(buttons)
        content.isLayoutMarginsRelativeArrangement = true
        // 帯は中身の safe area の外（下の端）にあるので、safe area を余白に足すと、中身を縮めるたびに帯が伸びる。
        content.insetsLayoutMarginsFromSafeArea = false
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        for view in [tint, separator, content] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        bottomSpace = bottomAnchor.constraint(equalTo: content.bottomAnchor)
        NSLayoutConstraint.activate([
            tint.topAnchor.constraint(equalTo: topAnchor),
            tint.bottomAnchor.constraint(equalTo: bottomAnchor),
            tint.leadingAnchor.constraint(equalTo: leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomSpace,
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func openWorkingCopy() { onWorkingCopy?() }
    @objc private func continueSequence() { onContinue?() }
    @objc private func skipStep() { onSkip?() }
    @objc private func retryThreeWay() { onRetryThreeWay?() }
    @objc private func abortSequence() { onAbort?() }
    @objc private func markWithoutMarkersResolved() { onMarkResolved?(withoutMarkers) }
    @objc private func reconnectRepository() { onReconnect?() }

    /// つながりが切れたことと Reconnect を出す（macOS と同じ文）。コアの理由が同じ見出しで始まるなら、残り（SSH 先の
    /// 標準エラー）だけを 2 行目に。
    func showDisconnected(host: String, reason: String) {
        disconnected = true
        let heading = L("Lost connection to %@", "\(host)")
        var reason = reason
        if reason.hasPrefix(heading) {
            let rest = reason.dropFirst(heading.count)
            reason = rest.hasPrefix(": ") ? String(rest.dropFirst(2)) : String(rest)
        }
        title.text = heading
        detail.text = reason
        detail.isHidden = reason.isEmpty
        icon.image = UIImage(systemName: "bolt.horizontal.circle")
        markResolved.superview?.isHidden = true
        for button in [workingCopy, retry, continueButton, skip, abort] { button.isHidden = true }
        reconnect.isHidden = false
    }

    /// 中身を `sequence` と残っているコンフリクトの数にする。
    func show(_ sequence: SequenceInfo, conflicts: Int, withoutMarkers: [String] = []) {
        guard !disconnected else { return }
        icon.image = UIImage(systemName: "arrow.triangle.merge")
        detail.isHidden = false
        abort.isHidden = false
        continueButton.isHidden = false
        title.text = Self.title(sequence)
        detail.text = Self.detail(sequence, conflicts: conflicts, withoutMarkers: withoutMarkers.count)
        self.withoutMarkers = withoutMarkers
        markResolved.superview?.isHidden = withoutMarkers.isEmpty
        markResolved.configuration?.title = L("Mark %ld Without Markers Resolved", Int(withoutMarkers.count))
        // コンフリクトを解くときと、edit で止めたとき（Split で分けてコミットする）に。macOS はサイドバーに Working Copy が
        // いつも見えるのでコンフリクトのときだけだが、iPhone では History から 1 段戻らないと見えない。
        workingCopy.isHidden = conflicts == 0 && sequence.editing != true
        skip.isHidden = !["rebase", "cherry-pick", "am"].contains(sequence.kind)
        // macOS の Retry with 3-Way Merge（iPhone の幅に収まるよう短く）。出ているときはこれを強調する。
        let canRetry = Self.canRetryThreeWay(sequence, conflicts: conflicts)
        retry.isHidden = !canRetry
        // コンフリクトが残っている間は Continue できない（git が断る）ので、強調しない。
        continueButton.configuration = conflicts == 0 && !canRetry ? .filled() : .gray()
        continueButton.configuration?.title = "Continue"
        continueButton.configuration?.buttonSize = .small
        continueButton.configuration?.titleLineBreakMode = .byClipping
    }

    /// 1 行目: 何をどこへしている途中か。
    static func title(_ s: SequenceInfo) -> String {
        let from = s.merging.map { ListFormatter.localizedString(byJoining: $0) } ?? s.from
        let title = switch (s.kind, s.branch, s.onto ?? from) {
        case let ("rebase", branch?, onto?): L("Rebasing %@ onto %@", "\(branch)", "\(onto)")
        case let ("merge", branch?, from?): L("Merging %@ into %@", "\(from)", "\(branch)")
        case let ("cherry-pick", branch?, _): L("Cherry-picking into %@", "\(branch)")
        case let ("squash", branch?, from?): L("Squashing %@ into %@", "\(from)", "\(branch)")
        case ("squash", _, _): L("Squash in progress")
        case let ("revert", branch?, _): L("Reverting in %@", "\(branch)")
        case let ("am", branch?, _): L("Applying patches to %@", "\(branch)")
        case ("am", _, _): L("Applying patches")
        case ("rebase", _, _): L("Rebase in progress")
        case ("merge", _, _): L("Merge in progress")
        case ("cherry-pick", _, _): L("Cherry-pick in progress")
        default: L("Revert in progress")
        }
        guard let current = s.current, let total = s.total else { return title }
        return "\(title) · " + L("step %ld of %ld", Int(current), Int(total))
    }

    static func canRetryThreeWay(_ s: SequenceInfo, conflicts: Int) -> Bool {
        s.kind == "am" && conflicts == 0 && s.threeWay != true && s.retried != true && s.empty != true
    }

    /// 2 行目: どこで・なぜ止まっていて、次に何をすればよいか。
    static func detail(_ s: SequenceInfo, conflicts: Int, withoutMarkers: Int = 0) -> String {
        let subject = s.step?.subject.map { "“\($0)”" }
        if s.step?.action == "exec", conflicts == 0 {
            return "The command \(subject ?? "") failed. Fix the problem, then Continue."
        }
        if conflicts > 0 {
            let files = L("%ld files have conflicts", Int(conflicts))
            let none = withoutMarkers > 0 ? L(" (%ld without markers)", Int(withoutMarkers)) : ""
            return files + (subject.map { L(" at %@", $0) } ?? "") + none + L(". Resolve them in Working Copy, then Continue.")
        }
        if s.editing == true {
            return "Stopped to edit \(subject ?? ""). Change files or amend the commit, then Continue."
        }
        if s.kind == "am", s.retried != true {
            if s.empty == true { return "\(subject ?? "") has no changes (a cover letter?). Skip it." }
            return s.threeWay == true
                ? "\(subject ?? "") doesn’t apply. Apply it by hand and Continue, or Skip it."
                : "\(subject ?? "") doesn’t apply. Retry it with a 3-way merge to resolve conflicts, apply it by hand and Continue, or Skip it."
        }
        return L("Conflicts resolved. Continue to finish, or Abort to go back to where you started.")
    }
}

private extension UIFont {
    var bold: UIFont { fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 0) } ?? self }
}

extension RepositoryActions {
    func continueSequence() { perform([["op": "continue"]], failure: L("Couldn’t Continue")) }
    func retryThreeWay() { perform([["op": "amThreeWay"]], failure: "Couldn’t Retry") }
    func skipStep() { perform([["op": "skip"]], failure: "Couldn’t Skip") }
    func abortSequence() { perform([["op": "abort"]], failure: "Couldn’t Abort") }
}
