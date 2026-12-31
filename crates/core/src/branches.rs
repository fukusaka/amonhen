//! ブランチの分け方（サイドバーで、関連するもの・自分の作業があるもの・古いものを分ける）。History のグラフから
//! 求めるので、git を動かさない。
//!
//! 「固有のコミット」は、既定のブランチ（`origin/HEAD` の先など）から辿れない、そのブランチだけのコミット。
//! 既定のブランチに取り込み済みなら固有のコミットはない（マージ済み）。

use amonhen_model::CommitGraph;

/// 1 本のブランチを調べた結果。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct BranchFacts {
    /// 既定のブランチに取り込み済み（先端が既定のブランチから辿れる）。
    pub merged: bool,
    /// 固有のコミットの行（新しい順、`limit` まで）。
    pub unique: Vec<u32>,
}

/// `bases`（既定のブランチの先端の行。手元のものと上流のもの）から辿れる行の印。
pub fn reachable(graph: &CommitGraph, bases: &[u32]) -> Vec<bool> {
    let mut seen = vec![false; graph.len()];
    let mut stack: Vec<u32> = bases.to_vec();
    while let Some(row) = stack.pop() {
        let seen_row = &mut seen[row as usize];
        if *seen_row {
            continue;
        }
        *seen_row = true;
        stack.extend(
            graph
                .parents(row as usize)
                .iter()
                .filter(|&&p| !seen[p as usize]),
        );
    }
    seen
}

/// `tip` の行から、`in_base` に当たるまで辿ったコミット（`limit` まで）。
pub fn facts(graph: &CommitGraph, in_base: &[bool], tip: u32, limit: usize) -> BranchFacts {
    if in_base[tip as usize] {
        return BranchFacts {
            merged: true,
            unique: Vec::new(),
        };
    }
    let mut seen = std::collections::HashSet::new();
    let mut stack = vec![tip];
    let mut unique = Vec::new();
    while let Some(row) = stack.pop() {
        if in_base[row as usize] || !seen.insert(row) {
            continue;
        }
        unique.push(row);
        if unique.len() >= limit {
            break;
        }
        stack.extend(graph.parents(row as usize));
    }
    // 行は新しい順（トポロジカル順）なので、行番号で並べれば新しい順になる。
    unique.sort_unstable();
    BranchFacts {
        merged: false,
        unique,
    }
}

/// 土台を決めるのに使う、ブランチごとの手がかり。
#[derive(Clone, Debug, Default)]
pub struct Candidate {
    /// 先端の行。History にない（コミット以外を指す）なら `None`。
    pub tip: Option<u32>,
    /// 幹（上流が同じ名前のリモートブランチ。`main` ↔ `origin/main`。push したブランチはどれも幹）。幹は先端
    /// だけでなく、固有のコミット（first-parent の鎖のうち、作った点より新しいもの）に当たっても土台になる。
    pub trunk: bool,
    /// 上流がある（長く使うブランチの印）。
    pub has_upstream: bool,
    /// 上流に当たる手元のブランチ（`wip` の上流が `origin/current` で、`current` の上流も `origin/current` なら
    /// `current`）。
    pub upstream_local: Option<usize>,
    /// 既定のブランチに取り込み済み（土台にも、積んだものにもならない）。
    pub merged: bool,
    /// ブランチを作った点の行（reflog の最初の行）。分からなければ `None`。
    pub created_at: Option<u32>,
}

/// 土台を探すときに、先端から辿るコミットの数の上限。これより前で分かれたブランチは、土台とは見なさない。
pub const PARENT_WALK: usize = 5000;

