/**
 * メインビューの History 画面。左にコミットの一覧とグラフ、右に選んだコミットの詳細を出す。
 * 一覧は見えている行だけを描く仮想スクロールで、グラフは行ごとの canvas に描く。
 * git で読むときは、末尾に近づいたら次のページを要求する。daemon の History は行の数が分かっているので、見えている
 * ところのまだない行をまとめて要求する（離れた行へもすぐ移れる）。
 */
import { type LaneMetrics, lanePositions } from '../history/lanes.ts';
import type { HistoryItem, MessageEdit, PairMode, RefLabel, RowData, Scope, SearchState, SignatureView } from '../history/protocol.ts';
import { extendTo, isContiguous, singleRow, toggleRow, type RowSelection } from '../history/selection.ts';
import type { HostMessage } from '../view/protocol.ts';
import { scopeRefs, scopeTitle } from '../history/scope.ts';
import { el, formatDate, post, type View } from './api.ts';
import { attachSplitter, createDetailsPane } from './details.ts';
import { highlightTerms } from '../history/messageParts.ts';
import { createEditMode } from './historyEdit.ts';
import { openMessageEditor } from './messageEditor.ts';
import { signatureMark } from './signature.ts';

/** 1 行の行と、件名と作者・日時の 2 行の行の高さ（アプリと同じ） */
const ONE_LINE_HEIGHT = 24;
const TWO_LINE_HEIGHT = 38;
/** 祖先の強調で、祖先でない点と線の不透明度（アプリと同じ） */
const DIMMED_ALPHA = 0.18;
/** 線を光らせないことを表す、光らせ始める行の値（コアの `lineage::NOT_LIT`） */
const LINEAGE_NOT_LIT = 0xffffffff;
/** shallow clone の帯の高さ */
const BAND_HEIGHT = 36;
const LANE_WIDTH = 14;
/** グラフの列の幅の上限。線が多い履歴でも、文字を押し出さない（アプリと同じ） */
const GRAPH_MAX_WIDTH = 120;
/** グラフの左右の余白の和 */
const GRAPH_INSET = 4;
const LANES: LaneMetrics = {
  full: LANE_WIDTH,
  thin: 3,
  minFull: 7,
  minThin: 0,
  available: GRAPH_MAX_WIDTH - GRAPH_INSET,
};
/** 見えている範囲の外に余分に描く行数 */
const OVERSCAN = 8;
/** 末尾からこの行数以内に来たら次を読む */
const PREFETCH = 50;
/** daemon の History で、1 回に頼む行の数（拡張ホストの PAGE と同じ） */
const CHUNK = 200;
const PALETTE = [
  '--vscode-charts-blue',
  '--vscode-charts-green',
  '--vscode-charts-orange',
  '--vscode-charts-purple',
  '--vscode-charts-red',
  '--vscode-charts-yellow',
  '--vscode-terminal-ansiCyan',
  '--vscode-terminal-ansiMagenta',
];

/** グラフの列の幅と、レーンごとの中心の横位置（左の余白を除く） */
interface GraphColumn {
  width: number;
  centers: readonly number[];
}

/** 行に出す札の数（残りは「+N」）と、札の名前の長さ（越えれば真ん中を切る） */
const MAX_LABELS = 3;
const LABEL_CHARS = 28;

/** 長い名前の真ん中を「…」で切る（頭と終わりが残るので、似た名前も見分けられる） */
function middleCut(name: string, max: number): string {
  if (name.length <= max) return name;
  const head = Math.ceil((max - 1) / 2);
  return `${name.slice(0, head)}…${name.slice(name.length - (max - 1 - head))}`;
}

/** 札の下に、その行のすべての名前の一覧を出す（外を押すと閉じる） */
function showRefNames(anchor: HTMLElement, refs: readonly RefLabel[]): void {
  document.querySelector('.ref-names')?.remove();
  const popup = el('div', 'ref-names');
  for (const ref of refs) popup.append(el('div', `ref-name ${ref.kind}`, ref.name));
  const rect = anchor.getBoundingClientRect();
  popup.style.left = `${Math.max(4, rect.left)}px`;
  popup.style.top = `${rect.bottom + 2}px`;
  document.body.append(popup);
  const close = (e: Event) => {
    if (popup.contains(e.target as Node)) return;
    popup.remove();
    document.removeEventListener('mousedown', close, true);
  };
  setTimeout(() => document.addEventListener('mousedown', close, true));
}

