import AmonhenKit
import UIKit

/// History の検索（macOS の History の検索欄）。上の検索バーに問い合わせを書いて Search で探し、一致した行に色を
/// 付け、下のツールバーで件数・前と次・一致だけを出す。欄を押したときの候補から、macOS の ▾ と同じ 9 つの絞り方を
/// 問い合わせに足せる。
extension HistoryViewController: UISearchBarDelegate, UISearchResultsUpdating {
    /// 検索バーの左のメニュー（macOS の検索欄の ▾ と同じ並び）。
    static let searchScopes: [(String, String)] = [
        ("Search by Author", "author:"), ("Search by Committer", "committer:"), ("Search by Commit ID", "commit:"),
        ("Search by Subject", "subject:"), ("Search by Message", "message:"), ("Search by Path", "path:"),
        ("Search by Contents", "contents:"), ("Committed After", "after:"), ("Committed Before", "before:"),
    ]

    func setUpSearch() {
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.hidesNavigationBarDuringPresentation = false
        let bar = searchController.searchBar
        bar.placeholder = L("Search History")
        bar.autocapitalizationType = .none
        bar.autocorrectionType = .no
        bar.returnKeyType = .search
        bar.delegate = self
        // 絞り方（macOS の検索欄の ▾）は、欄を押したときの候補に並べる。選ぶと問い合わせに足す。
        searchController.searchResultsUpdater = self
        searchController.searchSuggestions = Self.searchScopes.map { title, prefix in
            UISearchSuggestionItem(localizedSuggestion: prefix, localizedDescription: title, iconImage: nil)
        }
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = true
    }

    /// 問い合わせの終わりに `prefix` を足す（前に語があれば空白を挟む）。
    private func insertSearchPrefix(_ prefix: String) {
        let field = searchController.searchBar.searchTextField
        let text = field.text ?? ""
        field.text = text + (text.isEmpty || text.hasSuffix(" ") ? "" : " ") + prefix
    }

    func updateSearchResults(for searchController: UISearchController) {}

    func updateSearchResults(for searchController: UISearchController, selecting searchSuggestion: any UISearchSuggestion) {
        guard let prefix = searchSuggestion.localizedSuggestion else { return }
        insertSearchPrefix(prefix)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        submitSearch()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        // 欄を空にしたら、検索をやめて元に戻す（macOS で欄を消したときと同じ）。
        if searchText.trimmingCharacters(in: .whitespaces).isEmpty { submitSearch() }
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchBar.text = ""
        submitSearch()
    }