/// ブランチごとの土台のブランチ（`candidates` の添字）。`in_base` は既定のブランチから辿れる行の印
/// （[`reachable`]）。次の順で決める。
///
/// 1. 上流に当たる手元のブランチ（`wip` の上流が `origin/current` なら `current`）。上流は人が決めたものなので、
///    履歴より優先する。
/// 2. なければ、先端から first-parent を辿って最初に当たる、ほかのブランチの先端か、幹の固有のコミット。同じ行に
///    複数あれば、幹、上流のあるもの、固有のコミットが少ない幹（積み重ねの下のほう）の順。
///
/// 取り込み済みのものは土台を持たない。幹でないブランチは、先端が鎖にあるときだけ土台になる（同じ点から分かれた
/// 兄弟どうしを、互いの土台にしない）。既定のブランチの履歴はどの幹の印にもしない（push したブランチはどれも幹で、
/// その履歴は既定のブランチの履歴ごと持つ。見なすと、既定のブランチから分かれただけのブランチが、あとから分かれた
/// 無関係な幹の下に入る）。辿るのも既定のブランチの履歴に入ったところで止める。
///
/// 土台が分かれたあとに進むと、グラフだけでは土台と積んだほうが対称になる（分かれた点の両側に、それぞれの
/// コミットが続く）。そこでブランチを作った点（`created_at`）を使う。作った点とそれより古いコミットはそのブランチの
/// ものではないので、そこに当たっても土台にしない（作った点から分かれた兄弟か、自分の上に積んだもの）。作った点が
/// 分からなければ鎖の全部を固有と見なし、互いに土台になったら先端の古いほうを土台にする（輪を作らない）。
///
/// first-parent だけを辿るのは、取り込んだブランチをその土台と見なさないため（`develop` が取り込んだ feature の
/// 下に入らない。feature のほうは分かれた点で `develop` に当たる）。
pub fn parents(
    graph: &CommitGraph,
    in_base: &[bool],
    candidates: &[Candidate],
) -> Vec<Option<usize>> {
    let n = candidates.len();
    let in_base = |row: u32| in_base.get(row as usize).copied().unwrap_or(false);
    // 先端から first-parent を辿った鎖（既定のブランチの履歴に入る前まで、`PARENT_WALK` まで）。
    let chain = |tip: u32| -> Vec<u32> {
        let mut rows = Vec::new();
        let mut row = tip;
        while !in_base(row) && rows.len() < PARENT_WALK {
            rows.push(row);
            match graph.parents(row as usize).first() {
                Some(&p) => row = p,
                None => break,
            }
        }
        rows
    };
    // 幹ごとの、鎖の行のビットと、固有のコミット（作った点より新しいもの）の行のビットと数。
    struct Trunk {
        all: Vec<u64>,
        own: Vec<u64>,
        count: usize,
    }
    let words = graph.len().div_ceil(64);
    let has = |bits: &[u64], row: u32| bits[row as usize / 64] & (1 << (row % 64)) != 0;
    let trunks: Vec<Option<Trunk>> = candidates
        .iter()
        .map(|c| {
            let tip = c.tip.filter(|_| c.trunk && !c.merged)?;
            let rows = chain(tip);
            let own_end = c
                .created_at
                .and_then(|s| rows.iter().position(|&r| r == s))
                .unwrap_or(rows.len());
            let mut all = vec![0u64; words];
            let mut own = vec![0u64; words];
            for (i, &row) in rows.iter().enumerate() {
                let (w, b) = (row as usize / 64, row % 64);
                all[w] |= 1 << b;
                if i < own_end {
                    own[w] |= 1 << b;
                }
            }
            Some(Trunk {
                all,
                own,
                count: own_end,
            })
        })
        .collect();
    let trunk_size = |a: usize| trunks[a].as_ref().map_or(0, |t| t.count);
    // 先端の行 → その先端のブランチ（作ったばかりでコミットのないものは、作った点から分かれた兄弟なので除く）。
    let mut at_tip: std::collections::HashMap<u32, Vec<usize>> = std::collections::HashMap::new();
    for (a, c) in candidates.iter().enumerate() {
        if let Some(tip) = c.tip
            && !c.merged
            && c.created_at != Some(tip)
        {
            at_tip.entry(tip).or_default().push(a);
        }
    }
    let mut parents: Vec<Option<usize>> = (0..n)
        .map(|b| {
            let c = &candidates[b];
            let tip = c.tip?;
            if c.merged {
                return None;
            }
            if let Some(a) = c
                .upstream_local
                .filter(|&a| a != b && candidates[a].tip.is_some() && candidates[a].tip != c.tip)
            {
                return Some(a);
            }
            let prefer = |a: usize| {
                let k = &candidates[a];
                (
                    c.upstream_local != Some(a),
                    !k.trunk,
                    !k.has_upstream,
                    trunk_size(a),
                    a,
                )
            };
            // 自分の先端が鎖にある幹は、自分の上に積んだもの（か、自分がその途中に取り残されたもの）。
            let trunks_above: Vec<usize> = (0..n)
                .filter(|&a| a != b && trunks[a].as_ref().is_some_and(|t| !has(&t.all, tip)))
                .collect();
            let mut row = tip;
            let mut walked = 0;
            while let Some(&p) = graph.parents(row as usize).first() {
                row = p;
                walked += 1;
                if in_base(row) || walked > PARENT_WALK {
                    break;
                }
                if let Some(found) = at_tip.get(&row).and_then(|list| {
                    list.iter()
                        .copied()
                        .filter(|&a| a != b)
                        .min_by_key(|&a| prefer(a))
                }) {
                    return Some(found);
                }
                if let Some(found) = trunks_above
                    .iter()
                    .copied()
                    .filter(|&a| trunks[a].as_ref().is_some_and(|t| has(&t.own, row)))
                    .min_by_key(|&a| prefer(a))
                {
                    return Some(found);
                }
            }
            None
        })
        .collect();
    // 作った点が分からず、互いに土台になったら、先端の古いほうを土台にする（輪があると FE が困る）。
    let times = graph.commit_times();
    let tip_time = |a: usize| candidates[a].tip.map_or(i64::MIN, |t| times[t as usize]);
    let mut stamp = vec![0usize; n];
    for start in 0..n {
        let mut path = Vec::new();
        let mut cur = start;
        loop {
            if stamp[cur] == start + 1 {
                let from = path.iter().position(|&x| x == cur).unwrap_or(0);
                if let Some(&oldest) = path[from..].iter().min_by_key(|&&a| tip_time(a)) {
                    parents[oldest] = None;
                }
                break;
            }
            if stamp[cur] != 0 {
                break;
            }
            stamp[cur] = start + 1;
            path.push(cur);
            match parents[cur] {
                Some(p) => cur = p,
                None => break,
            }
        }
    }
    parents
}