export function createHistoryView(): View {
  const root = el('div', 'view history');
  const toolbar = el('div', 'toolbar');
  const scopeSelect = el('select');
  scopeSelect.setAttribute('aria-label', 'Scope');
  for (const [value, label] of [
    ['all', 'All Branches'],
    ['head', 'Current Branch'],
  ] as const) {
    const option = el('option', undefined, label);
    option.value = value;
    scopeSelect.append(option);
  }
  // ナビでブランチなどを選んだときは、その ref の選択肢を足す
  const refOption = el('option');
  function setScope(scope: Scope): void {
    if (scopeRefs(scope)) {
      refOption.value = scope;
      refOption.textContent = scopeTitle(scope);
      if (!refOption.parentElement) scopeSelect.append(refOption);
    } else {
      refOption.remove();
    }
    scopeSelect.value = scope;
  }
  // 検索（daemon の History のときだけ）。構文はコアのもの
  const search = el('div', 'search');
  search.hidden = true;
  const searchInput = el('input');
  searchInput.type = 'search';
  // 書き方はアプリの検索欄と同じ説明を出す（欄の中と吹き出し）
  searchInput.placeholder = 'Search (author:, path:, contents: also work)';
  searchInput.setAttribute('aria-label', 'Search History');
  searchInput.title = [
    'Words match the subject, author and ID. Spaces mean AND, “or” means OR, and parentheses group.',
    'author:name  committer:name  subject:text  message:text  commit:ID',
    'path:path  contents:"diff text"  after:date  before:date',
    'Example: path:fs/ (author:linus or author:greg)',
    'Enter: next match, Shift+Enter: previous match, Escape: clear',
  ].join('\n');
  const searchCount = el('span', 'search-count');
  const previousMatch = el('button', 'icon-button', '∧');
  previousMatch.title = 'Previous Match (Shift+Enter)';
  const nextMatch = el('button', 'icon-button', '∨');
  nextMatch.title = 'Next Match (Enter)';
  const matchingOnlyLabel = el('label', 'matching-only');
  const matchingOnly = el('input');
  matchingOnly.type = 'checkbox';
  matchingOnlyLabel.append(matchingOnly, 'Matching Only');
  matchingOnlyLabel.title = 'Show only the matching commits';
  // ▾: 作者・コミッター・ID・件名・メッセージ・パス・中身・日時で探す書き方を入れる（アプリの検索欄の ▾ と同じ 9 項目）
  const prefixButton = el('button', 'icon-button search-prefixes', '▾');
  prefixButton.title = 'Search by…';
  const prefixMenu = el('div', 'search-prefix-menu');
  prefixMenu.hidden = true;
  for (const [title, prefix] of [
    ['Search by Author (author:)', 'author:'],
    ['Search by Committer (committer:)', 'committer:'],
    ['Search by Commit ID (commit:)', 'commit:'],
    ['Search by Subject (subject:)', 'subject:'],
    ['Search by Message (message:)', 'message:'],
    ['Search by Path (path:)', 'path:'],
    ['Search by Contents (contents:)', 'contents:'],
    ['Committed After (after:)', 'after:'],
    ['Committed Before (before:)', 'before:'],
  ] as const) {
    const item = el('button', 'menu-item', title);
    item.addEventListener('click', () => {
      prefixMenu.hidden = true;
      // 書きかけの語の後ろに、空白で区切って足す
      const value = searchInput.value;
      searchInput.value = value && !/\s$/.test(value) ? `${value} ${prefix}` : `${value}${prefix}`;
      searchInput.focus();
      searchInput.setSelectionRange(searchInput.value.length, searchInput.value.length);
    });
    prefixMenu.append(item);
  }
  prefixButton.addEventListener('click', (e) => {
    e.stopPropagation();
    prefixMenu.hidden = !prefixMenu.hidden;
  });
  document.addEventListener('click', (e) => {
    if (!prefixMenu.hidden && !prefixMenu.contains(e.target as Node)) prefixMenu.hidden = true;
  });
  search.append(prefixButton, prefixMenu, searchInput, searchCount, previousMatch, nextMatch, matchingOnlyLabel);
  const status = el('span', 'status');
  // 今の HEAD のコミットへ（アプリの Go to HEAD）
  const goHead = el('button', 'secondary', 'HEAD');
  goHead.title = 'Go to HEAD';
  goHead.addEventListener('click', () => post({ type: 'goTo', to: 'head' }));
  // History の行を探すのは daemon だけ
  goHead.hidden = true;
  // リポジトリの形の札（shallow clone・partial clone。partial は押すと中身をすべて取る）
  const shallowChip = el('span', 'chip', 'Shallow');
  shallowChip.title = 'A shallow clone: older history isn’t fetched';
  shallowChip.hidden = true;
  const partialChip = el('button', 'chip', 'Partial');
  partialChip.hidden = true;
  partialChip.addEventListener('click', () => post({ type: 'fetchForm', what: 'contents' }));
  const displayButton = el('button', 'icon-button display-menu', '⋯');
  displayButton.title = 'History Display: order and row items';
  displayButton.setAttribute('aria-label', 'History Display');
  displayButton.addEventListener('click', () => post({ type: 'displayMenu' }));
  toolbar.append(scopeSelect, search, goHead, shallowChip, partialChip, status, displayButton);
  // shallow clone の History の最後の行の下の帯（取得していない古い履歴を取り足す）
  const band = el('div', 'shallow-band');
  const bandMore = el('button', 'secondary', 'Fetch More…');
  bandMore.title = 'Fetch older commits from the remote (git fetch --deepen)';
  bandMore.addEventListener('click', () => post({ type: 'fetchForm', what: 'more' }));
  const bandAll = el('button', 'secondary', 'Fetch All');
  bandAll.title = 'Fetch the whole history from the remote (git fetch --unshallow)';
  bandAll.addEventListener('click', () => post({ type: 'fetchForm', what: 'all' }));
  band.append(el('span', '', 'Older history isn’t fetched (shallow clone)'), bandMore, bandAll);
  /** shallow の境目のコミットの行 */
  let boundary = new Set<number>();
  let shallow = false;
  const body = el('div', 'split');
  const list = el('div', 'list');
  list.tabIndex = 0;
  const spacer = el('div', 'spacer');
  list.append(spacer);
  const splitter = el('div', 'splitter');
  // 密度の帯: 左半分がコミットの頻度、右半分がブランチの動き。押す・引くとそこへ（アプリと同じ）
  const densityBox = el('div', 'density-box');
  densityBox.title = 'Commit frequency (left) and branch activity (right). Click to jump there.';
  const densityCanvas = el('canvas', 'density');
  const densityViewport = el('div', 'density-viewport');
  densityBox.append(densityCanvas, densityViewport);
  densityBox.hidden = true;
  /** 区間ごとの頻度と動き（交互）。まだ届いていなければ null */
  let densityValues: Float32Array | null = null;
  let densityAsked = false;
  splitter.setAttribute('role', 'separator');
  const details = createDetailsPane(
    (oid) => {
      // 本文の短い ID も（読んである行のうち、その ID で始まるもの）
      const index = rows.findIndex((r) => r?.oid.startsWith(oid));
      if (index >= 0) select(index, true);
    },
    true,
    {
      // 検索の語を件名・本文で強調する（アプリと同じ）
      highlight: () => (submitted ? highlightTerms(submitted) : []),
      // 見出しの右クリックの Edit Message… は、行と同じく編集できるコミットだけ
      context: (oid) => ({ commitEditable: rows.find((r) => r?.oid === oid)?.editable === true }),
      // 名前を押すと、その人のコミットを探す（アプリと同じ author: の検索）
      onPerson: (name) => {
        searchInput.value = `author:"${name.replaceAll('"', '')}"`;
        submitSearch(1);
      },
    },
  );
  // 編集モード（開いている間は、一覧の代わりに出す）
  const editMode = createEditMode(
    () => {
      root.classList.remove('editing');
      list.focus();
      // 一覧で選んでいたコミットの詳細に戻す
      details.forget();
      const oid = rows[selected]?.oid;
      if (oid) post({ type: 'select', oid });
    },
    (oid) => post({ type: 'select', oid }),
  );
  body.append(list, densityBox, editMode.root, splitter, details.root);
  root.append(toolbar, body);

  /** 行の署名の印（コミット → 見せ方。署名のないものは入らない） */
  const signatures = new Map<string, SignatureView>();
  /** 行に出さない項目 */
  let hidden = new Set<HistoryItem>();
  /** 行を 1 行にするか（設定で 1 行にしたか、2 行目に出す項目がないとき） */
  let oneLine = false;
  let rowHeight = TWO_LINE_HEIGHT;
  /** 祖先の行のビットの列（目立たせないなら null） */
  let lineage: Uint8Array | null = null;
  /** 線ごとの、光らせ始める行（`LINEAGE_NOT_LIT` なら光らせない。古いエンジンなら null で、線は行で決める） */
  let lineageEdges: Uint32Array | null = null;
  /** 行。daemon の History では行の数だけの長さで、まだ届いていない行は空 */
  let rows: (RowData | undefined)[] = [];
  /** daemon の History（行の数が分かっていて、飛び飛びに頼む） */
  let sparse = false;
  /** 頼んで届いていない、daemon の History の区切り（CHUNK 行ずつの始め） */
  let pendingChunks = new Set<number>();
  let done = false;
  let requested = false;
  let selected = -1;
  /** 検索の様子と、一致した行（一致だけの History では空。すべての行が一致） */
  let searchState: SearchState | undefined;
  let matchSet = new Set<number>();
  /** 最後に頼んだ問い合わせ。同じなら Enter で次の一致へ */
  let submitted = '';
  let colors: string[] = [];
  let frame = 0;

  function resolveColors(): void {
    const style = getComputedStyle(document.body);
    colors = PALETTE.map((v) => style.getPropertyValue(v).trim() || '#888');
  }

  function scheduleRender(): void {
    if (!frame) {
      frame = requestAnimationFrame(() => {
        frame = 0;
        render();
      });
    }
  }

  function render(): void {
    const bandShown = shallow && done;
    spacer.style.height = `${rows.length * rowHeight + (bandShown ? BAND_HEIGHT : 0)}px`;
    const first = Math.max(0, Math.floor(list.scrollTop / rowHeight) - OVERSCAN);
    const last = Math.min(rows.length, Math.ceil((list.scrollTop + list.clientHeight) / rowHeight) + OVERSCAN);
    // レーンは描く範囲に合わせて並べ（点のあるレーンは広く、線だけのレーンは細く）、列は上限までに収める。
    // まだ届いていない行は飛ばす
    const lanes = lanePositions(
      rows.slice(first, last).map((r) => r?.graph),
      LANES,
    );
    const graph = {
      width: Math.min(GRAPH_MAX_WIDTH, GRAPH_INSET + Math.max(lanes.width, LANE_WIDTH)),
      centers: lanes.centers,
    };
    const elements: HTMLElement[] = [];
    for (let i = first; i < last; i++) {
      const row = rows[i];
      if (row) {
        elements.push(renderRow(row, i, graph));
      } else if (sparse) {
        // まだ届いていない行は、その区切りを頼む
        const chunk = Math.floor(i / CHUNK) * CHUNK;
        if (!pendingChunks.has(chunk)) {
          pendingChunks.add(chunk);
          post({ type: 'range', start: chunk, count: CHUNK });
        }
      }
    }
    if (bandShown) {
      band.style.top = `${rows.length * rowHeight}px`;
      elements.push(band);
    }
    spacer.replaceChildren(...elements);

    if (!done && !requested && last >= rows.length - PREFETCH) {
      requested = true;
      post({ type: 'more' });
    }
    status.textContent = done ? `${rows.length} commits` : `${rows.length}+ commits`;
  }

  function renderRow(row: RowData, index: number, graph: GraphColumn): HTMLElement {
    const el = document.createElement('div');
    el.className = isSelected(index) ? 'row selected' : 'row';
    if (!oneLine) el.classList.add('two-line');
    if (matchSet.has(index)) el.classList.add('match');
    el.style.top = `${index * rowHeight}px`;
    el.dataset.index = String(index);
    // Webview の右クリックメニュー（package.json の webview/context）に渡す情報
    el.dataset.vscodeContext = JSON.stringify(
      marked.size > 1 && marked.has(index)
        ? { webviewSection: 'commits', oid: row.oid, ...markedContext, preventDefaultContextMenuItems: true }
        : {
            webviewSection: 'commit',
            oid: row.oid,
            commitEditable: row.editable,
            commitCanSquash: row.canSquash,
            // ブランチ・タグの名前のコピー（アプリの Copy Branch Name “…”）
            ...(row.refs.some((r) => r.kind === 'branch' || r.kind === 'remote' || r.kind === 'tag') ? { commitHasRefs: true } : {}),
            ...(row.hidden ? { commitFolded: true } : {}),
            ...(row.expanded ? { commitExpanded: true } : {}),
            // merge はパッチにできない（Save as Patch を出さない。アプリは理由を添えて押せなくする）
            ...(row.merge ? { commitIsMerge: true } : {}),
            preventDefaultContextMenuItems: true,
          },
    );
    // 編集できるコミットはドラッグで並べ替えられる
    if (row.editable) {
      el.draggable = true;
    }

    el.append(drawGraph(row, index, graph));
    // 2 行なら、1 行目に札と件名、2 行目に署名の印と作者・日時・ID（アプリと同じ）
    const text = document.createElement('div');
    text.className = 'text';
    const meta = document.createElement('div');
    meta.className = 'meta';
    // 札は 3 つまで、残りは「+N」にまとめる。長い名前は真ん中を「…」で切る。切った札と「+N」を押すと名前の一覧（アプリと同じ）
    const refs = hidden.has('refs') ? [] : row.refs;
    for (const ref of refs.slice(0, MAX_LABELS)) {
      const badge = document.createElement('span');
      badge.className = `ref ${ref.kind}${ref.current ? ' current' : ''}`;
      const shown = middleCut(ref.name, LABEL_CHARS);
      badge.textContent = shown;
      if (shown !== ref.name) {
        badge.title = ref.name;
        badge.classList.add('cut');
        badge.addEventListener('click', (e) => {
          e.stopPropagation();
          showRefNames(badge, refs);
        });
      }
      text.append(badge);
    }
    if (refs.length > MAX_LABELS) {
      const more = document.createElement('button');
      more.className = 'ref more';
      more.textContent = `+${refs.length - MAX_LABELS}`;
      more.title = refs.slice(MAX_LABELS).map((r) => r.name).join('\n');
      more.addEventListener('click', (e) => {
        e.stopPropagation();
        showRefNames(more, refs);
      });
      text.append(more);
    }
    if (boundary.has(index)) {
      const cut = document.createElement('span');
      cut.className = 'boundary';
      cut.textContent = '⋯';
      cut.title = 'History stops here: its parents aren’t fetched (shallow clone)';
      text.append(cut);
    }
    if (row.hidden) {
      const folded = document.createElement('button');
      folded.className = 'folded-count';
      folded.textContent = `+${row.hidden}`;
      folded.title = `Show ${row.hidden} Merged Commits`;
      folded.addEventListener('click', (e) => {
        e.stopPropagation();
        post({ type: 'toggleFold', oid: row.oid });
      });
      text.append(folded);
    }
    const signed = signatures.get(row.oid);
    if (signed && !hidden.has('signature')) (oneLine ? text : meta).append(signatureMark(signed));
    const subject = document.createElement('span');
    subject.className = 'subject';
    subject.textContent = row.subject;
    text.append(subject);

    for (const [cls, value] of [
      ['author', row.author],
      ['date', formatDate(row.date)],
      ['oid', row.oid.slice(0, 8)],
    ] as const) {
      if (hidden.has(cls)) continue;
      const span = document.createElement('span');
      span.className = cls;
      span.textContent = value;
      meta.append(span);
    }
    if (oneLine) {
      el.append(text, ...meta.childNodes);
    } else {
      const lines = document.createElement('div');
      lines.className = 'row-lines';
      lines.append(text, meta);
      el.append(lines);
    }
    return el;
  }

  /** 祖先の強調で、`index` の行のコミットが祖先か（強調しないなら true） */
  function isAncestor(index: number): boolean {
    return !lineage || ((lineage[index >> 3] ?? 0) & (1 << (index & 7))) !== 0;
  }

  /**
   * 祖先の強調で、`index` の行の i 番目の線分のうち光らせる部分（y の範囲。光らせないなら undefined）。アプリと同じく、
   * 縦線は光らせ始める行の点から下を、曲線は全体を光らせるかまったく光らせない
   */
  function litPart(row: RowData, index: number, i: number): [number, number] | undefined {
    const [y1, x2, y2] = row.graph.segs.slice(i * 5 + 1, i * 5 + 4) as [number, number, number];
    const id = row.graph.edges?.[i];
    if (!lineage) return [y1, y2];
    // 線の番号がなければ（古いエンジン）、行が祖先かで決める
    if (id === undefined || !lineageEdges) return isAncestor(index) ? [y1, y2] : undefined;
    const from = lineageEdges[id] ?? LINEAGE_NOT_LIT;
    if (from === LINEAGE_NOT_LIT || from > index) return undefined;
    const vertical = row.graph.segs[i * 5] === x2;
    return vertical && from === index ? [Math.max(y1, 1), Math.max(y2, 1)] : [y1, y2];
  }

  function drawGraph(row: RowData, index: number, { width, centers }: GraphColumn): HTMLCanvasElement {
    const canvas = document.createElement('canvas');
    const ratio = window.devicePixelRatio || 1;
    canvas.width = width * ratio;
    canvas.height = rowHeight * ratio;
    canvas.style.width = `${width}px`;
    canvas.style.height = `${rowHeight}px`;
    const ctx = canvas.getContext('2d')!;
    ctx.scale(ratio, ratio);
    ctx.lineWidth = 1.5;
    const x = (col: number) => GRAPH_INSET / 2 + (centers[col] ?? col * LANE_WIDTH + LANE_WIDTH / 2);
    const y = (pos: number) => (pos * rowHeight) / 2;
    const { segs } = row.graph;
    const stroke = (x1: number, y1: number, x2: number, y2: number, alpha: number) => {
      if (y1 === y2) return;
      ctx.globalAlpha = alpha;
      ctx.beginPath();
      ctx.moveTo(x(x1), y(y1));
      if (x1 === x2) {
        ctx.lineTo(x(x2), y(y2));
      } else {
        // 列をまたぐ線はなめらかに曲げる
        const mid = (y(y1) + y(y2)) / 2;
        ctx.bezierCurveTo(x(x1), mid, x(x2), mid, x(x2), y(y2));
      }
      ctx.stroke();
    };
    for (let i = 0; i < segs.length; i += 5) {
      const [x1, y1, x2, y2, color] = segs.slice(i, i + 5) as [number, number, number, number, number];
      ctx.strokeStyle = colors[color % colors.length]!;
      const lit = litPart(row, index, i / 5);
      if (!lit) {
        stroke(x1, y1, x2, y2, DIMMED_ALPHA);
      } else if (x1 === x2 && lit[0] > y1) {
        // 縦線の光らない上の部分は薄く
        stroke(x1, y1, x2, lit[0], DIMMED_ALPHA);
        stroke(x1, lit[0], x2, y2, 1);
      } else {
        stroke(x1, y1, x2, y2, 1);
      }
    }
    if (!row.graph.pending) {
      ctx.globalAlpha = isAncestor(index) ? 1 : DIMMED_ALPHA;
      ctx.fillStyle = colors[row.graph.color % colors.length]!;
      ctx.beginPath();
      ctx.arc(x(row.graph.col), y(1), 4, 0, Math.PI * 2);
      ctx.fill();
    }
    return canvas;
  }

  let selectTimer = 0;
  /** History を切り替えたあと、最初の行が届いたら選んだ行を見せる */
  let revealOnRows = false;

  /** いくつも選んだ行（2 行以上のときだけ。1 行なら `selected`）。エンジンの History でだけ選べる */
  let marked: ReadonlySet<number> = new Set();
  let anchor = -1;
  let markedContext: Record<string, boolean> = {};
  let selectionToken = 0;
  let multiSelectable = false;

  function isSelected(index: number): boolean {
    return marked.size > 1 ? marked.has(index) : index === selected;
  }

  function currentSelection(): RowSelection {
    return marked.size > 1 ? { focus: selected, anchor, rows: marked } : singleRow(Math.max(0, selected));
  }

  /** ⌘・Ctrl-クリック、⇧-クリック、⇧+矢印の後 */
  function applySelection(next: RowSelection, reveal: boolean): void {
    if (next.rows.size <= 1) {
      select(next.focus, reveal);
      return;
    }
    selected = next.focus;
    anchor = next.anchor;
    marked = next.rows;
    const shown = [...marked].map((r) => rows[r]);
    markedContext = {
      // 読んでいない行があれば、続いているか・編集できるかはコアに確かめてもらう
      commitsCanCombine: isContiguous(marked) && shown.every((r) => !r || r.editable),
      commitsAreTwo: marked.size === 2,
      // merge を含めばパッチにできない。今のブランチに取り込むのは HEAD でないものが 2 つ以上（アプリと同じ）
      commitsHaveMerge: shown.some((r) => r?.merge === true),
      commitsCanMerge: shown.filter((r) => r && !r.refs.some((l) => l.current)).length >= 2,
    };
    requestSelection('forward');
    if (reveal) revealRow(next.focus);
    scheduleRender();
  }

  function requestSelection(pair: PairMode): void {
    clearTimeout(selectTimer);
    const token = ++selectionToken;
    details.showSelection({ count: marked.size });
    selectTimer = window.setTimeout(() => post({ type: 'selectRows', token, rows: [...marked], pair }), 60);
  }

  function select(index: number, reveal: boolean): void {
    if (index < 0 || index >= rows.length) {
      return;
    }
    if (marked.size > 1) {
      marked = new Set();
      selectionToken++;
    }
    anchor = index;
    selected = index;
    requestDetails();
    if (reveal) revealRow(index);
    scheduleRender();
  }

  /** 帯の区間の数を決めて頼む（1 区間に 25 行以上、高さ 2px に 1 区間まで。アプリと同じ） */
  function requestDensity(): void {
    if (!sparse || rows.length === 0) return;
    densityAsked = true;
    const height = list.clientHeight || 400;
    post({ type: 'density', buckets: Math.max(1, Math.min(Math.floor(height / 2), Math.floor(rows.length / 25))) });
  }

  function drawDensity(): void {
    const values = densityValues;
    densityBox.hidden = !values || values.length === 0;
    if (!values || densityBox.hidden) return;
    const ratio = window.devicePixelRatio || 1;
    const width = densityBox.clientWidth;
    const height = densityBox.clientHeight;
    densityCanvas.width = Math.max(1, Math.round(width * ratio));
    densityCanvas.height = Math.max(1, Math.round(height * ratio));
    const ctx = densityCanvas.getContext('2d');
    if (!ctx) return;
    ctx.scale(ratio, ratio);
    ctx.clearRect(0, 0, width, height);
    const style = getComputedStyle(document.body);
    const blue = style.getPropertyValue('--vscode-charts-blue').trim() || '#3794ff';
    const green = style.getPropertyValue('--vscode-charts-green').trim() || '#89d185';
    const n = values.length / 2;
    const h = height / n;
    for (let i = 0; i < n; i++) {
      ctx.globalAlpha = values[i * 2]! * 0.75;
      ctx.fillStyle = blue;
      ctx.fillRect(0, i * h, width / 2, h + 0.5);
      ctx.globalAlpha = values[i * 2 + 1]! * 0.75;
      ctx.fillStyle = green;
      ctx.fillRect(width / 2, i * h, width / 2, h + 0.5);
    }
    ctx.globalAlpha = 1;
    moveDensityViewport();
  }

  /** 帯の上の、今見えている範囲の枠 */
  function moveDensityViewport(): void {
    if (densityBox.hidden || rows.length === 0) return;
    const total = rows.length * rowHeight;
    const height = densityBox.clientHeight;
    const top = (list.scrollTop / total) * height;
    const bottom = Math.max(top + 3, ((list.scrollTop + list.clientHeight) / total) * height);
    densityViewport.style.top = `${top}px`;
    densityViewport.style.height = `${bottom - top}px`;
  }

  /** 帯を押した・引いたところの行を、一覧の真ん中に */
  function jumpTo(e: MouseEvent): void {
    const rect = densityBox.getBoundingClientRect();
    const fraction = Math.min(1, Math.max(0, (e.clientY - rect.top) / rect.height));
    const row = Math.min(rows.length - 1, Math.max(0, Math.floor(fraction * rows.length)));
    list.scrollTop = Math.max(0, row * rowHeight - list.clientHeight / 2);
  }
  densityBox.addEventListener('mousedown', (e) => {
    e.preventDefault();
    jumpTo(e);
    const onMove = (m: MouseEvent) => jumpTo(m);
    const onUp = () => {
      window.removeEventListener('mousemove', onMove);
      window.removeEventListener('mouseup', onUp);
    };
    window.addEventListener('mousemove', onMove);
    window.addEventListener('mouseup', onUp);
  });
  new ResizeObserver(() => {
    if (densityValues) drawDensity();
  }).observe(densityBox);

  function revealRow(index: number): void {
    const top = index * rowHeight;
    const far = top + rowHeight < list.scrollTop - list.clientHeight || top > list.scrollTop + 2 * list.clientHeight;
    if (far) {
      // 離れた行（検索の一致など）は、真ん中に出す
      spacer.style.height = `${rows.length * rowHeight}px`;
      list.scrollTop = top - (list.clientHeight - rowHeight) / 2;
    } else if (top < list.scrollTop) {
      list.scrollTop = top;
    } else if (top + rowHeight > list.scrollTop + list.clientHeight) {
      list.scrollTop = top + rowHeight - list.clientHeight;
    }
  }

  /** 一致した行（一致だけの History では、すべての行） */
  function matchRows(): readonly number[] | undefined {
    return searchState && !searchState.error && !searchState.matchingOnly ? searchState.rows : undefined;
  }

  /** 次（step が 1）か前（-1）の一致へ。今選んでいる行の下（上）で、いちばん近いもの。端では反対の端へ */
  function moveMatch(step: number): void {
    if (searchState?.matchingOnly) {
      if (rows.length > 0) select((selected + step + rows.length) % rows.length, true);
      return;
    }
    const matches = matchRows();
    if (!matches || matches.length === 0) {
      return;
    }
    let target: number | undefined;
    if (step > 0) {
      target = matches.find((r) => r > selected) ?? matches[0];
    } else {
      for (let i = matches.length - 1; i >= 0; i--) {
        if (matches[i]! < selected) {
          target = matches[i];
          break;
        }
      }
      target ??= matches[matches.length - 1];
    }
    if (target !== undefined) select(target, true);
    showSearchCount();
  }

  /** 件数の欄: 探している途中なら分かった数と割合、終われば何番目か */
  function showSearchCount(): void {
    const s = searchState;
    searchCount.title = '';
    searchCount.classList.toggle('error', !!s?.error);
    if (!s || !s.query) {
      searchCount.textContent = '';
    } else if (s.error) {
      searchCount.textContent = s.error;
      searchCount.title = s.error;
    } else if (s.searching) {
      const found = s.rows.length > 0 ? `${s.rows.length.toLocaleString()} found` : 'Searching…';
      searchCount.textContent = s.done > 0 ? `${found} · ${Math.floor(s.done * 100)}%` : found;
    } else {
      const total = s.matchingOnly ? rows.length : s.rows.length;
      if (total === 0) {
        searchCount.textContent = 'No Matches';
      } else {
        const index = s.matchingOnly ? selected : s.rows.indexOf(selected);
        searchCount.textContent =
          index >= 0 ? `${(index + 1).toLocaleString()} / ${total.toLocaleString()}` : `${total.toLocaleString()} found`;
      }
    }
    const navigable = !!s && !s.error && !s.searching && (s.matchingOnly ? rows.length > 0 : s.rows.length > 0);
    previousMatch.disabled = !navigable;
    nextMatch.disabled = !navigable;
  }

  function submitSearch(step: number): void {
    const query = searchInput.value.trim();
    if (query && query === submitted && searchState && !searchState.searching && !searchState.error) {
      moveMatch(step);
      return;
    }
    submitted = query;
    post({ type: 'search', query, matchingOnly: matchingOnly.checked, selected: Math.max(0, selected) });
  }

  function onSearchState(state: SearchState): void {
    // 探し終えたところか（途中の答えのあと、または一致だけの切り替え）
    const finished =
      !state.searching && (!searchState || searchState.searching || searchState.query !== state.query);
    searchState = state;
    if (!state.query) submitted = '';
    matchSet = state.matchingOnly ? new Set() : new Set(state.rows);
    // 探し終えたら、選んでいる行から下で、いちばん近い一致へ
    if (finished && !state.error && !state.matchingOnly && state.rows.length > 0 && !matchSet.has(selected)) {
      moveMatch(1);
    }
    showSearchCount();
    scheduleRender();
  }

  /** メッセージの編集欄（History の近道から） */
  function editMessage(oid: string, last: string | undefined, kind: MessageEdit, title: string, message: string): void {
    openMessageEditor(title, message, (text) => post({ type: 'saveMessage', oid, last, kind, message: text }), () => list.focus());
  }

  /** 選択が落ち着いてから詳細を求める。矢印キーを押し続けても要求が溜まらないように */
  function requestDetails(): void {
    const oid = rows[selected]?.oid;
    if (!oid || oid === details.shownOid) {
      return;
    }
    if (searchState?.query) showSearchCount();
    clearTimeout(selectTimer);
    selectTimer = window.setTimeout(() => post({ type: 'select', oid }), 60);
  }

  attachSplitter(body, splitter, details.root, scheduleRender);

  function rowIndex(event: Event): number | undefined {
    const row = (event.target as HTMLElement).closest<HTMLElement>('.row');
    return row ? Number(row.dataset.index) : undefined;
  }

  list.addEventListener('scroll', scheduleRender);
  list.addEventListener('scroll', moveDensityViewport);
  window.addEventListener('resize', scheduleRender);
  list.addEventListener('mousedown', (e) => {
    // 行を選ぶと描き直して、押している途中のボタンが消え、クリックが届かない
    if (e.button === 0 && (e.target as Element).closest('.folded-count')) return;
    const index = rowIndex(e);
    if (index === undefined) return;
    const mac = navigator.platform.startsWith('Mac');
    // 右クリック（Mac の Ctrl-クリックも）は、選んだ行の上なら選んだまま
    if (e.button !== 0 || (mac && e.ctrlKey)) {
      if (!isSelected(index)) select(index, false);
    } else if (multiSelectable && (mac ? e.metaKey : e.ctrlKey)) {
      applySelection(toggleRow(currentSelection(), index), false);
    } else if (multiSelectable && e.shiftKey) {
      e.preventDefault();
      applySelection(extendTo(currentSelection(), index), false);
    } else {
      select(index, false);
    }
  });
  list.addEventListener('dblclick', (e) => {
    const index = rowIndex(e);
    if (index !== undefined) post({ type: 'open', oid: rows[index]!.oid });
  });
  list.addEventListener('keydown', (e) => {
    const page = Math.max(1, Math.floor(list.clientHeight / rowHeight) - 1);
    const moves: Record<string, number> = { ArrowDown: 1, ArrowUp: -1, PageDown: page, PageUp: -page };
    if (e.key in moves) {
      e.preventDefault();
      const to = Math.min(rows.length - 1, Math.max(0, selected + moves[e.key]!));
      if (multiSelectable && e.shiftKey && selected >= 0) {
        applySelection(extendTo(currentSelection(), to), true);
      } else {
        select(to, true);
      }
    } else if ((e.key === 'ArrowLeft' || e.key === 'ArrowRight') && !e.altKey && !e.metaKey && !e.ctrlKey && !e.shiftKey && rows[selected]) {
      // 選んだ merge を ← で畳み、→ で開く（ツリーの開閉と同じ。アプリと同じ）
      const row = rows[selected]!;
      if (e.key === 'ArrowLeft' ? row.expanded : row.hidden) {
        e.preventDefault();
        post({ type: 'toggleFold', oid: row.oid });
      }
    } else if (e.key === 'Enter' && rows[selected]) {
      post({ type: 'open', oid: rows[selected]!.oid });
    } else if (e.key === 'F3' && searchState?.query) {
      e.preventDefault();
      moveMatch(e.shiftKey ? -1 : 1);
    }
  });
  scopeSelect.addEventListener('change', () => post({ type: 'scope', scope: scopeSelect.value as Scope }));
  searchInput.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') {
      e.preventDefault();
      submitSearch(e.shiftKey ? -1 : 1);
    } else if (e.key === 'Escape') {
      e.preventDefault();
      searchInput.value = '';
      submitSearch(1);
      list.focus();
    }
  });
  // × で消したとき
  searchInput.addEventListener('search', () => {
    if (!searchInput.value && submitted) submitSearch(1);
  });
  previousMatch.addEventListener('click', () => moveMatch(-1));
  nextMatch.addEventListener('click', () => moveMatch(1));
  matchingOnly.addEventListener('change', () => {
    if (submitted) {
      post({ type: 'search', query: submitted, matchingOnly: matchingOnly.checked, selected: Math.max(0, selected) });
    }
  });

  // ドラッグでの並べ替え。編集できるコミットの上にだけ落とせる。行の真ん中に落とすと、そのコミットにまとめる
  // （squash。アプリと同じ）
  let dragging: RowData | undefined;
  let dropTarget: HTMLElement | undefined;
  const clearDropTarget = () => {
    dropTarget?.classList.remove('drop-above', 'drop-below', 'drop-on');
    dropTarget = undefined;
  };
  list.addEventListener('dragstart', (e) => {
    const index = rowIndex(e);
    dragging = index === undefined ? undefined : rows[index];
    if (!dragging?.editable || !e.dataTransfer) {
      e.preventDefault();
      return;
    }
    e.dataTransfer.effectAllowed = 'move';
    e.dataTransfer.setData('text/plain', dragging.oid);
  });
  list.addEventListener('dragover', (e) => {
    const index = rowIndex(e);
    const target = index === undefined ? undefined : rows[index];
    if (!dragging || target?.chain === undefined || target.oid === dragging.oid) {
      clearDropTarget();
      return;
    }
    e.preventDefault();
    const el = (e.target as HTMLElement).closest<HTMLElement>('.row')!;
    clearDropTarget();
    dropTarget = el;
    el.classList.add(`drop-${dropZone(e, el)}`);
  });
  list.addEventListener('dragleave', clearDropTarget);
  list.addEventListener('drop', (e) => {
    e.preventDefault();
    const index = rowIndex(e);
    const target = index === undefined ? undefined : rows[index];
    const el = dropTarget;
    clearDropTarget();
    if (!dragging || dragging.chain === undefined || target?.chain === undefined || !el) {
      return;
    }
    const zone = dropZone(e, el);
    if (zone === 'on') {
      post({ type: 'squashOnto', oid: dragging.oid, onto: target.oid });
      dragging = undefined;
      return;
    }
    // 上の端なら target の上（より新しい側）、下の端なら下に置く
    let to = zone === 'above' ? target.chain : target.chain + 1;
    // 自分より下に動かすときは、自分が抜けた分だけ詰まる
    if (to > dragging.chain) to -= 1;
    if (to !== dragging.chain) {
      post({ type: 'move', oid: dragging.oid, to });
    }
    dragging = undefined;
  });
  list.addEventListener('dragend', () => {
    dragging = undefined;
    clearDropTarget();
  });

  /** 行のどこに落とすか: 上と下の 4 分の 1 は行の間（並べ替え）、真ん中はその行に重ねる（squash） */
  function dropZone(e: MouseEvent, el: HTMLElement): 'above' | 'on' | 'below' {
    const rect = el.getBoundingClientRect();
    const y = (e.clientY - rect.top) / rect.height;
    return y < 0.25 ? 'above' : y > 0.75 ? 'below' : 'on';
  }

  function isUpperHalf(e: MouseEvent, el: HTMLElement): boolean {
    const rect = el.getBoundingClientRect();
    return e.clientY < rect.top + rect.height / 2;
  }

  // テーマが変わったら色を取り直す
  new MutationObserver(() => {
    resolveColors();
    scheduleRender();
  }).observe(document.body, { attributes: true, attributeFilter: ['class'] });

  function onMessage(message: HostMessage): void {
    switch (message.type) {
      case 'lineage':
        lineage = message.rows ? Uint8Array.from(atob(message.rows), (c) => c.charCodeAt(0)) : null;
        lineageEdges = message.rows && message.edges ? new Uint32Array(Uint8Array.from(atob(message.edges), (c) => c.charCodeAt(0)).buffer) : null;
        render();
        break;
      case 'historyDisplay': {
        hidden = new Set(message.hidden);
        oneLine = message.oneLine || (['author', 'date', 'oid'] as const).every((item) => hidden.has(item));
        const height = oneLine ? ONE_LINE_HEIGHT : TWO_LINE_HEIGHT;
        if (height !== rowHeight) {
          // 高さが変わっても、上端の行を同じところに出す
          const top = list.scrollTop / rowHeight;
          rowHeight = height;
          spacer.style.height = `${rows.length * rowHeight}px`;
          list.scrollTop = top * rowHeight;
        }
        render();
        break;
      }
      case 'focusSearch':
        searchInput.focus();
        searchInput.select();
        break;
      case 'density':
        densityValues = new Float32Array(Uint8Array.from(atob(message.values), (c) => c.charCodeAt(0)).buffer);
        drawDensity();
        break;
      case 'reset':
        densityValues = null;
        densityAsked = false;
        densityBox.hidden = true;
        lineage = null;
        lineageEdges = null;
        // 形はこの後の form で送り直す（一致だけの History なら送らない）
        shallow = false;
        boundary = new Set();
        rows = [];
        sparse = false;
        pendingChunks = new Set();
        done = false;
        requested = true;
        matchSet = new Set();
        marked = new Set();
        selectionToken++;
        setScope(message.scope);
        if (message.select !== undefined) {
          // 一致だけの History との切り替え: 同じコミットを選んだまま、行が届いたら詳細を出し直す
          selected = message.select;
          details.forget();
          revealOnRows = true;
        } else {
          selected = -1;
          details.clear();
          list.scrollTop = 0;
        }
        break;
      case 'rows':
        if (message.total !== undefined) {
          if (!sparse || rows.length !== message.total) {
            rows = new Array<RowData | undefined>(message.total);
            sparse = true;
            densityAsked = false;
          }
          if (!densityAsked) requestDensity();
          message.rows.forEach((row, i) => (rows[message.start + i] = row));
          pendingChunks.delete(message.start);
        } else {
          rows.splice(message.start, rows.length - message.start, ...message.rows);
        }
        done = message.done;
        requested = false;
        if (selected < 0 && rows.length > 0) {
          selected = 0;
        }
        if (revealOnRows && selected >= 0) {
          revealOnRows = false;
          select(Math.min(selected, rows.length - 1), true);
        }
        requestDetails();
        break;
      case 'reveal':
        select(message.row, true);
        break;
      case 'searchable':
        search.hidden = !message.searchable;
        multiSelectable = message.searchable;
        goHead.hidden = !message.searchable;
        break;
      case 'search':
        onSearchState(message.state);
        break;
      case 'busy':
        root.classList.toggle('busy', message.busy);
        break;
      case 'details':
        if (editMode.isOpen || (marked.size <= 1 && message.details.oid === rows[selected]?.oid)) {
          details.show(message.details, undefined, message.choices);
        }
        return;
      case 'detailsExtras':
        details.showExtras(message.extras);
        return;
      case 'form':
        shallow = message.shallow;
        boundary = new Set(message.boundary);
        shallowChip.hidden = !message.shallow;
        partialChip.hidden = !message.partial;
        if (message.partial) {
          partialChip.title = `A partial clone (${message.partial.filter} from ${message.partial.remote}): contents are fetched when you ask for them or an operation needs them. Click to fetch all of them.`;
        }
        break;
      case 'signatures':
        if (message.reset) signatures.clear();
        for (const [oid, view] of Object.entries(message.marks)) signatures.set(oid, view);
        break;
      case 'selection':
        if (message.token === selectionToken && marked.size > 1) {
          details.showSelection({
            count: marked.size,
            view: message.view,
            error: message.error,
            onPair: requestSelection,
            onCommit: (row) => select(row, true),
            choices: message.choices,
          });
        }
        return;
      case 'commitDiff':
        details.showDiff(message.oid, message.path, message.diff);
        return;
      case 'treeEntries':
        details.showTreeEntries(message.oid, message.path, message.entries, message.error);
        return;
      case 'treePaths':
        details.showTreePaths(message.oid, message.entries, message.error);
        return;
      case 'treeFile':
        details.showTreeFile(message.oid, message.path, message.view);
        return;
      case 'commitPreview':
        details.showPreview(message.oid, message.path, message.choice, message.view);
        break;
      case 'commitImage':
        details.showImage(message.oid, message.path, message.before, message.after, message.error);
        return;
      case 'contentsFetched':
        details.contentsFetched(message.oid, message.path, message.error);
        return;
      case 'editMode':
        root.classList.add('editing');
        editMode.open(message.rows, message.original, message.editMessageAt);
        break;
      case 'editMore':
        editMode.more(message.rows);
        break;
      case 'editPreview':
        editMode.preview(message.key, message.lines, message.conflicts, message.stacked);
        break;
      case 'editApplied':
        editMode.applied(message.ok);
        break;
      case 'editMessage':
        editMessage(message.oid, message.last, message.kind, message.title, message.message);
        return;
      default:
        return;
    }
    scheduleRender();
  }

  resolveColors();

  return {
    root,
    onMessage,
    onShow() {
      scheduleRender();
      list.focus();
    },
  };
}
