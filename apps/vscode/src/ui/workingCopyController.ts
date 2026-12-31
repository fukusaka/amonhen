import { readFile, stat } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import * as vscode from 'vscode';
import { parseCommitObject } from '../git/commitObject.ts';
import { groupChanges, type Change, type ChangeGroup } from '../state/changes.ts';
import { conflictStates } from '../state/conflicts.ts';
import type { Repository } from '../state/repository.ts';
import { worktreeStamp } from '../git/stamp.ts';
import { daemonFor } from '../daemon/connection.ts';
import { applySyntax, changedRows, readRowsOf, readWorkingDiff, selectedRows, textSyntaxByLine, type DaemonDiff } from '../daemon/diff.ts';
import { applyDiffSelection, computeDiff, type ComputedDiff } from '../diff/fileDiff.ts';
import { discardFiles, discardLines } from '../state/discard.ts';
import { failureCause } from '../failure/cause.ts';
import { templateFilePath } from '../settings/templateFile.ts';
import { COMMIT_TYPES, fixupSubjects, templateMessage, type MessageParts } from '../workingCopy/commitMessage.ts';
import type { DiffWhitespace, FileView, ImageBlob, PictureColors, PreviewKind, TreeEntry } from '../history/protocol.ts';
import { previewKindOf } from '../history/previewKind.ts';
import type {
  DiffMenuAction,
  FileStat,
  LinePart,
  LineStaging,
  StackedFile,
  WorkingCopyHostMessage,
  WorkingCopyWebviewMessage,
} from '../workingCopy/protocol.ts';
import { gapKey, type GapOpen } from '../workingCopy/gaps.ts';
import { modeOf, sideNoteFor, stackedPaths, type DiffSide, type SideNote } from '../workingCopy/sides.ts';
import { openTogether } from '../history/stackedFiles.ts';
import { commitStaged } from './commit.ts';
import { addPictures, changedPreview, commitFiles, imageType, lazyRender, MAX_IMAGE_BYTES, pictureSettings, worktreeFile, worktreeFiles } from './filePreview.ts';
import { openConflict } from './diff.ts';
import { commitDraft, fileLayout, previewChoices, setCommitDraft, setFileLayout, setWorkingCopyLook, workingCopyLook } from './preferences.ts';
import { acceptConflicts, indexMode, showError, stageChanges } from './stageCommands.ts';

/**
 * メインビューの Working Copy の拡張ホスト側。
 * 変更ファイルの一覧と、選んだファイルの差分を送り、ファイル・hunk・行単位の stage とコミットを受け持つ。
 */
const RECENT_COMMITS = 30;

/** 行の Stage の形（設定 `amonhen.diff.lineStaging`） */
export function lineStaging(): LineStaging {
  return vscode.workspace.getConfiguration('amonhen').get<string>('diff.lineStaging') === 'bar' ? 'bar' : 'select';
}

/** 設定「Files to open together」（`amonhen.diff.filesToOpenTogether`）。並べる差分の数の上限 */
export function filesToOpenTogether(): number {
  return openTogether(vscode.workspace.getConfiguration('amonhen').get('diff.filesToOpenTogether'));
}

/**
 * たたんだ差分の、隙間の開き方（リポジトリ・見る側・ファイルごと）。拡張が動いている間だけ覚える（メインビューを
 * 閉じて開き直しても同じ。アプリと同じく保存はしない）
 */
const openGaps = new Map<string, GapOpen[]>();

/** 絵として比べる画像（SVG はプレビューの切り替えで見せる） */
const IMAGE_PATH = /\.(png|jpe?g|gif|webp|bmp|ico|avif)$/i;

export class WorkingCopyController implements vscode.Disposable {
  private readonly post: (message: WorkingCopyHostMessage) => void;
  private repo: Repository | undefined;
  private listeners: vscode.Disposable[] = [];
  private files: Change[] = [];
  private selected: { group: ChangeGroup; path: string } | undefined;
  /** いくつか選んで差分を並べているファイル（一覧の順。エンジンがあるときだけ） */
  private stack: string[] | undefined;
  private timer: NodeJS.Timeout | undefined;
  /** 差分と行数を読む前の、一覧のファイルの作業ツリーの様子（`worktreeStamp`） */
  private contents: string | undefined;
  /** amend のときにメッセージ欄へ入れる、HEAD のメッセージ */
  private head: { oid: string; message: string } | undefined;
  /**
   * 一覧の上の All Files を見ている（エンジンがあるとき。覚えない。アプリと同じ）。その間、変えたファイルは
   * ファイル全体の HEAD → 作業ツリーの差分（All）で出す（見る側は替えない）
   */
  private allFiles = false;
  /** All Files で開いた、変えていないファイルと、読んだときの HEAD（変えたファイルを開いていれば selected） */
  private treeFile: { path: string; head: string | undefined } | undefined;
  /** 図・数式・VectorDrawable の絵に当てる、Webview の画面の色と時間帯（Webview が開いたとき・テーマを変えたときに届く） */
  private colors: { colors: PictureColors; timeZone?: string } | undefined;

  /** 最近のコミット（新しい順） */
  private factsReading = 0;
  private recent: { message: string; author: string; email: string }[] = [];

  constructor(post: (message: WorkingCopyHostMessage) => void) {
    this.post = post;
  }

  setRepository(repo: Repository | undefined): void {
    vscode.Disposable.from(...this.listeners).dispose();
    this.repo = repo;
    this.contents = undefined;
    this.selected = undefined;
    this.stack = undefined;
    // 見る側は Working Copy で 1 つ。開き直したら Unstaged から（アプリと同じく覚えない）
    this.side = 'unstaged';
    this.treeSide = 'all';
    this.allFiles = false;
    this.treeFile = undefined;
    this.head = undefined;
    this.recent = [];
    this.listeners = repo
      ? [
          repo.onDidChange((changed) => changed.has('workingCopy') && this.schedule()),
          repo.onDidChangeContents(() => this.schedule()),
          // コンフリクトのファイルは、status が UU のままでもマーカーが消えることがある（ほかのエディタ・rerere）。
          // 取り直すたびに読み直す（アプリと同じ）。コンフリクトがなければ何もしない
          repo.onDidRefresh(() => this.files.some((f) => f.group === 'conflicts') && this.schedule()),
          // 変更済みのファイルを外でさらに書き換えても、status は同じまま（M など）。中身が変わったときだけ、差分と
          // 行数を読み直す（アプリと同じ）
          repo.onDidRefresh(() => void this.checkContents(repo).catch(showError)),
        ]
      : [];
    this.schedule();
    void this.sendMessage(repo).catch(showError);
  }

  /** コミット欄の中身を送る。下書きがなければ `commit.template` のファイル（`#` の行は除く） */
  private async sendMessage(repo: Repository | undefined): Promise<void> {
    const draft = repo && commitDraft(repo.root);
    const parts = draft ?? (repo ? await commitTemplate(repo) : undefined) ?? { summary: '', body: '' };
    if (repo === this.repo) this.post({ type: 'wcMessage', ...parts });
  }

  /** 一覧のファイルの作業ツリーの中身が、前に読んだときから変わっていれば読み直す */
  private async checkContents(repo: Repository): Promise<void> {
    const before = this.contents;
    if (before === undefined) return;
    const now = await worktreeStamp(repo.root, this.files.map((f) => f.path));
    // 調べる間に読み直していれば、それが新しい中身を読んでいる
    if (repo === this.repo && before === this.contents && now !== before) this.schedule();
  }