/// ほかのブランチに取り込んだブランチを、その下に置き直す。`parents` は [`parents`] の答えで、書き換える。答えは
/// ブランチごとに、取り込んだ先のブランチ（`candidates` の添字）。既定のブランチに取り込んだものは対象外
/// （それは `merged`）。
///
/// B を A に取り込むと、A の先端はマージのコミットに進み、B の先端は A から辿れるが A の first-parent の鎖にはない。
/// fast-forward で取り込んだら先端が同じになるので、B を作った点が A の鎖にあって A を作った点より新しいかで見る。
/// 取り込んだ先が何本もあれば、いちばん近いもの（先端の古いもの。B を取り込んだ A を、さらに C に取り込んだら A）。
///
/// A を B の上に作ったもの（A を作った点が B から辿れる、または A の土台を辿ると B）は対象外。積んだブランチに
/// 土台を取り込んで追いつかせただけで、B は A の土台のまま。
///
/// rebase・cherry-pick で取り込むと、B のコミットは書き直されて A から辿れない。そこで B の先端が A から辿れない
/// ときは、B だけにあるコミットを A だけにあるコミットと `keys` で比べる。B のコミットがすべて A にあり、A に B に
/// ないコミットもあれば、B は A に取り込み済み。`keys` は行ごとに、作者・作者の日時・件名から作った値を返す
/// （rebase は作者と作者の日時を変えず、衝突を直して中身が変わっても件名は残る）。要る行だけをまとめて 1 回で聞く。
/// 取り込んだ先が何本もあれば、上流のあるもの、幹、B にないコミットが少ないもの（いちばん近いもの）の順。
pub fn merged_into(
    graph: &CommitGraph,
    in_base: &[bool],
    candidates: &[Candidate],
    parents: &mut [Option<usize>],
    keys: &mut dyn FnMut(&[u32]) -> Vec<Option<u64>>,
) -> Vec<Option<usize>> {
    let n = candidates.len();
    let in_base = |row: u32| in_base.get(row as usize).copied().unwrap_or(false);
    let words = graph.len().div_ceil(64);
    let has = |bits: &[u64], row: u32| bits[row as usize / 64] & (1 << (row % 64)) != 0;
    let set = |bits: &mut [u64], row: u32| bits[row as usize / 64] |= 1 << (row % 64);
    // ブランチごとの、先端から辿れる行と first-parent の鎖の行（既定のブランチの履歴に入る前まで、`PARENT_WALK`
    // まで）。
    struct Reach {
        all: Vec<u64>,
        chain: Vec<u64>,
    }
    let reach: Vec<Option<Reach>> = candidates
        .iter()
        .map(|c| {
            let tip = c.tip.filter(|_| !c.merged)?;
            let mut chain = vec![0u64; words];
            let mut row = tip;
            let mut walked = 0;
            while !in_base(row) && walked < PARENT_WALK {
                set(&mut chain, row);
                walked += 1;
                match graph.parents(row as usize).first() {
                    Some(&p) => row = p,
                    None => break,
                }
            }
            let mut all = vec![0u64; words];
            let mut stack = vec![tip];
            let mut walked = 0;
            while let Some(row) = stack.pop() {
                if in_base(row) || has(&all, row) || walked >= PARENT_WALK {
                    continue;
                }
                set(&mut all, row);
                walked += 1;
                stack.extend(graph.parents(row as usize));
            }
            Some(Reach { all, chain })
        })
        .collect();
    // A を B の上に作った: A を作った点が B のコミット（B を作った点より新しいもの）。B を A の上に作ったなら、A を
    // 作った点は B から辿れるが、B を作った点からも辿れる（A の上に積んだ C の上に B を積んでも同じ）。B を作った点が
    // 分からなければ、A を作った点が B から辿れるかだけで見る。
    let reach_from = |row: u32| {
        let mut bits = vec![0u64; words];
        let mut stack = vec![row];
        let mut walked = 0;
        while let Some(row) = stack.pop() {
            if in_base(row) || has(&bits, row) || walked >= PARENT_WALK {
                continue;
            }
            set(&mut bits, row);
            walked += 1;
            stack.extend(graph.parents(row as usize));
        }
        bits
    };
    let made_reach: Vec<Option<Vec<u64>>> = candidates
        .iter()
        .map(|c| {
            c.created_at
                .filter(|_| c.tip.is_some() && !c.merged)
                .map(reach_from)
        })
        .collect();
    let built_on = |a: usize, b: usize, rb: &Reach| {
        candidates[a].created_at.is_some_and(|s| {
            has(&rb.all, s)
                && match (&made_reach[b], candidates[b].created_at) {
                    (Some(made), Some(pb)) => s != pb && !has(made, s),
                    _ => true,
                }
        })
    };
    let mut found = vec![None; n];
    for b in 0..n {
        let (Some(tip), Some(rb)) = (candidates[b].tip, reach[b].as_ref()) else {
            continue;
        };
        let into = (0..n)
            .filter(|&a| a != b)
            .filter(|&a| {
                let c = &candidates[a];
                let Some(ra) = reach[a].as_ref() else {
                    return false;
                };
                // 作ったばかりでコミットのないものは、作った点にいるだけ。
                if c.created_at == c.tip {
                    return false;
                }
                // A を B の上に作った。
                if built_on(a, b, rb) {
                    return false;
                }
                if c.tip == Some(tip) {
                    // fast-forward で取り込んだ。
                    let Some(made) = candidates[b].created_at.filter(|&s| s != tip) else {
                        return false;
                    };
                    has(&ra.chain, made) && c.created_at.is_none_or(|s| in_base(s) || s > made)
                } else {
                    has(&ra.all, tip) && !has(&ra.chain, tip)
                }
            })
            .min_by_key(|&a| (std::cmp::Reverse(candidates[a].tip), a));
        let Some(a) = into else {
            continue;
        };
        if !stacked_on(parents, a, b) {
            parents[b] = Some(a);
            found[b] = Some(a);
        }
    }
    // rebase・cherry-pick で取り込んだもの。まず先端から辿れる行の作者・日時・件名をまとめて聞き、B の先端と同じ
    // 値のコミット（書き直したもの）を持つブランチだけを A の候補にする。
    let rows_of = |bits: &[u64]| {
        bits.iter()
            .enumerate()
            .flat_map(|(w, &word)| {
                (0..64)
                    .filter(move |b| word & (1 << b) != 0)
                    .map(move |b| (w * 64 + b) as u32)
            })
            .collect::<Vec<u32>>()
    };
    let pending: Vec<usize> = (0..n)
        .filter(|&b| found[b].is_none() && candidates[b].tip.is_some() && reach[b].is_some())
        .collect();
    if pending.is_empty() {
        return found;
    }
    let mut wanted = vec![0u64; words];
    for r in reach.iter().flatten() {
        for (w, x) in wanted.iter_mut().zip(&r.all) {
            *w |= x;
        }
    }
    let wanted_rows = rows_of(&wanted);
    let mut key_of: std::collections::HashMap<u32, u64> = wanted_rows
        .iter()
        .zip(keys(&wanted_rows))
        .filter_map(|(&row, key)| Some((row, key?)))
        .collect();
    let mut rows_with: std::collections::HashMap<u64, Vec<u32>> = std::collections::HashMap::new();
    for (&row, &key) in &key_of {
        rows_with.entry(key).or_default().push(row);
    }
    // 写しは元より後にできる（下の向きの確かめと同じ）。
    let times = graph.commit_times();
    let mut pairs = Vec::new();
    for &b in &pending {
        let tip = candidates[b].tip.unwrap();
        let rb = reach[b].as_ref().unwrap();
        let Some(copies) = key_of.get(&tip).and_then(|k| rows_with.get(k)) else {
            continue;
        };
        for a in 0..n {
            let Some(ra) = reach[a].as_ref() else {
                continue;
            };
            let c = &candidates[a];
            // 上流のあるブランチ（長く使うもの）を、上流のないブランチの下には置かない（上流のあるブランチの上に
            // 作って、上流の rebase の前の形を写したまま rebase したもの）。
            if a != b
                && (c.has_upstream || !candidates[b].has_upstream)
                && c.created_at != c.tip
                && !built_on(a, b, rb)
                && !has(&ra.all, tip)
                && copies.iter().any(|&r| {
                    r != tip && has(&ra.all, r) && times[r as usize] >= times[tip as usize]
                })
            {
                pairs.push((b, a));
            }
        }
    }
    // 組ごとに、B だけにある行と A だけにある行を正しく求める（辿れる行は上限で切れているので、それでは比べない）。
    // 上流のある幹、上流のあるもの、そのほかの順に段を分け、前の段で決まった B は後の段で比べない（写しを持つ
    // 退避用のブランチが多くても、辿る組を増やさない）。
    let level = |a: usize| {
        let c = &candidates[a];
        (!c.has_upstream) as u8 * 2 + (!c.trunk) as u8
    };
    let mut best: Vec<Option<(usize, (usize, usize))>> = vec![None; n];
    for step in 0..4u8 {
        let group: Vec<(usize, usize)> = pairs
            .iter()
            .copied()
            .filter(|&(b, a)| level(a) == step && best[b].is_none())
            .collect();
        if group.is_empty() {
            continue;
        }
        let sides: Vec<Option<(Vec<u32>, Vec<u32>)>> = group
            .iter()
            .map(|&(b, a)| {
                only_each(
                    graph,
                    &in_base,
                    candidates[b].tip.unwrap(),
                    candidates[a].tip.unwrap(),
                )
            })
            .collect();
        let mut missing: Vec<u32> = sides
            .iter()
            .flatten()
            .flat_map(|(x, y)| x.iter().chain(y))
            .copied()
            .filter(|r| !key_of.contains_key(r))
            .collect();
        missing.sort_unstable();
        missing.dedup();
        if !missing.is_empty() {
            let got = keys(&missing);
            key_of.extend(
                missing
                    .iter()
                    .zip(got)
                    .filter_map(|(&row, key)| Some((row, key?))),
            );
        }
        for (&(b, a), side) in group.iter().zip(&sides) {
            let Some((only_b, only_a)) = side else {
                continue;
            };
            if let Some(extra) = rewritten_in(only_b, only_a, &key_of, times)
                && best[b].is_none_or(|(_, r)| (extra, a) < r)
            {
                best[b] = Some((a, (extra, a)));
            }
        }
    }
    for b in pending {
        if let Some((a, _)) = best[b]
            && !stacked_on(parents, a, b)
        {
            parents[b] = Some(a);
            found[b] = Some(a);
        }
    }
    found
}

