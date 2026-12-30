import AmonhenKit
import UIKit

/// 整形した Markdown（macOS の MarkdownView と同じ中身）。UIKit の文字には表の部品がないので、ブロックごとに
/// 部品を作って縦に並べる（段落・見出しは文字、表は升目、引用は左の線、図・数式は絵）。変えたファイルは、変わった
/// ブロックの左に色の帯を付け、消したブロックは薄く取り消し線を引く（macOS と同じ）。
final class MarkdownPreviewView: UIView, UITextViewDelegate {
    /// 見せるブロック 1 つと、変わり方（nil なら変わっていない、または差分でない）。
    struct Entry {
        let block: MarkdownBlock
        let change: MarkdownDiffEntry.Change?
        /// 変わったブロックの前の形（図の前後を比べるのに使う）。
        var before: MarkdownBlock? = nil
    }

    private let stack = UIStackView()
    /// 帯と見出しの下だけを流れる部分。
    private let scroll = UIScrollView()
    /// Markdown の中の画像を、リポジトリの根からのパスで読む（読めなければ nil）。裏のスレッドで呼ぶ。
    private let image: ((String) -> Data?)?
    /// Markdown のファイルのパス（画像の相対パスの起点）。
    private let path: String
    /// 読んだ画像（読めなかったものは nil。描き直すたびに読みに行かない）。
    private var imageCache: [String: UIImage?] = [:]
    private let entries: [Entry]
    /// 並べた中身を作ったときの明暗と、その明暗で色や画像を決めた絵があるか。
    private var builtDark = false
    private var hasColoredPictures = false
    /// 押して開閉した `<details>`（並び順の番号）。描き直しても開閉を保つ。
    private var toggledDetails: [Int: Bool] = [:]
    private var detailsCount = 0
    private let bodySize: CGFloat = 16