  /** 変更が続けて来てもまとめて 1 回送る */
  private schedule(): void {
    clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.refresh().catch(showError), 30);
  }

  private async refresh(): Promise<void> {
    await this.sendFiles();
    await this.sendDiff();
  }

  private async sendFiles(): Promise<void> {
    const repo = this.repo;
    const status = repo?.current.status;
    this.files = groupChanges(status?.entries ?? []).flatMap(([, changes]) => changes);
    // 読む前に覚える（読む間に書き換えられたら、次の取り直しで読み直す）
    const contents = repo ? await worktreeStamp(repo.root, this.files.map((f) => f.path)) : undefined;
    if (repo !== this.repo) return;
    this.contents = contents;
    // マーカーの残っていないコンフリクト（rerere が解決を当てた、ほかのエディタで直した）を見分ける
    if (repo && status && this.files.some((f) => f.group === 'conflicts')) {
      const states = await conflictStates(repo.root, repo.backend.dirs.gitDir, status.entries);
      for (const f of this.files) {
        const state = f.group === 'conflicts' ? states.get(f.path) : undefined;
        if (state) Object.assign(f, state);
      }
    }
    let lastMessage: string | undefined;
    const oid = status?.branch.oid;
    if (repo && oid) {
      if (this.head?.oid !== oid) {
        const obj = await repo.backend.object(oid);
        this.head = { oid, message: obj ? parseCommitObject(obj.data.toString('utf8')).message : '' };
        void this.sendRecent(repo).catch(showError);
      }
      lastMessage = this.head.message;
    }
    const engine = repo ? (await daemonFor(repo.root).catch(() => undefined)) !== undefined : false;
    if (repo !== this.repo) return;
    this.post({
      type: 'wcFiles',
      files: this.files,
      branch: status?.branch.head,
      lastMessage,
      layout: fileLayout(),
      engine,
      lineStaging: lineStaging(),
      ...(oid ? { head: oid } : {}),
      ...(repo ? { root: repo.root } : {}),
      allFiles: this.allFiles,
      ...workingCopyLook(),
    });
    if (repo) void this.sendEngineFacts(repo).catch(() => undefined);
  }

  /** 一覧に添える、エンジンから読む様子 */
  private async sendEngineFacts(repo: Repository): Promise<void> {
    const client = await daemonFor(repo.root);
    if (!client) return;
    // 読む間に次の読み直しが始まっていれば、古い答えで上書きしない
    const reading = ++this.factsReading;
    const reply = await client.call({ op: 'run', command: { op: 'workingStats' } });
    if (reading !== this.factsReading) return;
    const info = reply.json['info'] as { stats?: FileStat[] } | undefined;
    if (repo === this.repo) this.post({ type: 'wcStats', stats: info?.stats ?? [] });
    if (workingCopyLook().sections) await this.sendSplitStats(repo, reading);
    const form = await client.call({ op: 'run', command: { op: 'repositoryForm' } });
    const sparse = (form.json['info'] as { sparse?: { cone: boolean; folders: string[] } | null } | undefined)?.sparse;
    if (repo === this.repo && reading === this.factsReading) this.post({ type: 'wcSparse', sparse: sparse ?? null });
  }

  /** 節ごとの行数（Staged の節は HEAD → index、Unstaged の節は index → 作業ツリー）。節に分けているときだけ読む */
  private async sendSplitStats(repo: Repository, reading = this.factsReading): Promise<void> {
    const client = await daemonFor(repo.root);
    if (!client) return;
    const reply = await client.call({ op: 'run', command: { op: 'workingStatsSplit' } });
    if (reading !== this.factsReading || repo !== this.repo) return;
    const info = reply.json['info'] as { staged?: FileStat[]; unstaged?: FileStat[] } | undefined;
    this.post({ type: 'wcSplitStats', staged: info?.staged ?? [], unstaged: info?.unstaged ?? [] });
  }

  /** 最近のコミット 30 個を読む（一覧と ⌥↑・⌥↓ のため） */
  private async sendRecent(repo: Repository): Promise<void> {
    const commits = await repo.backend.log(['HEAD'], 0, RECENT_COMMITS);
    const recent = await Promise.all(
      commits.map(async (c) => {
        const obj = await repo.backend.object(c.oid);
        const message = obj ? parseCommitObject(obj.data.toString('utf8')).message.trim() : c.subject;
        return { message, author: c.author, email: c.email };
      }),
    );
    if (repo !== this.repo) return;
    this.recent = recent;
    this.post({ type: 'wcRecent', messages: recent.map((c) => c.message) });
  }

  private async commit(repo: Repository, message: string, amend: boolean, push: boolean): Promise<void> {
    this.post({ type: 'wcCommitting', committing: true });
    let result: Awaited<ReturnType<typeof commitStaged>>;
    try {
      result = await commitStaged(repo, message, amend);
    } finally {
      this.post({ type: 'wcCommitting', committing: false });
    }
    if (result.error) this.post({ type: 'wcCommitOutput', title: 'Couldn’t Commit', text: result.error });
    if (!result.committed) return;
    await setCommitDraft(repo.root, undefined);
    this.post({ type: 'wcCommitted' });
    const output = result.output?.trim();
    if (output) this.post({ type: 'wcCommitOutput', title: 'Committed (hooks output)', text: output });
    // Commit and Push は、上流が先に進んでいなければ確かめずに送る（アプリと同じ）
    if (push) await vscode.commands.executeCommand('amonhen.push', { quiet: true });
  }

  /** Commit の続き。Commit and Push は、Commit を押せるときだけ */
  private async commitMenu(repo: Repository, canCommit: boolean, message: string, amend: boolean): Promise<void> {
    const publishes = !repo.current.status?.branch.upstream;
    const push = { label: publishes ? 'Commit and Publish…' : 'Commit and Push', description: '⌘⇧↩' };
    const startAmend = { label: 'Amend Last Commit' };
    const subjects = fixupSubjects(this.recent.map((c) => c.message));
    const fixup = {
      label: 'Fixup Commit For…',
      detail: 'Commit as a fixup! of the chosen commit (combine later with rebase -i --autosquash)',
    };
    const squash = {
      label: 'Squash Commit For…',
      detail: 'Commit as a squash! of the chosen commit (its message is added when combined)',
    };
    const picked = await vscode.window.showQuickPick(
      [...(canCommit ? [push] : []), startAmend, ...(subjects.length > 0 ? [fixup, squash] : [])],
      { placeHolder: 'Commit' },
    );
    if (picked === fixup || picked === squash) {
      const subject = await vscode.window.showQuickPick(subjects, { placeHolder: picked.label });
      if (subject) this.post({ type: 'wcStartFixup', kind: picked === fixup ? 'fixup' : 'squash', subject });
      return;
    }
    if (picked === push) {
      await this.commit(repo, message, amend, true);
    } else if (picked === startAmend) {
      this.post({ type: 'wcStartAmend' });
    }
  }

  /** Conventional Commits の型と、トレーラー（Co-authored-by・Signed-off-by）を選んで入れる */
  private async pickInsert(repo: Repository): Promise<void> {
    type Item = vscode.QuickPickItem & { commitType?: string; line?: string; signOff?: boolean };
    const separator = (label: string): Item => ({ label, kind: vscode.QuickPickItemKind.Separator });
    const seen = new Set<string>();
    const authors = this.recent.flatMap((c): Item[] => {
      const key = c.email.toLowerCase();
      if (!key || seen.has(key)) return [];
      seen.add(key);
      return [{ label: `${c.author} <${c.email}>`, line: `Co-authored-by: ${c.author} <${c.email}>` }];
    });
    const picked = await vscode.window.showQuickPick<Item>(
      [
        separator('Conventional Commits Type'),
        ...COMMIT_TYPES.map((t) => ({ label: `${t}:`, commitType: t })),
        separator('Signed-off-by'),
        { label: 'Signed-off-by (Me)', signOff: true },
        separator('Co-authored-by'),
        ...authors,
      ],
      { placeHolder: 'Insert a Conventional Commits type, Co-authored-by or Signed-off-by' },
    );
    if (picked?.commitType) {
      this.post({ type: 'wcInsertType', commitType: picked.commitType });
    } else if (picked?.line) {
      this.post({ type: 'wcInsertTrailer', line: picked.line });
    } else if (picked?.signOff) {
      const [name, email] = await Promise.all([repo.backend.config('user.name'), repo.backend.config('user.email')]);
      if (name && email) {
        this.post({ type: 'wcInsertTrailer', line: `Signed-off-by: ${name} <${email}>` });
      } else {
        void vscode.window.showWarningMessage('Set user.name and user.email to sign off.');
      }
    }
  }

  /** ファイルを選ぶ（操作がコンフリクトで止まったとき、最初のコンフリクトのファイルを）。差分を送ると一覧でも選ばれる */
  select(change: Change): void {
    this.selected = { group: change.group, path: change.path };
    this.schedule();
  }

  /** 差分で行を比べるときに無視する空白（エンジンがあるときだけ。覚えない） */
  private whitespace: DiffWhitespace = 'exact';
  /** 差分で見る側（エンジンがあるときだけ。ファイルを替えても同じ、覚えない） */
  private side: DiffSide = 'unstaged';
  /** All Files で変えたファイルの差分を見る側（変更の一覧の side とは別に持つ。アプリと同じ） */
  private treeSide: DiffSide = 'all';
  /** 差分を頼んだ回数（読む間に選び直したら、古い差分を送らない） */
  private diffRequest = 0;

  /**
   * 選んでいるファイルの差分を送る。stage してグループが変わっても、同じファイルを見続ける。いくつか選んで並べて
   * いれば、残っているファイル（コンフリクトを除く）が 2 つ以上あるうちは、並べたまま読み直す（見る側は替えない。
   * アプリと同じ）
   */
  private async sendDiff(): Promise<void> {
    if (this.allFiles && this.treeFile) {
      // All Files で変えていないファイルを開いている: 変えたら差分に替える。HEAD が動いたら読み直す（でなければ、
      // そのまま。作業ツリーで書き換えれば status が変わり、差分に替わる。アプリと同じ）
      const path = this.treeFile.path;
      const change = this.allFilesChange(path);
      if (!change) {
        if (this.treeFile.head !== this.repo?.current.status?.branch.oid) await this.sendTreeFile(path);
        return;
      }
      this.treeFile = undefined;
      this.selected = { group: change.group, path };
    }
    if (this.stack) {
      const kept = this.stack.filter((p) => this.files.some((f) => f.path === p && f.group !== 'conflicts'));
      if (kept.length >= 2) {
        this.stack = kept;
        await this.sendStack(kept);
        return;
      }
      this.stack = undefined;
      // 1 つになったら、その差分を出す（押した行がなくなっていれば、残ったもの）
      if (kept.length === 1 && !this.files.some((f) => f.path === this.selected?.path)) {
        const change = this.files.find((f) => f.path === kept[0]);
        if (change) this.selected = { group: change.group, path: change.path };
      }
    }
    const selected = this.selected;
    if (!selected) {
      return;
    }
    const change =
      this.files.find((f) => f.group === selected.group && f.path === selected.path) ??
      this.files.find((f) => f.path === selected.path);
    if (!change) {
      this.selected = undefined;
      // All Files では、変更がなくなっても同じファイルの中身を出す（アプリと同じ）
      if (this.allFiles) {
        await this.sendTreeFile(selected.path);
        return;
      }
      this.post({ type: 'wcDiff', diff: undefined, gone: selected.path });
      return;
    }
    this.selected = { group: change.group, path: change.path };
    try {
      await this.sendDiffOf(change);
    } catch (err) {
      // 空の差分や知らせにせず、差分の場所に読めなかった理由を出す（アプリと同じ）
      if (this.selected?.path !== change.path) return;
      const message = err instanceof Error ? err.message : String(err);
      this.post({ type: 'wcDiffFailed', group: change.group, path: change.path, error: failureCause(message) });
    }
  }

  private async sendDiffOf(change: Change): Promise<void> {
    // 読んでいる間に空白の扱い・見る側・ファイルを選び直したら、この差分は送らない（選び直しで読み直した方を送る。
    // 古い差分に新しい扱いの札を付けない）
    const whitespace = this.whitespace;
    const allFiles = this.allFiles;
    const side = this.effectiveSide();
    const request = ++this.diffRequest;
    const stale = () => request !== this.diffRequest || whitespace !== this.whitespace || side !== this.effectiveSide() || allFiles !== this.allFiles;
    // 画像は History と同じ比べる欄で（アプリと同じ）。エンジンがあるとき
    if (IMAGE_PATH.test(change.path) && change.group !== 'conflicts' && this.repo && (await daemonFor(this.repo.root))) {
      const has = {
        staged: this.files.some((f) => f.group === 'staged' && f.path === change.path),
        unstaged: this.files.some((f) => f.group === 'unstaged' && f.path === change.path),
      };
      // 画像の比べ方は空白によらない
      const note = sideNoteFor(side, has, false);
      const group = side === 'all' ? change.group : side;
      if (note) {
        if (!stale()) this.post({ type: 'wcDiffNote', group, path: change.path, side, whitespace, note });
        return;
      }
      const image = await this.workingImage(change.path, side);
      if (!stale()) this.post({ type: 'wcImage', group, path: change.path, side, ...image });
      return;
    }
    // Markdown・SVG・VectorDrawable は、選んだ見せ方のプレビュー（既定）か、差分に帯の切り替えを添える（アプリと同じ）
    const preview = await this.sendPreview(change, side, stale);
    if (preview === 'shown') return;
    let shown: SideDiff | undefined;
    for (let attempt = 0; ; attempt++) {
      try {
        shown = await this.sideDiff(change, side, whitespace);
        break;
      } catch (err) {
        // daemon は拡張より新しい status を読むので、その間に変更がなくなったファイルは断られる。読み直して、もう変更が
        // なければ選びを外す（エラーにしない）
        await this.repo?.refresh();
        if (this.repo?.current.status?.entries.some((e) => e.path === change.path)) {
          // 読み直している間に、また変更された（daemon が見たのは、その間の変更のない一瞬）。もう一度だけ頼む
          if (attempt === 0) continue;
          throw err;
        }
        if (this.selected?.path === change.path) {
          this.selected = undefined;
          if (allFiles) await this.sendTreeFile(change.path);
          else this.post({ type: 'wcDiff', diff: undefined, gone: change.path });
        }
        return;
      }
    }
    if (stale()) return;
    if (shown && 'note' in shown) {
      this.post({ type: 'wcDiffNote', group: change.group, path: change.path, side, whitespace, note: shown.note });
      return;
    }
    if (shown) {
      const open = allFiles ? [] : this.gapsOf(side === 'all' ? 'combined' : side, change.path);
      const message = { type: 'wcDiff', group: shown.group, diff: shown.daemon.diff, whitespace, side, open, ...(preview ? { preview } : {}) } as const;
      this.post(message);
      void this.sendSyntax(shown.daemon, message, stale);
      return;
    }
    const { diff } = await this.loadDiff(change);
    if (stale()) return;
    this.post({ type: 'wcDiff', group: change.group, diff });
  }

  /**
   * いくつか選んだファイルの差分を並べて送る: 見る側に変更のあるものを、上から Files to open together の数まで、
   * ファイルごとに読む（行の stage・破棄はファイルごとの差分で頼む）。読めないファイルは並べない（アプリと同じ）
   */
  private async sendStack(paths: string[]): Promise<void> {
    const whitespace = this.whitespace;
    const side = this.side;
    const request = ++this.diffRequest;
    const stale = () => request !== this.diffRequest || whitespace !== this.whitespace || side !== this.side;
    const has = (path: string, group: ChangeGroup) => this.files.some((f) => f.group === group && f.path === path);
    const { shown, total } = stackedPaths(paths, has, side, filesToOpenTogether());
    // HEAD → 作業ツリーの差分では空白を無視できない（1 つのときと同じく、黙って替えずにわけを言う）
    const note: SideNote | undefined = side === 'all' && whitespace !== 'exact' ? 'allWhitespace' : undefined;
    const read = note
      ? []
      : await Promise.all(
          shown.map(async (path) => {
            const change =
              side === 'all'
                ? (this.files.find((f) => f.group === 'unstaged' && f.path === path) ?? this.files.find((f) => f.group === 'staged' && f.path === path))
                : this.files.find((f) => f.group === side && f.path === path);
            if (!change) return undefined;
            try {
              const daemon = await this.daemonDiff(change, modeOf(side), whitespace);
              return daemon && { group: side === 'all' ? change.group : side, daemon };
            } catch {
              return undefined;
            }
          }),
        );
    if (stale()) return;
    const daemons = read.flatMap((r) => r ?? []);
    const files: StackedFile[] = daemons.map(({ group, daemon }) => ({ group, diff: daemon.diff, open: this.gapsOf(modeOf(side), daemon.diff.path) }));
    const message: WorkingCopyHostMessage = { type: 'wcStack', side, whitespace, paths, total, files, ...(note ? { note } : {}) };
    this.post(message);
    // 構文の色は後から。付いたら同じ差分を送り直す（選んだ行はそのまま）
    void (async () => {
      const client = this.repo && (await daemonFor(this.repo.root));
      if (!client) return;
      let touched = false;
      for (const { daemon } of daemons) {
        try {
          touched = applySyntax(await client.call({ op: 'diffSyntax', diff: daemon.handle }), daemon.lines).size > 0 || touched;
        } catch {
          // 色なしのまま
        }
        if (stale()) return;
      }
      if (touched && !stale()) this.post(message);
    })();
  }

  /**
   * エンジンで読む、見る側の差分（エンジンがない・コンフリクトなら undefined）。その側に変更がない・All で出せない
   * ときは、そのわけ
   */
  private async sideDiff(change: Change, side: DiffSide, whitespace: DiffWhitespace): Promise<SideDiff | undefined> {
    if (change.group === 'conflicts' || !this.repo || !(await daemonFor(this.repo.root))) return undefined;
    const has = {
      staged: this.files.some((f) => f.group === 'staged' && f.path === change.path),
      unstaged: this.files.some((f) => f.group === 'unstaged' && f.path === change.path),
    };
    const note = sideNoteFor(side, has, whitespace !== 'exact');
    if (note) return { note };
    if (side !== 'all') {
      return { group: side, daemon: (await this.daemonDiff(change, side, whitespace))! };
    }
    try {
      return { group: change.group, daemon: (await this.daemonDiff(change, 'combined'))! };
    } catch (err) {
      // index を「HEAD に変更の一部を当てたもの」で表せないファイルは、コアが断る。片方の側は読めれば、そう言って
      // Unstaged・Staged へ案内する（読めなければ、読めないわけを出す）
      await this.daemonDiff(change, has.unstaged ? 'unstaged' : 'staged').catch(() => {
        throw err;
      });
      return { note: 'allUnavailable' };
    }
  }

  /** 構文の色を後から頼み、付いたら同じ差分を送り直す（選んだ行はそのまま）。古いエンジンが断れば色なしのまま */
  private async sendSyntax(daemon: DaemonDiff, message: WorkingCopyHostMessage, stale: () => boolean): Promise<void> {
    try {
      const client = this.repo && (await daemonFor(this.repo.root));
      if (!client) return;
      const touched = applySyntax(await client.call({ op: 'diffSyntax', diff: daemon.handle }), daemon.lines);
      if (touched.size > 0 && this.selected?.path === daemon.diff.path && !stale()) {
        this.post(message);
      }
    } catch {
      // 色なしのまま
    }
  }

  /**
   * 共有の daemon で読んだ差分（エンジンがあるとき）。コンフリクトは出さないので undefined。
   * 行単位の stage・破棄も、この差分の行の番号で daemon に頼むので、見せた差分と同じ mode で読む
   */
  private async daemonDiff(
    change: Change,
    mode: 'unstaged' | 'staged' | 'combined',
    whitespace = this.whitespace,
  ): Promise<DaemonDiff | undefined> {
    if (change.group === 'conflicts' || !this.repo) {
      return undefined;
    }
    const client = await daemonFor(this.repo.root);
    if (!client) {
      return undefined;
    }
    // HEAD → 作業ツリーの差分では空白を無視できない（コアが断る）
    const ws = mode !== 'combined' && whitespace !== 'exact' ? { whitespace } : {};
    // All Files では、変えたファイルをファイル全体で見せる（変更のない所もすべて。隙間の行の Stage Hunk と帯は
    // Changes と同じ。アプリと同じ）
    if (this.allFiles) {
      return readWorkingDiff(await client.call({ op: 'workingDiff', path: change.path, mode, ...ws, context: 'all', open: [] }), true);
    }
    // 変更のない所は隙間の行にたたみ、開いた分だけ見せる（stage・破棄の前の読み直しも、見せた差分と同じ開き方で）
    const open = this.gapsOf(mode, change.path);
    return readWorkingDiff(await client.call({ op: 'workingDiff', path: change.path, mode, ...ws, open }), true);
  }

  /** 差分で見る側（変更の一覧と All Files とで別） */
  private effectiveSide(): DiffSide {
    return this.allFiles ? this.treeSide : this.side;
  }

  /** All Files で path を開いたときの変更（コンフリクトが先、次に作業ツリーの側、なければ index の側） */
  private allFilesChange(path: string): Change | undefined {
    const of = (group: ChangeGroup) => this.files.find((f) => f.group === group && f.path === path);
    return of('conflicts') ?? of('unstaged') ?? of('staged');
  }

  /**
   * Markdown・SVG・VectorDrawable の変えたファイルを、選んだ見せ方のプレビューで送る（`shown`）。文字の差分で見せる
   * なら、差分の帯に出す切り替えの種類を返す（プレビューのないファイル・コンフリクト・エンジンがなければ undefined）。
   * 前と後は差分と同じ側（Unstaged は index → 作業ツリー、Staged は HEAD → index、All は HEAD → 作業ツリー）。
   * VectorDrawable の前は HEAD の資源で、後は作業ツリーの資源で描く（色を変えても絵に出る。アプリと同じ）
   */
  private async sendPreview(change: Change, side: DiffSide, stale: () => boolean): Promise<PreviewKind | 'shown' | undefined> {
    const kind = previewKindOf(change.path);
    const repo = this.repo;
    const client = repo && (await daemonFor(repo.root));
    if (!kind || change.group === 'conflicts' || !repo || !client) return undefined;
    const choice = previewChoices()[kind];
    // 文字の差分を選んでいる Markdown・SVG は、帯の切り替えだけ（VectorDrawable は中身を見ないと決まらない）
    if (choice === 'text' && kind !== 'drawable') return kind;
    const has = {
      staged: this.files.some((f) => f.group === 'staged' && f.path === change.path),
      unstaged: this.files.some((f) => f.group === 'unstaged' && f.path === change.path),
    };
    // その側に変更がない・All で出せないときは、差分と同じくわけを言う
    if (sideNoteFor(side, has, false)) return kind;
    const sides = await this.workingSides(change.path, side).catch(() => undefined);
    if (!sides || stale()) return kind;
    const head = repo.current.status?.branch.oid;
    const before = head ? lazyRender(commitFiles(client, repo, head)) : undefined;
    const after = lazyRender(worktreeFiles(client, repo, head));
    try {
      const view = await changedPreview(kind, choice, {
        client,
        repo,
        path: change.path,
        before: sides.before,
        after: sides.after,
        renderBefore: before?.render ?? (() => Promise.reject(new Error('No commit yet'))),
        renderAfter: after.render,
        colors: this.colors?.colors,
        settings: await pictureSettings(repo.root, this.colors?.timeZone),
        // Markdown の中の絵は作業ツリーから（アプリと同じ）
        readImage: (target) => worktreeFile(client, repo, head, target),
      });
      if (view.kind === 'none') return undefined;
      if (view.kind === 'text' || stale()) return kind;
      this.post({ type: 'wcPreview', group: side === 'all' ? change.group : side, path: change.path, side, kind, choice, view });
      return 'shown';
    } finally {
      before?.close();
      after.close();
    }
  }

  /** 選んだプレビューの見せ方が変わった: 出しているその種類の変えたファイルを出し直す（変えていないファイルは Webview で切り替える） */
  previewChoiceChanged(kind: PreviewKind): void {
    if (this.stack || (this.allFiles && this.treeFile) || !this.selected) return;
    if (previewKindOf(this.selected.path) === kind) void this.sendDiff().catch(showError);
  }

  /**
   * 変えたファイルの前と後の中身: Unstaged は index と作業ツリー、Staged は HEAD と index、All は HEAD と作業ツリー。
   * 足した側・消した側は片方だけ
   */
  private async workingSides(path: string, side: DiffSide): Promise<{ before?: Buffer; after?: Buffer }> {
    const repo = this.repo!;
    const staged = this.files.find((f) => f.group === 'staged' && f.path === path);
    const unstaged = this.files.find((f) => f.group === 'unstaged' && f.path === path);
    const object = async (rev: string) => (await repo.backend.object(rev))?.data;
    const worktree = () => readFile(join(repo.root, path));
    const head = `HEAD:${staged?.origPath ?? path}`;
    switch (side) {
      case 'unstaged':
        return {
          ...(unstaged?.letter === 'U' ? {} : { before: await object(`:${path}`) }),
          ...(unstaged?.letter === 'D' ? {} : { after: await worktree() }),
        };
      case 'staged':
        return {
          ...(staged?.letter === 'A' ? {} : { before: await object(head) }),
          ...(staged?.letter === 'D' ? {} : { after: await object(`:${path}`) }),
        };
      case 'all': {
        const added = unstaged?.letter === 'U' || staged?.letter === 'A';
        const deleted = unstaged?.letter === 'D' || (staged?.letter === 'D' && !unstaged);
        return {
          ...(added ? {} : { before: await object(head) }),
          ...(deleted ? {} : { after: await worktree() }),
        };
      }
    }
  }

  /**
   * 変えた画像の前と後（History の sendCommitImage と同じく、大きすぎるものは送らない）。足した側・消した側は片方だけ
   */
  private async workingImage(path: string, side: DiffSide): Promise<{ before?: ImageBlob; after?: ImageBlob; error?: string }> {
    const blob = (data: Buffer | undefined): ImageBlob | undefined => {
      if (!data) return undefined;
      if (data.length > MAX_IMAGE_BYTES) throw new Error(`The image is larger than ${MAX_IMAGE_BYTES / 1024 / 1024} MB`);
      return { url: `data:${imageType(path)};base64,${data.toString('base64')}`, bytes: data.length };
    };
    try {
      const { before, after } = await this.workingSides(path, side);
      return { ...(before ? { before: blob(before) } : {}), ...(after ? { after: blob(after) } : {}) };
    } catch (err) {
      return { error: failureCause(err instanceof Error ? err.message : String(err)) };
    }
  }

  /**
   * All Files のリストのために、HEAD の木のすべてのものを送る（まだコミットがなければ空）。フォルダごとに求めると、
   * SSH 先では 1 つごとに往復になる
   */
  private async sendTreePaths(): Promise<void> {
    const repo = this.repo;
    const head = repo?.current.status?.branch.oid;
    const client = repo && (await daemonFor(repo.root));
    if (!repo || !client) return;
    if (!head) {
      this.post({ type: 'wcTreePaths', head, entries: [] });
      return;
    }
    const reply = await client.call({ op: 'run', command: { op: 'treePaths', oid: head } });
    if (repo !== this.repo) return;
    const info = reply.json['info'] as { entries?: TreeEntry[] } | undefined;
    if (reply.json['ok'] !== true || !info?.entries) {
      this.post({ type: 'wcTreePaths', head, entries: [], error: String(reply.json['error'] ?? 'Can’t read the tree') });
      return;
    }
    this.post({ type: 'wcTreePaths', head, entries: info.entries.map((e) => ({ name: e.name, kind: e.kind })) });
  }

  /** All Files の木の、HEAD のフォルダ path の中身を送る（まだコミットがなければ空） */
  private async sendTreeEntries(path: string): Promise<void> {
    const repo = this.repo;
    const head = repo?.current.status?.branch.oid;
    const client = repo && (await daemonFor(repo.root));
    if (!repo || !client) return;
    if (!head) {
      this.post({ type: 'wcTreeEntries', head, path, entries: [] });
      return;
    }
    const reply = await client.call({ op: 'run', command: { op: 'treeEntries', oid: head, path } });
    if (repo !== this.repo) return;
    const info = reply.json['info'] as { entries?: TreeEntry[] } | undefined;
    if (reply.json['ok'] !== true || !info?.entries) {
      this.post({ type: 'wcTreeEntries', head, path, entries: [], error: String(reply.json['error'] ?? 'Can’t read the folder') });
      return;
    }
    this.post({ type: 'wcTreeEntries', head, path, entries: info.entries.map((e) => ({ name: e.name, kind: e.kind })) });
  }

  /**
   * All Files で開いた、HEAD から変えていないファイルの中身を送る: テキストは HEAD の中身（`treeFile` の plain。
   * 構文の色は History の All Files と同じ）、画像は 1 枚の絵、そのほかのバイナリはそう言う（アプリと同じ）
   */
  private async sendTreeFile(path: string): Promise<void> {
    const repo = this.repo;
    const client = repo && (await daemonFor(repo.root));
    if (!repo || !client) return;
    const head = repo.current.status?.branch.oid;
    this.treeFile = { path, head };
    const request = ++this.diffRequest;
    const send = (view: FileView) => {
      if (request === this.diffRequest && this.treeFile?.path === path && repo === this.repo) this.post({ type: 'wcTreeFile', path, view });
    };
    try {
      if (!head) {
        send({ kind: 'error', message: `${path} isn’t in HEAD` });
        return;
      }
      // partial clone で中身が手元になければ、取りに行かずにそう言う
      const missing = (await client.call({ op: 'run', command: { op: 'fileContentsMissing', oid: head, path } }).catch(() => undefined))?.json;
      const absent = missing?.['ok'] === true && ((missing['info'] as { missing?: string[] } | undefined)?.missing?.length ?? 0) > 0;
      if (IMAGE_PATH.test(path)) {
        // 変えていないので、作業ツリーのファイルは HEAD と同じ（なければ HEAD から。sparse checkout で外したもの）
        let data: Buffer | undefined = await readFile(join(repo.root, path)).catch(() => undefined);
        if (!data && !absent) data = (await repo.backend.object(`HEAD:${path}`))?.data;
        if (!data) {
          send({ kind: 'error', message: absent ? 'This file’s contents aren’t here yet.' : `Can’t read ${path}` });
          return;
        }
        if (data.length > MAX_IMAGE_BYTES) throw new Error(`The image is larger than ${MAX_IMAGE_BYTES / 1024 / 1024} MB`);
        send({ kind: 'image', image: { url: `data:${imageType(path)};base64,${data.toString('base64')}`, bytes: data.length } });
        return;
      }
      if (absent) {
        send({ kind: 'error', message: 'This file’s contents aren’t here yet.' });
        return;
      }
      const reply = await client.call({ op: 'treeFile', oid: head, path, plain: true });
      if (reply.json['binary'] === true) {
        const bytes = (await stat(join(repo.root, path)).catch(() => undefined))?.size ?? 0;
        send({ kind: 'binary', bytes });
        return;
      }
      const texts = readRowsOf(reply).map((r) => r.text);
      const colored = await client.call({ op: 'textSyntax', path, text: texts.join('\n') }).catch(() => undefined);
      const syntax = colored ? textSyntaxByLine(colored, texts) : undefined;
      const view: FileView & { kind: 'text' } = { kind: 'text', lines: texts.map((text, i) => (syntax?.[i]?.length ? { text, syntax: syntax[i] } : { text })) };
      // Markdown・SVG・VectorDrawable は History の「すべてのファイル」と同じプレビューも（中身・絵は作業ツリーから。
      // 変えていないので HEAD と同じ）
      if (previewKindOf(path)) {
        const data = await worktreeFile(client, repo, head, path);
        if (data) {
          const helper = lazyRender(worktreeFiles(client, repo, head));
          try {
            await addPictures(view, {
              client,
              repo,
              path,
              data,
              markdownAt: head,
              render: helper.render,
              colors: this.colors?.colors,
              settings: await pictureSettings(repo.root, this.colors?.timeZone),
              readImage: (target) => worktreeFile(client, repo, head, target),
            });
          } finally {
            helper.close();
          }
        }
      }
      send(view);
    } catch (err) {
      send({ kind: 'error', message: failureCause(err instanceof Error ? err.message : String(err)) });
    }
  }

  /** mode の差分の、path の隙間の開き方 */
  private gapsOf(mode: 'unstaged' | 'staged' | 'combined', path: string): GapOpen[] {
    if (!this.repo) return [];
    return openGaps.get(gapKey(this.repo.root, mode === 'combined' ? 'all' : mode, path)) ?? [];
  }

  /** 差分の右クリックの項目（package.json の webview/context）。選んだ行や hunk は Webview が知っているので、頼み返す */
  diffAction(action: DiffMenuAction, at: { gap?: number; hunk?: number; line?: string }): void {
    this.post({ type: 'wcDiffAction', action, ...at });
  }

  /** 設定 Files to open together を変えた: 並べていれば、その数で読み直す */
  filesToOpenTogetherChanged(): void {
    if (this.stack) this.schedule();
  }

  /** 行の Stage の形を設定で変えた */
  lineStagingChanged(): void {
    this.post({ type: 'wcLineStaging', lineStaging: lineStaging() });
  }

  private async loadDiff(change: Change): Promise<ComputedDiff> {
    const repo = this.repo!;
    const object = async (rev: string) => (await repo.backend.object(rev))?.data;
    switch (change.group) {
      case 'conflicts':
        // コンフリクトはマージエディタで解決する。差分は出さない
        return computeDiff(change.path, undefined, undefined);
      case 'unstaged': {
        const old = change.letter === 'U' ? undefined : await object(`:${change.path}`);
        // git に入れる形（改行の変換をかけたもの）で index と比べる
        const now = change.letter === 'D' ? undefined : await repo.backend.worktreeFile(change.path, old);
        const computed = computeDiff(change.path, old, now);
        if (change.letter !== 'D') {
          computed.diff.lineEndings = await repo.backend.lineEndings(change.path, old ?? Buffer.alloc(0));
        }
        return computed;
      }
      case 'staged': {
        const old = change.letter === 'A' ? undefined : await object(`HEAD:${change.origPath ?? change.path}`);
        const now = change.letter === 'D' ? undefined : await object(`:${change.path}`);
        return computeDiff(change.path, old, now);
      }
    }
  }

  async handle(message: WorkingCopyWebviewMessage): Promise<void> {
    if (message.type === 'wcLayout') {
      await setFileLayout(message.layout);
      return;
    }
    if (message.type === 'wcColors') {
      // テーマが変わったら、色で描いた絵（図・数式・VectorDrawable）を描き直す
      const changed = this.colors !== undefined && JSON.stringify(this.colors) !== JSON.stringify({ colors: message.colors, timeZone: message.timeZone });
      this.colors = { colors: message.colors, ...(message.timeZone ? { timeZone: message.timeZone } : {}) };
      const shown = this.treeFile?.path ?? this.selected?.path;
      if (changed && !this.stack && shown && previewKindOf(shown)) {
        if (this.allFiles && this.treeFile) await this.sendTreeFile(this.treeFile.path).catch(showError);
        else await this.sendDiff().catch(showError);
      }
      return;
    }
    if (message.type === 'wcLook') {
      const { type: _, ...patch } = message;
      const before = workingCopyLook().sections;
      await setWorkingCopyLook(patch);
      // 節に分けたら、節ごとの行数を読む
      if (patch.sections && !before && this.repo) await this.sendSplitStats(this.repo).catch(() => undefined);
      return;
    }
    const repo = this.repo;
    if (!repo) {
      // コミットを頼まれていれば、Webview がコミット中のままにならないよう知らせる
      if (message.type === 'wcCommit') this.post({ type: 'wcCommitting', committing: false });
      return;
    }
    if (message.type === 'wcDraft') {
      await setCommitDraft(repo.root, { summary: message.summary, body: message.body });
      return;
    }
    if (message.type === 'wcShowFolders') {
      await vscode.commands.executeCommand('amonhen.showRepositorySettings');
      return;
    }
    if (message.type === 'wcPickRecent') {
      const seen = new Set<string>();
      const items = this.recent.flatMap((c) => {
        if (seen.has(c.message)) return [];
        seen.add(c.message);
        const [subject = '', ...rest] = c.message.split('\n');
        return [{ label: subject.slice(0, 80), detail: rest.join(' ').trim() || undefined, message: c.message }];
      });
      const picked = await vscode.window.showQuickPick(items, { placeHolder: 'Insert the message of a recent commit' });
      if (picked) this.post({ type: 'wcUseMessage', message: picked.message });
      return;
    }
    if (message.type === 'wcPickInsert') {
      await this.pickInsert(repo);
      return;
    }
    const find = (group: ChangeGroup, path: string) => this.files.find((f) => f.group === group && f.path === path);
    switch (message.type) {
      case 'wcContent':
        this.allFiles = message.allFiles;
        // Webview を作り直した後でも、出しているボタンと同じ側で読む
        if (message.allFiles) this.treeSide = message.side;
        // 並べた差分・開いていたファイルはやめる（Webview が選び直す。変更の一覧に戻ったら、そこで選んでいたもの）
        this.stack = undefined;
        this.treeFile = undefined;
        if (!message.allFiles) this.diffRequest++;
        break;
      case 'wcTreePaths':
        await this.sendTreePaths().catch((err) =>
          this.post({ type: 'wcTreePaths', head: repo.current.status?.branch.oid, entries: [], error: failureCause(String(err)) }),
        );
        break;
      case 'wcTreeEntries':
        await this.sendTreeEntries(message.path).catch((err) =>
          this.post({ type: 'wcTreeEntries', head: repo.current.status?.branch.oid, path: message.path, entries: [], error: failureCause(String(err)) }),
        );
        break;
      case 'wcTreeOpen': {
        this.allFiles = true;
        this.stack = undefined;
        const change = this.allFilesChange(message.path);
        if (change) {
          this.treeFile = undefined;
          this.selected = { group: change.group, path: change.path };
          await this.sendDiff();
        } else {
          this.selected = undefined;
          await this.sendTreeFile(message.path);
        }
        break;
      }
      case 'wcSelect':
        this.selected = { group: message.group, path: message.path };
        this.stack = undefined;
        if (message.side) this.side = message.side;
        await this.sendDiff();
        break;
      case 'wcSelectFiles':
        this.selected = { group: message.group, path: message.path };
        // エンジンがなければ並べない（押した行の差分だけ）
        this.stack = message.paths.length >= 2 && (await daemonFor(repo.root)) ? message.paths : undefined;
        if (message.side) this.side = message.side;
        await this.sendDiff();
        break;
      case 'wcSide':
        if (message.side !== this.effectiveSide()) {
          if (this.allFiles) this.treeSide = message.side;
          else this.side = message.side;
          await this.sendDiff();
        }
        break;
      case 'wcGaps': {
        const key = gapKey(repo.root, message.side, message.path);
        if (message.open.length > 0) openGaps.set(key, message.open);
        else openGaps.delete(key);
        const shown = this.stack ? this.stack.includes(message.path) : this.selected?.path === message.path;
        if (shown && message.side === this.side) await this.sendDiff();
        break;
      }
      case 'wcStageFiles': {
        const changes = message.files.flatMap((f) => find(f.group, f.path) ?? []);
        await stageChanges(repo, changes, message.op);
        break;
      }
      case 'wcStageLines': {
        if (this.whitespace !== 'exact') break;
        const change = find(message.group, message.path);
        if (change) {
          await this.stageLines(repo, change, message.version, message.lines, message.stage ?? true, message.combined === true).catch(showError);
        }
        break;
      }
      case 'wcLineParts':
        if (this.whitespace !== 'exact') break;
        await this.lineParts(repo, message.op, message.parts).catch((err) => showError(err, message.op === 'discard' ? { op: 'discard' } : {}));
        break;
      case 'wcDiscardFiles': {
        const changes = message.paths.flatMap((p) => find('unstaged', p) ?? []);
        if (changes.length === 0) break;
        const target = changes.length === 1 ? changes[0]!.path : `${changes.length} files`;
        // untracked のファイルは消す（アプリと同じく Delete と言う。消す前の中身を記録するので Undo で戻せる）
        const untracked = changes.every((c) => c.letter === 'U');
        const choice = await vscode.window.showWarningMessage(
          untracked ? `Delete ${target}?` : `Discard the changes to ${target}?`,
          {
            modal: true,
            detail: untracked
              ? `${changes.length === 1 ? 'It’s' : 'They’re'} untracked. You can undo this.`
              : 'The unstaged changes are discarded. You can undo this.',
          },
          untracked ? 'Delete' : 'Discard',
        );
        if (choice !== (untracked ? 'Delete' : 'Discard')) break;
        await this.discard(repo, () => discardFiles(repo.backend, repo.undo, changes));
        break;
      }
      case 'wcDiscardLines': {
        if (this.whitespace !== 'exact') break;
        const change = find('unstaged', message.path);
        if (!change) break;
        const daemon = await this.daemonDiff(change, message.combined ? 'combined' : 'unstaged');
        if (daemon) {
          if (daemon.diff.version !== message.version) {
            vscode.window.setStatusBarMessage('The file changed, so the diff was updated. Select the lines again.', 4000);
            await this.sendDiff();
            break;
          }
          const client = (await daemonFor(repo.root))!;
          await this.discard(repo, async () => {
            await client.call({ op: 'discardRows', diff: daemon.handle, rows: selectedRows(daemon.rows, message.lines) });
          });
          break;
        }
        const fresh = await this.loadDiff(change);
        if (fresh.diff.version !== message.version) {
          this.post({ type: 'wcDiff', group: change.group, diff: fresh.diff });
          vscode.window.setStatusBarMessage('The file changed, so the diff was updated. Select the lines again.', 4000);
          break;
        }
        await this.discard(repo, () => discardLines(repo.backend, repo.undo, change.path, fresh, message.lines));
        break;
      }
      case 'wcCommit':
        await this.commit(repo, message.message, message.amend, message.push === true);
        break;
      case 'wcCommitMenu':
        await this.commitMenu(repo, message.canCommit, message.message, message.amend);
        break;
      case 'wcCommitRefused':
        void vscode.window.showWarningMessage(`Can’t commit: ${message.reason}`);
        break;
      case 'wcWhitespace':
        if (message.whitespace !== this.whitespace) {
          this.whitespace = message.whitespace;
          await this.sendDiff();
        }
        break;
      case 'wcOpenFile':
        await vscode.commands.executeCommand('vscode.open', vscode.Uri.file(join(repo.root, message.path)), {
          viewColumn: vscode.ViewColumn.Beside,
        });
        break;
      case 'wcResolve': {
        const change = find('conflicts', message.path);
        if (!change) break;
        if (message.action === 'merge') {
          await openConflict(repo.root, change, repo.current.sequence);
        } else {
          await acceptConflicts(repo, [change], message.action);
        }
        break;
      }
    }
  }

  /**
   * 破棄する。破棄した内容は Undo で戻せる。ファイルごとのときは呼ぶ前に確かめ、選んだ行・hunk はアプリと同じく
   * 確かめない（選んで押すので。Undo で戻せる）
   */
  private async discard(repo: Repository, run: () => Promise<void>): Promise<void> {
    try {
      await run();
    } catch (err) {
      showError(err, { op: 'discard' });
    } finally {
      await repo.refresh();
    }
  }

  private async stageLines(
    repo: Repository,
    change: Change,
    version: string,
    lines: Extract<WorkingCopyWebviewMessage, { type: 'wcStageLines' }>['lines'],
    stage = true,
    combined = false,
  ): Promise<void> {
    const daemon = await this.daemonDiff(change, combined ? 'combined' : change.group === 'staged' ? 'staged' : 'unstaged');
    if (daemon) {
      return this.stageLinesThroughDaemon(repo, change, version, lines, daemon, stage);
    }
    // 表示している差分と今の内容が違えば、選んだ行がずれるので当てない
    const fresh = await this.loadDiff(change);
    if (fresh.diff.version !== version) {
      this.post({ type: 'wcDiff', group: change.group, diff: fresh.diff });
      vscode.window.setStatusBarMessage('The file changed, so the diff was updated. Select the lines again.', 4000);
      return;
    }
    const op = change.group === 'staged' ? 'unstage' : 'stage';
    const next = applyDiffSelection(fresh, op, lines);
    const current = (op === 'stage' ? fresh.oldLines : fresh.newLines).join('');
    if (next === current) {
      return;
    }
    try {
      // 中身が空になったら、index のエントリごと戻す（削除の stage、新規ファイルの unstage）
      const otherSideMissing = op === 'stage' ? change.letter === 'D' : change.letter === 'A';
      if (next === '' && otherSideMissing) {
        await (op === 'stage' ? repo.backend.stage([change.path]) : repo.backend.unstage([change.path]));
      } else {
        const mode = await indexMode(repo, change.path, join(repo.root, change.path));
        await repo.backend.writeIndex(change.path, mode, Buffer.from(next, 'latin1'));
      }
    } finally {
      await repo.refresh();
    }
  }

  /** 共有の daemon で、選んだ行を stage（staged の差分なら unstage）する */
  private async stageLinesThroughDaemon(
    repo: Repository,
    change: Change,
    version: string,
    lines: Extract<WorkingCopyWebviewMessage, { type: 'wcStageLines' }>['lines'],
    fresh: DaemonDiff,
    stage: boolean,
  ): Promise<void> {
    if (fresh.diff.version !== version) {
      vscode.window.setStatusBarMessage('The file changed, so the diff was updated. Select the lines again.', 4000);
      await this.sendDiff();
      return;
    }
    const rows = selectedRows(fresh.rows, lines);
    if (rows.length === 0) {
      return;
    }
    const client = (await daemonFor(repo.root))!;
    try {
      await stageRowsOf(client, change, fresh, rows, stage);
    } finally {
      await repo.refresh();
    }
  }

  /**
   * 並べた差分で選んだ行を、ファイルごとにそのファイルの差分で stage・unstage・破棄する（アプリと同じ）。先に
   * すべてのファイルを読み直し、どれかの版が見せた差分と違えば、どれも当てずに読み直した差分を送る。当てた後に
   * 1 回だけ読み直す
   */
  private async lineParts(repo: Repository, op: 'stage' | 'discard', parts: LinePart[]): Promise<void> {
    // 並べた差分はエンジンがあるときだけ
    const client = await daemonFor(repo.root);
    if (!client) return;
    const ready: { change: Change; fresh: DaemonDiff; rows: number[]; stage: boolean }[] = [];
    for (const part of parts) {
      const change = this.files.find((f) => f.group === (op === 'discard' ? 'unstaged' : part.group) && f.path === part.path);
      if (!change) continue;
      const mode = part.combined ? 'combined' : op === 'discard' || change.group !== 'staged' ? 'unstaged' : 'staged';
      const fresh = await this.daemonDiff(change, mode);
      if (!fresh) return;
      if (fresh.diff.version !== part.version) {
        vscode.window.setStatusBarMessage('The file changed, so the diff was updated. Select the lines again.', 4000);
        await this.sendDiff();
        return;
      }
      const rows = selectedRows(fresh.rows, part.lines);
      if (rows.length > 0) ready.push({ change, fresh, rows, stage: part.stage ?? true });
    }
    if (ready.length === 0) return;
    if (op === 'discard') {
      await this.discard(repo, async () => {
        for (const { fresh, rows } of ready) await client.call({ op: 'discardRows', diff: fresh.handle, rows });
      });
      return;
    }
    try {
      for (const { change, fresh, rows, stage } of ready) await stageRowsOf(client, change, fresh, rows, stage);
    } finally {
      await repo.refresh();
    }
  }

  dispose(): void {
    clearTimeout(this.timer);
    vscode.Disposable.from(...this.listeners).dispose();
  }
}