/// B だけにあるコミット（`only_b`）がすべて、A だけにあるコミット（`only_a`）に書き直されて入っているなら、A に
/// あって B にないコミットの数（1 以上）。書き直したのが A のほう（A の写しが B の元より後にできた）であること
/// も見る。B のほうを後から書き直したなら、A は B の前の形を持っているだけ（B の上に作った A を、B の rebase の
/// 後に残したもの）。
fn rewritten_in(
    only_b: &[u32],
    only_a: &[u32],
    key_of: &std::collections::HashMap<u32, u64>,
    times: &[i64],
) -> Option<usize> {
    // 値ごとの、A の写しのいちばん新しいコミットの日時。
    let mut newest: std::collections::HashMap<u64, i64> = std::collections::HashMap::new();
    for &row in only_a {
        let t = times[row as usize];
        let e = newest.entry(*key_of.get(&row)?).or_insert(t);
        *e = (*e).max(t);
    }
    let mut mine = std::collections::HashSet::new();
    for &row in only_b {
        let key = *key_of.get(&row)?;
        if newest.get(&key).is_none_or(|&t| t < times[row as usize]) {
            return None;
        }
        mine.insert(key);
    }
    let extra = newest.keys().filter(|k| !mine.contains(k)).count();
    (!mine.is_empty() && extra > 0).then_some(extra)
}