    /// `top` は上に重なるもの（表の見出し）の高さ。
    init(entries: [Entry], path: String, top: CGFloat = 0, image: ((String) -> Data?)?) {
        self.entries = entries
        self.image = image
        self.path = path
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: top),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
        ])
        fill()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 中身を並べる。
    private func fill() {
        builtDark = traitCollection.userInterfaceStyle == .dark
        hasColoredPictures = false
        detailsCount = 0
        if entries.isEmpty { stack.addArrangedSubview(note("Empty file")) }
        for entry in entries {
            var views = build([entry.block], depth: 0, removed: entry.change == .removed)
            if case let .diagram(_, _, after?, afterConfig, _, _) = entry.block,
               case let .diagram(_, _, before?, beforeConfig, _, _)? = entry.before {
                // 変えた図は前後の絵を比べられる（macOS は絵を押す。タッチでは絵の下のボタン）。
                views.append(compareButton(before: (before, beforeConfig), after: (after, afterConfig)))
            }
            guard let change = entry.change, change != .same else {
                views.forEach(stack.addArrangedSubview)
                continue
            }
            stack.addArrangedSubview(marked(views, change: change))
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        recolor()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { recolor() }
    }

    /// 図・数式の色と `<picture>` の画像は作るときの明暗で決まるので、明暗が変わったら作り直す（文字の色は UIKit が
    /// 替える）。見ている位置・`<details>` の開閉・探している一致は保つ。
    private func recolor() {
        guard hasColoredPictures, builtDark != (traitCollection.userInterfaceStyle == .dark) else { return }
        let (current, offset) = (findCurrent, scroll.contentOffset)
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        unpainted = [:]
        fill()
        if !findQuery.isEmpty {
            find(findQuery, scroll: false)
            findCurrent = current.flatMap { $0 < matches.count ? $0 : nil }
            paint()
        }
        // 中身がいったん短くなると先頭へ寄せられるので、高さが決まってから戻す。
        layoutIfNeeded()
        scroll.contentOffset = offset
    }

    /// 変わったブロックの枠（左に色の帯、薄い地の色）。
    private func marked(_ views: [UIView], change: MarkdownDiffEntry.Change) -> UIView {
        let color: UIColor = switch change {
        case .added: .systemGreen
        case .removed: .systemRed
        default: .systemBlue
        }
        let inner = vertical(views, spacing: 12)
        let bar = UIView()
        bar.backgroundColor = color
        bar.widthAnchor.constraint(equalToConstant: 3).isActive = true
        let row = UIStackView(arrangedSubviews: [bar, inner])
        row.spacing = 10
        row.backgroundColor = color.withAlphaComponent(0.07)
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 8)
        if change == .removed { inner.alpha = 0.6 }
        row.accessibilityLabel = change == .added ? "Added" : change == .removed ? "Removed" : "Changed"
        return row
    }

    private func vertical(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = spacing
        return stack
    }

    // MARK: - Blocks

    private func build(_ blocks: [MarkdownBlock], depth: Int, removed: Bool) -> [UIView] {
        blocks.flatMap { block(_: $0, depth: depth, removed: removed) }
    }

    private func block(_ block: MarkdownBlock, depth: Int, removed: Bool) -> [UIView] {
        switch block {
        case let .heading(level, runs, align, _):
            let sizes: [CGFloat] = [28, 23, 19, 17, 16, 15]
            let view = text(attributed(runs, size: sizes[min(max(level, 1), 6) - 1], bold: true, removed: removed), align: align)
            guard level <= 2 else { return [view] }
            // 1・2 の見出しの下には線（GitHub と同じ）。
            return [vertical([view, line()], spacing: 6)]
        case let .paragraph(runs, align):
            return [text(attributed(runs, size: bodySize, removed: removed), align: align)]
        case let .code(language, code):
            return [codeBlock(language: language, code: code, removed: removed)]
        case let .diagram(language, code, svg, config, note, error):
            guard let svg, let picture = diagram(svg, own: config) else {
                var views = [codeBlock(language: language, code: code, removed: removed)]
                if let error { views.append(errorText(error)) }
                return views
            }
            var views: [UIView] = [pictureView(picture)]
            if let note { views.append(self.note(note)) }
            return views
        case let .math(code, formula, error):
            guard let formula, let picture = formulaImage(formula, fontSize: bodySize) else {
                var views = [codeBlock(language: "math", code: code, removed: removed)]
                if let error { views.append(errorText(error)) }
                return views
            }
            let view = pictureView(picture)
            view.accessibilityLabel = code
            return [view]
        case let .quote(alert, inner):
            let (color, title) = Self.alert(alert)
            var views: [UIView] = []
            if let title {
                let label = UILabel()
                label.text = title
                label.font = .boldSystemFont(ofSize: bodySize)
                label.textColor = color
                views.append(label)
            }
            let content = build(inner, depth: depth, removed: removed)
            if alert == nil { content.forEach(dim) }
            views += content
            let bar = UIView()
            bar.backgroundColor = color
            bar.layer.cornerRadius = 2
            bar.widthAnchor.constraint(equalToConstant: 4).isActive = true
            let row = UIStackView(arrangedSubviews: [bar, vertical(views, spacing: 8)])
            row.spacing = 12
            return [row]
        case let .list(start, items):
            let rows: [UIView] = items.enumerated().map { i, item in
                let marker = UILabel()
                if let task = item.task {
                    marker.text = task ? "☑" : "☐"
                } else if let start {
                    marker.text = "\(start + i)."
                } else {
                    marker.text = ["•", "◦", "▪︎"][depth % 3]
                }
                marker.font = .systemFont(ofSize: bodySize)
                marker.textColor = .secondaryLabel
                marker.textAlignment = .right
                marker.setContentHuggingPriority(.required, for: .horizontal)
                let gutter = UIView()
                gutter.addSubview(marker)
                marker.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    gutter.widthAnchor.constraint(equalToConstant: start == nil ? 18 : 28),
                    marker.topAnchor.constraint(equalTo: gutter.topAnchor),
                    marker.trailingAnchor.constraint(equalTo: gutter.trailingAnchor),
                ])
                let row = UIStackView(arrangedSubviews: [gutter, vertical(build(item.blocks, depth: depth + 1, removed: removed), spacing: 6)])
                row.spacing = 6
                row.alignment = .top
                return row
            }
            return [vertical(rows, spacing: 4)]
        case let .table(aligns, head, rows):
            let columns = max(head.count, rows.map(\.count).max() ?? 0)
            var cells: [GridView.Cell] = []
            for (r, row) in ([head] + rows).enumerated() {
                for column in 0..<columns {
                    let align = column < aligns.count ? aligns[column] : nil
                    let runs = column < row.count ? row[column] : []
                    cells.append(GridView.Cell(
                        row: r, column: column, rowspan: 1, colspan: 1, header: r == 0,
                        view: text(attributed(runs, size: bodySize - 1, bold: r == 0, removed: removed), align: align)))
                }
            }
            return [GridView(columns: columns, cells: cells)]
        case let .htmlTable(columns, _, tableCells):
            let cells = tableCells.map { cell in
                let header = cell.header == true
                return GridView.Cell(
                    row: cell.row, column: cell.column, rowspan: max(cell.rowspan, 1), colspan: max(cell.colspan, 1), header: header,
                    view: text(attributed(cell.runs, size: bodySize - 1, bold: header, removed: removed),
                               align: cell.align ?? (header ? "center" : nil)))
            }
            return [GridView(columns: max(columns, 1), cells: cells)]
        case .rule:
            return [line()]
        case let .footnote(label, inner):
            let title = UILabel()
            title.text = "[\(label)]"
            title.font = .systemFont(ofSize: bodySize - 2)
            title.textColor = .secondaryLabel
            let content = vertical(build(inner, depth: depth, removed: removed), spacing: 6)
            content.isLayoutMarginsRelativeArrangement = true
            content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 0)
            return [vertical([title, content], spacing: 2)]
        case let .details(summary, open, inner):
            let index = detailsCount
            detailsCount += 1
            let open = toggledDetails[index] ?? open
            let content = vertical(build(inner, depth: depth, removed: removed), spacing: 10)
            content.isHidden = !open
            let header = DetailsHeader(
                title: summary.isEmpty ? NSAttributedString(string: L("Details"), attributes: [.font: UIFont.systemFont(ofSize: bodySize)])
                    : attributed(summary, size: bodySize, removed: removed),
                open: open)
            header.onToggle = { [weak self, weak content] isOpen in
                self?.toggledDetails[index] = isOpen
                UIView.animate(withDuration: 0.2) { content?.isHidden = !isOpen }
            }
            return [vertical([header, content], spacing: 8)]
        }
    }

    /// 引用の中身を薄くする（GitHub と同じ）。
    private func dim(_ view: UIView) {
        if let text = view as? UITextView, let string = text.attributedText?.mutableCopy() as? NSMutableAttributedString {
            string.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: string.length)) { value, range, _ in
                if (value as? UIColor) == .label { string.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: range) }
            }
            text.attributedText = string
        }
        view.subviews.forEach(dim)
    }

    private func line() -> UIView {
        let line = UIView()
        line.backgroundColor = .separator
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    private func note(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }

    /// 描けなかった図・数式の理由（位置を ^ で指すので等幅）。
    private func errorText(_ error: String) -> UIView {
        let label = UILabel()
        label.text = error
        label.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        label.textColor = .systemRed
        label.numberOfLines = 0
        return label
    }

    private func codeBlock(language: String, code: String, removed: Bool) -> UIView {
        let string = NSMutableAttributedString(string: code, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular), .foregroundColor: UIColor.label,
        ])
        // 構文の色（フェンスの言葉を拡張子とみて）。
        if let spans = SyntaxSpans.highlight(path: "code." + Self.fileExtension(language), text: code) {
            spans.withSpans { all in
                for span in all where span.end > span.start {
                    let range = NSRange(location: Int(span.start), length: Int(span.end - span.start))
                    if NSMaxRange(range) <= string.length {
                        string.addAttribute(.foregroundColor, value: ThemeSettings.syntax(span.kind), range: range)
                    }
                }
            }
        }
        if removed { strike(string) }
        let view = text(string, align: nil)
        view.backgroundColor = .tertiarySystemFill
        view.layer.cornerRadius = 8
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        return view
    }

    /// 図の前後を比べるボタン。押すと画像の比較（2-Up・スワイプ・オニオンスキン・違うピクセル）をシートで出す。
    private func compareButton(before: (String, MermaidThemeConfig?), after: (String, MermaidThemeConfig?)) -> UIView {
        var configuration = UIButton.Configuration.borderless()
        configuration.title = L("Compare this diagram before and after")
        configuration.image = UIImage(systemName: "rectangle.split.2x1")
        configuration.imagePadding = 6
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.compare(before: before, after: after)
        })
        button.contentHorizontalAlignment = .leading
        return button
    }

    private func compare(before: (String, MermaidThemeConfig?), after: (String, MermaidThemeConfig?)) {
        guard let host = sequence(first: next, next: { $0?.next }).lazy.compactMap({ $0 as? UIViewController }).first else { return }
        let (old, new) = (diagram(before.0, own: before.1), diagram(after.0, own: after.1))
        let (oldData, newData) = (Data(before.0.utf8), Data(after.0.utf8))
        // 色は今の明暗で付けた絵を使う（中身の SVG は比べる大きさの説明だけに使う）。
        let view = ImageCompareView(before: oldData, after: newData, decode: { $0 == oldData ? old : new })
        let controller = UIViewController()
        controller.view = view
        controller.title = L("Compare this diagram before and after")
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak controller] _ in controller?.dismiss(animated: true) })
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .pageSheet
        host.present(navigation, animated: true)
    }

    private func pictureView(_ picture: UIImage) -> UIView {
        let view = UIImageView(image: picture)
        view.contentMode = .scaleAspectFit
        view.isAccessibilityElement = true
        // 列より広い絵は縮め、狭い絵はそのまま（左寄せ）。
        let holder = UIView()
        holder.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let ratio = picture.size.width > 0 ? picture.size.height / picture.size.width : 1
        let width = view.widthAnchor.constraint(equalToConstant: picture.size.width)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: holder.topAnchor),
            view.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            view.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor),
            view.heightAnchor.constraint(equalTo: view.widthAnchor, multiplier: ratio),
            width,
        ])
        return holder
    }

    private func text(_ string: NSAttributedString, align: String?) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = self
        let string = NSMutableAttributedString(attributedString: string)
        if let align {
            let style = NSMutableParagraphStyle()
            style.alignment = align == "center" ? .center : align == "right" ? .right : .natural
            string.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: string.length))
        }
        view.attributedText = string
        return view
    }

    private func strike(_ string: NSMutableAttributedString) {
        string.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: UIColor.systemRed],
                             range: NSRange(location: 0, length: string.length))
    }

    // MARK: - Runs

    private func attributed(_ runs: [MarkdownBlock.Run], size: CGFloat, bold: Bool = false, removed: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let dark = traitCollection.userInterfaceStyle == .dark
        for run in runs {
            if run.lineBreak == true {
                out.append(NSAttributedString(string: "\u{2028}"))
                continue
            }
            if let src = run.image(dark: dark) {
                if run.imageDark != nil || run.imageLight != nil { hasColoredPictures = true }
                if let picture = loadImage(src) {
                    let attachment = FittingAttachment(
                        image: picture, width: run.width, height: run.height, widthPercent: run.widthPercent)
                    let piece = NSMutableAttributedString(attachment: attachment)
                    if let link = run.link { piece.addAttribute(.link, value: link, range: NSRange(location: 0, length: piece.length)) }
                    out.append(piece)
                } else {
                    // 読めない画像（外の URL など）は代わりの文。
                    var attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor.secondaryLabel]
                    if let link = run.link { attributes[.link] = link }
                    out.append(NSAttributedString(string: "[\(run.text.isEmpty ? src : run.text)]", attributes: attributes))
                }
                continue
            }
            if let formula = run.math, let picture = formulaImage(formula, fontSize: size) {
                // 文中の数式: 基線を本文にそろえる（深さの分だけ下に出す）。
                let em = size * CGFloat(MarkdownBlock.Formula.fontScale)
                let attachment = NSTextAttachment(image: picture)
                attachment.bounds = CGRect(x: 0, y: -formula.depth * em, width: picture.size.width, height: picture.size.height)
                attachment.accessibilityLabel = run.text
                out.append(NSAttributedString(attachment: attachment))
                continue
            }
            let small = run.sub == true || run.sup == true
            let fontSize = small ? size * 0.75 : size
            var font: UIFont = run.code == true || run.kbd == true
                ? .monospacedSystemFont(ofSize: fontSize - 1.5, weight: .regular) : .systemFont(ofSize: fontSize)
            var traits: UIFontDescriptor.SymbolicTraits = []
            if bold || run.bold == true { traits.insert(.traitBold) }
            if run.italic == true { traits.insert(.traitItalic) }
            if !traits.isEmpty, let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                font = UIFont(descriptor: descriptor, size: font.pointSize)
            }
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
            if run.code == true { attributes[.backgroundColor] = UIColor.tertiarySystemFill }
            if run.kbd == true {
                // キーの札（枠の代わりに地の色と前後の細い空き）。
                attributes[.backgroundColor] = UIColor.secondarySystemFill
            }
            if run.strike == true { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if run.underline == true { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if run.sub == true { attributes[.baselineOffset] = -size * 0.2 }
            if run.sup == true { attributes[.baselineOffset] = size * 0.35 }
            if let link = run.link { attributes[.link] = link }
            if run.mathError != nil { attributes[.foregroundColor] = UIColor.systemRed }
            if run.customEmoji != nil {
                // GitHub 独自の絵文字は画像を持たないので、名前を薄い札で見せる。
                attributes[.font] = UIFont.systemFont(ofSize: size - 2)
                attributes[.foregroundColor] = UIColor.secondaryLabel
                attributes[.backgroundColor] = UIColor.quaternarySystemFill
            }
            var text = run.text
            if run.kbd == true { text = "\u{2009}\(text)\u{2009}" }
            if let note = run.footnote {
                text = "[\(note)]"
                attributes[.baselineOffset] = size * 0.35
                attributes[.font] = UIFont.systemFont(ofSize: size * 0.7)
            }
            out.append(NSAttributedString(string: text, attributes: attributes))
        }
        if removed { strike(out) }
        return out
    }

    /// Markdown の中の画像（Markdown のファイルからの相対パス）。外の URL は読まない。
    private func loadImage(_ link: String) -> UIImage? {
        if let hit = imageCache[link] { return hit }
        guard let image, !link.contains("://"), let resolved = Self.resolve(link, from: path) else { return nil }
        let picture = image(resolved).flatMap { SVGPicture.isSVG(resolved) ? SVGPicture.image($0) : UIImage(data: $0) }
        imageCache[link] = .some(picture)
        return picture
    }

    /// Markdown のファイル `from` からの相対リンクを、リポジトリの根からのパスにする（`/` で始まれば根から）。
    static func resolve(_ link: String, from: String) -> String? {
        var link = link
        if let cut = link.firstIndex(where: { $0 == "#" || $0 == "?" }) { link = String(link[..<cut]) }
        link = link.removingPercentEncoding ?? link
        guard !link.isEmpty else { return nil }
        var parts = link.hasPrefix("/") ? [] : (from as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
        for part in link.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    // MARK: - Pictures

    private func diagram(_ svg: String, own: MermaidThemeConfig?) -> UIImage? {
        hasColoredPictures = true
        let dark = traitCollection.userInterfaceStyle == .dark
        return MarkdownBlock.colorizeDiagram(svg, scheme: "pele", dark: dark, theme: [:], own: own).flatMap { SVGPicture.image($0) }
    }

    private func formulaImage(_ formula: MarkdownBlock.Formula, fontSize: CGFloat) -> UIImage? {
        hasColoredPictures = true
        let em = fontSize * CGFloat(MarkdownBlock.Formula.fontScale)
        let size = CGSize(width: formula.width * em, height: (formula.height + formula.depth) * em)
        return MarkdownBlock.colorizeMath(formula.svg, foreground: Self.hex(.label, traitCollection))
            .flatMap { SVGPicture.image($0, scale: 3, size: size) }
    }

    static func hex(_ color: UIColor, _ traits: UITraitCollection) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        let v = { (x: CGFloat) in Int((max(0, min(1, x)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", v(r), v(g), v(b))
    }

    /// GitHub の囲みの色と見出し。
    private static func alert(_ kind: String?) -> (UIColor, String?) {
        switch kind {
        case "note": (.systemBlue, "Note")
        case "tip": (.systemGreen, "Tip")
        case "important": (.systemPurple, "Important")
        case "warning": (.systemOrange, "Warning")
        case "caution": (.systemRed, "Caution")
        default: (.separator, nil)
        }
    }

    /// フェンスの言葉から、構文の色付けの拡張子を決める（macOS と同じ）。
    static func fileExtension(_ language: String) -> String {
        let names: [String: String] = [
            "rust": "rs", "python": "py", "javascript": "js", "typescript": "ts", "shell": "sh", "bash": "sh", "zsh": "sh",
            "ruby": "rb", "kotlin": "kt", "markdown": "md", "yaml": "yml", "csharp": "cs", "c#": "cs", "c++": "cpp",
            "objective-c": "m", "golang": "go", "jsx": "jsx", "tsx": "tsx",
        ]
        let lower = language.lowercased()
        return names[lower] ?? lower
    }

    // MARK: - Find

    /// 一致（文字の部品と範囲）。閉じた `<details>` と絵は探さない（macOS と同じ）。
    private var matches: [(view: UITextView, range: NSRange)] = []
    /// 色を付ける前の文字（戻すため）。
    private var unpainted: [ObjectIdentifier: (view: UITextView, text: NSAttributedString)] = [:]
    private(set) var findCurrent: Int?
    private var findQuery = ""
    var findCount: Int { matches.count }

    /// `query` を探して色を付ける。`scroll` なら見えている所から最初の一致へ送る。
    func find(_ query: String, scroll reveals: Bool) {
        findQuery = query
        restore()
        matches = []
        findCurrent = nil
        guard !query.isEmpty else { return }
        for view in searchable(stack) {
            let text = (view.attributedText?.string ?? "") as NSString
            var range = NSRange(location: 0, length: text.length)
            while range.length > 0 {
                let hit = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: range)
                if hit.location == NSNotFound || hit.length == 0 { break }
                matches.append((view, hit))
                range = NSRange(location: NSMaxRange(hit), length: text.length - NSMaxRange(hit))
            }
        }
        if reveals, !matches.isEmpty {
            layoutIfNeeded()
            let top = scroll.contentOffset.y
            findCurrent = matches.indices.first { (rect(of: $0)?.minY ?? 0) >= top } ?? 0
        }
        paint()
        if reveals { reveal() }
    }

    /// 次（`forward`）か前の一致へ。端では反対の端へ回る。
    func stepFind(forward: Bool) {
        guard !matches.isEmpty else { return }
        if let current = findCurrent {
            findCurrent = (current + (forward ? 1 : matches.count - 1)) % matches.count
        } else {
            findCurrent = forward ? 0 : matches.count - 1
        }
        paint()
        reveal()
    }

    private func searchable(_ view: UIView) -> [UITextView] {
        if view.isHidden { return [] }
        if let text = view as? UITextView { return [text] }
        return view.subviews.flatMap(searchable)
    }

    private func restore() {
        for (_, saved) in unpainted { saved.view.attributedText = saved.text }
        unpainted = [:]
    }

    private func paint() {
        restore()
        for (i, match) in matches.enumerated() {
            let id = ObjectIdentifier(match.view)
            if unpainted[id] == nil { unpainted[id] = (match.view, match.view.attributedText ?? NSAttributedString()) }
            let string = NSMutableAttributedString(attributedString: match.view.attributedText ?? NSAttributedString())
            let color = i == findCurrent ? UIColor.systemYellow : UIColor.systemYellow.withAlphaComponent(0.35)
            string.addAttribute(.backgroundColor, value: color, range: match.range)
            match.view.attributedText = string
        }
    }

    /// 一致の枠（流れる部分の座標）。
    private func rect(of index: Int) -> CGRect? {
        let (view, range) = matches[index]
        guard let start = view.position(from: view.beginningOfDocument, offset: range.location),
              let end = view.position(from: start, offset: range.length),
              let textRange = view.textRange(from: start, to: end) else { return nil }
        return view.convert(view.firstRect(for: textRange), to: scroll)
    }

    private func reveal() {
        guard let findCurrent else { return }
        layoutIfNeeded()
        guard let rect = rect(of: findCurrent), !rect.isNull else { return }
        let visible = scroll.bounds.height
        let y = min(max(rect.midY - visible / 2, -scroll.adjustedContentInset.top),
                    max(scroll.contentSize.height + scroll.adjustedContentInset.bottom - visible, -scroll.adjustedContentInset.top))
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: true)
    }

    // MARK: - Links

    /// http(s) などのリンクはシステムで開き、リポジトリの中の相対リンクは開かない（iOS では外のアプリに渡せない）。
    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case let .link(url) = textItem.content else { return defaultAction }
        return url.scheme == nil ? nil : defaultAction
    }
}

/// 列の幅に縮む画像（macOS の FittingAttachment と同じ）。
private final class FittingAttachment: NSTextAttachment {
    private let natural: CGSize
    /// 幅の割合（HTML の `width="50%"`）。基準は列（表のマスの中ならマス）の幅。
    private let percent: CGFloat?
    private let fixedHeight: CGFloat?

    /// `width`・`height`（HTML の大きさ、pt）があればその大きさで（片方だけなら比を保つ）。
    init(image: UIImage, width: Int?, height: Int?, widthPercent: Int?) {
        let size = image.size
        percent = widthPercent.map { CGFloat($0) / 100 }
        fixedHeight = height.map { CGFloat($0) }
        natural = switch (width, height) {
        case let (w?, h?): CGSize(width: w, height: h)
        case let (w?, nil): CGSize(width: CGFloat(w), height: size.width > 0 ? size.height * CGFloat(w) / size.width : size.height)
        case let (nil, h?): CGSize(width: size.height > 0 ? size.width * CGFloat(h) / size.height : size.width, height: CGFloat(h))
        case (nil, nil): size
        }
        super.init(data: nil, ofType: nil)
        self.image = image
        bounds = CGRect(origin: .zero, size: natural)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 幅 `width` に収めた大きさ。
    private func fitting(_ width: CGFloat) -> CGRect {
        var size = natural
        // 幅が決まる前（測るときの限りない幅）には割合を使えない。
        if let percent, width < 100_000 {
            let w = (width * percent).rounded()
            let picture = image?.size ?? natural
            size = CGSize(width: w, height: fixedHeight ?? (picture.width > 0 ? picture.height * w / picture.width : picture.height))
        }
        if width > 0, size.width > width { size = CGSize(width: width, height: size.height * width / size.width) }
        return CGRect(origin: .zero, size: size)
    }

    /// TextKit 2（UITextView）。
    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        fitting(proposedLineFragment.width)
    }

    /// TextKit 1（UILabel）。
    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        fitting(lineFrag.width)
    }
}