/**
 * エンジンで読んだ差分 fresh の rows 行目を stage する（Staged の差分なら unstage、HEAD → 作業ツリーの差分なら
 * stage で入れるか外すか）。読み直しは呼ぶ側で
 */
async function stageRowsOf(
  client: NonNullable<Awaited<ReturnType<typeof daemonFor>>>,
  change: Change,
  fresh: DaemonDiff,
  rows: number[],
  stage: boolean,
): Promise<void> {
  if (fresh.diff.combined) {
    // HEAD → 作業ツリーの差分: 選んだ行を index に入れる・外す（すべて入れれば git add、すべて外せば git reset と同じ）
    await client.call({ op: 'stageRows', diff: fresh.handle, rows, stage });
    return;
  }
  const op = change.group === 'staged' ? 'unstage' : 'stage';
  // すべての行を選んで中身が空になるなら、index のエントリごと戻す（削除の stage、新規ファイルの unstage）
  const otherSideMissing = op === 'stage' ? change.letter === 'D' : change.letter === 'A';
  if (otherSideMissing && rows.length === changedRows(fresh.rows).length) {
    await client.call({ op, paths: [change.path] });
  } else {
    await client.call({ op: 'stageRows', diff: fresh.handle, rows });
  }
}

/** エンジンで読んだ、見る側の差分（group はその側のグループ）か、出さないわけ */
type SideDiff = { group: ChangeGroup; daemon: DaemonDiff } | { note: SideNote };

/** `commit.template` のファイルの中身。相対パスはリポジトリから（git と同じ） */
async function commitTemplate(repo: Repository): Promise<MessageParts | undefined> {
  const path = await repo.backend.config('commit.template');
  if (!path) return undefined;
  const file = templateFilePath(path, repo.root, homedir());
  try {
    return templateMessage(await readFile(file, 'utf8'));
  } catch {
    return undefined;
  }
}