/// `b` の先端からだけ辿れる行と、`a` の先端からだけ辿れる行（既定のブランチの履歴は除く）。行はトポロジカル順
/// （子が先）なので、小さい行から順に印を親へ移し、片方だけの印の行がなくなったら止める。どちらかが
/// `PARENT_WALK` を超えたら `None`。
fn only_each(
    graph: &CommitGraph,
    in_base: &dyn Fn(u32) -> bool,
    b: u32,
    a: u32,
) -> Option<(Vec<u32>, Vec<u32>)> {
    use std::cmp::Reverse;
    use std::collections::{BinaryHeap, HashMap};
    struct Walk {
        mark: HashMap<u32, u8>,
        heap: BinaryHeap<Reverse<u32>>,
        // 待っている行のうち、片方だけの印のものの数。
        single: usize,
    }
    impl Walk {
        fn add(&mut self, row: u32, m: u8) {
            let e = self.mark.entry(row).or_insert(0);
            let old = *e;
            let new = old | m;
            if old == 0 {
                self.heap.push(Reverse(row));
                if new != 3 {
                    self.single += 1;
                }
            } else if old != 3 && new == 3 {
                self.single -= 1;
            }
            *e = new;
        }
    }
    let mut walk = Walk {
        mark: HashMap::new(),
        heap: BinaryHeap::new(),
        single: 0,
    };
    for (tip, m) in [(b, 1), (a, 2)] {
        if !in_base(tip) {
            walk.add(tip, m);
        }
    }
    let (mut only_b, mut only_a) = (Vec::new(), Vec::new());
    while walk.single > 0 {
        let Reverse(row) = walk.heap.pop()?;
        let m = walk.mark[&row];
        if m != 3 {
            walk.single -= 1;
            if m == 1 {
                only_b.push(row);
            } else {
                only_a.push(row);
            }
            if only_b.len() > PARENT_WALK || only_a.len() > PARENT_WALK {
                return None;
            }
        }
        for &p in graph.parents(row as usize) {
            if !in_base(p) {
                walk.add(p, m);
            }
        }
    }
    Some((only_b, only_a))
}

/// A の土台を辿って B に当たる（A は B の上に積んだもの）。
fn stacked_on(parents: &[Option<usize>], a: usize, b: usize) -> bool {
    let mut cur = parents[a];
    let mut steps = 0;
    while let Some(p) = cur {
        if p == b {
            return true;
        }
        if steps > parents.len() {
            return false;
        }
        cur = parents[p];
        steps += 1;
    }
    false
}

/// コミットのオブジェクトの `author` の行のメールアドレス（小文字）。
pub fn author_email(raw: &[u8]) -> Option<String> {
    let header_end = raw
        .windows(2)
        .position(|w| w == b"\n\n")
        .unwrap_or(raw.len());
    let line = raw[..header_end]
        .split(|&b| b == b'\n')
        .find(|l| l.starts_with(b"author "))?;
    let start = line.iter().position(|&b| b == b'<')? + 1;
    let end = start + line[start..].iter().position(|&b| b == b'>')?;
    Some(String::from_utf8_lossy(&line[start..end]).to_lowercase())
}

#[cfg(test)]
mod tests {
    use super::*;
    use amonhen_model::{CommitGraphBuilder, Oid};

    fn id(n: u8) -> Oid {
        Oid([n; 20])
    }

    /// 新しい順: 4（topic の先、親 2）、3（main の先、親 1）、2（親 1）、1。
    fn graph() -> CommitGraph {
        let mut b = CommitGraphBuilder::with_capacity(4);
        b.push(id(4), 40, [id(2)]);
        b.push(id(3), 30, [id(1)]);
        b.push(id(2), 20, [id(1)]);
        b.push(id(1), 10, []);
        b.build()
    }

    #[test]
    fn finds_unique_commits_and_merged_branches() {
        let g = graph();
        let in_base = reachable(&g, &[1]);
        assert_eq!(in_base, vec![false, true, false, true]);
        assert_eq!(
            facts(&g, &in_base, 0, 100),
            BranchFacts {
                merged: false,
                unique: vec![0, 2]
            }
        );
        assert_eq!(
            facts(&g, &in_base, 3, 100),
            BranchFacts {
                merged: true,
                unique: vec![]
            }
        );
        assert_eq!(facts(&g, &in_base, 0, 1).unique, vec![0]);
    }

    #[test]
    fn finds_the_branch_underneath() {
        // 新しい順: 0（c の先、親 1）、1（b の先、親 2）、2（a の先、親 3）、3（main）。d は b と同じ先端。
        let mut builder = CommitGraphBuilder::with_capacity(4);
        builder.push(id(4), 40, [id(3)]);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let cand = |tip: u32, trunk: bool| Candidate {
            tip: Some(tip),
            trunk,
            has_upstream: trunk,
            ..Default::default()
        };
        // a は main の上、b は a の上、c は b の上（同じ先端の d ではなく、添字の小さい b）、d は a の上。
        let cands = [
            cand(2, false),
            cand(1, false),
            cand(0, false),
            cand(1, false),
            cand(3, true),
        ];
        assert_eq!(
            parents(&g, &[false; 4], &cands),
            vec![Some(4), Some(0), Some(1), Some(0), None]
        );
    }