    /// Search で探す。同じ問い合わせなら次の一致へ進む。空なら検索をやめる。
    func submitSearch() {
        let query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let base = baseHistory ?? history else {
            stopSearch()
            return
        }
        if query == searchQuery {
            closeSearchField()
            return moveSearch(by: 1)
        }
        guard Self.searchesContents(query) else { return runSearch(query, in: base) }
        // partial clone では、中身の検索（git log -G）の前に、要る中身のうち手元にないものを数えて断る。
        let generation = beginSearch()
        searchProgress = L("Checking…")
        updateSearchBar()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try base.contentsToFetch(query) }
            DispatchQueue.main.async { [self] in
                guard generation == searchGeneration, (baseHistory ?? history) === base else { return }
                searchRunning = false
                searchProgress = nil
                switch result {
                case .success(nil):
                    runSearch(query, in: base)
                case let .success(need?):
                    confirmContentsSearch(query, in: base, need: need)
                case let .failure(error):
                    searchProgress = "\(error)"
                    updateSearchBar()
                }
            }
        }
    }

    /// partial clone で中身を探す前に、取る中身の数を出して断る。上限を超えるなら探さず、絞るよう頼む。
    private func confirmContentsSearch(_ query: String, in base: History, need: (count: Int, more: Bool)) {
        let count = NumberFormatter.localizedString(from: NSNumber(value: need.count), number: .decimal)
        if need.more {
            let alert = UIAlertController(
                title: L("Too Many Contents to Fetch"),
                message: L("This search needs more than %@ file contents not fetched yet. Narrow it with path:, after: or before:.", count),
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
            return present(alert, animated: true)
        }
        let alert = UIAlertController(title: L("Search the Contents?"), message: L("This search fetches %@ file contents not fetched yet.", "\(count)"),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Search"), style: .default) { [weak self] _ in
            guard let self, (baseHistory ?? history) === base else { return }
            runSearch(query, in: base)
        })
        present(alert, animated: true)
    }

    /// 問い合わせに `contents:`（`content:`）があるか（macOS と同じ）。
    static func searchesContents(_ query: String) -> Bool {
        query.range(of: #"(^|[\s(])contents?:\S"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 検索バーを閉じる。書いた問い合わせは残し、ツールバーの検索のボタンから開き直せる。
    private func closeSearchField() {
        let text = searchController.searchBar.text
        searchController.isActive = false
        searchController.searchBar.text = text
    }

    private func beginSearch() -> Int {
        repository.cancelSearch()
        searchGeneration += 1
        searchRunning = true
        return searchGeneration
    }

    /// `base` で探す。分かった分から色を付け、件数と進み具合を出す。一致だけを出すなら、一致したコミットだけの
    /// History にして出す。
    private func runSearch(_ query: String, in base: History) {
        let generation = beginSearch()
        searchProgress = L("Searching…")
        updateSearchBar()
        // 検索バーを閉じて（問い合わせは残る）、下に件数・前と次の帯を出す。
        closeSearchField()
        let repository = self.repository
        // 走っている間は、分かった分を 0.3 秒ごとに見せる。
        func poll() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, generation == searchGeneration, searchRunning else { return }
                let partial = repository.searchPartial()
                if partial.done > 0 || !partial.rows.isEmpty {
                    if history === base { searchRowSet = Set(partial.rows) }
                    searchProgress = L("%ld found · %ld%%", partial.rows.count, Int(partial.done * 100))
                    repaintSearchRows()
                    updateSearchBar()
                }
                poll()
            }
        }
        poll()
        let matchingOnly = self.matchingOnly
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { () -> ([Int], History?) in
                let rows = try base.search(query)
                return (rows, matchingOnly && !rows.isEmpty ? repository.matchingHistory(of: base, rows: rows) : nil)
            }
            DispatchQueue.main.async { [self] in
                guard generation == searchGeneration, (baseHistory ?? history) === base else { return }
                searchRunning = false
                switch result {
                case let .failure(error):
                    // 構文の誤りなどは下の帯に出す。
                    searchProgress = "\(error)"
                    updateSearchBar()
                case let .success((rows, filtered)):
                    searchProgress = nil
                    searchQuery = query
                    let selected = tableView.indexPathForSelectedRow.flatMap { history?.commitID(row: $0.row) }
                    if let filtered {
                        baseHistory = base
                        show(filtered)
                        searchRows = Array(0..<filtered.rowCount)
                        // 全部の行が一致なので、行に色は付けない。
                        searchRowSet = []
                        searchIndex = selected.flatMap { filtered.row(of: $0) } ?? 0
                    } else {
                        if baseHistory != nil {
                            baseHistory = nil
                            show(base)
                        }
                        searchRows = rows
                        searchRowSet = Set(rows)
                        // 今選んでいる行から下で、いちばん近い一致へ。
                        let from = selected.flatMap { base.row(of: $0) } ?? 0
                        searchIndex = rows.isEmpty ? nil : (rows.firstIndex { $0 >= from } ?? 0)
                    }
                    repaintSearchRows()
                    showSearchResult()
                }
            }
        }
    }

    /// 検索をやめ、一致だけを出していたら元に戻す。
    func stopSearch() {
        repository.cancelSearch()
        searchGeneration += 1
        searchRunning = false
        searchProgress = nil
        if let base = baseHistory {
            baseHistory = nil
            show(base)
        }
        searchQuery = nil
        searchRows = []
        searchRowSet = []
        searchIndex = nil
        repaintSearchRows()
        updateSearchBar()
    }

    /// History を読み直したときに、結果だけを捨てる（問い合わせは欄に残る）。
    func discardSearchResults() {
        repository.cancelSearch()
        searchGeneration += 1
        searchRunning = false
        searchProgress = nil
        baseHistory = nil
        searchQuery = nil
        searchRows = []
        searchRowSet = []
        searchIndex = nil
        updateSearchBar()
    }

    /// `filtered`（一致だけ）か元の History を出す。札は行の番号が変わるので付け直す。
    private func show(_ shown: History) {
        history = shown
        chunks = [:]
        loadingChunks = []
        if let lastRefs { labels = Self.labels(refs: lastRefs, history: shown) }
        tableView.reloadData()
        redrawGraph()
    }

    private func moveSearch(by step: Int) {
        guard searchQuery != nil, !searchRows.isEmpty else { return }
        searchIndex = ((searchIndex ?? -step) + step + searchRows.count) % searchRows.count
        showSearchResult()
    }

    private func showSearchResult() {
        if let i = searchIndex, searchRows.indices.contains(i) {
            let path = IndexPath(row: searchRows[i], section: 0)
            if !isEditing {
                tableView.selectRow(at: path, animated: true, scrollPosition: .middle)
                // 詳細が横に並ぶときだけ出す（iPhone では詳細へ移ると一致の行が見えなくなる）。
                if splitViewController?.isCollapsed == false, let id = history?.commitID(row: path.row) { onSelect?(id) }
            }
        }
        updateSearchBar()
    }

    /// 見えている行の色を付け直す。
    private func repaintSearchRows() {
        for case let cell as CommitCell in tableView.visibleCells {
            guard let row = tableView.indexPath(for: cell)?.row else { continue }
            cell.backgroundColor = searchRowSet.contains(row) ? UIColor.systemYellow.withAlphaComponent(0.18) : nil
        }
    }

    /// 下の帯: 前・件数・次・一致だけ（探しているときだけ。選んでいる間は選んだものの帯）。
    func updateSearchBar() {
        guard !isEditing else { return }
        let active = searchQuery != nil || searchRunning || searchProgress != nil
        navigationController?.setToolbarHidden(!active, animated: true)
        guard active else {
            toolbarItems = nil
            return
        }
        let previous = UIBarButtonItem(image: UIImage(systemName: "chevron.up"), primaryAction: UIAction { [weak self] _ in
            self?.moveSearch(by: -1)
        })
        previous.accessibilityLabel = "Previous Match"
        let next = UIBarButtonItem(image: UIImage(systemName: "chevron.down"), primaryAction: UIAction { [weak self] _ in
            self?.moveSearch(by: 1)
        })
        next.accessibilityLabel = "Next Match"
        previous.isEnabled = !searchRows.isEmpty
        next.isEnabled = !searchRows.isEmpty
        let text = searchProgress ?? {
            guard let i = searchIndex else { return L("No Matches") }
            return "\(i + 1) / \(searchRows.count)"
        }()
        let label = UIBarButtonItem(title: text)
        label.isEnabled = false
        let only = UIBarButtonItem(
            image: UIImage(systemName: matchingOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"),
            primaryAction: UIAction { [weak self] _ in self?.toggleMatchingOnly() })
        only.accessibilityLabel = "Show Matching Commits Only"
        only.isEnabled = searchQuery != nil || baseHistory != nil
        var items: [UIBarButtonItem] = [previous, next, .flexibleSpace(), label, .flexibleSpace(), only]
        // iOS 26 では下のツールバーに検索バーが入る（置き場所を示さないと、ツールバーを出したときに見えなくなる）。
        if #available(iOS 26.0, *) { items.append(navigationItem.searchBarPlacementBarButtonItem) }
        toolbarItems = items
    }

    /// 一致だけを出すかを切り替え、同じ問い合わせで探し直す（探している途中なら、終わったときに見る）。
    private func toggleMatchingOnly() {
        matchingOnly.toggle()
        guard !searchRunning, let query = searchQuery, let base = baseHistory ?? history else { return updateSearchBar() }
        runSearch(query, in: base)
    }
}