/// `<details>` の見出し（押すと開く・閉じる）。
private final class DetailsHeader: UIControl {
    var onToggle: ((Bool) -> Void)?
    private var open: Bool
    private let triangle = UILabel()

    init(title: NSAttributedString, open: Bool) {
        self.open = open
        super.init(frame: .zero)
        let label = UILabel()
        label.attributedText = title
        label.numberOfLines = 0
        triangle.font = .systemFont(ofSize: 11)
        triangle.textColor = .secondaryLabel
        triangle.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [triangle, label])
        row.spacing = 8
        row.alignment = .center
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        update()
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.open.toggle()
            update()
            onToggle?(self.open)
        }, for: .touchUpInside)
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func update() {
        triangle.text = open ? "▼" : "▶"
        accessibilityValue = open ? "Expanded" : "Collapsed"
    }
}

/// 表の升目（Markdown の表と HTML の表）。列は同じ幅で、行の高さは中身の高いほうに合わせる。`colspan`・`rowspan`
/// のマスは並んだ升をまたぐ。
final class GridView: UIView {
    struct Cell {
        let row: Int
        let column: Int
        let rowspan: Int
        let colspan: Int
        let header: Bool
        let view: UIView
    }

    private let columns: Int
    private let cells: [Cell]
    private let boxes: [UIView]
    private let padding: CGFloat = 8
    private var height: CGFloat = 0