    #[test]
    fn finds_the_branch_it_forked_from_even_after_it_moved() {
        // 0（trunk の先、親 2）、1（wip の先、親 2）、2（分かれた点、親 3）、3。trunk は wip を切ったあとに進んだ。
        let mut builder = CommitGraphBuilder::with_capacity(4);
        builder.push(id(4), 40, [id(2)]);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let trunk = Candidate {
            tip: Some(0),
            trunk: true,
            has_upstream: true,
            ..Default::default()
        };
        let wip = Candidate {
            tip: Some(1),
            upstream_local: Some(0),
            ..Default::default()
        };
        // 同じ点から分かれたもう 1 本（上流なし）があっても、上流に当たる trunk を選ぶ。
        let sibling = Candidate {
            tip: Some(1),
            ..Default::default()
        };
        assert_eq!(
            parents(&g, &[false; 4], &[trunk.clone(), wip.clone()]),
            vec![None, Some(0)]
        );
        let mut builder = CommitGraphBuilder::with_capacity(5);
        builder.push(id(5), 50, [id(2)]);
        builder.push(id(4), 40, [id(2)]);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let sibling = Candidate {
            tip: Some(0),
            ..sibling
        };
        let wip = Candidate {
            tip: Some(1),
            upstream_local: Some(1),
            ..wip
        };
        let trunk = Candidate {
            tip: Some(2),
            ..trunk
        };
        assert_eq!(
            parents(&g, &[false; 5], &[sibling, trunk, wip]),
            vec![Some(1), None, Some(1)]
        );
    }

    fn trunk(tip: u32) -> Candidate {
        Candidate {
            tip: Some(tip),
            trunk: true,
            has_upstream: true,
            ..Default::default()
        }
    }

    fn topic(tip: u32) -> Candidate {
        Candidate {
            tip: Some(tip),
            ..Default::default()
        }
    }

    #[test]
    fn does_not_stack_on_a_trunk_that_only_shares_the_default_branch() {
        // 0（pr の先、親 1）、1（main の先、親 2）、2（old の先、親 3）、3。old は main の古い所から分かれた
        // だけで、あとから main を push した pr とは無関係。pr の履歴は main の履歴ごと持つが、それを幹の印と
        // 見なさない。
        let mut builder = CommitGraphBuilder::with_capacity(4);
        builder.push(id(4), 40, [id(3)]);
        builder.push(id(3), 30, [id(1)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[1]);
        let main = Candidate {
            merged: true,
            ..trunk(1)
        };
        assert_eq!(
            parents(&g, &in_base, &[trunk(0), main, topic(2)]),
            vec![None, None, None]
        );
        // pr の固有のコミットから分かれたものは、pr の上。
        let mut builder = CommitGraphBuilder::with_capacity(5);
        builder.push(id(5), 50, [id(4)]);
        builder.push(id(4), 40, [id(2)]);
        builder.push(id(3), 30, [id(1)]);
        builder.push(id(2), 20, [id(0)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[2]);
        let main = Candidate {
            merged: true,
            ..trunk(2)
        };
        assert_eq!(
            parents(&g, &in_base, &[topic(0), trunk(1), main]),
            vec![Some(1), None, None]
        );
    }

    #[test]
    fn stops_at_the_trunk_it_forked_from() {
        // 0（x の先、親 2）、1（pr の先、親 2）、2（pr の古いコミット、親 3）、3（stale の先、親 4）、4（main）。
        // pr は stale の上に作ったあと進み、x は pr の途中から分かれた。x の土台は pr であって、その向こうの
        // stale ではない。pr の土台は stale。
        let mut builder = CommitGraphBuilder::with_capacity(5);
        builder.push(id(5), 50, [id(3)]);
        builder.push(id(4), 40, [id(3)]);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[4]);
        let main = Candidate {
            merged: true,
            ..trunk(4)
        };
        assert_eq!(
            parents(&g, &in_base, &[topic(0), trunk(1), topic(3), main]),
            vec![Some(1), Some(2), None, None]
        );
    }

    #[test]
    fn prefers_the_lower_trunk_when_both_hold_the_fork_point() {
        // 0（upper の先、親 1）、1（lower の先、親 3）、2（x の先、親 3）、3（lower の古いコミット、親 4）、
        // 4（main）。upper は lower の上に積んであり、x は lower の途中から分かれた。どちらの幹も 3 を持つが、
        // 土台は固有のコミットが少ない lower（添字は upper のほうが小さくても）。upper の土台は lower。
        let mut builder = CommitGraphBuilder::with_capacity(5);
        builder.push(id(5), 50, [id(4)]);
        builder.push(id(4), 40, [id(2)]);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[4]);
        let main = Candidate {
            merged: true,
            ..trunk(4)
        };
        assert_eq!(
            parents(&g, &in_base, &[trunk(0), trunk(1), topic(2), main]),
            vec![Some(1), None, Some(1), None]
        );
    }

    #[test]
    fn stacks_pushed_branches_by_where_they_were_created() {
        // 0（lower の先の fix、親 3）、1（upper の先、親 2）、2（upper の最初、親 3）、3（lower の元の先）、
        // 4（lower の最初、親 5）、5（main）。upper は lower が 3 だったときに作り、そのあと lower に fix が
        // 乗った。グラフだけでは 3 の両側にそれぞれのコミットがあって対称だが、作った点で upper が積んだほうと
        // 分かる。
        let mut builder = CommitGraphBuilder::with_capacity(6);
        builder.push(id(10), 60, [id(13)]);
        builder.push(id(11), 50, [id(12)]);
        builder.push(id(12), 40, [id(13)]);
        builder.push(id(13), 30, [id(14)]);
        builder.push(id(14), 20, [id(15)]);
        builder.push(id(15), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[5]);
        let main = Candidate {
            merged: true,
            ..trunk(5)
        };
        let lower = Candidate {
            created_at: Some(5),
            ..trunk(0)
        };
        let upper = Candidate {
            created_at: Some(3),
            ..trunk(1)
        };
        assert_eq!(
            parents(&g, &in_base, &[lower, upper, main.clone()]),
            vec![None, Some(0), None]
        );
        // 作った点が分からないと互いに土台になるので、先端の古い upper を土台にする（輪にしない）。
        assert_eq!(
            parents(&g, &in_base, &[trunk(0), trunk(1), main]),
            vec![Some(1), None, None]
        );
    }