    init(columns: Int, cells: [Cell]) {
        self.columns = max(columns, 1)
        self.cells = cells
        boxes = cells.map { cell in
            let box = UIView()
            box.layer.borderColor = UIColor.separator.cgColor
            box.layer.borderWidth = 0.5
            if cell.header { box.backgroundColor = .secondarySystemFill }
            box.addSubview(cell.view)
            return box
        }
        super.init(frame: .zero)
        boxes.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        boxes.forEach { $0.layer.borderColor = UIColor.separator.cgColor }
    }

    /// 幅 `width` での升の枠（行の高さを中身から決める）。
    private func frames(width: CGFloat) -> [CGRect] {
        let columnWidth = width / CGFloat(columns)
        let rows = (cells.map { $0.row + $0.rowspan }.max() ?? 0)
        var heights = [CGFloat](repeating: 0, count: rows)
        let fit = cells.map { cell -> CGFloat in
            let inner = columnWidth * CGFloat(cell.colspan) - padding * 2
            return cell.view.sizeThatFits(CGSize(width: max(inner, 1), height: .greatestFiniteMagnitude)).height + padding * 2
        }
        // 1 行のマスで行の高さを決め、またぐマスは足りない分を最後の行に足す。
        for (i, cell) in cells.enumerated() where cell.rowspan == 1 { heights[cell.row] = max(heights[cell.row], fit[i]) }
        for (i, cell) in cells.enumerated() where cell.rowspan > 1 {
            let span = heights[cell.row..<min(cell.row + cell.rowspan, rows)].reduce(0, +)
            if fit[i] > span { heights[min(cell.row + cell.rowspan, rows) - 1] += fit[i] - span }
        }
        var tops = [CGFloat](repeating: 0, count: rows + 1)
        for r in 0..<rows { tops[r + 1] = tops[r] + heights[r] }
        height = tops[rows]
        return cells.map { cell in
            let bottom = tops[min(cell.row + cell.rowspan, rows)]
            return CGRect(x: columnWidth * CGFloat(cell.column), y: tops[cell.row],
                          width: columnWidth * CGFloat(cell.colspan), height: bottom - tops[cell.row])
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let previous = height
        for (box, frame) in zip(boxes, frames(width: bounds.width)) {
            box.frame = frame
            box.subviews.first?.frame = frame.insetBy(dx: padding, dy: padding).offsetBy(dx: -frame.minX, dy: -frame.minY)
        }
        if height != previous { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: CGSize {
        if bounds.width > 0 { _ = frames(width: bounds.width) }
        return CGSize(width: UIView.noIntrinsicMetric, height: height)
    }
}