    #[test]
    fn does_not_nest_an_integration_branch_under_what_it_merged() {
        // 0（develop の先、feature を取り込んだ merge。親 2 と 1）、1（feature の先、親 3）、2（develop、親 4）、
        // 3（feature の最初、親 4）、4（develop。feature を作った点）、5（main）。develop は first-parent しか
        // 辿らないので feature の下に入らず、feature は分かれた点で develop に当たる。
        let mut builder = CommitGraphBuilder::with_capacity(6);
        builder.push(id(6), 60, [id(4), id(5)]);
        builder.push(id(5), 50, [id(3)]);
        builder.push(id(4), 40, [id(2)]);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[5]);
        let main = Candidate {
            merged: true,
            ..trunk(5)
        };
        let feature = Candidate {
            created_at: Some(4),
            ..topic(1)
        };
        assert_eq!(
            parents(&g, &in_base, &[trunk(0), feature, main]),
            vec![None, Some(0), None]
        );
    }

    #[test]
    fn skips_a_branch_just_created_at_one_of_its_own_commits() {
        // 0（x の先、親 1）、1（x。ここで next を作った）、2（main）。next にはまだコミットがないので、x は next
        // の上ではない。
        let mut builder = CommitGraphBuilder::with_capacity(3);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[2]);
        let main = Candidate {
            merged: true,
            ..trunk(2)
        };
        let next = Candidate {
            created_at: Some(1),
            ..topic(1)
        };
        assert_eq!(
            parents(&g, &in_base, &[trunk(0), next, main.clone()]),
            vec![None, None, None]
        );
        // 作った点が分からなければ、先端が履歴にあるブランチとして土台になる。
        assert_eq!(
            parents(&g, &in_base, &[trunk(0), topic(1), main]),
            vec![Some(1), None, None]
        );
    }

    /// `parents` と `merged_into` を続けて呼ぶ（`branchGroups` と同じ）。
    fn stack(
        g: &CommitGraph,
        in_base: &[bool],
        cands: &[Candidate],
    ) -> (Vec<Option<usize>>, Vec<Option<usize>>) {
        let mut p = parents(g, in_base, cands);
        let into = merged_into(g, in_base, cands, &mut p, &mut |rows| {
            vec![None; rows.len()]
        });
        (p, into)
    }

    #[test]
    fn keeps_a_branch_under_the_branch_it_was_merged_into() {
        // 0（a の先、b を取り込んだ merge。親 1 と 2）、1（a、親 3）、2（b の先、親 3）、3（a の最初。ここで b を
        // 作った。親 4）、4（main）。a は push していない（幹ではない）ので、b から辿っても a の先端には当たらない。
        let mut builder = CommitGraphBuilder::with_capacity(5);
        builder.push(id(5), 50, [id(4), id(3)]);
        builder.push(id(4), 40, [id(2)]);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[4]);
        let main = Candidate {
            merged: true,
            ..trunk(4)
        };
        let a = Candidate {
            created_at: Some(4),
            ..topic(0)
        };
        let b = Candidate {
            created_at: Some(3),
            ..topic(2)
        };
        assert_eq!(
            stack(&g, &in_base, &[a.clone(), b.clone(), main.clone()]),
            (vec![None, Some(0), None], vec![None, Some(0), None])
        );
        // 作った点が分からなくても同じ。
        assert_eq!(
            stack(&g, &in_base, &[topic(0), topic(2), main.clone()]),
            (vec![None, Some(0), None], vec![None, Some(0), None])
        );
        // a を b の上に作って、b を取り込んで追いついただけなら、b は a の土台のまま（取り込み先にしない）。
        let a_on_b = Candidate {
            created_at: Some(3),
            ..topic(0)
        };
        let b_lower = Candidate {
            created_at: Some(4),
            ..topic(2)
        };
        assert_eq!(
            stack(&g, &in_base, &[a_on_b, b_lower, main.clone()]),
            (vec![None, None, None], vec![None, None, None])
        );
        // 幹どうしで、a の土台を辿ると b なら、取り込み先にしない。
        let (p, into) = stack(&g, &in_base, &[trunk(0), trunk(2), main]);
        assert_eq!(into, vec![None, None, None]);
        assert_ne!(p[1], Some(0));
    }

    #[test]
    fn keeps_a_branch_under_a_stacked_branch_it_was_merged_into() {
        // c の上に a、a の上に b を積み、b を a に取り込んだ。0（a の先、merge。親 1 と 2）、1（a、親 3）、2（b の先、
        // 親 3）、3（a の最初。ここで b を作った。親 4）、4（c の先。ここで a を作った。親 5）、5（main）。a を作った
        // 点は b から辿れるが、b を作った点からも辿れるので、a は b の上に作ったものではない。
        let mut builder = CommitGraphBuilder::with_capacity(6);
        builder.push(id(6), 60, [id(5), id(4)]);
        builder.push(id(5), 50, [id(3)]);
        builder.push(id(4), 40, [id(3)]);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[5]);
        let main = Candidate {
            merged: true,
            ..trunk(5)
        };
        let a = Candidate {
            created_at: Some(4),
            ..topic(0)
        };
        let b = Candidate {
            created_at: Some(3),
            ..topic(2)
        };
        let c = Candidate {
            created_at: Some(5),
            ..topic(4)
        };
        assert_eq!(
            stack(&g, &in_base, &[a, b, c, main]),
            (
                vec![Some(2), Some(0), None, None],
                vec![None, Some(0), None, None]
            )
        );
    }

    #[test]
    fn picks_the_nearest_branch_and_handles_fast_forward() {
        // 0（c の先、a を取り込んだ merge。親 1 と 2）、1（c、親 5）、2（a の先、b を取り込んだ merge。親 3 と 4）、
        // 3（a、親 5）、4（b の先、親 5）、5（main）。b は a にも c にも入っているが、取り込んだのは a。
        let mut builder = CommitGraphBuilder::with_capacity(6);
        builder.push(id(6), 60, [id(5), id(4)]);
        builder.push(id(5), 50, [id(1)]);
        builder.push(id(4), 40, [id(3), id(2)]);
        builder.push(id(3), 30, [id(1)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[5]);
        let main = Candidate {
            merged: true,
            ..trunk(5)
        };
        assert_eq!(
            stack(&g, &in_base, &[topic(0), topic(2), topic(4), main]).1,
            vec![None, Some(0), Some(1), None]
        );
        // fast-forward: 0（b の先 = a の先、親 1）、1（a の元の先。ここで b を作った。親 2）、2（main）。
        let mut builder = CommitGraphBuilder::with_capacity(3);
        builder.push(id(3), 30, [id(2)]);
        builder.push(id(2), 20, [id(1)]);
        builder.push(id(1), 10, []);
        let g = builder.build();
        let in_base = reachable(&g, &[2]);
        let main = Candidate {
            merged: true,
            ..trunk(2)
        };
        let a = Candidate {
            created_at: Some(2),
            ..topic(0)
        };
        let b = Candidate {
            created_at: Some(1),
            ..topic(0)
        };
        assert_eq!(
            stack(&g, &in_base, &[a, b, main]),
            (vec![None, Some(0), None], vec![None, Some(0), None])
        );
    }

    #[test]
    fn keeps_a_branch_under_the_branch_it_was_rebased_into() {
        // 0（a の先。a 自身のコミット、親 1）、1・2（b の 3・4 を書き直したもの、親 2・5）、3（b の先、親 4）、
        // 4（b の最初、親 5）、5（main）。a は b を rebase で取り込んだ（作者・日時・件名が同じ）。
        let build = |copy_time: i64| {
            let mut builder = CommitGraphBuilder::with_capacity(6);
            builder.push(id(6), copy_time + 1, [id(5)]);
            builder.push(id(5), copy_time, [id(4)]);
            builder.push(id(4), copy_time, [id(1)]);
            builder.push(id(3), 30, [id(2)]);
            builder.push(id(2), 20, [id(1)]);
            builder.push(id(1), 10, []);
            builder.build()
        };
        // 行 → 作者・日時・件名の値。
        let key = |row: u32| [Some(100), Some(3), Some(4), Some(3), Some(4), Some(1)][row as usize];
        let run = |g: &CommitGraph, cands: &[Candidate], keys: &dyn Fn(u32) -> Option<u64>| {
            let in_base = reachable(g, &[5]);
            let mut p = parents(g, &in_base, cands);
            merged_into(g, &in_base, cands, &mut p, &mut |rows| {
                rows.iter().map(|&r| keys(r)).collect()
            })
        };
        let main = Candidate {
            merged: true,
            ..trunk(5)
        };
        let g = build(50);
        assert_eq!(
            run(&g, &[topic(0), topic(3), main.clone()], &key),
            vec![None, Some(0), None]
        );
        // b に a にないコミットがあれば、取り込み済みではない。
        let partial = |row: u32| if row == 4 { Some(9) } else { key(row) };
        assert_eq!(
            run(&g, &[topic(0), topic(3), main.clone()], &partial),
            vec![None, None, None]
        );
        // 写しのほうが古い（b を後から書き直した）なら、a は b の前の形を持っているだけ。
        let g = build(15);
        assert_eq!(
            run(&g, &[topic(0), topic(3), main.clone()], &key),
            vec![None, None, None]
        );
        // 上流のある b を、上流のない a の下には置かない。
        let g = build(50);
        assert_eq!(
            run(&g, &[topic(0), trunk(3), main], &key),
            vec![None, None, None]
        );
    }

    #[test]
    fn reads_the_author_email() {
        let raw = b"tree x\nauthor A B <A@Example.com> 1 +0900\ncommitter C <c@x> 1 +0900\n\nmsg author <no>";
        assert_eq!(author_email(raw).as_deref(), Some("a@example.com"));
    }
}
