/// <reference types="mocha" />
/**
 * VSCode を起動して、拡張を実際に動かす結合テスト（`npm run test:e2e`。e2e/run.mjs が一時ディレクトリにリポジトリと
 * エンジンの置き場所を用意し、そのリポジトリを開いた VSCode の拡張ホストで走る）。
 * メインビューの Webview が送るメッセージを拡張ホストに直接入れ、拡張ホストが Webview に送るメッセージと git の様子を
 * 確かめる。テストは上から順に、前のテストの結果を引き継いで進む
 */
import type { FileStat } from '../src/workingCopy/protocol.ts';
import assert from 'node:assert/strict';
import childProcess from 'node:child_process';
import http from 'node:http';
import { appendFileSync, chmodSync, closeSync, cpSync, existsSync, mkdirSync, openSync, readFileSync, readSync, readdirSync, realpathSync, renameSync, rmSync, statSync, writeFileSync as writeFileOnce } from 'node:fs';

/**
 * ファイルを書く。Windows では、書いた直後のファイルをほかのプロセス（Defender の検査など）がメモリに写している
 * 間は、書き直しが UNKNOWN（ERROR_USER_MAPPED_FILE）・EBUSY・EPERM で失敗するので、少し待ってやり直す。
 */
function writeFileSync(...args: Parameters<typeof writeFileOnce>): void {
  for (let attempt = 1; ; attempt++) {
    try {
      writeFileOnce(...args);
      return;
    } catch (e) {
      const code = (e as NodeJS.ErrnoException).code ?? '';
      if (process.platform !== 'win32' || attempt >= 6 || !['UNKNOWN', 'EBUSY', 'EPERM'].includes(code)) {
        throw e;
      }
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 50 * attempt);
    }
  }
}
import { basename, dirname, join, resolve } from 'node:path';
import * as vscode from 'vscode';
import { DaemonClient } from '../src/daemon/client.ts';
import { type EditRow, planSteps } from '../src/history/editPlan.ts';
import type { DiffLine, FileDiff, SelectedLine } from '../src/diff/fileDiff.ts';
import { settingsFile } from '../src/git/choice.ts';
import { samePath } from '../src/git/worktrees.ts';
import type { activate } from '../src/extension.ts';
import type { HostMessage, Sheet, SheetAnswer } from '../src/view/protocol.ts';
import type { Drawing } from '../src/history/drawing.ts';
import { folderChildren, statusOverlay } from '../src/workingCopy/treeFiles.ts';

type Api = Awaited<ReturnType<typeof activate>>;
type Message<T extends HostMessage['type']> = Extract<HostMessage, { type: T }>;

/** 拡張が起動した子プロセス */
interface Spawned {
  args: readonly string[];
  options: childProcess.SpawnOptions;
  child: childProcess.ChildProcess;
}

const FILE = 'crlf.txt';
const ext = vscode.extensions.getExtension<Api>('fukusaka.amonhen')!;
const root = vscode.workspace.workspaceFolders![0]!.uri.fsPath;
const spawned: Spawned[] = [];
const posted: HostMessage[] = [];
/** メインビューに重ねた確認のシート（画面を押さず、sheetAnswer で答える。既定は既定のボタンと、はじめに選んであるもの） */
const sheets: Omit<Sheet, 'id'>[] = [];
const pressDefault = (sheet: Omit<Sheet, 'id'>): SheetAnswer => ({ index: 0, choice: sheet.choice ?? 0 });
type Answerer = (sheet: Omit<Sheet, 'id'>, open?: (item: number) => void) => SheetAnswer | undefined;
let sheetAnswer: Answerer = pressDefault;
/** 拡張が出したエラーの知らせ */
const errors: string[] = [];
let api: Api;

/**
 * テストの git。Windows では、拡張やエンジンの git が `.git/config` を書き換える瞬間に読むと「Permission denied」で
 * 何もしないまま止まる（拡張の `GitExecutor.exec`・エンジンと同じく、少し待ってやり直す）
 */
function git(...args: string[]): string {
  const start = Date.now();
  try {
    for (const wait of [50, 150, 400]) {
      try {
        return childProcess.execFileSync('git', args, { cwd: root, encoding: 'utf8' });
      } catch (e) {
        const text = `${(e as Error).message} ${String((e as { stderr?: unknown }).stderr ?? '')}`;
        if (!text.includes('unknown error occurred while reading the configuration files')) throw e;
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, wait);
      }
    }
    return childProcess.execFileSync('git', args, { cwd: root, encoding: 'utf8' });
  } catch (e) {
    // 試験自身の git が鍵とぶつかったときも、拡張のエラーと同じく様子を添え、時刻を残す（e2e の終わりに、
    // その前後の鍵のファイルの出来事が出る。CI でまれに落ちる件で、鍵を持っていたのが誰かを読むため）
    const text = `${(e as Error).message} ${String((e as { stderr?: unknown }).stderr ?? '')}`;
    if (text.includes('index.lock') || text.includes('could not lock config file')) {
      (e as Error).message += `\n（試験の git ${args[0]} が鍵とぶつかった: ${lockHolders(text)}）`;
    }
    throw e;
  } finally {
    // 同期で待つ間は拡張ホストが止まる。遅かったものを残す（CI の Windows で遅れる件の手がかり）
    const ms = Date.now() - start;
    if (ms >= 1000) console.log(`      遅い git（${ms} ms）: git ${args.join(' ')}`);
  }
}

/**
 * 待つ長さの既定。CI の Windows の runner は同じ操作が run ごとに 2〜3 倍ばらつくので倍にする（.vscode-test.mjs の
 * mocha の timeout も）
 */
const WAIT = process.platform === 'win32' ? 40_000 : 20_000;

/**
 * 行のアイコンの名前: どの FE でも同じ形のアイコン（フォントの `amonhen-<名前>`）ならその名前に色を添えたもの
 * （`signed-green` など）、codicon ならその id。
 */
function iconName(item: vscode.TreeItem): string | undefined {
  const icon = item.iconPath as vscode.ThemeIcon | undefined;
  if (!icon?.id?.startsWith('amonhen-')) return icon?.id;
  const colors: Record<string, string> = {
    'charts.green': 'green',
    'charts.yellow': 'yellow',
    'charts.orange': 'orange',
    'charts.red': 'red',
    'list.warningForeground': 'warning',
  };
  const color = icon.color ? colors[icon.color.id] : undefined;
  return icon.id.slice('amonhen-'.length) + (color ? `-${color}` : '');
}

/** fn が値を返すまで待つ。来なければ、seen（そこまでに来たもの）を添えて失敗する */
async function until<T>(
  what: string,
  fn: () => T | undefined | false | Promise<T | undefined | false>,
  ms = WAIT,
  seen?: () => string,
): Promise<T> {
  const start = Date.now();
  for (;;) {
    const value = await fn();
    if (value) {
      return value;
    }
    if (Date.now() - start > ms) {
      throw new Error(`待っても来ません: ${what}${seen ? `（来たもの: ${seen()}）` : ''}`);
    }
    await new Promise((r) => setTimeout(r, 50));
  }
}

/** 開いているマージエディタのタブ（file で終わる Result のもの。省けばすべて） */
function mergeEditorTabs(file?: string): vscode.Tab[] {
  return vscode.window.tabGroups.all
    .flatMap((g) => g.tabs)
    .filter((t) => {
      // TabInputTextMerge（使っている型定義にはまだない）。base・input1・input2・result を持つ
      const input = t.input as { result?: vscode.Uri; input1?: vscode.Uri } | undefined;
      return !!input?.result && !!input.input1 && (!file || input.result.fsPath.endsWith(file));
    });
}

/** 時間切れのときに添える、直近に出たエラー（操作が失敗した理由） */
const lastErrors = (): string => errors.slice(-3).map((e) => `エラー「${e}」`).join('、') || 'エラーなし';

/** 拡張が出した、エラーでない知らせ（「Nothing to Undo」など）。操作が黙って何もしなかったときの理由 */
const notices: string[] = [];

/**
 * Undo の記録（`<git dir>/amonhen/undo.json`）の様子: 件数と最後の label、保留の記録の有無。読めない・壊れて
 * いるときはそう言う（コアと拡張が同じファイルを読み書きするので、Windows でまれに Undo が空振りする件の手がかり）
 */
function undoLogState(): string {
  const dir = join(git('rev-parse', '--absolute-git-dir').trim(), 'amonhen');
  const pending = existsSync(join(dir, 'undo-pending.json')) ? '、保留の記録あり' : '';
  let text: string;
  try {
    text = readFileSync(join(dir, 'undo.json'), 'utf8');
  } catch (e) {
    return `undo.json を読めません（${(e as NodeJS.ErrnoException).code ?? String(e)}）${pending}`;
  }
  try {
    const entries = JSON.parse(text) as { label?: string }[];
    return `undo.json は ${entries.length} 件、最後は「${entries.at(-1)?.label ?? 'なし'}」${pending}`;
  } catch {
    return `undo.json が壊れています（${text.length} 字: ${JSON.stringify(text.slice(0, 80))}）${pending}`;
  }
}

/** amonhen.undo を実行し、そのときの様子（前後の記録・知らせ・エラー）を返す。assert に添える */
async function undoWithDiagnosis(): Promise<string> {
  const before = undoLogState();
  const noticed = notices.length;
  await vscode.commands.executeCommand('amonhen.undo');
  const said = notices.slice(noticed).map((n) => `知らせ「${n}」`).join('、') || '知らせなし';
  return `Undo の前: ${before}。後: ${undoLogState()}。${said}、${lastErrors()}`;
}

/** since 番目より後に Webview に送られた type のメッセージで、match に合う最初のもの */
function waitPosted<T extends HostMessage['type']>(
  type: T,
  since: number,
  match: (m: Message<T>) => boolean = () => true,
): Promise<Message<T>> {
  return until(
    `${type} のメッセージ`,
    () => posted.slice(since).find((m): m is Message<T> => m.type === type && match(m as Message<T>)),
    undefined,
    () => {
      const kinds = posted.slice(since).map((m) => (m.type === 'rows' ? `rows[${m.start}+${m.rows.length}${m.total === undefined ? '' : `/${m.total}`}]` : m.type));
      // 同じ種類が来ていて合わなかったなら、最後のものの中身を添える（どこが合わないか分かるように）
      const last = posted.slice(since).filter((m) => m.type === type && m.type !== 'rows').at(-1);
      const content = last ? [`最後の ${type}: ${JSON.stringify(last).slice(0, 2000)}`] : [];
      return [kinds.join(', ') || 'なし', ...content, ...errors.slice(-3).map((e) => `エラー「${e}」`)].join('、');
    },
  );
}

/**
 * Webview への頼み（ファイルを選ぶなど）を送り、その答えを待つ。本物の Webview も読み直しのたびに自分で選び直して
 * 頼むので、試験の頼みが後から来た Webview の頼みに替えられることがある（新しい頼みが勝つのが正しいふるまい）。
 * そのときは頼み直す
 */
async function sendAndWait<T extends HostMessage['type']>(
  send: () => Promise<unknown>,
  type: T,
  match: (m: Message<T>) => boolean,
): Promise<Message<T>> {
  for (let attempt = 0; ; attempt++) {
    const at = posted.length;
    await send();
    const last = attempt === 2;
    try {
      return await until(
        `${type} のメッセージ`,
        () => posted.slice(at).find((m): m is Message<T> => m.type === type && match(m as Message<T>)),
        last ? WAIT : WAIT / 4,
        () => posted.slice(at).map((m) => m.type).join(', ') || 'なし',
      );
    } catch (err) {
      if (last) throw err;
    }
  }
}

/**
 * 拡張が spawn・execFile で起動した子プロセスを記録する（呼び出し元が拡張の dist/extension.js のものだけ）。
 * 拡張は child_process の関数を呼ぶたびに引くので、モジュールの関数を差し替えれば拡張の呼び出しも通る
 */
function recordSpawns(): void {
  // Windows ではドライブ文字の大文字小文字が extensionPath とスタックで違うことがあるので、そろえて比べる
  const normalize = (path: string) => path.replaceAll('\\', '/').toLowerCase();
  const own = normalize(join(ext.extensionPath, 'dist', 'extension.js'));
  const cp = childProcess as unknown as Record<string, (...a: unknown[]) => childProcess.ChildProcess>;
  for (const name of ['spawn', 'execFile']) {
    const original = cp[name]!;
    cp[name] = function (this: unknown, ...a: unknown[]) {
      const child = original.apply(this, a);
      if (normalize(new Error().stack ?? '').includes(own)) {
        const args = Array.isArray(a[1]) ? (a[1] as string[]) : [];
        const options = (a.slice(1).find((x) => x && typeof x === 'object' && !Array.isArray(x)) ?? {}) as childProcess.SpawnOptions;
        spawned.push({ args, options, child });
      }
      return child;
    };
  }
}

/** メインビューの確認のシートに、sheetAnswer で答える（拡張が自分でメインビューを開いたときも） */
function answerSheets(panel: NonNullable<ReturnType<Api['panel']>>): void {
  panel.answerSheet ??= (sheet, open) => {
    sheets.push(sheet);
    return sheetAnswer(sheet, open);
  };
}

async function showView(command: 'amonhen.showWorkingCopy' | 'amonhen.showHistory' | 'amonhen.showReflog' | 'amonhen.showDaemon') {
  const start = Date.now();
  await vscode.commands.executeCommand(command);
  const panel = await until('メインビュー', () => api.panel());
  answerSheets(panel);
  // Webview に送るメッセージを記録する（コントローラーは panel.post を呼ぶたびに引く）
  if (!Object.hasOwn(panel, 'post')) {
    const post = panel.post.bind(panel);
    panel.post = (m) => {
      if (posted.length === 0) {
        console.log(`      Webview の準備: ${((Date.now() - start) / 1000).toFixed(1)}s`);
      }
      posted.push(m);
      post(m);
    };
  }
  return panel;
}

/** 拡張が出すエラーの知らせを記録する（待っても来ないときに添える） */
function recordErrors(): void {
  const show = vscode.window.showErrorMessage.bind(vscode.window) as (message: string, ...rest: unknown[]) => Thenable<unknown>;
  (vscode.window as { showErrorMessage: unknown }).showErrorMessage = (message: string, ...rest: unknown[]) => {
    const lock = message.includes('index.lock') || message.includes('could not lock config file');
    errors.push(lock ? `${message}（${lockHolders(message)}）` : message);
    return show(message, ...rest);
  };
  // 尋ねない知らせ（modal でないもの）も記録する。試験が差し替えている間は、差し替えた方が受ける
  for (const name of ['showInformationMessage', 'showWarningMessage'] as const) {
    const original = vscode.window[name].bind(vscode.window) as (message: string, ...rest: unknown[]) => Thenable<unknown>;
    (vscode.window as Record<string, unknown>)[name] = (message: string, ...rest: unknown[]) => {
      if (!(rest[0] as { modal?: boolean } | undefined)?.modal) notices.push(message);
      return original(message, ...rest);
    };
  }
}

/**
 * index か設定の鍵とぶつかったときの、その場の様子（鍵のファイルと、動いている git）。CI でまれに落ちる件で、
 * 鍵を持っていたのが誰かを残す。設定の鍵は git が場所を言わないので、`<ファイル>.lock` をリポジトリから探す
 */
function lockHolders(message: string): string {
  const config = /could not lock config file (\S+?): /.exec(message)?.[1];
  const lock = /'([^']*index\.lock)'/.exec(message)?.[1] ?? (config && resolve(root, `${config}.lock`));
  let file = '鍵のファイルの場所が分かりません';
  if (lock) {
    try {
      const stat = statSync(lock);
      file = `鍵は ${Math.round(Date.now() - stat.mtimeMs)} ms 前から`;
    } catch {
      file = '鍵はもうありません';
    }
  }
  let processes: string;
  try {
    processes =
      process.platform === 'win32'
        ? childProcess.execFileSync('tasklist', ['/v', '/fi', 'imagename eq git.exe'], { encoding: 'utf8' })
        : childProcess
            .execFileSync('ps', ['-axww', '-o', 'pid=,ppid=,etime=,command='], { encoding: 'utf8' })
            .split('\n')
            .filter((line) => /\bgit\b/.test(line) && !/ ps |fsmonitor--daemon/.test(line))
            .join('\n');
  } catch (e) {
    processes = `一覧を取れません: ${e}`;
  }
  const lockLog = process.env['AMONHEN_E2E_LOCK_LOG'];
  if (lockLog) {
    // 前後の鍵のファイルの出来事は、e2e の終わりに出す（e2e/locks-windows.mjs・locks-macos.mjs）
    const code = process.platform === 'win32' ? `（${codeProcesses()}）` : '';
    appendFileSync(lockLog, `${Date.now()} ${message.split('\n', 1)[0]}${code}\n`);
  }
  const later = lockLog ? '。鍵のファイルの記録は e2e の終わりに出す' : '';
  return `${file}。動いている git: ${processes.trim() || 'なし'}。直前の git: ${recentGits()}${later}`;
}

/** VSCode のプロセスと種類（Windows。鍵のファイルの記録は pid と実行ファイルの名前しか言わないので、添える） */
function codeProcesses(): string {
  try {
    return childProcess
      .execFileSync(
        'powershell',
        [
          '-NoProfile',
          '-Command',
          "Get-CimInstance Win32_Process -Filter 'Name = ''Code.exe''' | ForEach-Object { '{0} {1}' -f $_.ProcessId, $(if ($_.CommandLine -match '--utility-sub-type=(\\S+)' -or $_.CommandLine -match '--type=(\\S+)') { $Matches[1] } else { 'main' }) }",
        ],
        { encoding: 'utf8' },
      )
      .trim()
      .split(/\r?\n/)
      .join(', ');
  } catch (e) {
    return `VSCode のプロセスを取れません: ${e}`;
  }
}

/**
 * 直前の 3 秒に動いていた git（trace2 の記録から）。引数と、始まり・終わりが今の何 ms 前か、失敗したものは終わりの
 * コード（鍵を取れずに落ちたのがどれかを見分ける）。index に書かないと決めてあるもの（`GIT_OPTIONAL_LOCKS=0`）は
 * 鍵を取らないので、直前の 300 ms のものを除いて数だけ言う
 */
function recentGits(): string {
  const trace = process.env['GIT_TRACE2_EVENT'];
  if (!trace) {
    return '記録していません';
  }
  const now = Date.now();
  type Run = { argv?: string[]; start?: number; end?: number; locks?: string; code?: number };
  const runs = new Map<string, Run>();
  try {
    // 終わりのほうだけ読む（全体は数 MB になる）
    const size = statSync(trace).size;
    const length = Math.min(size, 4 << 20);
    const buffer = Buffer.alloc(length);
    const fd = openSync(trace, 'r');
    try {
      readSync(fd, buffer, 0, length, size - length);
    } finally {
      closeSync(fd);
    }
    for (const line of buffer.toString('utf8').split('\n')) {
      let e: {
        event?: string;
        sid?: string;
        time?: string;
        argv?: string[];
        param?: string;
        value?: string;
        code?: number;
      };
      try {
        e = JSON.parse(line);
      } catch {
        continue;
      }
      if (!e.sid) {
        continue;
      }
      const run = runs.get(e.sid) ?? {};
      runs.set(e.sid, run);
      const at = e.time ? Date.parse(e.time) : undefined;
      if (e.event === 'start') {
        run.argv = e.argv;
        run.start = at;
      } else if (e.event === 'atexit') {
        run.end = at;
        run.code = e.code;
      } else if (e.event === 'def_param' && e.param === 'GIT_OPTIONAL_LOCKS') {
        run.locks = e.value;
      }
    }
  } catch (e) {
    return `記録を読めません: ${e}`;
  }
  const recent = [...runs.values()].filter((r) => r.argv && r.start !== undefined && (r.end ?? now) >= now - 3000);
  const reading = (r: Run) => r.locks === '0' || r.argv!.includes('--no-optional-locks');
  // 直前の 300 ms に動いていたものは、鍵を取らないはずのものも出す（それより前は数だけ）。鍵を取るものがどれも
  // 持ち主でなかったときに、残りを見るため
  const near = (r: Run) => (r.end ?? now) >= now - 300;
  const lines = recent
    .filter((r) => !reading(r) || near(r))
    .sort((a, b) => a.start! - b.start!)
    .map((r) => {
      const failed = r.code ? ` → 終わりのコード ${r.code}` : '';
      const mark = reading(r) ? '（任意の鍵なし）' : '';
      return `[${r.start! - now}〜${r.end === undefined ? '動作中' : r.end - now} ms] ${r.argv!.join(' ')}${mark}${failed}`;
    });
  return `${lines.join(' / ') || 'なし'}（ほかに鍵を取らないもの ${recent.length - lines.length}）`;
}

/** daemon の様子（`amonhen daemon status --json`）。動いていなければ undefined */
function daemonStatus(): { pid: number; connections: number; repos: { path: string }[] } | undefined {
  const engine = process.env['AMONHEN_E2E_ENGINE']!;
  try {
    return JSON.parse(childProcess.execFileSync(engine, ['daemon', 'status', '--json'], { encoding: 'utf8' }));
  } catch {
    return undefined;
  }
}

/**
 * CRLF のファイルの 1 行を変え、Working Copy で行単位の stage・unstage、行の破棄と Undo、コミットと Undo をする。
 * どれも、変えた 1 行だけが変わったものとして扱われることを確かめる
 */
async function workingCopyFlow(label: string): Promise<void> {
  const panel = await showView('amonhen.showWorkingCopy');
  const wc = panel.workingCopy;
  const path = join(root, FILE);
  const before = readFileSync(path, 'latin1');
  // 3 行目（前の流れでコミットした内容）を書き換える
  const old = before.split('\r\n')[2]!;
  assert.ok(old.startsWith('three') && !old.includes('\n'), '作業中のファイルは CRLF');
  const changed = before.replace(`${old}\r\n`, `three ${label}\r\n`);
  writeFileSync(path, changed, 'latin1');
  // ファイル一覧の見せ方は覚えて、次に送る一覧で返す
  await wc.handle({ type: 'wcLayout', layout: 'tree' });
  const mark = posted.length;
  await vscode.commands.executeCommand('amonhen.refresh');
  await waitPosted('wcFiles', mark, (m) => m.layout === 'tree' && m.files.some((f) => f.group === 'unstaged' && f.path === FILE));
  await wc.handle({ type: 'wcLayout', layout: 'list' });

  /**
   * 差分を選び、変わった行が 1 行の書き換えだけであることを確かめて、その行を返す。節の行を選んだときと同じく、
   * 見る側をその節にそろえる（エンジンがなければ見る側はなく、節の側を出す）
   */
  const select = async (group: 'unstaged' | 'staged') => {
    const at = posted.length;
    await wc.handle({ type: 'wcSelect', group, path: FILE, side: group });
    const { diff } = await waitPosted('wcDiff', at, (m) => m.group === group && m.diff?.path === FILE);
    const lines = diff!.hunks.flatMap((h) => h.lines).filter((l) => l.kind !== ' ');
    assert.deepEqual(
      lines.map((l) => [l.kind, l.text]),
      [
        ['-', old],
        ['+', `three ${label}`],
      ],
      '変えた 1 行だけが差分になる（改行の違いで全体が書き換えに見えない）',
    );
    const selected = lines.map((l): SelectedLine => (l.kind === '-' ? { kind: '-', old: l.old! } : { kind: '+', new: l.new! }));
    // エンジンがあっても、見る側が Unstaged・Staged ならその側の差分（All は workingSidesFlow）
    assert.equal(diff!.combined, undefined, 'その側の差分');
    return { group, path: FILE, version: diff!.version, lines: selected };
  };
  const numstat = (...args: string[]) => git('diff', '--numstat', ...args).trim();
  const one = `1\t1\t${FILE}`;

  // 行単位の stage と unstage
  await wc.handle({ type: 'wcStageLines', ...(await select('unstaged')) });
  await until('stage', () => numstat('--cached') === one && numstat() === '');
  // 1 つの差分では、外すことを stage: false で頼む（git 実行層では見ない）
  await wc.handle({ type: 'wcStageLines', ...(await select('staged')), stage: false });
  await until('unstage', () => numstat('--cached') === '' && numstat() === one);

  // 行の破棄（アプリと同じく確かめない。Undo で戻せる）と、その Undo
  const { version, lines } = await select('unstaged');
  let asked = false;
  const showWarningMessage = async () => {
    asked = true;
    return undefined;
  };
  await withWindow({ showWarningMessage }, () =>
    wc.handle({ type: 'wcDiscardLines', path: FILE, version, lines }),
  );
  assert.equal(asked, false, '行の破棄は確かめない');
  await until('行の破棄', () => git('status', '--porcelain').trim() === '');
  assert.equal(readFileSync(path, 'latin1'), before, '破棄したら元の内容（CRLF のまま）');
  await vscode.commands.executeCommand('amonhen.undo');
  await until('破棄の Undo', () => readFileSync(path, 'latin1') === changed);

  // stage してコミットし、Undo で stage した状態に戻してから、もう一度コミットする
  await wc.handle({ type: 'wcStageLines', ...(await select('unstaged')) });
  await until('stage', () => numstat('--cached') === one);
  const head = git('rev-parse', 'HEAD').trim();
  const commit = async () => {
    const at = posted.length;
    await wc.handle({ type: 'wcCommit', message: `change three (${label})`, amend: false });
    await waitPosted('wcCommitted', at);
    // コミットしている間は Commit を押せない（始めたことと終えたことを Webview に知らせる）
    const committing = posted.slice(at).flatMap((m) => (m.type === 'wcCommitting' ? [m.committing] : []));
    assert.deepEqual(committing, [true, false]);
    assert.equal(git('log', '-1', '--format=%s').trim(), `change three (${label})`);
    assert.equal(git('rev-parse', 'HEAD~').trim(), head);
    assert.equal(git('status', '--porcelain').trim(), '');
  };
  await commit();
  await vscode.commands.executeCommand('amonhen.undo');
  await until('コミットの Undo', () => git('rev-parse', 'HEAD').trim() === head && numstat('--cached') === one);
  await commit();
  assert.ok(!git('show', `HEAD:${FILE}`).includes('\r'), 'コミットした内容は LF');
  assert.equal(readFileSync(path, 'latin1'), changed, '作業中のファイルは CRLF のまま');
}

/**
 * `.mailmap` を置くと、History の行と詳細が mailmap の名前になり（詳細には記録されたものも付く）、`log.mailmap` を
 * false にすると記録のままに戻る。`mailmap.file` も、その中身を書き換えたときも同じ。どれも開いたまま、知らせ
 * （ここでは amonhen.refresh）で読み直す
 */
async function mailmapFlow(): Promise<void> {
  const panel = await showView('amonhen.showHistory');
  const mailmap = join(root, '.mailmap');
  const shared = join(dirname(root), 'shared-mailmap');
  const show = async (author: string) => {
    const mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    const rows = await waitPosted('rows', mark, (m) => m.rows.some((r) => r.subject === 'first' && r.author === author));
    const first = rows.rows.find((r) => r.subject === 'first')!;
    await panel.history.handle({ type: 'select', oid: first.oid });
    return (await waitPosted('details', mark, (m) => m.details.oid === first.oid)).details;
  };
  writeFileSync(mailmap, 'Ann Example <ann@example.com> <a@example.com>\n');
  try {
    const mapped = await show('Ann Example');
    assert.deepEqual([mapped.author.name, mapped.author.email], ['Ann Example', 'ann@example.com']);
    assert.deepEqual(mapped.recordedAuthor, { name: 'a', email: 'a@example.com' });
    git('config', 'log.mailmap', 'false');
    const recorded = await show('a');
    assert.deepEqual([recorded.author.name, recorded.author.email], ['a', 'a@example.com']);
    assert.equal(recorded.recordedAuthor, undefined);
    git('config', '--unset', 'log.mailmap');
    rmSync(mailmap);
    writeFileSync(shared, 'Carol Example <a@example.com>\n');
    git('config', 'mailmap.file', shared);
    assert.equal((await show('Carol Example')).author.name, 'Carol Example');
    // 設定はそのままで、ファイルの中身だけを変える
    writeFileSync(shared, 'Dave Example <a@example.com>\n');
    assert.equal((await show('Dave Example')).author.name, 'Dave Example');
  } finally {
    // 途中で消したものもあるので、あれば消す（ない設定を消すと git は失敗する）
    for (const key of ['log.mailmap', 'mailmap.file']) {
      try {
        git('config', '--unset', key);
      } catch {
        // なかった
      }
    }
    rmSync(mailmap, { force: true });
    rmSync(shared, { force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * ブランチを書き換えると（ここでは update-ref で）、そのブランチの右クリックの Compare with Previous Version が、
 * 書き換える前の版と比べた Range Diff のページを開き、サイドバーに Range Diff の行が出る。上の欄の範囲で比べ直せ、
 * 閉じると行が消える。range-diff を動かすのは、daemon を使うならコア、使わなければ拡張の git
 */
async function rangeDiffFlow(path: 'daemon' | 'git'): Promise<void> {
  const branch = `range-diff-${path}`;
  const tree = git('rev-parse', 'HEAD^{tree}').trim();
  const make = (parent: string, message: string) => git('commit-tree', tree, '-p', parent, '-m', message).trim();
  const head = git('rev-parse', 'HEAD').trim();
  const one = make(head, 'one');
  const two = make(one, 'two');
  git('branch', branch, two);
  git('update-ref', '-m', 'rewrite', `refs/heads/${branch}`, make(head, 'one, reworded'));
  const rangeDiffRow = () => api.sidebar.getChildren().some((n) => n.kind === 'view' && n.view === 'rangeDiff');
  const panel = await showView('amonhen.showHistory');
  const mark = spawned.length;
  try {
    let at = posted.length;
    const target = { kind: 'branch', remote: false, ref: { name: `refs/heads/${branch}` } };
    await vscode.commands.executeCommand('amonhen.compareWithPrevious', target);
    const result = await waitPosted('rangeDiff', at, (m) => m.pairs !== null);
    assert.equal(result.error, undefined);
    assert.equal(result.summary, `${branch}@{1} → ${branch} · rewrite`);
    assert.ok(result.ranges.length > 0);
    // 中身のないコミットなので、どれとどれが組になるかは決まらない。two は消えたものになる
    const removed = result.pairs!.find((p) => p.subject === 'two');
    assert.deepEqual([removed?.status, removed?.old?.oid, removed?.new], ['removed', two, null], JSON.stringify(result.pairs));
    assert.ok(rangeDiffRow(), 'サイドバーに Range Diff の行');
    assert.equal(
      spawned.slice(mark).some((s) => s.args.includes('range-diff')),
      path === 'git',
      path === 'git' ? '拡張が git range-diff を動かす' : 'range-diff はコアがする',
    );

    // 上の欄の範囲で比べ直す（ここでは書き換える前の版どうし: どれも同じ）
    at = posted.length;
    await panel.rangeDiff.handle({ type: 'rangeDiffCompare', ranges: [`${head}..${two}`, `${head}..${two}`] });
    const again = await waitPosted('rangeDiff', at, (m) => m.pairs !== null);
    assert.deepEqual(again.pairs!.map((p) => [p.status, p.subject]), [['same', 'one'], ['same', 'two']]);

    // 開き直すと、今の結果を送り直す
    at = posted.length;
    await panel.rangeDiff.handle({ type: 'rangeDiffLoad' });
    assert.equal((await waitPosted('rangeDiff', at)).pairs?.length, 2);

    // 閉じると History に戻り、サイドバーの行が消える
    at = posted.length;
    await panel.rangeDiff.handle({ type: 'rangeDiffClose' });
    await waitPosted('show', at, (m) => m.view === 'history');
    await until('Range Diff の行が消える', () => !rangeDiffRow() || undefined);
  } finally {
    await panel.rangeDiff.handle({ type: 'rangeDiffClose' });
    git('branch', '-D', branch);
  }
}

/**
 * サイドバーのタグに、リモートでの様子（fetch で読む）と署名の印が出て、右クリックで origin への push・置き換え・
 * 削除と手元の削除（Undo で戻る）ができる。リモートは追加・名前の変更・URL の変更・prune・削除ができる。
 * どれもコアの命令（daemon だけ）
 */
async function tagsAndRemotesFlow(): Promise<void> {
  const repo = api.manager.current!;
  const sidebar = api.sidebar;
  const origin = git('remote', 'get-url', 'origin').trim();
  const inOrigin = (...args: string[]) => childProcess.execFileSync('git', args, { cwd: origin, encoding: 'utf8' });
  // Tags の節はタグがあるときだけ出る
  const tagsSection = () => sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'tags');
  await repo.want('tags');
  const tagItem = (name: string) => {
    const section = tagsSection();
    const node = section && sidebar.getChildren(section).find((n) => n.kind === 'tag' && n.ref.name === `refs/tags/${name}`);
    return node && { node, item: sidebar.getTreeItem(node) };
  };
  const tagIs = (name: string, what: string, fn: (item: vscode.TreeItem) => boolean) =>
    until(
      `${name} が ${what}`,
      () => {
        const found = tagItem(name);
        return found && fn(found.item) && found;
      },
      undefined,
      () => {
        const item = tagItem(name)?.item;
        return `${item?.contextValue}「${String(item?.description)}」${errors.slice(-2).join('、')}`;
      },
    );
  // Fetch は確かめてから（リモートが 1 つなら確認、いくつもならすべて）
  const fetch = () =>
    withWindow(
      {
        showInformationMessage: async (_m: string, ...rest: unknown[]) => (rest.includes('Fetch') ? 'Fetch' : undefined),
        showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items[0],
      },
      async () => vscode.commands.executeCommand('amonhen.fetch'),
    );
  const tag = 'e2e-tag';
  const several = ['e2e-many-a', 'e2e-many-b'];
  const remote = 'e2e-mirror';
  try {
    // まだ origin にないタグは「どのリモートにもない」。Push で origin に置く
    git('tag', tag);
    await fetch();
    let found = await tagIs(tag, 'どのリモートにもない', (i) => String(i.description).startsWith('not on any remote'));
    assert.match(String(found.item.contextValue), /;push/);
    assert.doesNotMatch(String(found.item.contextValue), /;onRemote/);
    // リモートと話すので先に聞く（アプリと同じ）
    let pushAsked = '';
    await withWindow(
      {
        showWarningMessage: async (message: string) => {
          pushAsked = message;
          return 'Push';
        },
      },
      async () => vscode.commands.executeCommand('amonhen.tag.push', found.node),
    );
    assert.equal(pushAsked, `Push ${tag} to origin?`);
    assert.equal(inOrigin('rev-parse', tag).trim(), git('rev-parse', tag).trim());
    found = await tagIs(tag, 'origin にある', (i) => /;onRemote/.test(String(i.contextValue)));
    assert.doesNotMatch(String(found.item.contextValue), /;push/);
    assert.equal(found.item.description, git('log', '-1', '--format=%s', tag).trim());

    // origin で同じ名前の別のタグにすると、fetch の後に「違う」と出る。Replace で手元のものに置き換える
    inOrigin('tag', '-f', tag, `${tag}~1`);
    await fetch();
    found = await tagIs(tag, 'origin で違う', (i) => String(i.description).startsWith('different on origin'));
    assert.match(String(found.item.contextValue), /;replace/);
    await withWindow({ showWarningMessage: async () => 'Replace' }, async () =>
      vscode.commands.executeCommand('amonhen.tag.replace', found.node),
    );
    assert.equal(inOrigin('rev-parse', tag).trim(), git('rev-parse', tag).trim());

    // origin から消す。手元のものは残る
    found = await tagIs(tag, '置き換わる', (i) => !String(i.description).startsWith('different'));
    await withWindow({ showWarningMessage: async () => 'Delete' }, async () =>
      vscode.commands.executeCommand('amonhen.tag.deleteFromRemote', found.node),
    );
    assert.equal(inOrigin('tag', '--list', tag).trim(), '');
    found = await tagIs(tag, '消えたと分かる', (i) => String(i.description).startsWith('not on any remote'));

    // 手元のタグを消し、Undo で戻す
    const oid = git('rev-parse', tag).trim();
    await withWindow({ showWarningMessage: async () => 'Delete', showInformationMessage: async () => undefined }, async () =>
      vscode.commands.executeCommand('amonhen.tag.delete', found.node),
    );
    assert.equal(git('tag', '--list', tag).trim(), '');
    await vscode.commands.executeCommand('amonhen.undo');
    await until('タグの Undo', () => git('tag', '--list', tag).trim() === tag);
    assert.equal(git('rev-parse', tag).trim(), oid);

    // いくつも選んだタグは、まとめて push・リモートから削除・手元の削除（アプリの「… N Tags」）
    for (const t of several) git('tag', t);
    await vscode.commands.executeCommand('amonhen.refresh');
    const picked = await until('選んだタグの行', () => {
      const nodes = several.map((t) => tagItem(t)?.node);
      return nodes.every((n) => n) && (nodes as NonNullable<(typeof nodes)[number]>[]);
    });
    const titles: string[] = [];
    const answer = (button: string) => ({
      showWarningMessage: async (message: string) => {
        titles.push(message);
        return button;
      },
      showInformationMessage: async () => undefined,
    });
    await withWindow(answer('Push'), async () => vscode.commands.executeCommand('amonhen.tags.push', picked[0], picked));
    assert.equal(titles.at(-1), 'Push 2 tags to origin?');
    for (const t of several) assert.equal(inOrigin('rev-parse', t).trim(), git('rev-parse', t).trim());
    await withWindow(answer('Delete'), async () => vscode.commands.executeCommand('amonhen.tags.deleteFromRemote', picked[0], picked));
    assert.equal(titles.at(-1), 'Delete 2 tags from origin?');
    assert.equal(inOrigin('tag', '--list', 'e2e-many-*').trim(), '');
    await withWindow(answer('Delete'), async () => vscode.commands.executeCommand('amonhen.tags.delete', picked[0], picked));
    assert.equal(titles.at(-1), 'Delete 2 tags?');
    assert.equal(git('tag', '--list', 'e2e-many-*').trim(), '');

    // SSH の鍵で署名したタグ（git 2.34 から）は、allowed signers に載っていれば Verified
    const [major, minor] = git('--version').match(/(\d+)\.(\d+)/)!.slice(1).map(Number) as [number, number];
    if (major > 2 || (major === 2 && minor >= 34)) {
      const key = join(dirname(root), 'e2e-signing-key');
      childProcess.execFileSync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', 'a@example.com', '-f', key]);
      const signers = join(dirname(root), 'e2e-allowed-signers');
      writeFileSync(signers, `a@example.com ${readFileSync(`${key}.pub`, 'utf8')}`);
      git('-c', 'gpg.format=ssh', '-c', `user.signingkey=${key}`, 'tag', '-s', '-m', 'signed', 'e2e-signed');
      git('config', 'gpg.ssh.allowedSignersFile', signers);
      await vscode.commands.executeCommand('amonhen.refresh');
      const signed = await tagIs('e2e-signed', 'Verified', (i) => iconName(i) === 'signed-green');
      assert.match((signed.item.tooltip as vscode.MarkdownString).value, /\*\*Verified\*\* \(ssh\)/);
      assert.equal(iconName(tagItem(tag)!.item), 'tag');
    }

    // リモートを足し、名前と URL を変え、prune して、外す。足すのはアプリと同じ 1 つのシート（Name・Fetch URL・
    // Push URL・Points to・Check Connection）で、メインビューが開いていなければ入力欄を順に
    const pushUrl = join(origin, '.git');
    let addSheet: Omit<Sheet, 'id'> | undefined;
    await withSheets(
      (sheet) => {
        addSheet = sheet;
        return { index: 0, choice: 0, values: [remote, origin, pushUrl] };
      },
      () =>
        withWindow({ showInputBox: inputs(remote, origin, pushUrl) }, async () => vscode.commands.executeCommand('amonhen.remote.add')),
    );
    if (addSheet) {
      assert.deepEqual(
        addSheet.fields?.map((f) => f.label),
        ['Name', 'Fetch URL', 'Push URL'],
      );
      assert.equal(addSheet.pointsTo, 1);
      assert.equal(addSheet.check, 1);
    }
    assert.equal(git('remote', 'get-url', remote).trim(), origin);
    assert.equal(git('remote', 'get-url', '--push', remote).trim(), pushUrl);
    // ブランチのないリモートはサイドバーに出ない（アプリと同じ。操作は Repository Settings の Remotes から、同じ
    // コマンドで）。ブランチを置くと出る
    const remotesSection = () => sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'remotes');
    const remoteRow = (name: string) => {
      const section = remotesSection();
      return section && sidebar.getChildren(section).find((n) => n.kind === 'remote' && n.remote.name === name);
    };
    const remoteNode = (name: string) =>
      until(`リモート ${name}`, async () => {
        await repo.refresh();
        return git('remote').split('\n').includes(name) && { kind: 'remote' as const, remote: { name } };
      });
    await repo.refresh();
    assert.equal(remoteRow(remote), undefined, 'ブランチのないリモートは出ない');
    git('update-ref', `refs/remotes/${remote}/shown`, 'HEAD');
    await until('ブランチを置いたリモートが出る', async () => {
      await repo.refresh();
      return remoteRow(remote);
    });
    git('update-ref', '-d', `refs/remotes/${remote}/shown`);

    // ブランチをリモートの見出しに落として Push: 送り先を名前で確かめ、上流にする（アプリと同じ）
    const dropped = 'e2e-drop';
    git('branch', dropped, 'HEAD');
    try {
      await repo.refresh();
      const data = new vscode.DataTransfer();
      const source = { kind: 'branch', ref: { name: `refs/heads/${dropped}` }, label: dropped };
      data.set('application/vnd.code.tree.amonhen.sidebar', new vscode.DataTransferItem(source));
      const dropAsked: { message: string; detail?: string }[] = [];
      await withWindow(
        {
          showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items.find((i) => i.label.includes('$(cloud-upload)')),
          showWarningMessage: async (message: string, options: vscode.MessageOptions) => {
            dropAsked.push({ message, detail: options.detail });
            return 'Push';
          },
        },
        async () => api.dragAndDrop.handleDrop((await remoteNode(remote)) as never, data),
      );
      assert.deepEqual(dropAsked, [{ message: `Push ${dropped} to ${remote}/${dropped}?`, detail: `Creates ${remote}/${dropped}.` }]);
      assert.equal(inOrigin('rev-parse', dropped).trim(), git('rev-parse', dropped).trim());
      assert.equal(git('config', `branch.${dropped}.remote`).trim(), remote);
    } finally {
      git('branch', '-D', dropped);
      if (inOrigin('branch', '--list', dropped).trim()) inOrigin('branch', '-D', dropped);
      for (const r of [`refs/remotes/${remote}/${dropped}`]) if (git('for-each-ref', r).trim()) git('update-ref', '-d', r);
    }
    await withWindow({ showInputBox: inputs(`${remote}-2`) }, async () =>
      vscode.commands.executeCommand('amonhen.remote.rename', await remoteNode(remote)),
    );
    assert.equal(git('remote', 'get-url', `${remote}-2`).trim(), origin);
    const url = join(origin, '.git');
    await withWindow({ showInputBox: inputs(url) }, async () =>
      vscode.commands.executeCommand('amonhen.remote.editUrl', await remoteNode(`${remote}-2`)),
    );
    assert.equal(git('remote', 'get-url', `${remote}-2`).trim(), url);
    // prune で、リモートで消えたブランチの追跡が消える
    git('update-ref', `refs/remotes/${remote}-2/gone`, 'HEAD');
    let pruneAsked = '';
    await withWindow(
      {
        showWarningMessage: async (message: string) => {
          pruneAsked = message;
          return 'Prune';
        },
      },
      async () => vscode.commands.executeCommand('amonhen.remote.prune', await remoteNode(`${remote}-2`)),
    );
    assert.equal(pruneAsked, `Prune ${remote}-2?`);
    assert.equal(git('for-each-ref', `refs/remotes/${remote}-2/gone`).trim(), '');
    await withWindow({ showWarningMessage: async () => 'Remove' }, async () =>
      vscode.commands.executeCommand('amonhen.remote.remove', await remoteNode(`${remote}-2`)),
    );
    assert.equal(git('remote').split('\n').includes(`${remote}-2`), false);
  } finally {
    for (const t of [tag, 'e2e-signed', ...several]) if (git('tag', '--list', t).trim()) git('tag', '-d', t);
    for (const t of [tag, ...several]) if (inOrigin('tag', '--list', t).trim()) inOrigin('tag', '-d', t);
    for (const r of [remote, `${remote}-2`]) if (git('remote').split('\n').includes(r)) git('remote', 'remove', r);
    try {
      git('config', '--unset', 'gpg.ssh.allowedSignersFile');
    } catch {
      // 署名を試していない
    }
    await repo.refresh();
  }
}

/**
 * worktree を作ると Working Copy の下に並び（書き込む先は ✎）、書き込む先がそれになる。変更の数が出て、
 * 別の worktree が checkout しているブランチに印が付く。メインに戻し、消し、フォルダの消えた worktree を片付ける。
 * どれもコアの命令（daemon だけ）
 */
async function worktreeFlow(): Promise<void> {
  const sidebar = api.sidebar;
  const manager = api.manager;
  const main = manager.repositories.find((r) => samePath(r.root, root))!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const folder = join(dirname(root), 'repo-e2e-wt');
  const gone = join(dirname(root), 'repo-e2e-gone');
  const late = join(dirname(root), 'repo-e2e-late');
  const rows = () => {
    const wc = sidebar.getChildren().find((n) => n.kind === 'view' && n.view === 'workingCopy')!;
    return sidebar.getChildren(wc).flatMap((n) => (n.kind === 'cleanWorktrees' ? sidebar.getChildren(n) : [n]));
  };
  const row = (path: string) => {
    const node = rows().find((n) => n.kind === 'worktree' && samePath(n.worktree.path, path));
    return node && { node, item: sidebar.getTreeItem(node) };
  };
  const icon = iconName;
  try {
    // HEAD から e2e-wt を作り、それを checkout した worktree を書き込む先にする
    await withWindow({ showInputBox: inputs('e2e-wt', folder) }, async () => vscode.commands.executeCommand('amonhen.worktree.new'));
    assert.equal(git('-C', folder, 'symbolic-ref', '--short', 'HEAD').trim(), 'e2e-wt');
    await until('新しい worktree が書き込む先', () => manager.current && samePath(manager.current.root, folder));
    const editing = await until('✎ の行', () => {
      const r = row(folder);
      return r && icon(r.item) === 'edited-worktree' && r;
    });
    assert.match(String(editing.item.description), /^e2e-wt · no changes/);
    assert.equal(icon(row(root)!.item), 'main-worktree');
    // メインの作業ツリーが checkout しているブランチは、上流との差などの後ろに ⌂（worktree の名前はツールチップ）。
    // Checkout の代わりに Open Worktree。今のブランチには ✎
    const branches = sidebar.getChildren(sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'branches')!);
    const mainBranch = branches.find((n) => n.kind === 'branch' && n.ref.name === `refs/heads/${branch}`)!;
    const mainItem = sidebar.getTreeItem(mainBranch);
    assert.match(String(mainItem.description), /^(↑\d+ )?(↓\d+ )?⌂$/);
    assert.match(String(mainItem.tooltip), new RegExp(`Checked out in the worktree “${basename(root)}”`));
    assert.match(String(mainItem.contextValue), /;elsewhere/);
    const current = branches.find((n) => n.kind === 'branch' && n.ref.name === 'refs/heads/e2e-wt')!;
    assert.match(String(sidebar.getTreeItem(current).description), /^✎/);

    // worktree の変更の数が出る
    writeFileSync(join(folder, 'wt-change.txt'), 'change\n');
    await vscode.commands.executeCommand('amonhen.refresh');
    await until('変更の数', () => /1 changed/.test(String(row(folder)?.item.description)));

    // メインに戻す
    await vscode.commands.executeCommand('amonhen.worktree.edit', row(root)!.node);
    assert.ok(samePath(manager.current!.root, root));
    await until('✎ が戻る', () => icon(row(root)!.item) === 'edited-worktree');
    // 書き込む先でなくなった worktree の数は、コアが数え直す（HEAD と index は変わっていない）
    await until('戻した後の変更の数', () => /1 changed/.test(String(row(folder)?.item.description)));

    // 変更があっても、確かめてから消す（ブランチは残る）
    await withWindow({ showWarningMessage: async () => 'Remove Worktree' }, async () =>
      vscode.commands.executeCommand('amonhen.worktree.remove', row(folder)!.node),
    );
    await until('フォルダーが消える', () => !existsSync(folder) && !git('worktree', 'list').includes('repo-e2e-wt'), 10_000, lastErrors);
    assert.equal(git('branch', '--list', 'e2e-wt').trim(), 'e2e-wt');

    // メインの側の変更の数は古いことがある（変更のない worktree は、HEAD か index が変わるまで数え直さない）。消す前に
    // 数え直し、後から足したファイルがあれば、それも消すと確かめる
    git('worktree', 'add', '-q', '-b', 'e2e-late', late);
    git('-C', late, 'commit', '-q', '--allow-empty', '-m', 'e2e-late');
    await new Promise((r) => setTimeout(r, 1000));
    await sidebar.worktrees.reload();
    await until('後から足す worktree', () => row(late));
    writeFileSync(join(late, 'late.txt'), 'late\n');
    let detail = '';
    await withWindow(
      {
        showWarningMessage: async (_message: string, options: vscode.MessageOptions) => {
          detail = String(options.detail);
          return 'Remove Worktree';
        },
      },
      async () => vscode.commands.executeCommand('amonhen.worktree.remove', row(late)!.node),
    );
    assert.match(detail, /uncommitted changes in 1 files/);
    await until('後から足したファイルごと消える', () => !existsSync(late) && !git('worktree', 'list').includes('repo-e2e-late'), 10_000, lastErrors);

    // フォルダの消えた worktree は「folder is gone」と出て、Prune で片付く。git が prunable と言うのは 2.31 から
    git('worktree', 'add', '-q', '-b', 'e2e-gone', gone);
    rmSync(gone, { recursive: true, force: true });
    const [major, minor] = git('--version').match(/(\d+)\.(\d+)/)!.slice(1).map(Number) as [number, number];
    if (major > 2 || (major === 2 && minor >= 31)) {
      await sidebar.worktrees.reload();
      await until('folder is gone', () => /folder is gone/.test(String(row(gone)?.item.description)));
    }
    await vscode.commands.executeCommand('amonhen.worktree.prune');
    await until('片付く', () => !row(gone) && !git('worktree', 'list').includes('repo-e2e-gone'));
  } finally {
    manager.select(main);
    await manager.forget(folder);
    for (const path of [folder, gone, late]) {
      if (git('worktree', 'list').includes(basename(path))) git('worktree', 'remove', '--force', path);
    }
    git('worktree', 'prune');
    for (const b of ['e2e-wt', 'e2e-gone', 'e2e-late']) if (git('branch', '--list', b).trim()) git('branch', '-D', b);
    await sidebar.worktrees.reload();
  }
}

/**
 * ファイルの右クリックの File History で、名前の変更を追ってファイルを変えたコミットが出る。マージも出す・出さないを
 * 切り替え、行のコミットを History で選ぶ。コアの命令（daemon だけ）
 */
async function fileHistoryFlow(): Promise<void> {
  const panel = await showView('amonhen.showHistory');
  const start = git('rev-parse', 'HEAD').trim();
  const commit = (message: string) => git('commit', '-q', '-m', message);
  try {
    writeFileSync(join(root, 'fh-a.txt'), 'one\n');
    git('add', 'fh-a.txt');
    commit('add fh-a');
    writeFileSync(join(root, 'fh-a.txt'), 'one\ntwo\n');
    git('commit', '-q', '-a', '-m', 'change fh-a');
    git('mv', 'fh-a.txt', 'fh-b.txt');
    commit('rename fh-a to fh-b');
    git('commit', '-q', '--allow-empty', '-m', 'not about fh');
    await vscode.commands.executeCommand('amonhen.refresh');

    // エクスプローラーの右クリック（Uri）から
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.fileHistory', vscode.Uri.file(join(root, 'fh-b.txt')));
    const shown = await waitPosted('fileHistory', mark, (m) => m.path === 'fh-b.txt' && m.complete);
    assert.deepEqual(
      shown.entries.map((e) => [e.subject, e.path]),
      [
        ['rename fh-a to fh-b', 'fh-b.txt'],
        ['change fh-a', 'fh-a.txt'],
        ['add fh-a', 'fh-a.txt'],
      ],
    );
    assert.equal(shown.merges, false);

    // 開くと先頭の行を選び、右にそのコミットでのこのファイルの差分だけを出す（Webview が詳細を受けて差分を求める）
    const newest = shown.entries[0]!;
    await waitPosted('commitDiff', mark, (m) => m.oid === newest.oid && m.path === 'fh-b.txt');

    // 行を選ぶと、そのコミットの変更（History と同じ）が届き、そのときのパスの差分を求められる
    const oldest = shown.entries[2]!;
    mark = posted.length;
    await panel.history.handle({ type: 'select', oid: oldest.oid });
    assert.deepEqual((await waitPosted('details', mark, (m) => m.details.oid === oldest.oid)).details.files.map((f) => f.path), ['fh-a.txt']);
    mark = posted.length;
    await panel.history.handle({ type: 'commitDiff', oid: oldest.oid, path: 'fh-a.txt' });
    const added = (await waitPosted('commitDiff', mark, (m) => m.oid === oldest.oid && m.path === 'fh-a.txt')).diff;
    assert.deepEqual(added.hunks.flatMap((h) => h.lines.map((l) => `${l.kind}${l.text}`)), ['+one']);

    // マージも出すに切り替えると読み直す
    mark = posted.length;
    await panel.fileHistory.handle({ type: 'fileHistoryLoad', merges: true });
    // 前の読み込みの答えが後から届くことがある。切り替えた答えを待つ
    await waitPosted('fileHistory', mark, (m) => m.complete && m.merges);

    // ダブルクリックで、そのコミットを History で選ぶ
    mark = posted.length;
    await panel.fileHistory.handle({ type: 'fileHistoryReveal', oid: oldest.oid });
    await waitPosted('reveal', mark);

    // メインビューのファイルの右クリック（リポジトリの中のパス）から
    mark = posted.length;
    await vscode.commands.executeCommand('amonhen.fileHistory', { path: 'fh-b.txt' });
    await waitPosted('fileHistory', mark, (m) => m.path === 'fh-b.txt' && m.entries.length === 3);
  } finally {
    git('reset', '-q', '--hard', start);
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * ファイルの右クリックの Blame で、各行を最後に変えたコミットが出る（まだコミットしていない行も）。作業中の変更で
 * 読み直し、コミットの行からはそのコミットの内容を出し、行のコミットを History で選ぶ。コアの命令（daemon だけ）
 */
async function blameFlow(): Promise<void> {
  const panel = await showView('amonhen.showHistory');
  const start = git('rev-parse', 'HEAD').trim();
  const file = join(root, 'bl.txt');
  try {
    writeFileSync(file, 'one\ntwo\n');
    git('add', 'bl.txt');
    git('commit', '-q', '-m', 'add bl');
    const first = git('rev-parse', 'HEAD').trim();
    writeFileSync(file, 'one\nTWO\nthree\n');
    git('commit', '-q', '-a', '-m', 'change bl');
    writeFileSync(file, 'one\nTWO\nthree\nfour\n');
    await vscode.commands.executeCommand('amonhen.refresh');

    // エクスプローラーの右クリック（Uri）から: 作業ツリーの内容
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.blame', vscode.Uri.file(file));
    const shown = await waitPosted('blame', mark, (m) => m.path === 'bl.txt' && !m.loading);
    const by = (m: typeof shown) => m.lines.map((l) => [l.t, /^0+$/.test(m.commits[l.c]!.oid) ? '' : m.commits[l.c]!.summary]);
    assert.equal(shown.rev, undefined);
    assert.deepEqual(by(shown), [
      ['one', 'add bl'],
      ['TWO', 'change bl'],
      ['three', 'change bl'],
      ['four', ''],
    ]);

    // 作業中の変更で読み直す
    mark = posted.length;
    writeFileSync(file, 'one\nTWO\nthree\nfour\nfive\n');
    await vscode.commands.executeCommand('amonhen.refresh');
    await waitPosted('blame', mark, (m) => m.lines.length === 5);

    // コミットの行（History の詳細など）から: そのコミットの内容
    mark = posted.length;
    await vscode.commands.executeCommand('amonhen.blame', { path: 'bl.txt', oid: first });
    const old = await waitPosted('blame', mark, (m) => m.rev === first && !m.loading);
    assert.deepEqual(by(old), [
      ['one', 'add bl'],
      ['two', 'add bl'],
    ]);

    // ダブルクリックで、そのコミットを History で選ぶ
    mark = posted.length;
    await panel.blame.handle({ type: 'blameReveal', oid: first });
    await waitPosted('reveal', mark);
  } finally {
    rmSync(file, { force: true });
    git('reset', '-q', '--hard', start);
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * エンジンがあれば Branches がアプリと同じ並びになる: 90 日コミットのないブランチは Inactive、アーカイブしたものは
 * Archived に畳まれ、お気に入りは ★ で上に並ぶ（順を変えられる）。どれも git の設定に書く（daemon だけ）
 */
async function branchArrangeFlow(): Promise<void> {
  // 絞り込み（Branches・Remotes・Tags）も、ここで確かめる
  const sidebar = api.sidebar;
  const section = sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'branches')!;
  /** Branches の中のブランチの名前を、入れ子・グループごとに */
  const shape = (nodes = sidebar.getChildren(section)): unknown[] =>
    nodes.map((n) =>
      n.kind === 'branch'
        ? n.stack?.length
          ? [n.label, shape(sidebar.getChildren(n))]
          : n.label
        : n.kind === 'branchGroup'
          ? { [n.key]: shape(sidebar.getChildren(n)) }
          : n.kind === 'branchFolder'
            ? { [`${n.label}/`]: shape(sidebar.getChildren(n)) }
            : n.kind,
    );
  const node = (name: string) => {
    const find = (nodes: ReturnType<typeof sidebar.getChildren>): ReturnType<typeof sidebar.getChildren>[number] | undefined => {
      for (const n of nodes) {
        if (n.kind === 'branch' && n.ref.name === `refs/heads/${name}`) return n;
        const inner = n.kind === 'branch' || n.kind === 'branchGroup' || n.kind === 'branchFolder' ? find(sidebar.getChildren(n)) : undefined;
        if (inner) return inner;
      }
      return undefined;
    };
    return find(sidebar.getChildren(section))!;
  };
  const config = (key: string) => {
    try {
      return git('config', key).trim();
    } catch {
      return undefined;
    }
  };
  const settle = async () => {
    await vscode.commands.executeCommand('amonhen.refresh');
    await sidebar.branchFacts.reload();
  };
  const names = ['arr-old', 'arr-a', 'arr-b', 'arr-arch'];
  const head = git('rev-parse', 'HEAD').trim();
  const current = git('symbolic-ref', '--short', 'HEAD').trim();
  try {
    // 200 日前のコミットだけのブランチ
    const old = new Date(Date.now() - 200 * 86_400_000).toISOString();
    const tree = git('rev-parse', 'HEAD^{tree}').trim();
    const commit = childProcess
      .execFileSync('git', ['commit-tree', tree, '-p', head, '-m', 'old work'], {
        cwd: root,
        encoding: 'utf8',
        env: { ...process.env, GIT_AUTHOR_DATE: old, GIT_COMMITTER_DATE: old },
      })
      .trim();
    git('branch', 'arr-old', commit);
    for (const b of ['arr-a', 'arr-b', 'arr-arch']) git('branch', b, head);
    await settle();
    await until('Inactive', () => JSON.stringify(shape()).includes('{"inactive":["arr-old"'));

    // 絞り込むと、名前にどの言葉も含むものだけが平らに出る（大文字小文字は区別しない）
    await withWindow({ showInputBox: inputs('ARR- ch') }, async () => vscode.commands.executeCommand('amonhen.filterRefs'));
    assert.deepEqual(shape(), ['arr-arch']);
    // 合うもののない節は出さない（アプリと同じ）
    assert.equal(sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'remotes'), undefined);
    assert.match(String(sidebar.getTreeItem(section).id), /:filtered$/);
    await vscode.commands.executeCommand('amonhen.clearRefsFilter');
    assert.equal(sidebar.filter, '');
    assert.ok(JSON.stringify(shape()).includes('{"inactive":["arr-old"'));

    // アーカイブすると Archived に移り、戻すと元の場所に戻る
    await vscode.commands.executeCommand('amonhen.branch.archive', node('arr-arch'));
    assert.equal(config('branch.arr-arch.amonhenArchived'), 'true');
    await until('Archived', () => JSON.stringify(shape()).includes('{"archived":["arr-arch"]}'));
    assert.match(String(sidebar.getTreeItem(node('arr-arch')).contextValue), /;archived/);
    await vscode.commands.executeCommand('amonhen.branch.unarchive', node('arr-arch'));
    assert.equal(config('branch.arr-arch.amonhenArchived'), undefined);
    await until('Archived が消える', () => !JSON.stringify(shape()).includes('archived'));

    // お気に入りは ★ で一番上に、足した順に並び、順を変えられる。いくつも選んでもよい
    await vscode.commands.executeCommand('amonhen.branch.addToFavorites', node('arr-b'), [node('arr-b'), node('arr-a')]);
    assert.deepEqual([config('branch.arr-b.amonhenPinned'), config('branch.arr-a.amonhenPinned')], ['1', '2']);
    await until('お気に入り', () => {
      const top = shape().slice(0, 2);
      return JSON.stringify(top) === JSON.stringify(['arr-b', 'arr-a']);
    });
    assert.equal(iconName(sidebar.getTreeItem(node('arr-a'))), 'favorite');
    await vscode.commands.executeCommand('amonhen.branch.favoriteUp', node('arr-a'));
    await until('並べ替え', () => JSON.stringify(shape().slice(0, 2)) === JSON.stringify(['arr-a', 'arr-b']));
    await vscode.commands.executeCommand('amonhen.branch.removeFromFavorites', node('arr-a'), [node('arr-a'), node('arr-b')]);
    assert.deepEqual([config('branch.arr-a.amonhenPinned'), config('branch.arr-b.amonhenPinned')], [undefined, undefined]);
    // お気に入りでなくなったブランチは、どの FE でも同じ形の Branch
    await until('お気に入りが消える', () => iconName(sidebar.getTreeItem(node('arr-a'))) === 'branch');

    // いくつも選んで merge すると 1 つのコミットになり（Undo 1 回で戻る）、まとめて消せる
    for (const b of ['arr-a', 'arr-b']) {
      git('switch', '-q', b);
      writeFileSync(join(root, `${b}.txt`), `${b}\n`);
      git('add', `${b}.txt`);
      git('commit', '-q', '-m', b);
    }
    git('switch', '-q', current);
    await settle();
    const before = git('rev-parse', 'HEAD').trim();
    await withWindow(
      {
        showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items[0],
        showInformationMessage: async () => undefined,
      },
      async () => vscode.commands.executeCommand('amonhen.nav.merge', node('arr-a'), [node('arr-a'), node('arr-b')]),
    );
    // HEAD はどちらの祖先でもあるので、git は片方へ fast-forward してから、もう片方を merge する
    const parents = git('rev-list', '--parents', '-n', '1', 'HEAD').trim().split(' ').slice(1);
    assert.deepEqual(parents.sort(), [git('rev-parse', 'arr-a').trim(), git('rev-parse', 'arr-b').trim()].sort());
    await vscode.commands.executeCommand('amonhen.undo');
    await until('merge の Undo', () => git('rev-parse', 'HEAD').trim() === before);
    await settle();
    // 取り込んでいないので、アプリと同じく 1 度の確認で、ほかにないコミットの数を見せて Delete Anyway を聞く
    const asked: string[] = [];
    const answer = async (message: string, options: vscode.MessageOptions) => {
      asked.push(`${message}\n${options.detail ?? ''}`);
      return 'Delete Anyway';
    };
    await withWindow({ showWarningMessage: answer }, async () =>
      vscode.commands.executeCommand('amonhen.nav.delete', node('arr-a'), [node('arr-a'), node('arr-b')]),
    );
    assert.equal(git('branch', '--list', 'arr-a', 'arr-b').trim(), '');
    assert.equal(asked.length, 1, JSON.stringify(asked));
    assert.match(asked[0]!, /arr-a \(1 commit only on it\)/);
  } finally {
    if (git('symbolic-ref', '--short', 'HEAD').trim() !== current) git('switch', '-q', current);
    for (const b of names) if (git('branch', '--list', b).trim()) git('branch', '-D', b);
    await settle();
  }
}

/**
 * History の行に署名の印が出て（SSH の鍵で署名したコミット。git 2.34 から）、詳細に署名と子のコミットが出る。
 * HEAD・親・子のコミットに移れる。どれもコアの命令（daemon だけ）
 */
async function historySignatureFlow(): Promise<void> {
  const panel = await showView('amonhen.showHistory');
  const start = git('rev-parse', 'HEAD').trim();
  const key = join(dirname(root), 'e2e-commit-key');
  const signers = join(dirname(root), 'e2e-commit-signers');
  const [major, minor] = git('--version').match(/(\d+)\.(\d+)/)!.slice(1).map(Number) as [number, number];
  const ssh = major > 2 || (major === 2 && minor >= 34);
  try {
    if (ssh) {
      childProcess.execFileSync('ssh-keygen', ['-q', '-t', 'ed25519', '-N', '', '-C', 'a@example.com', '-f', key]);
      writeFileSync(signers, `a@example.com ${readFileSync(`${key}.pub`, 'utf8')}`);
      git('config', 'gpg.ssh.allowedSignersFile', signers);
      git('-c', 'gpg.format=ssh', '-c', `user.signingkey=${key}`, 'commit', '-q', '-S', '--allow-empty', '-m', 'signed commit');
    } else {
      git('commit', '-q', '--allow-empty', '-m', 'signed commit');
    }
    const signed = git('rev-parse', 'HEAD').trim();
    git('commit', '-q', '--allow-empty', '-m', 'after signed');
    const after = git('rev-parse', 'HEAD').trim();
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    await panel.history.reset();
    await waitPosted('rows', mark, (m) => m.rows.some((r) => r.oid === signed));
    if (ssh) {
      const marks = await waitPosted('signatures', mark, (m) => signed in m.marks);
      assert.equal(marks.marks[signed]!.kind, 'verified');
      assert.equal(marks.marks[after], undefined, '署名のないコミットに印はない');
    }

    // 詳細に署名と子のコミット
    mark = posted.length;
    await panel.history.handle({ type: 'select', oid: signed });
    const extras = (await waitPosted('detailsExtras', mark, (m) => m.extras.oid === signed)).extras;
    assert.deepEqual(extras.children, [after]);
    // 詳細（Full）の項目が届く（含むブランチなどは daemon の ref による）
    assert.ok(extras.full, JSON.stringify(extras));
    if (ssh) {
      assert.equal(extras.signature?.label, 'Verified');
      assert.equal(extras.signature?.format, 'SSH');
    }

    // 子・親・HEAD へ移る
    for (const [to, oid] of [
      ['child', signed],
      ['parent', after],
      ['head', undefined],
    ] as const) {
      mark = posted.length;
      await panel.history.handle({ type: 'goTo', to, ...(oid ? { oid } : {}) });
      await waitPosted('reveal', mark);
    }
  } finally {
    git('reset', '-q', '--hard', start);
    try {
      git('config', '--unset', 'gpg.ssh.allowedSignersFile');
    } catch {
      // 署名を試していない
    }
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * shallow で partial な clone を開くと、History に Shallow・Partial の札と境目の印、最後に取り足す帯が出る。
 * Fetch More History で取り足すと、shallow でなくなる。コアの命令（daemon だけ）
 */
async function shallowFlow(): Promise<void> {
  const manager = api.manager;
  const main = manager.current!;
  const origin = git('remote', 'get-url', 'origin').trim();
  const clone = join(dirname(root), 'shallow-e2e');
  await showView('amonhen.showHistory');
  try {
    // partial clone の中身をすべて取るのは git 2.36 から（古い git では shallow だけを確かめる）
    const [major, minor] = git('--version').match(/(\d+)\.(\d+)/)!.slice(1).map(Number) as [number, number];
    const partial = major > 2 || (major === 2 && minor >= 36);
    childProcess.execFileSync('git', ['-C', origin, 'config', 'uploadpack.allowFilter', 'true']);
    const url = `file://${origin.replaceAll('\\', '/')}`;
    childProcess.execFileSync('git', ['clone', '-q', '--depth', '1', ...(partial ? ['--filter=blob:none'] : []), url, clone]);
    const repo = (await manager.openPath(clone))!;
    let mark = posted.length;
    manager.select(repo);
    const form = await waitPosted('form', mark, (m) => m.shallow);
    assert.equal(form.boundary.length, 1, 'the one commit fetched is the boundary');
    if (partial) assert.equal(form.partial?.filter, 'blob:none');

    mark = posted.length;
    await withWindow({ showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items[0] }, async () =>
      vscode.commands.executeCommand('amonhen.fetchMoreHistory'),
    );
    assert.equal(childProcess.execFileSync('git', ['-C', clone, 'rev-parse', '--is-shallow-repository'], { encoding: 'utf8' }).trim(), 'false');
    await waitPosted('form', mark, (m) => !m.shallow && m.boundary.length === 0);
  } finally {
    manager.select(main);
    await manager.forget(clone);
    // Windows では daemon がまだ見張っていて消せないことがある（e2e の一時ディレクトリごと、終わりに消える）
    try {
      rmSync(clone, { recursive: true, force: true });
    } catch {
      // 後で消える
    }
    childProcess.execFileSync('git', ['-C', origin, 'config', '--unset', 'uploadpack.allowFilter']);
  }
}

/**
 * Submodules の行に印と URL・追うブランチが出る。Add Submodule… で足し、追うブランチと URL を変え、Update with Options… で追う
 * ブランチの最新にし（違うコミットの印）、Remove… で外す（.git/modules は残す）。コアの命令（daemon だけ）
 */
async function submoduleFlow(): Promise<void> {
  const sidebar = api.sidebar;
  const repo = api.manager.current!;
  const start = git('rev-parse', 'HEAD').trim();
  const lib = join(dirname(root), 'sm-lib');
  const moved = join(dirname(root), 'sm-lib-moved');
  const path = 'vendor/sm-lib';
  const gitDir = git('rev-parse', '--absolute-git-dir').trim();
  const libGit = (...args: string[]) => childProcess.execFileSync('git', ['-C', lib, ...args], { encoding: 'utf8' });
  const url = (p: string) => `file://${p.replaceAll('\\', '/')}`;
  // Submodules の節は submodule があるときだけ出る
  const section = () => sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'submodules');
  const row = () => {
    const s = section();
    return s && sidebar.getChildren(s).find((n) => n.kind === 'submodule' && n.submodule.path === path);
  };
  const gitmodules = (key: string) => {
    try {
      return git('config', '--file', '.gitmodules', `submodule.${path}.${key}`).trim();
    } catch {
      return undefined;
    }
  };
  // git 2.38.1 から、submodule の clone は file の URL を断る（試験の HOME の設定で許す）
  git('config', '--global', 'protocol.file.allow', 'always');
  childProcess.execFileSync('git', ['init', '-q', lib]);
  libGit('symbolic-ref', 'HEAD', 'refs/heads/main');
  libGit('-c', 'user.name=a', '-c', 'user.email=a@example.com', 'commit', '-q', '--allow-empty', '-m', 'lib one');
  try {
    assert.equal(section(), undefined, 'submodule がなければ Submodules は出ない');
    await withWindow({ showInputBox: inputs(url(lib), path, '') }, async () => vscode.commands.executeCommand('amonhen.submodules.add'));
    assert.equal(gitmodules('url'), url(lib));
    await until('submodule の行', () => row());
    const fact = await until('取り出してある', () => sidebar.submoduleFacts.get(path)?.initialized && sidebar.submoduleFacts.get(path));
    assert.equal(fact.url, url(lib));
    assert.equal(sidebar.getTreeItem(row()!).description, undefined);
    assert.match(String(sidebar.getTreeItem(row()!).tooltip), /Follows the recorded commit/);
    // 取り出してあるので Open in New Window が出る
    assert.match(String(sidebar.getTreeItem(row()!).contextValue), /;checkedOut/);

    // 追うブランチと URL を変える
    await withWindow({ showInputBox: inputs('main') }, async () => vscode.commands.executeCommand('amonhen.submodule.setBranch', row()));
    assert.equal(gitmodules('branch'), 'main');
    cpSync(lib, moved, { recursive: true });
    await withWindow({ showInputBox: inputs(url(moved)) }, async () => vscode.commands.executeCommand('amonhen.submodule.editUrl', row()));
    assert.equal(gitmodules('url'), url(moved));
    assert.equal(git('config', `submodule.${path}.url`).trim(), url(moved));

    // 追うブランチの最新にすると、記録と違うコミットになる
    childProcess.execFileSync('git', ['-C', moved, '-c', 'user.name=a', '-c', 'user.email=a@example.com', 'commit', '-q', '--allow-empty', '-m', 'lib two']);
    await withWindow(
      { showQuickPick: async (items: readonly (vscode.QuickPickItem & { key: string })[]) => items.filter((i) => i.key === 'remote') },
      async () => vscode.commands.executeCommand('amonhen.submodule.updateWith', row()),
    );
    assert.equal(git('-C', path, 'log', '-1', '--format=%s').trim(), 'lib two');
    await until('違うコミットの印', () => /another commit/.test(String(sidebar.getTreeItem(row()!).description)));

    // 外す。.git/modules は残す（git の既定）。.gitmodules の変更が stage されていないと、git rm が断る
    git('add', '.gitmodules');
    await withWindow({ showWarningMessage: async () => 'Remove' }, async () => vscode.commands.executeCommand('amonhen.submodule.remove', row()));
    assert.equal(gitmodules('url'), undefined, lastErrors());
    assert.ok(!existsSync(join(root, path)));
    assert.ok(existsSync(join(gitDir, 'modules', path)));
    await until('行が消える', () => !row());
  } finally {
    git('reset', '-q', '--hard', start);
    rmSync(join(root, 'vendor'), { recursive: true, force: true });
    rmSync(join(gitDir, 'modules'), { recursive: true, force: true });
    try {
      git('config', '--remove-section', `submodule.${path}`);
    } catch {
      // ない
    }
    git('config', '--global', '--unset', 'protocol.file.allow');
    for (const p of [lib, moved]) rmSync(p, { recursive: true, force: true });
    await repo.refresh();
  }
}

/**
 * git に git subtree があれば Subtrees が出る。Add Subtree… で取り込み、相手を覚え、Pull… で新しいコミットを取り込み、
 * Split… でフォルダの履歴だけのブランチを作り、Push… で相手に送る。コアの命令（daemon だけ）
 */
async function subtreeFlow(): Promise<void> {
  const sidebar = api.sidebar;
  const repo = api.manager.current!;
  const facts = sidebar.subtreeFacts;
  await facts.reload();
  if (!facts.available) return;
  const start = git('rev-parse', 'HEAD').trim();
  const lib = join(dirname(root), 'st-lib');
  const dir = 'vendor/st-lib';
  const libGit = (...args: string[]) =>
    childProcess.execFileSync('git', ['-C', lib, '-c', 'user.name=a', '-c', 'user.email=a@example.com', ...args], { encoding: 'utf8' });
  const url = `file://${lib.replaceAll('\\', '/')}`;
  const quiet = { showInformationMessage: async () => undefined };
  const keepHistory = { showQuickPick: async (items: readonly (vscode.QuickPickItem & { squash: boolean })[]) => items.find((i) => !i.squash) };
  childProcess.execFileSync('git', ['init', '-q', lib]);
  libGit('symbolic-ref', 'HEAD', 'refs/heads/main');
  writeFileSync(join(lib, 'one.txt'), 'one\n');
  libGit('add', 'one.txt');
  libGit('commit', '-q', '-m', 'lib one');
  try {
    const section = () => sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'subtrees');
    assert.ok(section(), 'git subtree があれば Subtrees が出る');
    await withWindow({ ...quiet, ...keepHistory, showInputBox: inputs(url, 'main', dir) }, async () =>
      vscode.commands.executeCommand('amonhen.subtrees.add'),
    );
    assert.ok(existsSync(join(root, dir, 'one.txt')));
    const added = await until('覚えた相手', () => facts.get(dir)?.url === url && facts.get(dir));
    assert.equal(added.ref, 'main');
    const row = () => sidebar.getChildren(section()!).find((n) => n.kind === 'subtree' && n.subtree.dir === dir)!;
    assert.match(String(sidebar.getTreeItem(row()).tooltip), /From .*st-lib \(main\)/);

    // 相手の新しいコミットを取り込む
    writeFileSync(join(lib, 'two.txt'), 'two\n');
    libGit('add', 'two.txt');
    libGit('commit', '-q', '-m', 'lib two');
    await withWindow({ ...quiet, ...keepHistory, showInputBox: inputs(url, 'main') }, async () =>
      vscode.commands.executeCommand('amonhen.subtree.pull', row()),
    );
    assert.ok(existsSync(join(root, dir, 'two.txt')));

    // フォルダの履歴だけのブランチ
    await withWindow({ ...quiet, showInputBox: inputs('st-split') }, async () => vscode.commands.executeCommand('amonhen.subtree.split', row()));
    assert.equal(git('show', 'st-split:two.txt').replaceAll('\r\n', '\n'), 'two\n');

    // 相手の別のブランチに送る
    await withWindow({ ...quiet, showInputBox: inputs(url, 'from-repo') }, async () => vscode.commands.executeCommand('amonhen.subtree.push', row()));
    assert.equal(libGit('rev-parse', 'from-repo').trim(), git('rev-parse', 'st-split').trim());
    await until('Push の先を覚える', () => facts.get(dir)?.pushRef === 'from-repo');
  } finally {
    git('reset', '-q', '--hard', start);
    if (git('branch', '--list', 'st-split').trim()) git('branch', '-q', '-D', 'st-split');
    try {
      git('config', '--remove-section', `amonhen.subtree.${dir}`);
    } catch {
      // 覚えていない
    }
    rmSync(join(root, 'vendor'), { recursive: true, force: true });
    rmSync(lib, { recursive: true, force: true });
    await repo.refresh();
    await facts.reload();
  }
}

/**
 * History のファイルの Restore the Version Before… で、作業ツリーのファイルを 1 つ前の版にし、Undo で戻す。
 * Restore and Stage は index にも入れる。コアの命令（daemon だけ）
 */
async function restoreFlow(): Promise<void> {
  const repo = api.manager.current!;
  const start = git('rev-parse', 'HEAD').trim();
  const path = join(root, 'restore-e2e.txt');
  const read = () => readFileSync(path, 'utf8').replaceAll('\r\n', '\n');
  writeFileSync(path, 'one\n');
  git('add', 'restore-e2e.txt');
  git('commit', '-q', '-m', 'restore one');
  writeFileSync(path, 'two\n');
  git('commit', '-q', '-am', 'restore two');
  const head = git('rev-parse', 'HEAD').trim();
  try {
    await repo.refresh();
    await withWindow({ showWarningMessage: async () => 'Restore' }, async () =>
      vscode.commands.executeCommand('amonhen.restoreFile.versionBefore', { oid: head, path: 'restore-e2e.txt' }),
    );
    assert.equal(read(), 'one\n', lastErrors());
    assert.equal(git('diff', '--cached', '--name-only').trim(), '', 'Restore は index に入れない');
    await withWindow({ showWarningMessage: async () => 'Undo' }, async () => vscode.commands.executeCommand('amonhen.undo'));
    assert.equal(read(), 'two\n');

    // この版（HEAD）に戻すのは何も変えない。1 つ前の版を stage まで
    await withWindow({ showWarningMessage: async () => 'Restore and Stage' }, async () =>
      vscode.commands.executeCommand('amonhen.restoreFile.versionBefore', { oid: head, path: 'restore-e2e.txt' }),
    );
    assert.equal(git('diff', '--cached', '--name-only').trim(), 'restore-e2e.txt', lastErrors());

    // 名前を変えたコミットの前の版に戻すと、新しい名前は消え、元の名前が戻る
    git('reset', '-q', '--hard', head);
    git('mv', 'restore-e2e.txt', 'restore-e2e-renamed.txt');
    git('commit', '-q', '-m', 'restore rename');
    const renamed = git('rev-parse', 'HEAD').trim();
    await repo.refresh();
    await withWindow({ showWarningMessage: async () => 'Restore' }, async () =>
      vscode.commands.executeCommand('amonhen.restoreFile.versionBefore', {
        oid: renamed,
        path: 'restore-e2e-renamed.txt',
        origPath: 'restore-e2e.txt',
      }),
    );
    assert.equal(read(), 'two\n', lastErrors());
    assert.ok(!existsSync(join(root, 'restore-e2e-renamed.txt')), '新しい名前のファイルは消える');
  } finally {
    git('reset', '-q', '--hard', start);
    rmSync(path, { force: true });
    rmSync(join(root, 'restore-e2e-renamed.txt'), { force: true });
    await repo.refresh();
  }
}

/**
 * Stash… で stage したものだけ（git 2.35 から）・stage した変更を残して stash し、Working Copy のファイルの Stash… で
 * そのファイルだけを stash する。コアの命令（daemon だけ）
 */
async function stashOptionsFlow(): Promise<void> {
  const repo = api.manager.current!;
  const [major, minor] = git('--version').match(/(\d+)\.(\d+)/)!.slice(1).map(Number) as [number, number];
  const a = join(root, 'so-a.txt');
  const b = join(root, 'so-b.txt');
  const start = git('rev-parse', 'HEAD').trim();
  writeFileSync(a, 'a\n');
  writeFileSync(b, 'b\n');
  git('add', 'so-a.txt', 'so-b.txt');
  git('commit', '-q', '-m', 'stash options');
  // アプリと同じシート: まず何を（すべて・stage した変更だけ）、すべてなら組み合わせる選び方（canPickMany）
  const pick = (what: string, options: string[] = [], message = '') => ({
    showQuickPick: async (items: readonly vscode.QuickPickItem[], opts?: vscode.QuickPickOptions) =>
      opts?.canPickMany ? items.filter((i) => options.includes(i.label)) : items.find((i) => i.label === what),
    showInputBox: inputs(message),
  });
  try {
    // stage した変更を残す: a（stage）も b（stage していない）も stash に入り、a の stage は残る
    writeFileSync(a, 'a2\n');
    writeFileSync(b, 'b2\n');
    git('add', 'so-a.txt');
    await repo.refresh();
    await withWindow(pick('All changes', ['Keep the staged changes in the working tree (--keep-index)']), async () => vscode.commands.executeCommand('amonhen.stash'));
    assert.equal(git('diff', '--cached', '--name-only').trim(), 'so-a.txt', lastErrors());
    assert.equal(git('diff', '--name-only').trim(), '');
    assert.equal(git('stash', 'list').trim().split('\n').length, 1);
    git('reset', '-q', '--hard');
    git('stash', 'drop', '-q');

    if (major > 2 || (major === 2 && minor >= 35)) {
      // stage したものだけ: b の変更は作業ツリーに残る
      writeFileSync(a, 'a3\n');
      writeFileSync(b, 'b3\n');
      git('add', 'so-a.txt');
      await repo.refresh();
      await withWindow(pick('Only the staged changes'), async () => vscode.commands.executeCommand('amonhen.stash'));
      assert.equal(git('diff', '--cached', '--name-only').trim(), '', lastErrors());
      assert.equal(git('diff', '--name-only').trim(), 'so-b.txt');
      assert.equal(git('stash', 'show', '--name-only').trim(), 'so-a.txt');
      git('reset', '-q', '--hard');
      git('stash', 'drop', '-q');
    }

    // ファイルを選んで: b だけを stash する
    writeFileSync(a, 'a4\n');
    writeFileSync(b, 'b4\n');
    await repo.refresh();
    await withWindow(pick('All changes', [], 'only b'), async () => vscode.commands.executeCommand('amonhen.stash.files', { path: 'so-b.txt' }));
    assert.equal(git('diff', '--name-only').trim(), 'so-a.txt', lastErrors());
    assert.equal(git('stash', 'show', '--name-only').trim(), 'so-b.txt');

    // いくつも選んで: 選んだファイルすべてを 1 つの stash に
    writeFileSync(b, 'b5\n');
    await repo.refresh();
    await withWindow(pick('All changes', [], 'both'), async () =>
      vscode.commands.executeCommand('amonhen.stash.files', { path: 'so-a.txt', paths: ['so-a.txt', 'so-b.txt'] }),
    );
    assert.equal(git('diff', '--name-only').trim(), '', lastErrors());
    assert.deepEqual(git('stash', 'show', '--name-only').trim().split('\n').sort(), ['so-a.txt', 'so-b.txt']);
  } finally {
    git('reset', '-q', '--hard', start);
    while (git('stash', 'list').trim()) git('stash', 'drop', '-q');
    for (const p of [a, b]) rmSync(p, { force: true });
    await repo.refresh();
  }
}

/**
 * worktree をロックし（理由つき）、外し、別のフォルダに移し、手で移したものの今の場所を教える（repair は git 2.29
 * から）。コアの命令（daemon だけ）
 */
async function worktreeMoreFlow(): Promise<void> {
  const sidebar = api.sidebar;
  const repo = api.manager.current!;
  const folder = join(dirname(root), 'wt-more-a');
  const moved = join(dirname(root), 'wt-more-b');
  const byHand = join(dirname(root), 'wt-more-c');
  const [major, minor] = git('--version').match(/(\d+)\.(\d+)/)!.slice(1).map(Number) as [number, number];
  const node = async (path: string) => {
    await sidebar.worktrees.reload();
    const worktree = await until(`worktree ${path}`, () => sidebar.worktrees.worktrees.find((w) => samePath(w.path, path)));
    return { kind: 'worktree', worktree };
  };
  const porcelain = () => git('worktree', 'list', '--porcelain');
  git('worktree', 'add', '-q', '-b', 'wt-more', folder);
  try {
    // ロックは git dir の locked に理由を書く（`worktree list` が locked を出すのは git 2.31 から）
    const locked = join(git('-C', folder, 'rev-parse', '--absolute-git-dir').trim(), 'locked');
    await withWindow({ showInputBox: inputs('keep it') }, async () => vscode.commands.executeCommand('amonhen.worktree.lock', await node(folder)));
    assert.equal(existsSync(locked) && readFileSync(locked, 'utf8').trim(), 'keep it', lastErrors());
    await vscode.commands.executeCommand('amonhen.worktree.unlock', await node(folder));
    assert.ok(!existsSync(locked), lastErrors());

    await withWindow({ showInputBox: inputs(moved) }, async () => vscode.commands.executeCommand('amonhen.worktree.move', await node(folder)));
    assert.ok(existsSync(moved) && !existsSync(folder), lastErrors());
    assert.match(porcelain().replaceAll('\\', '/'), new RegExp(basename(moved)));

    if (major > 2 || (major === 2 && minor >= 29)) {
      // 手で移すと、git は場所を見失う。今の場所を教えると直る
      renameSync(moved, byHand);
      await withWindow({ showOpenDialog: async () => [vscode.Uri.file(byHand)] }, async () =>
        vscode.commands.executeCommand('amonhen.worktree.repair', await node(moved)),
      );
      assert.match(porcelain().replaceAll('\\', '/'), new RegExp(basename(byHand)), lastErrors());
      assert.equal(git('-C', byHand, 'symbolic-ref', '--short', 'HEAD').trim(), 'wt-more');
    }
  } finally {
    for (const p of [folder, moved, byHand]) {
      if (existsSync(p)) {
        try {
          // 途中で落ちたときはロックが残っている
          git('worktree', 'unlock', p);
        } catch {
          // ロックしていなければ git が断る
        }
        try {
          git('worktree', 'remove', '--force', p);
        } catch {
          rmSync(p, { recursive: true, force: true });
        }
      }
    }
    git('worktree', 'prune');
    if (git('branch', '--list', 'wt-more').trim()) git('branch', '-q', '-D', 'wt-more');
    await sidebar.worktrees.reload();
    await repo.refresh();
  }
}

/**
 * 手で clone してから足した submodule は、データを自分のフォルダに持つ。Move Repository Data into .git/modules で
 * 移し、Run in Each Submodule… でそれぞれの中で命令を動かす。コアの命令（daemon だけ）
 */
async function submoduleMoreFlow(): Promise<void> {
  const sidebar = api.sidebar;
  const repo = api.manager.current!;
  const start = git('rev-parse', 'HEAD').trim();
  const lib = join(dirname(root), 'smm-lib');
  const path = 'vendor/smm-lib';
  const gitDir = git('rev-parse', '--absolute-git-dir').trim();
  git('config', '--global', 'protocol.file.allow', 'always');
  childProcess.execFileSync('git', ['init', '-q', lib]);
  childProcess.execFileSync('git', ['-C', lib, '-c', 'user.name=a', '-c', 'user.email=a@example.com', 'commit', '-q', '--allow-empty', '-m', 'lib']);
  try {
    // 手で clone してから足す（データはその中に残る）
    git('clone', '-q', `file://${lib.replaceAll('\\', '/')}`, path);
    git('submodule', 'add', '-q', `file://${lib.replaceAll('\\', '/')}`, path);
    await repo.refresh();
    await sidebar.submoduleFacts.reload();
    await until('自分のフォルダにデータ', () => sidebar.submoduleFacts.get(path)?.ownGitDir);
    const row = await until('submodule の行', () => {
      const section = sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'submodules');
      return section && sidebar.getChildren(section).find((n) => n.kind === 'submodule' && n.submodule.path === path);
    });
    assert.match(String(sidebar.getTreeItem(row).contextValue), /;ownGitDir/);
    await vscode.commands.executeCommand('amonhen.submodule.absorb', row);
    assert.ok(existsSync(join(gitDir, 'modules', path)), lastErrors());
    assert.ok(statSync(join(root, path, '.git')).isFile(), '.git はファイル（gitdir: の指し先）になる');

    // 命令の出力は出力パネルに出る（アプリの Activity にあたる）
    const shown: string[] = [];
    const channel = { appendLine: (line: string) => shown.push(line), show: () => {}, dispose: () => {} };
    await withWindow(
      {
        showInputBox: inputs('git tag foreach-e2e && echo tagged $sm_path'),
        showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items[0],
        createOutputChannel: () => channel,
      },
      async () => vscode.commands.executeCommand('amonhen.submodules.foreach'),
    );
    assert.equal(git('-C', path, 'tag', '--list', 'foreach-e2e').trim(), 'foreach-e2e', lastErrors());
    assert.match(shown.join('\n'), new RegExp(`Entering '${path}'\\ntagged ${path}`), shown.join('\n'));
  } finally {
    git('reset', '-q', '--hard', start);
    rmSync(join(root, 'vendor'), { recursive: true, force: true });
    rmSync(join(gitDir, 'modules'), { recursive: true, force: true });
    try {
      git('config', '--remove-section', `submodule.${path}`);
    } catch {
      // ない
    }
    git('config', '--global', '--unset', 'protocol.file.allow');
    rmSync(lib, { recursive: true, force: true });
    await repo.refresh();
  }
}

/**
 * rerere が当てた解決を Forget Resolution で忘れると、コンフリクトのマーカーが戻る。Repository Settings の
 * Forget All… で、覚えた解決をすべて消す。コアの命令（daemon だけ）
 */
async function rerereForgetFlow(): Promise<void> {
  const panel = await showView('amonhen.showWorkingCopy');
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const gitDir = git('rev-parse', '--absolute-git-dir').trim();
  const file = join(root, 'rf.txt');
  const side = (name: string) => {
    writeFileSync(file, `1\n${name}\n3\n`);
    git('add', 'rf.txt');
    git('commit', '-q', '-m', `rf ${name}`);
  };
  const merge = () => assert.throws(() => childProcess.execFileSync('git', ['merge', '-q', 'rf-theirs'], { cwd: root, stdio: 'ignore' }));
  git('config', 'rerere.enabled', 'true');
  git('switch', '-q', '-c', 'rf-ours');
  side('ours');
  git('switch', '-q', '-c', 'rf-theirs', 'HEAD~');
  side('theirs');
  git('switch', '-q', 'rf-ours');
  try {
    merge();
    writeFileSync(file, '1\nboth\n3\n');
    git('rerere');
    git('merge', '--abort');
    merge();
    assert.equal(readFileSync(file, 'utf8'), '1\nboth\n3\n', 'rerere が当てる');
    await vscode.commands.executeCommand('amonhen.forgetResolution', { path: 'rf.txt' });
    assert.match(readFileSync(file, 'utf8'), /^<<<<<<< /m, lastErrors());
    git('merge', '--abort');

    // 覚えた解決をすべて忘れる（もう一度覚えさせてから）
    merge();
    writeFileSync(file, '1\nboth\n3\n');
    git('rerere');
    git('merge', '--abort');
    assert.ok(readdirSync(join(gitDir, 'rr-cache')).length > 0);
    await withWindow({ showWarningMessage: async () => 'Forget All' }, async () =>
      panel.settings.handle({ type: 'settingsRun', action: 'forgetAllResolutions' }),
    );
    assert.equal(existsSync(join(gitDir, 'rr-cache')) ? readdirSync(join(gitDir, 'rr-cache')).length : 0, 0, lastErrors());
  } finally {
    try {
      git('merge', '--abort');
    } catch {
      // もうやめている
    }
    git('switch', '-q', branch);
    git('branch', '-q', '-D', 'rf-ours', 'rf-theirs');
    git('config', '--unset', 'rerere.enabled');
    rmSync(join(gitDir, 'rr-cache'), { recursive: true, force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * New Orphan Branch… で履歴のないブランチに切り替える。Keep the Files なら今のファイルが stage されて残り、Start Empty
 * なら何もない。コアの命令（daemon だけ）
 */
/**
 * Export Archive… は選んだ形・最上位のフォルダで git archive を書き、Save Repository as Bundle… はすべての履歴を、
 * 「Only commits after…」は前提のコミット付きの bundle を書く。Fetch from Bundle… はブランチを refs/remotes/<name>/ に
 * 取り込み、Clone from Bundle… は選んだフォルダに clone する。clone のほかはコアの命令（daemon だけ）
 */
async function bundleArchiveFlow(): Promise<void> {
  const repo = api.manager.current!;
  const out = join(dirname(root), 'bundle-archive-e2e');
  rmSync(out, { recursive: true, force: true });
  mkdirSync(out, { recursive: true });
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const head = git('rev-parse', 'HEAD').trim();
  const pickLabels = (...labels: string[]) => {
    let i = 0;
    return async (items: readonly vscode.QuickPickItem[]) => {
      const label = labels[i++];
      return items.find((item) => (label === undefined ? true : item.label === label));
    };
  };
  const quiet = { showInformationMessage: async () => undefined };
  try {
    // zip、最上位のフォルダは入力した名前（既定は <リポジトリ>-<ブランチ>。アプリと同じく好きな名前にできる）
    const zip = join(out, 'e2e.zip');
    const top = 'archive-e2e-top';
    let suggested: string | undefined;
    await withWindow(
      {
        ...quiet,
        showQuickPick: pickLabels('zip', 'All Files'),
        showInputBox: async (options?: vscode.InputBoxOptions) => {
          suggested = options?.value;
          return ` ${top}/ `;
        },
        showSaveDialog: async () => vscode.Uri.file(zip),
      },
      async () => vscode.commands.executeCommand('amonhen.exportArchive'),
    );
    assert.equal(suggested, `${basename(root)}-${branch}`.replace(/[\\/:*?"<>|\s]+/g, '-'));
    assert.ok(existsSync(zip), lastErrors());
    assert.equal(readFileSync(zip).subarray(0, 2).toString('latin1'), 'PK', 'zip の形');
    assert.ok(readFileSync(zip).includes(`${top}/${FILE}`), '最上位のフォルダの下に入る');

    // すべての履歴の bundle
    const bundle = join(out, 'all.bundle');
    await withWindow(
      { ...quiet, showQuickPick: pickLabels('All history'), showSaveDialog: async () => vscode.Uri.file(bundle) },
      async () => vscode.commands.executeCommand('amonhen.saveRepositoryBundle'),
    );
    assert.ok(existsSync(bundle), lastErrors());
    const listed = git('bundle', 'list-heads', bundle);
    assert.ok(listed.includes(`${head} HEAD`) && listed.includes(`refs/heads/${branch}`), listed);
    assert.ok(!readFileSync(bundle).toString('latin1').split('\n\n', 1)[0]!.includes('\n-'), '前提のコミットはない');

    // 1 つ前のコミットより後だけ
    const after = join(out, 'after.bundle');
    const base = git('rev-parse', 'HEAD~1').trim();
    await withWindow(
      {
        ...quiet,
        showQuickPick: pickLabels('Only commits after…', 'A Commit…'),
        showInputBox: inputs(base),
        showSaveDialog: async () => vscode.Uri.file(after),
      },
      async () => vscode.commands.executeCommand('amonhen.saveRepositoryBundle'),
    );
    assert.ok(existsSync(after), lastErrors());
    assert.ok(readFileSync(after).toString('latin1').includes(`\n-${base}`), '前提のコミットが入る');

    // bundle のブランチを refs/remotes/bundle-e2e/ に
    await withWindow(
      { ...quiet, showOpenDialog: async () => [vscode.Uri.file(bundle)], showInputBox: inputs('bundle-e2e') },
      async () => vscode.commands.executeCommand('amonhen.fetchBundle'),
    );
    assert.equal(git('rev-parse', `refs/remotes/bundle-e2e/${branch}`).trim(), head, lastErrors());
    // 設定のないリモートの名前でも、Remotes の下に並ぶ（リモートの操作は出さない）
    const sidebar = api.sidebar;
    const fetched = await until('Remotes の下に bundle-e2e が出る', () => {
      const remotes = sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'remotes');
      return remotes && sidebar.getChildren(remotes).find((n) => n.kind === 'remote' && n.remote.name === 'bundle-e2e');
    });
    assert.equal((sidebar.getTreeItem(fetched) as vscode.TreeItem).contextValue, 'remote.unconfigured');

    // clone（ファイル、フォルダの順に選ぶ）
    await withWindow(
      {
        ...quiet,
        showOpenDialog: async (options: vscode.OpenDialogOptions) => [vscode.Uri.file(options.canSelectFolders ? out : bundle)],
        showInputBox: inputs('cloned'),
      },
      async () => vscode.commands.executeCommand('amonhen.cloneBundle'),
    );
    const cloned = join(out, 'cloned');
    assert.ok(existsSync(join(cloned, '.git')), lastErrors());
    assert.equal(childProcess.execFileSync('git', ['rev-parse', 'HEAD'], { cwd: cloned, encoding: 'utf8' }).trim(), head);
  } finally {
    for (const ref of git('for-each-ref', '--format=%(refname)', 'refs/remotes/bundle-e2e').split('\n').filter(Boolean)) {
      git('update-ref', '-d', ref);
    }
    rmSync(out, { recursive: true, force: true });
    await repo.refresh();
  }
}

/**
 * createQuickPick の代わり（withWindow に渡す）: show で typed を打ってから、choose が選んだ行を受け入れる。受け入れても
 * 閉じなければ（押せない行）閉じる。show の時点の並びは pickSeen に、閉じたかは pickHidden に
 */
let pickSeen: vscode.QuickPickItem[] = [];
function fakeQuickPick(choose: (items: readonly vscode.QuickPickItem[]) => vscode.QuickPickItem | undefined, typed = '') {
  return {
    createQuickPick: () => {
      const on: { value?: (v: string) => void; accept?: () => void; hide?: () => void } = {};
      let hidden = false;
      const pick = {
        items: [] as vscode.QuickPickItem[],
        selectedItems: [] as vscode.QuickPickItem[],
        activeItems: [] as vscode.QuickPickItem[],
        value: '',
        title: '',
        placeholder: '',
        matchOnDescription: false,
        matchOnDetail: false,
        onDidChangeValue: (f: (v: string) => void) => (on.value = f),
        onDidAccept: (f: () => void) => (on.accept = f),
        onDidHide: (f: () => void) => (on.hide = f),
        show: () => {
          if (typed) {
            pick.value = typed;
            on.value?.(typed);
          }
          pickSeen = [...pick.items];
          const item = choose(pick.items);
          if (item) {
            pick.selectedItems = [item];
            on.accept?.();
          }
          if (!hidden) pick.hide();
        },
        hide: () => {
          if (hidden) return;
          hidden = true;
          on.hide?.();
        },
        dispose: () => undefined,
      };
      return pick;
    },
  };
}

/**
 * Switch Branch…（QuickPick）: 打った名前のブランチを作って切り替え、最近のものとして上に出たブランチに戻り、リモートの
 * ブランチを選ぶと追跡するブランチを作って切り替える
 */
async function branchSwitcherFlow(): Promise<void> {
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const head = () => git('symbolic-ref', '--short', 'HEAD').trim();
  try {
    await withWindow(fakeQuickPick((items) => items.find((i) => i.label.includes('Create branch sw-new')), 'sw-new'), async () =>
      vscode.commands.executeCommand('amonhen.switchBranch'),
    );
    assert.equal(head(), 'sw-new', lastErrors());
    await until('今のブランチが sw-new になる', () => repo.current.status?.branch.head === 'sw-new');

    // 戻る先は最近のものとして先頭に出る
    await withWindow(fakeQuickPick((items) => items.find((i) => i.label.endsWith(` ${branch}`))), async () =>
      vscode.commands.executeCommand('amonhen.switchBranch'),
    );
    assert.equal(head(), branch, lastErrors());
    await until(`今のブランチが ${branch} になる`, () => repo.current.status?.branch.head === branch);
    await withWindow(fakeQuickPick(() => undefined), async () => vscode.commands.executeCommand('amonhen.switchBranch'));
    assert.match(pickSeen[0]?.label ?? '', /sw-new$/, pickSeen.map((i) => i.label).join(', '));

    // リモートのブランチは追跡するブランチを作って切り替える
    git('remote', 'add', 'sw-remote', root);
    git('branch', 'sw-track');
    git('fetch', '-q', 'sw-remote', 'sw-track');
    git('branch', '-D', 'sw-track');
    await repo.refresh();
    await withWindow(fakeQuickPick((items) => items.find((i) => i.label.endsWith(' sw-remote/sw-track'))), async () =>
      vscode.commands.executeCommand('amonhen.switchBranch'),
    );
    assert.equal(head(), 'sw-track', lastErrors());
    assert.equal(git('rev-parse', '--abbrev-ref', 'sw-track@{upstream}').trim(), 'sw-remote/sw-track');
  } finally {
    git('switch', '-q', '-f', branch);
    for (const b of ['sw-new', 'sw-track']) if (git('branch', '--list', b)) git('branch', '-D', b);
    if (git('remote').split('\n').includes('sw-remote')) git('remote', 'remove', 'sw-remote');
    await repo.refresh();
  }
}

/**
 * Fetch: リモートがいくつもあれば、すべてか 1 つを選ぶ。片づけるかは git の設定のとおりで、選ぶ行にそれを書く
 */
async function fetchSheetFlow(): Promise<void> {
  const repo = api.manager.current!;
  const remote = 'fs-remote';
  let shown: vscode.QuickPickItem[] = [];
  const fetchFrom = (label: string) =>
    withWindow(
      {
        showQuickPick: async (items: readonly vscode.QuickPickItem[]) => {
          shown = [...items];
          return items.find((i) => i.label === label);
        },
      },
      async () => vscode.commands.executeCommand('amonhen.fetch'),
    );
  try {
    git('remote', 'add', remote, root);
    git('config', `remote.${remote}.prune`, 'true');
    git('branch', 'fs-gone');
    await repo.refresh();
    await until('リモートが 2 つになる', () => (repo.current.remotes ?? []).length >= 2);
    // origin だけにあるブランチは、fs-remote から取っても来ない
    const origin = git('remote', 'get-url', 'origin').trim();
    childProcess.execFileSync('git', ['branch', 'fs-only-origin'], { cwd: origin });
    await fetchFrom(remote);
    assert.ok(git('for-each-ref', `refs/remotes/${remote}/fs-gone`).trim(), lastErrors());
    assert.equal(git('for-each-ref', 'refs/remotes/origin/fs-only-origin').trim(), '', '選んだリモートからだけ取る');
    assert.match(shown[0]!.label, /^All Remotes \(.*fs-remote.*\)$/);
    assert.equal(
      shown.find((i) => i.label === remote)?.detail,
      'Remote branches deleted there are removed here too (remote.fs-remote.prune).',
    );
    // 片づける設定なので、消したブランチは次の fetch で消える
    git('branch', '-D', 'fs-gone');
    await fetchFrom(remote);
    assert.equal(git('for-each-ref', `refs/remotes/${remote}/fs-gone`).trim(), '', lastErrors());
  } finally {
    if (git('branch', '--list', 'fs-gone')) git('branch', '-D', 'fs-gone');
    childProcess.execFileSync('git', ['branch', '-D', 'fs-only-origin'], { cwd: git('remote', 'get-url', 'origin').trim(), stdio: 'ignore' });
    if (git('remote').split('\n').includes(remote)) git('remote', 'remove', remote);
    await repo.refresh();
  }
}

/**
 * Pull: 取り込み方を選ぶ行に、それで何が起きるかが出る。手元にコミットがなければ fast-forward。分かれていれば
 * Fast-Forward Only は押せず（何も変わらない）、Rebase を選ぶと手元のコミットが上に載る。上流がなければ取り込み元を
 * 選んで上流にする
 */
async function pullSheetFlow(): Promise<void> {
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const remote = 'pl-remote';
  const commit = (name: string) => {
    writeFileSync(join(root, `${name}.txt`), `${name}\n`);
    git('add', `${name}.txt`);
    git('commit', '-q', '-m', name);
  };
  // メインビューに重ねた Pull のシートで、取り込み方（label）を選んで Pull を押す。押せない取り込み方では押せない
  let seen: Omit<Sheet, 'id'> | undefined;
  const pull = (label: RegExp, source?: string) =>
    withSheets(
      (sheet) => {
        seen = sheet;
        const choice = (sheet.choices ?? []).findIndex((c) => label.test(c.label));
        return choice < 0 || sheet.choices![choice]!.blocked ? undefined : { index: 0, choice };
      },
      () =>
        withWindow(
          {
            showQuickPick: async (items: readonly string[]) => items.find((i) => i === source),
            showInformationMessage: async () => undefined,
          },
          async () => vscode.commands.executeCommand('amonhen.pull'),
        ),
    );
  try {
    // pl-src に 2 つ進んだものを用意し、pl-remote から取れるようにする
    git('switch', '-q', '-c', 'pl-src');
    commit('pl-a');
    commit('pl-b');
    git('switch', '-q', branch);
    git('remote', 'add', remote, root);
    git('fetch', '-q', remote, 'pl-src');
    git('branch', 'pl-main', 'pl-src~2');
    git('switch', '-q', 'pl-main');
    await repo.refresh();
    await until('pl-main に切り替わる', () => repo.current.status?.branch.head === 'pl-main');

    // 上流がないので、取り込み元を選ぶ（上流になる）
    await pull(/Follow git’s Settings/, `${remote}/pl-src`);
    assert.equal(git('rev-parse', 'pl-main').trim(), git('rev-parse', 'pl-src').trim(), lastErrors());
    assert.equal(git('rev-parse', '--abbrev-ref', 'pl-main@{upstream}').trim(), `${remote}/pl-src`);

    // 分かれる: 手元に 1 つ、pl-src に 1 つ
    commit('pl-local');
    git('switch', '-q', 'pl-src');
    commit('pl-c');
    git('switch', '-q', 'pl-main');
    git('fetch', '-q', remote, 'pl-src');
    await repo.refresh();
    await until('上流が読める', () => (repo.current.branches ?? []).some((b) => b.name === 'refs/heads/pl-main' && b.upstream));
    const before = git('rev-parse', 'pl-main').trim();
    await pull(/Fast-Forward Only/);
    assert.equal(git('rev-parse', 'pl-main').trim(), before, 'Fast-Forward Only は押せない');
    const choices = seen?.choices ?? [];
    const ff = choices.find((c) => /Fast-Forward Only/.test(c.label))!;
    assert.ok(ff.blocked);
    // 押せないわけは、絵の右に
    assert.match(drawnText(ff.drawing), /can’t pull these: you have 1 local commit/);
    const rebase = choices.find((c) => /^Rebase/.test(c.label));
    assert.match(String(rebase?.lines?.join(' ')), /replayed on top/);
    assert.match(drawnText(rebase?.drawing), /After the rebase:\n  pl-local′/);
    assert.ok(seen?.lists?.[0]?.items.some((i) => i.label === 'pl-c'), '取り込むコミットが並ぶ');

    await pull(/^Rebase/);
    await until('rebase が終わる', () => git('log', '-1', '--format=%s', 'pl-main').trim() === 'pl-local');
    assert.equal(git('rev-parse', 'pl-main~1').trim(), git('rev-parse', 'pl-src').trim(), lastErrors());
  } finally {
    git('switch', '-q', '-f', branch);
    for (const b of ['pl-main', 'pl-src']) if (git('branch', '--list', b)) git('branch', '-D', b);
    if (git('remote').split('\n').includes(remote)) git('remote', 'remove', remote);
    await repo.refresh();
  }
}

/**
 * Push: 送るコミットと見ておくこと（fixup!・秘密らしいファイル）を見せてから送る。上流が先に進んでいれば、消える
 * コミットを見せて Pull… か Force Push。Force Push は見せたときの上流のコミットのときだけ置き換える
 */
async function pushSheetFlow(): Promise<void> {
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const bare = join(root, '..', `amonhen-push-sheet-${process.pid}.git`);
  const remote = 'ps-remote';
  const commit = (name: string, subject = name) => {
    writeFileSync(join(root, name), `${name}\n`);
    git('add', name);
    git('commit', '-q', '-m', subject);
  };
  const inBare = (...args: string[]) => childProcess.execFileSync('git', args, { cwd: bare, encoding: 'utf8' });
  // メインビューに重ねた Push のシート。一覧の行（open）を押すと差分を開く。press はボタン。before は答える前に
  let seen: Omit<Sheet, 'id'> | undefined;
  const push = (action: { open?: RegExp; press?: string }, command = 'amonhen.push', before?: () => void) =>
    withSheets(
      (sheet, open) => {
        seen = sheet;
        before?.();
        if (action.open) {
          open?.((sheet.lists ?? []).flatMap((l) => l.items).findIndex((i) => action.open!.test(i.label)));
          return undefined;
        }
        const index = sheet.buttons.indexOf(action.press ?? '');
        return index < 0 ? undefined : { index, choice: 0 };
      },
      () => withWindow({ showInformationMessage: async () => undefined }, async () => vscode.commands.executeCommand(command)),
    );
  try {
    git('init', '-q', '--bare', bare);
    git('remote', 'add', remote, bare);
    git('switch', '-q', '-c', 'ps-branch');
    git('push', '-q', '-u', remote, 'ps-branch');
    commit('ps-a.txt', 'fixup! ps');
    commit('.env', 'Add settings');
    await repo.refresh();
    await until('ps-branch の上流が読める', () =>
      (repo.current.branches ?? []).some((b) => b.name === 'refs/heads/ps-branch' && b.upstream),
    );
    // 送る変更すべての行とコミットの行は、差分を開く（送らない）
    const tabs = () => vscode.window.tabGroups.all.flatMap((g) => g.tabs).map((t) => t.label);
    await push({ open: /^All changes to send/ });
    // 複数ファイルの diff エディタのタブは、名前の後ろにファイルの数が付く
    const opened = (title: string) => tabs().some((t) => t.startsWith(title));
    await until('送る変更すべての差分が開く', () => opened('All changes to send (2): ps-remote/ps-branch → ps-branch'));
    await push({ open: /^Add settings$/ });
    const settings = git('rev-parse', '--short=8', 'HEAD').trim();
    await until('コミットの差分が開く', () => opened(`${settings} Add settings`));
    assert.notEqual(inBare('rev-parse', 'ps-branch').trim(), git('rev-parse', 'HEAD').trim(), '差分を開くだけで送らない');
    await vscode.window.tabGroups.close(
      vscode.window.tabGroups.all.flatMap((g) => g.tabs).filter((t) => /^All changes to send|Add settings/.test(t.label)),
    );
    await push({ press: 'Push' });
    assert.equal(inBare('rev-parse', 'ps-branch').trim(), git('rev-parse', 'HEAD').trim(), lastErrors());
    assert.equal(seen?.title, 'Push 2 commits to ps-remote/ps-branch?');
    const warnings = seen?.warnings ?? [];
    assert.ok(warnings.includes('1 commit looks unfinished (fixup!, squash! or WIP).'), warnings.join(' | '));
    assert.ok(warnings.includes('Adds files that may hold secrets: .env'), warnings.join(' | '));
    assert.ok(seen?.lists?.[0]?.items.some((i) => i.label === 'Add settings'));
    // 送った後の形: 上流の札が手元の先端へ
    assert.match(drawnText(seen?.drawing), /After the push:\n  Add settings  \[ps-remote\/ps-branch/);

    // 上流が先に進む（別の場所からの push）。手元にも 1 つ
    const theirs = git('commit-tree', '-p', 'HEAD', '-m', 'theirs', `HEAD^{tree}`).trim();
    git('push', '-q', remote, `${theirs}:refs/heads/ps-branch`);
    git('fetch', '-q', remote);
    commit('ps-b.txt', 'ours');
    await repo.refresh();
    await push({ press: 'Force Push' });
    assert.match(seen?.lines.join('\n') ?? '', /loses 1 commit\. Replaces ps-remote\/ps-branch only if it is still at/);
    assert.deepEqual(seen?.buttons, ['Pull…', 'Force Push']);
    // 上流から消えるコミット
    assert.match(drawnText(seen?.drawing), /After the force push:[^]*\n  theirs\n/);
    assert.equal(inBare('rev-parse', 'ps-branch').trim(), git('rev-parse', 'HEAD').trim(), lastErrors());

    // 見せた後に上流が動いていれば、Force Push は断られる
    commit('ps-c.txt', 'ours again');
    const moved = git('commit-tree', '-p', theirs, '-m', 'moved', `HEAD^{tree}`).trim();
    git('fetch', '-q', remote);
    await repo.refresh();
    const errorsBefore = errors.length;
    // 見せた後に（選ぶ前に）上流が動く
    await push({ press: 'Force Push' }, 'amonhen.forcePush', () => git('push', '-q', '-f', remote, `${moved}:refs/heads/ps-branch`));
    assert.equal(inBare('rev-parse', 'ps-branch').trim(), moved, `置き換えない（${lastErrors()}）`);
    assert.ok(errors.length > errorsBefore, 'push が断られたと知らせる');
  } finally {
    git('switch', '-q', '-f', branch);
    if (git('branch', '--list', 'ps-branch')) git('branch', '-D', 'ps-branch');
    if (git('remote').split('\n').includes(remote)) git('remote', 'remove', remote);
    rmSync(bare, { recursive: true, force: true });
    await repo.refresh();
  }
}

/**
 * 構文の色: History の詳細のコミットの差分、Working Copy の差分、Blame の行に、エンジンの tree-sitter の色が後から
 * 届く（TypeScript の `const` はキーワード）
 */
async function syntaxFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  const file = join(root, 'syn.ts');
  const keyword = (line: { syntax?: [number, number, number][] } | undefined) => line?.syntax?.some((s) => s[0] === 0 && s[1] === 5 && s[2] === 1);
  try {
    writeFileSync(file, 'const a = 1;\n');
    git('add', 'syn.ts');
    git('commit', '-q', '-m', 'add syn.ts');
    const oid = git('rev-parse', 'HEAD').trim();
    const panel = await showView('amonhen.showHistory');
    let mark = posted.length;
    await panel.history.handle({ type: 'select', oid });
    await waitPosted('details', mark, (m) => m.details.oid === oid);
    await panel.history.handle({ type: 'commitDiff', oid, path: 'syn.ts' });
    await waitPosted('commitDiff', mark, (m) => m.oid === oid && keyword(m.diff.hunks[0]?.lines[0]) === true);

    // Working Copy の差分（追加した行）
    writeFileSync(file, 'const a = 1;\nconst b = 2;\n');
    const wc = (await showView('amonhen.showWorkingCopy')).workingCopy;
    mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    await waitPosted('wcFiles', mark, (m) => m.files.some((f) => f.path === 'syn.ts'));
    mark = posted.length;
    await wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'syn.ts' });
    await waitPosted(
      'wcDiff',
      mark,
      (m) => m.diff?.path === 'syn.ts' && m.diff.hunks.some((h) => h.lines.some((l) => l.kind === '+' && keyword(l))),
    );

    // Blame の行
    mark = posted.length;
    await vscode.commands.executeCommand('amonhen.blame', vscode.Uri.file(file));
    const blame = await waitPosted('blameSyntax', mark, (m) => m.path === 'syn.ts');
    assert.equal(blame.syntax.length, 2);
    assert.ok(keyword({ syntax: blame.syntax[1] }), JSON.stringify(blame.syntax));
  } finally {
    git('reset', '-q', '--hard', start);
    rmSync(file, { force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * Working Copy の差分で空白を無視する（エンジン）: 空白だけの変更は差分に出ず、その間は行を stage しない。戻すと出る
 */
async function workingWhitespaceFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  const file = join(root, 'ws.txt');
  const wc = (await showView('amonhen.showWorkingCopy')).workingCopy;
  const choose = async (whitespace: 'exact' | 'all') => {
    const at = posted.length;
    await wc.handle({ type: 'wcWhitespace', whitespace });
    return (await waitPosted('wcDiff', at, (m) => m.diff?.path === 'ws.txt' && m.whitespace === whitespace)).diff!;
  };
  const removed = (diff: { hunks: { lines: { kind: string }[] }[] }) => diff.hunks.some((h) => h.lines.some((l) => l.kind === '-'));
  try {
    writeFileSync(file, 'a b\nc\n');
    git('add', 'ws.txt');
    git('commit', '-q', '-m', 'add ws.txt');
    writeFileSync(file, 'a  b\nc\nd\n');
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    await waitPosted('wcFiles', mark, (m) => m.files.some((f) => f.path === 'ws.txt'));
    mark = posted.length;
    await wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'ws.txt' });
    const first = await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'ws.txt');
    assert.equal(first.whitespace, 'exact');
    assert.ok(removed(first.diff!), JSON.stringify(first.diff));

    const ignored = await choose('all');
    assert.ok(!removed(ignored), JSON.stringify(ignored));
    assert.ok(ignored.hunks.some((h) => h.lines.some((l) => l.kind === '+' && l.text === 'd')), JSON.stringify(ignored));
    // 無視している間は、行の stage を断る（index は変わらない）
    await wc.handle({ type: 'wcStageLines', group: 'unstaged', path: 'ws.txt', version: ignored.version, lines: [{ kind: '+', new: 3 }] });
    assert.equal(git('diff', '--cached', '--name-only').trim(), '');

    assert.ok(removed(await choose('exact')));
  } finally {
    await wc.handle({ type: 'wcWhitespace', whitespace: 'exact' });
    git('reset', '-q', '--hard', start);
    rmSync(file, { force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * Working Copy の差分で見る側を選ぶ（エンジン）: Unstaged・Staged・All はファイルを替えても同じで、その側に変更が
 * なければ、空白を無視していて All を出せなければ、HEAD → 作業ツリーの 1 つの差分で表せなければ、そう言う。
 * 節に分けたら、節ごとの行数（workingStatsSplit）を送る
 */
async function workingSidesFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  const file = join(root, 'sides.txt');
  const other = join(root, 'sides-other.txt');
  const wc = (await showView('amonhen.showWorkingCopy')).workingCopy;
  const changed = (diff: { hunks: { lines: { kind: string; text: string; staged?: boolean }[] }[] }) =>
    diff.hunks.flatMap((h) => h.lines).filter((l) => l.kind !== ' ');
  /** 見る側を選んで、その答え（差分かわけ）を待つ */
  const choose = async (side: 'unstaged' | 'staged' | 'all', path = 'sides.txt') => {
    const at = posted.length;
    await wc.handle({ type: 'wcSide', side });
    return waitPosted('wcDiff', at, (m) => m.diff?.path === path && m.side === side);
  };
  const note = async (run: () => Promise<unknown>, path = 'sides.txt') => {
    const at = posted.length;
    await run();
    return (await waitPosted('wcDiffNote', at, (m) => m.path === path)).note;
  };
  try {
    writeFileSync(file, 'a\nb\nc\nd\ne\n');
    writeFileSync(other, 'x\n');
    git('add', 'sides.txt', 'sides-other.txt');
    git('commit', '-q', '-m', 'add sides.txt');
    // 2 行目を stage し、4 行目は作業ツリーだけで変える
    writeFileSync(file, 'a\nB\nc\nd\ne\n');
    git('add', 'sides.txt');
    writeFileSync(file, 'a\nB\nc\nD\ne\n');
    writeFileSync(other, 'y\n');
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    // daemon は別のプロセスで、git add の後、作業ツリーを書き換える前の status を先に送ることがある（staged だけ）。
    // 両方の側に出るまで待つ（Unstaged に変更がないと、差分の代わりにわけが来る）
    const both = (m: Message<'wcFiles'>, path: string) =>
      m.files.some((f) => f.group === 'staged' && f.path === path) && m.files.some((f) => f.group === 'unstaged' && f.path === path);
    await waitPosted('wcFiles', mark, (m) => m.engine && both(m, 'sides.txt'));

    // 最初は Unstaged（index → 作業ツリー）
    const unstagedDiff = (
      await sendAndWait(
        () => wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'sides.txt', side: 'unstaged' }),
        'wcDiff',
        (m) => m.diff?.path === 'sides.txt' && m.side === 'unstaged',
      )
    ).diff!;
    assert.deepEqual(changed(unstagedDiff).map((l) => [l.kind, l.text]), [['-', 'd'], ['+', 'D']]);
    assert.equal(unstagedDiff.combined, undefined);

    // Staged（HEAD → index）
    const stagedDiff = await choose('staged');
    assert.equal(stagedDiff.group, 'staged');
    assert.deepEqual(changed(stagedDiff.diff!).map((l) => [l.kind, l.text]), [['-', 'b'], ['+', 'B']]);

    // All（HEAD → 作業ツリー）: 行ごとに stage したか
    const all = await choose('all');
    assert.equal(all.diff!.combined, true);
    assert.deepEqual(
      changed(all.diff!).map((l) => [l.kind, l.text, l.staged]),
      [
        ['-', 'b', true],
        ['+', 'B', true],
        ['-', 'd', false],
        ['+', 'D', false],
      ],
    );

    // 見る側はファイルを替えても同じ。stage していないファイルの All は、作業ツリーの側だけ
    mark = posted.length;
    await wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'sides-other.txt' });
    const otherAll = await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'sides-other.txt');
    assert.equal(otherAll.side, 'all');
    assert.ok(changed(otherAll.diff!).every((l) => l.staged === false), JSON.stringify(otherAll.diff));
    // Staged に変更がなければ、そう言う
    assert.equal(await note(() => wc.handle({ type: 'wcSide', side: 'staged' }), 'sides-other.txt'), 'noStaged');

    // 空白を無視している間は All を出さない（黙って替えず、わけを言う）
    mark = posted.length;
    await wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'sides.txt', side: 'all' });
    await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'sides.txt' && m.side === 'all');
    assert.equal(await note(() => wc.handle({ type: 'wcWhitespace', whitespace: 'all' })), 'allWhitespace');
    mark = posted.length;
    await wc.handle({ type: 'wcWhitespace', whitespace: 'exact' });
    await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'sides.txt' && m.diff.combined === true);

    // index の変更を作業ツリーで戻した: 1 つの差分では表せない（status の形は変わらないので、一覧は送り直さない）
    writeFileSync(file, 'a\nb\nc\nd\ne\n');
    await vscode.commands.executeCommand('amonhen.refresh');
    assert.equal(await note(() => wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'sides.txt' })), 'allUnavailable');
    // Unstaged・Staged では読める
    assert.deepEqual(changed((await choose('unstaged')).diff!).map((l) => [l.kind, l.text]), [['-', 'B'], ['+', 'b']]);

    // 節に分けたら、節ごとの行数（Staged は HEAD → index、Unstaged は index → 作業ツリー）
    writeFileSync(file, 'a\nB\nc\nD\ne\nf\n');
    await vscode.commands.executeCommand('amonhen.refresh');
    mark = posted.length;
    await wc.handle({ type: 'wcLook', sections: true });
    const split = await waitPosted('wcSplitStats', mark, (m) => m.unstaged.some((s) => s.path === 'sides.txt'));
    const count = (list: { path: string; added: number | null; removed: number | null }[]) => {
      const s = list.find((x) => x.path === 'sides.txt')!;
      return [s.added, s.removed];
    };
    assert.deepEqual(count(split.staged), [1, 1]);
    assert.deepEqual(count(split.unstaged), [2, 1]);
  } finally {
    await wc.handle({ type: 'wcLook', sections: false });
    await wc.handle({ type: 'wcWhitespace', whitespace: 'exact' });
    await wc.handle({ type: 'wcSide', side: 'unstaged' });
    git('reset', '-q', '--hard', start);
    rmSync(file, { force: true });
    rmSync(other, { force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * Working Copy のたたんだ差分（エンジン）: 変更のない所は隙間の行にたたまれ、20 行ずつ・すべて開ける。開いても
 * version は変わらないので、開く前に選んだ行の stage が「ファイルが変わった」と断られない。Show Whole File（すべての
 * 隙間を開く）の行でも stage でき、All の帯（Webview は stage: false で頼む）で外せる
 */
async function workingFoldFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  const file = join(root, 'fold.txt');
  const wc = (await showView('amonhen.showWorkingCopy')).workingCopy;
  const lines = Array.from({ length: 80 }, (_, i) => `line ${i + 1}`);
  const changedLines = (diff: FileDiff) => diff.hunks.flatMap((h) => h.lines).filter((l) => l.kind !== ' ');
  const gapsOf = (diff: FileDiff) => diff.hunks.flatMap((h) => (h.gap ? [[h.gap.index, h.gap.hidden, h.gap.shown]] : []));
  /** 変更の行を、選んだ行（wcStageLines の lines）に */
  const selection = (lines: DiffLine[]): SelectedLine[] => lines.map((l) => (l.kind === '-' ? { kind: '-', old: l.old! } : { kind: '+', new: l.new! }));
  /** 隙間の開き方を変えて、読み直した差分を待つ */
  const setGaps = async (side: 'unstaged' | 'staged' | 'all', open: { gap: number; top: number; bottom: number }[]) => {
    const at = posted.length;
    await wc.handle({ type: 'wcGaps', path: 'fold.txt', side, open });
    return (await waitPosted('wcDiff', at, (m) => m.diff?.path === 'fold.txt' && JSON.stringify(m.open) === JSON.stringify(open))).diff!;
  };
  try {
    writeFileSync(file, `${lines.join('\n')}\n`);
    git('add', 'fold.txt');
    git('commit', '-q', '-m', 'add fold.txt');
    writeFileSync(file, `${lines.map((l) => (l === 'line 10' ? 'LINE 10' : l === 'line 60' ? 'LINE 60' : l)).join('\n')}\n`);
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    await waitPosted('wcFiles', mark, (m) => m.engine && m.files.some((f) => f.path === 'fold.txt'));
    const closed = (
      await sendAndWait(
        () => wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'fold.txt', side: 'unstaged' }),
        'wcDiff',
        (m) => m.diff?.path === 'fold.txt' && m.side === 'unstaged',
      )
    ).diff!;
    // `@@` の見出しの代わりに隙間の行: 頭の 6 行、間の 43 行、末尾の 17 行
    assert.equal(closed.folded, true);
    assert.deepEqual(gapsOf(closed), [
      [0, 6, 0],
      [1, 43, 0],
      [2, 17, 0],
    ]);
    assert.ok(closed.hunks.every((h) => !h.header.startsWith('@@')), JSON.stringify(closed.hunks.map((h) => h.header)));

    // 間の隙間を下へ 20 行、末尾の隙間をすべて開く。変更の行も version も同じ
    const down = await setGaps('unstaged', [{ gap: 1, top: 20, bottom: 0 }]);
    assert.deepEqual(gapsOf(down), [
      [0, 6, 0],
      [1, 23, 20],
      [2, 17, 0],
    ]);
    assert.equal(down.version, closed.version, '開いても version は変わらない');
    const opened = await setGaps('unstaged', [
      { gap: 1, top: 20, bottom: 0 },
      { gap: 2, top: 0, bottom: 0xffffffff },
    ]);
    assert.deepEqual(gapsOf(opened)[2], [2, 0, 17]);
    assert.ok(opened.hunks.at(-1)!.lines.some((l) => l.text === 'line 80'), '末尾まで見える');

    // 開く前（closed）に選んだ 10 行目の書き換えを stage する: 断られず、その行だけが入る
    let warned = false;
    const setStatusBarMessage = () => {
      warned = true;
      return { dispose() {} };
    };
    const ten = changedLines(closed).slice(0, 2);
    // stage した後の読み直しは、amonhen.refresh より先に届くことがある（そのときは refresh では送り直さない）
    mark = posted.length;
    await withWindow({ setStatusBarMessage }, () =>
      wc.handle({
        type: 'wcStageLines',
        group: 'unstaged',
        path: 'fold.txt',
        version: closed.version,
        lines: selection(ten),
      }),
    );
    assert.equal(warned, false, '「ファイルが変わった」と言わない');
    await until('10 行目の stage', () => git('diff', '--cached', '--', 'fold.txt').includes('+LINE 10'));
    assert.ok(!git('diff', '--cached', '--', 'fold.txt').includes('LINE 60'));
    // 開き方はファイルと側ごとに覚える（読み直しても開いたまま）
    await vscode.commands.executeCommand('amonhen.refresh');
    const kept = (await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'fold.txt' && !changedLines(m.diff).some((l) => l.text === 'LINE 10'))).diff!;
    assert.deepEqual(gapsOf(kept).at(-1), [gapsOf(kept).length - 1, 0, 17]);

    // Show Whole File（すべての隙間を開く）の差分の行で、60 行目を stage する
    const count = gapsOf(kept).length;
    const whole = await setGaps(
      'unstaged',
      Array.from({ length: count }, (_, gap) => ({ gap, top: 0, bottom: 0xffffffff })),
    );
    assert.ok(gapsOf(whole).every(([, hidden]) => hidden === 0), JSON.stringify(gapsOf(whole)));
    assert.equal(whole.hunks.flatMap((h) => h.lines).length, 81, 'ファイル全体（80 行と消した 1 行）');
    const sixty = changedLines(whole);
    await wc.handle({
      type: 'wcStageLines',
      group: 'unstaged',
      path: 'fold.txt',
      version: whole.version,
      lines: selection(sixty),
    });
    await until('60 行目の stage', () => git('diff', '--cached', '--', 'fold.txt').includes('+LINE 60') && git('diff', '--', 'fold.txt') === '');

    // All: 帯で 60 行目を外す（Webview は帯を押すと combined の stage: false で頼む）
    mark = posted.length;
    await wc.handle({ type: 'wcSide', side: 'all' });
    const all = (await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'fold.txt' && m.side === 'all')).diff!;
    assert.equal(all.combined, true);
    assert.equal(all.folded, true);
    const allLines = changedLines(all);
    assert.ok(allLines.every((l) => l.staged), JSON.stringify(allLines));
    const sixtyAll = allLines.filter((l) => l.text.endsWith('60'));
    await wc.handle({
      type: 'wcStageLines',
      group: 'staged',
      path: 'fold.txt',
      version: all.version,
      lines: selection(sixtyAll),
      stage: false,
      combined: true,
    });
    await until('60 行目を外す', () => !git('diff', '--cached', '--', 'fold.txt').includes('LINE 60') && git('diff', '--', 'fold.txt').includes('+LINE 60'));
  } finally {
    await wc.handle({ type: 'wcSide', side: 'unstaged' });
    for (const side of ['unstaged', 'staged', 'all'] as const) await wc.handle({ type: 'wcGaps', path: 'fold.txt', side, open: [] });
    git('reset', '-q', '--hard', start);
    rmSync(file, { force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * Working Copy でいくつか選んだファイルの並べた差分（エンジン）: 選んだ見る側に変更のあるファイルの差分が、ファイル
 * ごとに届く。Files to open together の数で削る。並べた中の 1 つのファイルの行を、そのファイルの差分で stage できる。
 * 1 つをすべて stage しても、選んだまま並べ直す（見る側は替えない。そのファイルは Unstaged の側から外れる）
 */
async function workingStackFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  const names = Array.from({ length: 6 }, (_, i) => `stack-${i + 1}.txt`);
  const wc = (await showView('amonhen.showWorkingCopy')).workingCopy;
  const lines = Array.from({ length: 30 }, (_, i) => `line ${i + 1}`);
  const changedLines = (diff: FileDiff) => diff.hunks.flatMap((h) => h.lines).filter((l) => l.kind !== ' ');
  const selectedOf = (l: DiffLine): SelectedLine => (l.kind === '-' ? { kind: '-', old: l.old! } : { kind: '+', new: l.new! });
  const config = vscode.workspace.getConfiguration('amonhen');
  /** ファイルを選んで、並べた差分を待つ */
  const choose = async (paths: string[], match: (m: Message<'wcStack'>) => boolean = () => true) => {
    return sendAndWait(
      () => wc.handle({ type: 'wcSelectFiles', group: 'unstaged', path: paths.at(-1)!, paths }),
      'wcStack',
      (m) => m.paths.join() === paths.join() && match(m),
    );
  };
  try {
    for (const name of names) writeFileSync(join(root, name), `${lines.join('\n')}\n`);
    git('add', ...names);
    git('commit', '-q', '-m', 'add stack files');
    // どれも 5 行目を、2 つ目は 25 行目も書き換える
    for (const [i, name] of names.entries()) {
      writeFileSync(join(root, name), `${lines.map((l) => (l === 'line 5' || (i === 1 && l === 'line 25') ? l.toUpperCase() : l)).join('\n')}\n`);
    }
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    await waitPosted('wcFiles', mark, (m) => m.engine && names.every((n) => m.files.some((f) => f.path === n)));
    await wc.handle({ type: 'wcSide', side: 'unstaged' });

    // 3 つ選ぶと、3 つの差分が選んだ順に、ファイルごとに届く
    const three = names.slice(0, 3);
    const stacked = await choose(three, (m) => m.files.length === 3);
    assert.equal(stacked.side, 'unstaged');
    assert.equal(stacked.total, 3);
    assert.deepEqual(stacked.files.map((f) => [f.group, f.diff.path, f.diff.folded]), three.map((n) => ['unstaged', n, true]));
    assert.deepEqual(changedLines(stacked.files[1]!.diff).map((l) => [l.kind, l.text]), [['-', 'line 5'], ['+', 'LINE 5'], ['-', 'line 25'], ['+', 'LINE 25']]);

    // Files to open together の数で削る（6 つ選んで、5 つまで）
    await config.update('diff.filesToOpenTogether', 5, vscode.ConfigurationTarget.Global);
    const capped = await choose(names, (m) => m.files.length === 5);
    assert.equal(capped.total, 6);
    assert.deepEqual(capped.files.map((f) => f.diff.path), names.slice(0, 5));
    await config.update('diff.filesToOpenTogether', undefined, vscode.ConfigurationTarget.Global);

    // 並べた中の 2 つ目のファイルの、5 行目の書き換えだけを stage する（そのファイルの差分で頼む）
    const again = await choose(three, (m) => m.files.length === 3);
    const second = again.files[1]!;
    const five = changedLines(second.diff).slice(0, 2);
    mark = posted.length;
    await wc.handle({
      type: 'wcStageLines',
      group: second.group,
      path: second.diff.path,
      version: second.diff.version,
      lines: five.map(selectedOf),
    });
    await until('2 つ目の 5 行目の stage', () => git('diff', '--cached', '--', names[1]!).includes('+LINE 5'));
    assert.ok(!git('diff', '--cached', '--', names[1]!).includes('LINE 25'));
    assert.equal(git('diff', '--cached', '--name-only').trim(), names[1]);
    // 並べたまま読み直す: 2 つ目は 25 行目だけ
    const restacked = await waitPosted('wcStack', mark, (m) => m.paths.join() === three.join() && m.files.length === 3 && changedLines(m.files[1]!.diff).length === 2);
    assert.ok(changedLines(restacked.files[1]!.diff).every((l) => l.text.endsWith('25')), JSON.stringify(changedLines(restacked.files[1]!.diff)));

    // 1 つ目をすべて stage しても、3 つとも選んだまま。見る側は Unstaged のまま、1 つ目は並べた差分から外れる
    mark = posted.length;
    await wc.handle({ type: 'wcStageFiles', op: 'stage', files: [{ group: 'unstaged', path: names[0]! }] });
    const after = await waitPosted('wcStack', mark, (m) => m.paths.join() === three.join() && m.files.length === 2);
    assert.equal(after.side, 'unstaged');
    assert.equal(after.total, 2);
    assert.deepEqual(after.files.map((f) => f.diff.path), [names[1], names[2]]);
    // 2 つのファイルにまたがって選んだ行（2 つ目の 25 行目と 3 つ目の 5 行目）を 1 回で stage する（ファイルごとに、
    // そのファイルの差分の版で。アプリと同じ）。本物の Webview が読み直して版が替わったら、最後に届いた並べた差分で頼み直す
    let latest = after;
    await sendAndWait(
      async () => {
        latest =
          [...posted].reverse().find((m): m is Message<'wcStack'> => m.type === 'wcStack' && m.side === 'unstaged' && m.paths.join() === three.join()) ?? latest;
        await wc.handle({
          type: 'wcLineParts',
          op: 'stage',
          parts: latest.files.map((f) => ({ group: f.group, path: f.diff.path, version: f.diff.version, lines: changedLines(f.diff).map(selectedOf) })),
        });
      },
      'wcStack',
      (m) => m.side === 'unstaged' && m.paths.join() === three.join() && m.files.length === 0,
    );
    await until('2 つのファイルにまたがった行の stage', () => git('diff', '--cached', '--', names[1]!).includes('+LINE 25') && git('diff', '--cached', '--', names[2]!).includes('+LINE 5'));
    assert.equal(git('diff', '--', ...three).trim(), '');
    // Staged の側では、stage した 3 つとも
    mark = posted.length;
    await wc.handle({ type: 'wcSide', side: 'staged' });
    const staged = await waitPosted('wcStack', mark, (m) => m.side === 'staged');
    assert.deepEqual(staged.files.map((f) => [f.group, f.diff.path]), three.map((n) => ['staged', n]));
    // All では 3 つとも（HEAD → 作業ツリー）
    mark = posted.length;
    await wc.handle({ type: 'wcSide', side: 'all' });
    const all = await waitPosted('wcStack', mark, (m) => m.side === 'all');
    assert.deepEqual(all.files.map((f) => [f.diff.path, f.diff.combined]), three.map((n) => [n, true]));
  } finally {
    await config.update('diff.filesToOpenTogether', undefined, vscode.ConfigurationTarget.Global);
    await wc.handle({ type: 'wcSide', side: 'unstaged' });
    git('reset', '-q', '--hard', start);
    for (const name of names) rmSync(join(root, name), { force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * Working Copy の All Files（エンジン）: HEAD の木（treeEntries）に status（untracked など）を重ねる。変えていない
 * ファイルは HEAD の中身（treeFile の plain。HEAD で変えたファイルでも印は付けない）、変えたファイルはファイル全体の
 * HEAD → 作業ツリーの差分で、その行を stage できる。変えた画像は前と後、変えていない画像は 1 枚の絵
 */
async function workingAllFilesFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  const dir = join(root, 'allfiles');
  const wc = (await showView('amonhen.showWorkingCopy')).workingCopy;
  // 1×1 の PNG（赤と青）
  const red = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==', 'base64');
  const blue = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==', 'base64');
  const lines = Array.from({ length: 12 }, (_, i) => `line ${i + 1}`);
  const changedLines = (diff: FileDiff) => diff.hunks.flatMap((h) => h.lines).filter((l) => l.kind !== ' ');
  try {
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'kept.txt'), 'one\n');
    writeFileSync(join(dir, 'changed.txt'), `${lines.join('\n')}\n`);
    writeFileSync(join(dir, 'pic.png'), red);
    writeFileSync(join(dir, 'same.png'), red);
    git('add', 'allfiles');
    git('commit', '-q', '-m', 'add allfiles');
    // HEAD で kept.txt を変える（History の All Files なら印が付く）
    writeFileSync(join(dir, 'kept.txt'), 'one\ntwo\n');
    git('add', 'allfiles/kept.txt');
    git('commit', '-q', '-m', 'change kept.txt');
    const head = git('rev-parse', 'HEAD').trim();
    // 作業ツリーで 2 行目と 11 行目、画像を変え、untracked のファイルを足す
    writeFileSync(join(dir, 'changed.txt'), `${lines.map((l) => (l === 'line 2' || l === 'line 11' ? l.toUpperCase() : l)).join('\n')}\n`);
    writeFileSync(join(dir, 'pic.png'), blue);
    mkdirSync(join(dir, 'new'), { recursive: true });
    writeFileSync(join(dir, 'new', 'u.txt'), 'untracked\n');
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    const filesMessage = await waitPosted('wcFiles', mark, (m) => m.engine && m.head === head && m.files.some((f) => f.path === 'allfiles/new/u.txt'));
    await wc.handle({ type: 'wcContent', allFiles: true, side: 'all' });

    // 木: HEAD のフォルダの中身に、untracked のフォルダ・ファイルを重ねる
    const entries = async (path: string) => {
      const at = posted.length;
      await wc.handle({ type: 'wcTreeEntries', path });
      return waitPosted('wcTreeEntries', at, (m) => m.path === path);
    };
    const top = await entries('');
    assert.equal(top.head, head);
    assert.ok(top.entries.some((e) => e.name === 'allfiles' && e.kind === 'folder'), JSON.stringify(top.entries));
    const inside = await entries('allfiles');
    assert.deepEqual(inside.entries.map((e) => e.name).sort(), ['changed.txt', 'kept.txt', 'pic.png', 'same.png']);
    const overlay = statusOverlay(filesMessage.files);
    assert.ok(overlay.folders.has('allfiles') && overlay.folders.has('allfiles/new'));
    assert.deepEqual(
      folderChildren('allfiles', inside.entries, overlay).map((n) => [n.name, n.folder, n.mark?.letter ?? '']),
      [
        ['new', true, ''],
        ['changed.txt', false, 'M'],
        ['kept.txt', false, ''],
        ['pic.png', false, 'M'],
        ['same.png', false, ''],
      ],
    );
    assert.deepEqual(folderChildren('allfiles/new', [], overlay).map((n) => [n.path, n.mark?.letter]), [['allfiles/new/u.txt', 'U']]);

    // リスト: HEAD の木全体を 1 回で読む（名前は根からのパス、フォルダの中身は親の後）
    const pathsAt = posted.length;
    await wc.handle({ type: 'wcTreePaths' });
    const paths = await waitPosted('wcTreePaths', pathsAt, () => true);
    assert.equal(paths.head, head);
    assert.equal(paths.error, undefined);
    const wholeNames = paths.entries.map((e) => e.name);
    for (const name of ['allfiles', 'allfiles/changed.txt', 'allfiles/kept.txt']) assert.ok(wholeNames.includes(name), JSON.stringify(wholeNames));
    assert.ok(wholeNames.indexOf('allfiles') < wholeNames.indexOf('allfiles/kept.txt'));
    assert.equal(paths.entries.find((e) => e.name === 'allfiles')?.kind, 'folder');

    // 変えていないファイル: HEAD の中身だけ（HEAD で変えた行にも印を付けない）
    mark = posted.length;
    await wc.handle({ type: 'wcTreeOpen', path: 'allfiles/kept.txt' });
    const kept = await waitPosted('wcTreeFile', mark, (m) => m.path === 'allfiles/kept.txt');
    assert.equal(kept.view.kind, 'text');
    if (kept.view.kind === 'text') {
      assert.deepEqual(kept.view.lines.map((l) => l.text), ['one', 'two']);
      assert.ok(kept.view.lines.every((l) => l.mark === undefined && l.removedBefore === undefined), JSON.stringify(kept.view.lines));
    }

    // 変えたファイル: ファイル全体の HEAD → 作業ツリーの差分（Changes と同じ隙間の行の形で、隠した行はない）。
    // 2 行目の書き換えだけを stage する
    mark = posted.length;
    await wc.handle({ type: 'wcTreeOpen', path: 'allfiles/changed.txt' });
    const whole = (await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'allfiles/changed.txt')).diff!;
    assert.equal(whole.combined, true);
    assert.equal(whole.folded, true, '隙間の行の形');
    assert.ok(whole.hunks.every((h) => (h.gap?.hidden ?? 0) === 0), JSON.stringify(whole.hunks.map((h) => h.gap)));
    assert.equal(whole.hunks.flatMap((h) => h.lines).filter((l) => l.kind !== '-').length, 12, 'ファイル全体');
    const two = changedLines(whole).filter((l) => l.text.endsWith('2'));
    assert.equal(two.length, 2, JSON.stringify(changedLines(whole)));
    await wc.handle({
      type: 'wcStageLines',
      group: 'unstaged',
      path: 'allfiles/changed.txt',
      version: whole.version,
      lines: two.map((l): SelectedLine => (l.kind === '-' ? { kind: '-', old: l.old! } : { kind: '+', new: l.new! })),
      stage: true,
      combined: true,
    });
    await until('2 行目の stage', () => git('diff', '--cached', '--', 'allfiles/changed.txt').includes('+LINE 2'));
    assert.ok(!git('diff', '--cached', '--', 'allfiles/changed.txt').includes('LINE 11'));
    // 読み直しても、All Files ではファイル全体の差分のまま（2 行目は stage 済み）
    const again = (await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'allfiles/changed.txt' && changedLines(m.diff).some((l) => l.staged))).diff!;
    assert.ok(again.hunks.every((h) => (h.gap?.hidden ?? 0) === 0), '読み直してもファイル全体');
    assert.deepEqual(changedLines(again).map((l) => [l.text, l.staged === true]), [['line 2', true], ['LINE 2', true], ['line 11', false], ['LINE 11', false]]);

    // stage した行をもう一度変えると All では出せない。見る側を Staged・Unstaged に替えれば、ファイル全体で見られる
    mark = posted.length;
    writeFileSync(join(dir, 'changed.txt'), `${lines.map((l) => (l === 'line 2' ? 'again 2' : l === 'line 11' ? 'LINE 11' : l)).join('\n')}\n`);
    await wc.handle({ type: 'wcTreeOpen', path: 'allfiles/changed.txt' });
    const note = await waitPosted('wcDiffNote', mark, (m) => m.path === 'allfiles/changed.txt');
    assert.deepEqual([note.side, note.note], ['all', 'allUnavailable']);
    const sideDiffs = [
      ['staged', ['line 2', 'LINE 2']],
      ['unstaged', ['LINE 2', 'again 2', 'line 11', 'LINE 11']],
    ] as const;
    for (const [side, texts] of sideDiffs) {
      mark = posted.length;
      await wc.handle({ type: 'wcSide', side });
      const shown = await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'allfiles/changed.txt' && m.side === side);
      assert.deepEqual(changedLines(shown.diff!).map((l) => l.text), texts);
      assert.equal(shown.diff!.hunks.flatMap((h) => h.lines).filter((l) => l.kind !== '-').length, 12, 'ファイル全体');
    }
    await wc.handle({ type: 'wcSide', side: 'all' });

    // 変えた画像は前（HEAD）と後（作業ツリー）、変えていない画像は 1 枚の絵
    mark = posted.length;
    await wc.handle({ type: 'wcTreeOpen', path: 'allfiles/pic.png' });
    const pic = await waitPosted('wcImage', mark, (m) => m.path === 'allfiles/pic.png');
    assert.equal(pic.side, 'all');
    assert.equal(pic.before?.url, `data:image/png;base64,${red.toString('base64')}`);
    assert.equal(pic.after?.url, `data:image/png;base64,${blue.toString('base64')}`);
    mark = posted.length;
    await wc.handle({ type: 'wcTreeOpen', path: 'allfiles/same.png' });
    const same = await waitPosted('wcTreeFile', mark, (m) => m.path === 'allfiles/same.png');
    assert.equal(same.view.kind, 'image');

    // Changes に戻ると、変更の一覧の見る側（Unstaged）で比べる: 前は index、後は作業ツリー
    await wc.handle({ type: 'wcContent', allFiles: false, side: 'unstaged' });
    mark = posted.length;
    // 側を渡さなくても、All Files で選んだ側にはならない
    await wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'allfiles/pic.png' });
    const unstagedPic = await waitPosted('wcImage', mark, (m) => m.path === 'allfiles/pic.png');
    assert.equal(unstagedPic.side, 'unstaged');
    assert.equal(unstagedPic.before?.url, `data:image/png;base64,${red.toString('base64')}`);
    assert.equal(unstagedPic.after?.url, `data:image/png;base64,${blue.toString('base64')}`);
    // 変更の一覧の差分は、たたんだ差分に戻る
    mark = posted.length;
    await wc.handle({ type: 'wcSelect', group: 'unstaged', path: 'allfiles/changed.txt', side: 'unstaged' });
    const folded = (await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'allfiles/changed.txt')).diff!;
    assert.equal(folded.folded, true);
    // 外でさらに書き換えても status は同じ。中身が変わったので、差分を読み直す
    mark = posted.length;
    writeFileSync(join(root, 'allfiles/changed.txt'), readFileSync(join(root, 'allfiles/changed.txt'), 'utf8').replace('LINE 11', 'LINE eleven'));
    await vscode.commands.executeCommand('amonhen.refresh');
    await waitPosted('wcDiff', mark, (m) => m.diff?.path === 'allfiles/changed.txt' && changedLines(m.diff).some((l) => l.text === 'LINE eleven'));
  } finally {
    await wc.handle({ type: 'wcContent', allFiles: false, side: 'unstaged' });
    await wc.handle({ type: 'wcSide', side: 'unstaged' });
    git('reset', '-q', '--hard', start);
    rmSync(dir, { recursive: true, force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * History でコミットを選ぶと、先頭から Files to open together の数だけ開いて、その差分を求める（Webview が求め、
 * 拡張が答える）。生成物（lockfile）は畳んだまま、数より後のファイルも畳んだまま
 */
async function historyFirstOpenFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  const names = ['hf/1.txt', 'hf/2/Cargo.lock', 'hf/3.txt', 'hf/4.txt', 'hf/5.txt', 'hf/6.txt', 'hf/7.txt'];
  const config = vscode.workspace.getConfiguration('amonhen');
  try {
    await config.update('diff.filesToOpenTogether', 5, vscode.ConfigurationTarget.Global);
    for (const name of names) {
      mkdirSync(dirname(join(root, name)), { recursive: true });
      writeFileSync(join(root, name), `${name}\n`);
    }
    git('add', 'hf');
    git('commit', '-q', '-m', 'add hf files');
    const oid = git('rev-parse', 'HEAD').trim();
    const panel = await showView('amonhen.showHistory');
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    await waitPosted('rows', mark, (m) => m.rows.some((r) => r.oid === oid));
    mark = posted.length;
    await panel.history.handle({ type: 'select', oid });
    const { details } = await waitPosted('details', mark, (m) => m.details.oid === oid);
    assert.deepEqual(details.files.map((f) => f.path), names);
    const opened = ['hf/1.txt', 'hf/3.txt', 'hf/4.txt', 'hf/5.txt'];
    for (const path of opened) await waitPosted('commitDiff', mark, (m) => m.oid === oid && m.path === path);
    // 少し待っても、畳んだままのファイルの差分は求めない
    await new Promise((r) => setTimeout(r, 1500));
    const asked = posted.slice(mark).flatMap((m) => (m.type === 'commitDiff' && m.oid === oid ? [m.path] : []));
    assert.deepEqual([...new Set(asked)].sort(), opened, JSON.stringify(asked));
  } finally {
    await config.update('diff.filesToOpenTogether', undefined, vscode.ConfigurationTarget.Global);
    git('reset', '-q', '--hard', start);
    rmSync(join(root, 'hf'), { recursive: true, force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/** git notes は詳細の残り（commitExtras）で届く（エンジン） */
async function notesFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  // 詳細の残りは覚えておくので、まだ出していない新しいコミットで
  git('commit', '-q', '--allow-empty', '-m', 'notes e2e');
  const oid = git('rev-parse', 'HEAD').trim();
  git('notes', 'add', '-f', '-m', 'A note for e2e', oid);
  await api.manager.current!.refresh();
  try {
    const panel = await showView('amonhen.showHistory');
    const mark = posted.length;
    await panel.history.handle({ type: 'select', oid });
    const extras = (await waitPosted('detailsExtras', mark, (m) => m.extras.oid === oid)).extras;
    assert.equal(extras.notes?.trim(), 'A note for e2e');
  } finally {
    git('notes', 'remove', '--ignore-missing', oid);
    git('reset', '-q', '--hard', start);
    await api.manager.current!.refresh();
  }
}

/**
 * アプリのメニューにあってボタンの中にしかなかった操作のコマンド: Stage All、Set Upstream…（QuickPick で選ぶ）、
 * Find in History…（検索の欄へ）
 */
async function menuCommandsFlow(): Promise<void> {
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const upstream = (() => {
    try {
      return git('rev-parse', '--abbrev-ref', `${branch}@{u}`).trim();
    } catch {
      return '';
    }
  })();
  const file = join(root, 'stage-all-e2e.txt');
  try {
    writeFileSync(file, 'new\n');
    await repo.refresh();
    await vscode.commands.executeCommand('amonhen.stageAll');
    assert.ok(git('diff', '--cached', '--name-only').split('\n').includes('stage-all-e2e.txt'), lastErrors());

    git('update-ref', 'refs/remotes/origin/menu-up-e2e', 'HEAD');
    await repo.refresh();
    await withWindow(fakeQuickPick((items) => items.find((i) => i.label.endsWith('origin/menu-up-e2e'))), async () =>
      vscode.commands.executeCommand('amonhen.setUpstream'),
    );
    assert.equal(git('rev-parse', '--abbrev-ref', `${branch}@{u}`).trim(), 'origin/menu-up-e2e', lastErrors());
    // 上流があれば、先頭の None で外せる
    await repo.refresh();
    await withWindow(fakeQuickPick((items) => items[0]), async () => vscode.commands.executeCommand('amonhen.setUpstream'));
    assert.match(String(pickSeen[0]?.label), /None \(Remove the Upstream\)/);
    assert.throws(() => git('rev-parse', '--abbrev-ref', `${branch}@{u}`), lastErrors());

    const at = posted.length;
    await vscode.commands.executeCommand('amonhen.history.find');
    await waitPosted('focusSearch', at);
  } finally {
    git('reset', '-q');
    rmSync(file, { force: true });
    try {
      if (upstream) git('branch', `--set-upstream-to=${upstream}`, branch);
      else git('branch', '--unset-upstream', branch);
    } catch {
      // 上流を変える前に落ちた
    }
    git('update-ref', '-d', 'refs/remotes/origin/menu-up-e2e');
    await repo.refresh();
  }
}

/** 詳細の見出しの右クリックのコピー（件名・メッセージ・短い ID・git show） */
async function detailsCopyFlow(): Promise<void> {
  await showView('amonhen.showHistory');
  const oid = git('rev-parse', 'HEAD').trim();
  const copied = async (id: string) => {
    await vscode.commands.executeCommand(id, { webviewSection: 'commitDetails', oid });
    return vscode.env.clipboard.readText();
  };
  assert.equal(await copied('amonhen.details.copySubject'), git('log', '-1', '--format=%s', oid).trim());
  assert.equal(await copied('amonhen.details.copyMessage'), git('log', '-1', '--format=%B', oid).trim());
  assert.equal(await copied('amonhen.details.copyShortId'), oid.slice(0, 8));
  assert.equal(await copied('amonhen.details.copyShowCommand'), `git show ${oid}`);
  // History の行の右クリック: このコミットを指すブランチの名前（HEAD のブランチ 1 つなら選ばずにそのまま）
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const names = git('for-each-ref', '--points-at', oid, '--format=%(refname:short)', 'refs/heads', 'refs/remotes', 'refs/tags').trim().split('\n');
  if (names.length === 1) {
    await vscode.commands.executeCommand('amonhen.history.copyRefName', { webviewSection: 'commit', oid });
    assert.equal(await vscode.env.clipboard.readText(), branch);
  }
}

/** コミットを指す注釈付きのタグは、詳細の残りに Tag の行（タガーと件名）として届く（エンジン） */
async function tagRowsFlow(): Promise<void> {
  const start = git('rev-parse', 'HEAD').trim();
  // 詳細の残りは覚えておくので、まだ出していない新しいコミットで
  git('commit', '-q', '--allow-empty', '-m', 'tag rows e2e');
  const oid = git('rev-parse', 'HEAD').trim();
  git('tag', '-a', 'tag-rows-e2e', '-m', 'Release for e2e', oid);
  git('tag', 'tag-rows-light-e2e', oid);
  await api.manager.current!.refresh();
  try {
    const panel = await showView('amonhen.showHistory');
    const mark = posted.length;
    await panel.history.handle({ type: 'select', oid });
    const extras = (await waitPosted('detailsExtras', mark, (m) => m.extras.oid === oid)).extras;
    const byName = (n: string) => extras.tags?.find((t) => t.name === n);
    assert.equal(byName('tag-rows-e2e')?.subject, 'Release for e2e', JSON.stringify(extras.tags));
    assert.ok(byName('tag-rows-e2e')?.tagger);
    assert.ok(byName('tag-rows-light-e2e'), '軽量のタグも並ぶ');
    assert.equal(byName('tag-rows-light-e2e')?.subject, undefined);
  } finally {
    git('tag', '-d', 'tag-rows-e2e', 'tag-rows-light-e2e');
    git('reset', '-q', '--hard', start);
    await api.manager.current!.refresh();
  }
}

/**
 * ファイルの見出しと差分の行のメニュー: Open File at This Commit は、詳細の「すべてのファイル」で（行があればその行へ）
 * 開くよう Webview に頼む。「すべてのファイル」がなければ、Webview はエディタでその行を開くよう頼み返す
 */
async function fileHeaderMenuFlow(): Promise<void> {
  const panel = await showView('amonhen.showHistory');
  const oid = git('rev-parse', 'HEAD').trim();
  const path = git('diff-tree', '--no-commit-id', '--name-only', '-r', '--root', oid).trim().split('\n')[0]!;
  if (!path) return;
  let mark = posted.length;
  await vscode.commands.executeCommand('amonhen.commitFile.openAtCommit', { webviewSection: 'commitFile', oid, path });
  await waitPosted('openAtCommit', mark, (m) => m.oid === oid && m.path === path && m.line === undefined);
  mark = posted.length;
  await vscode.commands.executeCommand('amonhen.commitFile.openAtCommit', { webviewSection: 'commitLine', oid, path, commitLine: 1 });
  await waitPosted('openAtCommit', mark, (m) => m.oid === oid && m.path === path && m.line === 1);
  // 「すべてのファイル」がないとき（エンジンなし）: その行を選んでエディタで開く
  await panel.history.handle({ type: 'openTreeFile', oid, path, line: 1 });
  const editor = await until('その時点のファイルが開く', () =>
    vscode.window.activeTextEditor?.document.uri.path.endsWith(path) ? vscode.window.activeTextEditor : undefined,
  );
  assert.equal(editor.selection.active.line, 0);
  await vscode.commands.executeCommand('workbench.action.closeActiveEditor');
}

async function orphanFlow(): Promise<void> {
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const pick = (name: string, label: string) => ({
    showInputBox: inputs(name),
    showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items.find((i) => i.label === label),
  });
  const unborn = () => assert.throws(() => git('rev-parse', '-q', '--verify', 'HEAD'), 'まだコミットがない');
  try {
    await withWindow(pick('orphan-keep', 'Keep the Files'), async () => vscode.commands.executeCommand('amonhen.branch.newOrphan'));
    assert.equal(git('symbolic-ref', '--short', 'HEAD').trim(), 'orphan-keep', lastErrors());
    unborn();
    assert.ok(git('diff', '--cached', '--name-only').includes(FILE), '今のファイルは stage されて残る');
    git('reset', '-q');
    git('switch', '-q', '-f', branch);

    await withWindow(pick('orphan-empty', 'Start Empty'), async () => vscode.commands.executeCommand('amonhen.branch.newOrphan'));
    assert.equal(git('symbolic-ref', '--short', 'HEAD').trim(), 'orphan-empty', lastErrors());
    unborn();
    assert.equal(git('ls-files').trim(), '', '空から始まる');
  } finally {
    git('switch', '-q', '-f', branch);
    await repo.refresh();
  }
}

/**
 * Delete Ignored Files… は git clean -X が消すもの（フォルダは 1 つ）を先に見せ、選んだものだけを消す。ignore されて
 * いないファイルは残る。コアの命令（daemon だけ）
 */
async function deleteIgnoredFlow(): Promise<void> {
  const repo = api.manager.current!;
  const exclude = join(git('rev-parse', '--absolute-git-dir').trim(), 'info', 'exclude');
  const before = existsSync(exclude) ? readFileSync(exclude, 'utf8') : '';
  const files = ['di-a.log', 'di-b.log', 'di-build/out.bin', 'di-keep.txt'];
  writeFileSync(exclude, `${before}\n*.log\ndi-build/\n`);
  mkdirSync(join(root, 'di-build'), { recursive: true });
  for (const f of files) writeFileSync(join(root, f), 'x\n');
  let listed: string[] = [];
  try {
    await withWindow(
      {
        showQuickPick: async (items: readonly vscode.QuickPickItem[]) => {
          listed = items.map((i) => i.label);
          return items.filter((i) => i.label !== 'di-b.log');
        },
        showWarningMessage: async () => 'Delete',
      },
      async () => vscode.commands.executeCommand('amonhen.deleteIgnored'),
    );
    assert.deepEqual(listed.sort(), ['di-a.log', 'di-b.log', 'di-build/'], lastErrors());
    assert.ok(!existsSync(join(root, 'di-a.log')) && !existsSync(join(root, 'di-build')), lastErrors());
    assert.ok(existsSync(join(root, 'di-b.log')), '選ばなかったものは残る');
    assert.ok(existsSync(join(root, 'di-keep.txt')), 'ignore されていないものは残る');
  } finally {
    writeFileSync(exclude, before);
    for (const f of files) rmSync(join(root, f), { force: true });
    rmSync(join(root, 'di-build'), { recursive: true, force: true });
    await repo.refresh();
  }
}

/**
 * Clean Up Branches… は、既定のブランチに取り込んだもの（チェック済み）と上流が消えたもの（チェックなし）を理由ごとに
 * 並べ、選んだものをまとめて消す。Undo 1 回で、設定（上流）ごと戻る。コアの命令（daemon だけ）
 */
async function branchCleanupFlow(): Promise<void> {
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const start = git('rev-parse', 'HEAD').trim();
  const commit = (name: string) => {
    writeFileSync(join(root, `${name}.txt`), `${name}\n`);
    git('add', `${name}.txt`);
    git('commit', '-q', '-m', name);
  };
  let listed: vscode.QuickPickItem[] = [];
  try {
    // 取り込んだもの
    git('switch', '-q', '-c', 'cu-merged');
    commit('cu-merged');
    git('switch', '-q', branch);
    git('merge', '-q', '--no-ff', '--no-edit', 'cu-merged');
    // 上流が消えたもの（取り込んでいない。自分のコミットごと消える）
    git('remote', 'add', 'cu-remote', root);
    git('switch', '-q', '-c', 'cu-gone');
    commit('cu-gone');
    git('config', 'branch.cu-gone.remote', 'cu-remote');
    git('config', 'branch.cu-gone.merge', 'refs/heads/cu-gone');
    git('switch', '-q', branch);
    await repo.refresh();

    await withWindow(
      {
        showQuickPick: async (items: readonly vscode.QuickPickItem[]) => {
          listed = [...items];
          return items.filter((i) => i.kind !== vscode.QuickPickItemKind.Separator);
        },
      },
      async () => vscode.commands.executeCommand('amonhen.branches.cleanUp'),
    );
    const item = (label: string) => listed.find((i) => i.label === label && i.kind !== vscode.QuickPickItemKind.Separator);
    assert.equal(item('cu-merged')?.picked, true, lastErrors());
    assert.equal(item('cu-gone')?.picked, false, '上流が消えたものはチェックしない');
    assert.ok(!item(branch), '今のブランチは並ばない');
    assert.deepEqual(
      listed.filter((i) => i.kind === vscode.QuickPickItemKind.Separator).map((i) => i.label),
      [`Merged into ${branch}`, 'Upstream gone, not merged (their own commits go with them)'],
    );
    assert.equal(git('branch', '--list', 'cu-merged', 'cu-gone').trim(), '', lastErrors());

    // Undo 1 回で両方が、上流の設定ごと戻る
    await vscode.commands.executeCommand('amonhen.undo');
    await until('Undo で戻る', () => git('branch', '--list', 'cu-merged', 'cu-gone').split('\n').filter(Boolean).length === 2);
    assert.equal(git('config', 'branch.cu-gone.remote').trim(), 'cu-remote');
  } finally {
    for (const b of ['cu-merged', 'cu-gone']) if (git('branch', '--list', b).trim()) git('branch', '-q', '-D', b);
    if (git('remote').split('\n').includes('cu-remote')) git('remote', 'remove', 'cu-remote');
    git('reset', '-q', '--keep', start);
    await repo.refresh();
  }
}

/**
 * GitHub のプルリクエストで（squash・rebase で）取り込んだブランチに、取り込み済みの印が出る。消すときはプルリクエストを
 * 添えた確認 1 回で消え、Undo で戻る。先端が違うプルリクエストでは印を出さない（gh の答えは差し替える）
 */
async function pullRequestMarkFlow(): Promise<void> {
  const sidebar = api.sidebar;
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const facts = sidebar.branchFacts;
  const readMerged = facts.readMerged;
  const section = () => sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'branches');
  const row = (name = 'pm-squashed') => {
    const find = (nodes: ReturnType<typeof sidebar.getChildren>): ReturnType<typeof sidebar.getChildren>[number] | undefined => {
      for (const n of nodes) {
        if (n.kind === 'branch' && n.ref.name === `refs/heads/${name}`) return n;
        const inner = n.kind === 'branch' || n.kind === 'branchGroup' || n.kind === 'branchFolder' ? find(sidebar.getChildren(n)) : undefined;
        if (inner) return inner;
      }
      return undefined;
    };
    return find(sidebar.getChildren(section()!));
  };
  const line = () => {
    const n = row();
    return n && sidebar.getTreeItem(n);
  };
  const setMerged = async (oid: string) => {
    facts.readMerged = async () => [{ number: 77, branch: 'pm-squashed', oid }];
    await facts.readPullRequests(true);
  };
  try {
    git('switch', '-q', '-c', 'pm-squashed');
    writeFileSync(join(root, 'pm.txt'), 'pm\n');
    git('add', 'pm.txt');
    git('commit', '-q', '-m', 'pm');
    git('switch', '-q', branch);
    await vscode.commands.executeCommand('amonhen.refresh');
    await facts.reload();
    const before = await until('印のない行', () => line());
    assert.ok(!/merged/.test(String(before.description)), String(before.description));
    const tip = git('rev-parse', 'pm-squashed').trim();

    // 先端が違うプルリクエストでは印を出さない
    await setMerged(git('rev-parse', branch).trim());
    assert.ok(!/merged/.test(String(line()!.description)));

    await setMerged(tip);
    const marked = await until('取り込み済みの印', () => {
      const item = line();
      return item && /merged/.test(String(item.description)) && item;
    });
    assert.match(String(marked.tooltip), /Merged by pull request #77/);

    // 確認は 1 回だけで、プルリクエストの番号が出る
    // squash でまとめたので、ほかにないコミットがあり、メインビューに重ねたシートで消えるコミットを見せる
    const asked: Asked[] = [];
    await withSheets(sheetLikeModal(asked, () => 'Delete'), () =>
      withWindow(
        {
          showWarningMessage: async (message: string, options: vscode.MessageOptions) => {
            asked.push({ message, detail: options.detail ?? '', buttons: [] });
            return 'Delete';
          },
        },
        async () => vscode.commands.executeCommand('amonhen.nav.delete', row()),
      ),
    );
    assert.equal(asked.length, 1, JSON.stringify(asked));
    assert.match(asked[0]!.detail, /#77/);
    assert.match(drawnText(asked[0]!.drawing), /After deleting:/);
    assert.equal(git('branch', '--list', 'pm-squashed').trim(), '', lastErrors());
    await vscode.commands.executeCommand('amonhen.undo');
    await until('Undo で戻る', () => git('branch', '--list', 'pm-squashed').trim() !== '');
    assert.equal(git('rev-parse', 'pm-squashed').trim(), tip);

    // どこにも取り込まれていないブランチは、シートで消えるコミットを見せて Delete Anyway を聞き、もう一度は聞かない
    git('switch', '-q', '-c', 'pm-lone');
    writeFileSync(join(root, 'pm-lone.txt'), 'pm\n');
    git('add', 'pm-lone.txt');
    git('commit', '-q', '-m', 'pm-lone');
    git('switch', '-q', branch);
    await vscode.commands.executeCommand('amonhen.refresh');
    await facts.reload();
    const lone = await until('取り込んでいない行', () => row('pm-lone'));
    asked.length = 0;
    await withSheets(sheetLikeModal(asked, () => 'Delete Anyway'), () =>
      withWindow(
        {
          showWarningMessage: async (message: string, options: vscode.MessageOptions) => {
            asked.push({ message, detail: options.detail ?? '', buttons: [] });
            return 'Delete Anyway';
          },
        },
        async () => vscode.commands.executeCommand('amonhen.nav.delete', lone),
      ),
    );
    assert.equal(asked.length, 1, JSON.stringify(asked));
    assert.deepEqual(asked[0]!.buttons, ['Delete Anyway']);
    assert.match(asked[0]!.detail, /go with the branch/);
    assert.match(drawnText(asked[0]!.drawing), /After deleting:/);
    assert.equal(git('branch', '--list', 'pm-lone').trim(), '', lastErrors());

    // 取り込んでいないものと一緒に選ぶと、1 度の確認にプルリクエストと、ほかにないコミットの数が添えられる
    git('switch', '-q', '-c', 'pm-plain');
    writeFileSync(join(root, 'pm-plain.txt'), 'pm\n');
    git('add', 'pm-plain.txt');
    git('commit', '-q', '-m', 'pm-plain');
    git('switch', '-q', branch);
    await vscode.commands.executeCommand('amonhen.refresh');
    await facts.reload();
    const squashed = await until('取り込み済みの行', () => /merged/.test(String(line()?.description)) && row());
    const plain = await until('取り込んでいない行', () => row('pm-plain'));
    asked.length = 0;
    await withWindow(
      {
        showWarningMessage: async (message: string, options: vscode.MessageOptions) => {
          asked.push({ message, detail: options.detail ?? '', buttons: [] });
          return 'Delete Anyway';
        },
      },
      async () => vscode.commands.executeCommand('amonhen.nav.delete', squashed, [squashed, plain]),
    );
    assert.equal(asked.length, 1, JSON.stringify(asked));
    assert.match(asked[0]!.detail, /pm-squashed \(merged by pull request #77\)/);
    assert.match(asked[0]!.detail, /pm-plain \(1 commit only on it\)/);
    assert.equal(git('branch', '--list', 'pm-squashed', 'pm-plain').trim(), '', lastErrors());
  } finally {
    facts.readMerged = readMerged;
    await facts.readPullRequests(true);
    for (const b of ['pm-squashed', 'pm-plain', 'pm-lone']) if (git('branch', '--list', b).trim()) git('branch', '-q', '-D', b);
    await repo.refresh();
  }
}

/**
 * Stashes は stash があるときだけ出て、行に作ったときのブランチ・土台と HEAD の離れ具合・untracked が出る。
 * stash からブランチを作り（git stash branch）、新しい stash を確かめてから pop する（daemon だけ）
 */
async function historySelectionFlow(): Promise<void> {
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const panel = await showView('amonhen.showHistory');
  const warning = vscode.window.showWarningMessage;
  const information = vscode.window.showInformationMessage;
  const subjects = (n: number) => git('log', `-${n}`, '--format=%s').trim().split('\n');
  // ref や HEAD の変化を知ると History を読み直し、選んだ行は消える。読み直しが落ち着くまで待つ
  const settled = async () => {
    for (;;) {
      const mark = posted.length;
      await new Promise((r) => setTimeout(r, 800));
      if (!posted.slice(mark).some((m) => m.type === 'reset' || m.type === 'rows' || m.type === 'details')) return;
    }
  };
  const read = async (names: string[]) => {
    // status の HEAD が古いままだと、追いついたときに History を読み直す（選んだ行が消える）。追いつくまで待つ
    const head = git('rev-parse', 'HEAD').trim();
    await until('status の HEAD', () => repo.current.status?.branch.oid === head || undefined);
    await settled();
    const mark = posted.length;
    await panel.history.reset();
    await waitPosted('searchable', mark, (m) => m.searchable);
    const { rows } = await waitPosted('rows', mark, (m) => m.total !== undefined);
    // Webview が最初の行を選び終えるまで待つ（1 行を選ぶと、いくつも選んだ状態は消える）
    await waitPosted('details', mark);
    await settled();
    return names.map((name) => {
      const row = rows.findIndex((r) => r.subject === name);
      assert.ok(row >= 0, `${name} in ${rows.map((r) => r.subject).join(', ')}`);
      return row;
    });
  };
  /** History を読み直したことを示すメッセージ（選んだ行は消える） */
  const reloaded = (m: HostMessage) => m.type === 'reset' || (m.type === 'rows' && m.total !== undefined);
  const select = async (token: number, rows: number[], pair: 'forward' | 'reverse' | 'mergeBase' = 'forward') => {
    for (;;) {
      const mark = posted.length;
      await panel.history.handle({ type: 'selectRows', token, rows, pair });
      // ref や HEAD の変化を遅れて知って History を読み直すと、読んでいる途中の選択は捨てられる（答えが来ない）。
      // 読み直しが落ち着いてから選び直す（行は同じ）
      const answer = await until(
        'selection のメッセージ',
        () => {
          const since = posted.slice(mark);
          // 読み直しは reset のほか、rows（total つき）だけで来ることもある
          return since.find((m): m is Message<'selection'> => m.type === 'selection' && m.token === token)
            ?? (since.some(reloaded) ? 'reset' as const : undefined);
        },
        undefined,
        () => posted.slice(mark).map((m) => m.type).join(', ') || 'なし',
      );
      if (answer === 'reset') {
        await settled();
        continue;
      }
      assert.ok(answer.view, answer.error);
      return answer.view;
    }
  };
  // 選んだ後、コマンドを動かす前後に History を読み直すと、選んだ行は消え、コマンドは何もしない（いくつも選んだ
  // ときだけ動く）。done が答えを返すまで待ち、その前に読み直したら、落ち着いてから選び直して動かし直す
  const onSelection = async <T>(
    token: number,
    rows: number[],
    what: string,
    run: () => PromiseLike<unknown>,
    done: (since: number) => T | undefined | false | Promise<T | undefined | false>,
  ): Promise<{ value: T; since: number }> => {
    for (;;) {
      await select(token, rows);
      // 選んだ答えより後に来たものを見る（答えを受け取ってから戻るまでに、読み直しが来ていることもある）
      let since = posted.length;
      while (since > 0 && !(posted[since - 1]!.type === 'selection' && (posted[since - 1] as Message<'selection'>).token === token)) since--;
      await run();
      const value = await until<T | 'reloaded'>(
        what,
        async () => (await done(since)) || (posted.slice(since).some(reloaded) ? 'reloaded' as const : undefined),
        undefined,
        () => [posted.slice(since).map((m) => m.type).join(', ') || 'なし', lastErrors()].join('、'),
      );
      if (value !== 'reloaded') return { value, since };
      await settled();
    }
  };
  try {
    const base = git('rev-parse', 'HEAD').trim();
    git('switch', '-q', '-c', 'sel-base');
    for (const name of ['s1', 's2', 's3', 's4']) {
      writeFileSync(join(root, `${name}.txt`), `${name}\n`);
      git('add', `${name}.txt`);
      git('commit', '-q', '-m', name);
    }
    await vscode.commands.executeCommand('amonhen.refresh');
    const [s1, s2, s3, s4] = await read(['s1', 's2', 's3', 's4']) as [number, number, number, number];

    // 続いた行は 1 つにまとめた差分
    const range = await select(1, [s4, s3]);
    assert.equal(range.kind, 'range');
    assert.deepEqual(range.files.map((f) => f.path).sort(), ['s3.txt', 's4.txt']);
    assert.deepEqual(range.commits.map((c) => c.subject), ['s4', 's3']);
    const mark = posted.length;
    await panel.history.handle({ type: 'commitDiff', oid: range.key, path: 's3.txt' });
    const { diff } = await waitPosted('commitDiff', mark, (m) => m.oid === range.key);
    assert.ok(diff.hunks.some((h) => h.lines.some((l) => l.kind === '+' && l.text === 's3')), JSON.stringify(diff));

    // 1 つのコミットの詳細には行数が付く
    const s4oid = git('rev-parse', 'sel-base').trim();
    const at = posted.length;
    await panel.history.handle({ type: 'select', oid: s4oid });
    const one = await waitPosted('details', at, (m) => m.details.oid === s4oid);
    assert.deepEqual(one.details.files, [{ status: 'A', path: 's4.txt', added: 1, removed: 0 }]);

    // 変わったファイルの見せ方（リストか木か）は覚えて、Webview に返す
    const layout = async (tree: boolean) => {
      const at = posted.length;
      await panel.history.handle({ type: 'detailsLayout', layout: { tree } });
      return (await waitPosted('detailsLayout', at)).layout;
    };
    assert.deepEqual(await layout(true), { tree: true });
    assert.deepEqual(await layout(false), { tree: false });

    // エンジンなら無視する空白を選べる。選び直すと詳細を読み直し、前後の行はファイルごとに広げられる
    assert.deepEqual(one.choices, { whitespace: 'exact' });
    const reread = async (whitespace: 'exact' | 'all') => {
      const at = posted.length;
      await panel.history.handle({ type: 'whitespace', whitespace });
      return waitPosted('details', at, (m) => m.details.oid === s4oid);
    };
    assert.deepEqual((await reread('all')).choices, { whitespace: 'all' });
    assert.deepEqual((await reread('exact')).choices, { whitespace: 'exact' });
    const widened = posted.length;
    await panel.history.handle({ type: 'fileContext', oid: s4oid, path: 's4.txt', context: 'all' });
    const whole = await waitPosted('commitDiff', widened, (m) => m.oid === s4oid && m.path === 's4.txt');
    assert.ok(whole.diff.hunks.some((h) => h.lines.some((l) => l.kind === '+' && l.text === 's4')), JSON.stringify(whole.diff));

    // すべてのファイル: コミットの木を 1 段ずつ読み、このコミットで足したファイルの行には印が付く
    const listed = posted.length;
    await panel.history.handle({ type: 'treeEntries', oid: s4oid, path: '' });
    const top = await waitPosted('treeEntries', listed, (m) => m.oid === s4oid && m.path === '');
    assert.ok(top.entries.some((e) => e.name === 's4.txt' && e.kind === 'file'), JSON.stringify(top.entries));
    // リストは木全体を 1 回で読む
    const pathsAt = posted.length;
    await panel.history.handle({ type: 'treePaths', oid: s4oid });
    const paths = await waitPosted('treePaths', pathsAt, (m) => m.oid === s4oid);
    assert.equal(paths.error, undefined);
    assert.ok(paths.entries.some((e) => e.name === 's4.txt' && e.kind === 'file'), JSON.stringify(paths.entries));
    const opened = posted.length;
    await panel.history.handle({ type: 'treeFile', oid: s4oid, path: 's4.txt' });
    const file = await waitPosted('treeFile', opened, (m) => m.oid === s4oid && m.path === 's4.txt');
    assert.deepEqual(file.view.kind === 'text' && file.view.lines.map((l) => [l.text, l.mark]), [['s4', 'added']], JSON.stringify(file.view));

    // 離れた 2 つは取り方を選べる。逆にすると足した行が消した行になる
    const pair = await select(2, [s4, s1]);
    assert.equal(pair.kind, 'pair');
    assert.ok(pair.files.some((f) => f.path === 's4.txt' && f.added === 1), JSON.stringify(pair.files));
    const reverse = await select(3, [s4, s1], 'reverse');
    assert.ok(reverse.files.some((f) => f.path === 's4.txt' && f.removed === 1), JSON.stringify(reverse.files));
    assert.equal((await select(4, [s4, s1], 'mergeBase')).kind, 'pair');

    // 離れた 3 つ以上はコミットごと
    const each = await select(5, [s4, s2, s1]);
    assert.equal(each.kind, 'each');
    assert.equal(each.files.length, 3);

    // ID はまとめてコピーできる（新しい順）
    const ids = [git('rev-parse', 'sel-base').trim(), git('rev-parse', 'sel-base~2').trim()].join('\n');
    await onSelection(6, [s4, s2], 'コピーした ID', async () => {
      await vscode.env.clipboard.writeText('');
      await vscode.commands.executeCommand('amonhen.history.selection.copyIds');
    }, async () => (await vscode.env.clipboard.readText()) === ids);

    // 2 つは、それぞれを先端とする 2 つの版として Range Diff で比べられる
    const { value: compared, since: compareAt } = await onSelection(
      7,
      [s4, s2],
      'rangeDiff のメッセージ',
      () => vscode.commands.executeCommand('amonhen.history.selection.rangeDiff'),
      (since) => posted.slice(since).find((m): m is Message<'rangeDiff'> => m.type === 'rangeDiff' && m.pairs !== null),
    );
    const [newer, older] = [git('rev-parse', 'sel-base').trim(), git('rev-parse', 'sel-base~2').trim()];
    assert.deepEqual(compared.ranges, [`${older}...${newer}`]);
    await waitPosted('show', compareAt, (m) => m.view === 'rangeDiff');
    await panel.rangeDiff.handle({ type: 'rangeDiffClose' });

    // 選んだコミットを、古い順に 1 回で cherry-pick する
    const prompts: string[] = [];
    // 終わりの知らせ（Undo のボタンつき）は、閉じるまで待たされる
    (vscode.window as { showInformationMessage: unknown }).showInformationMessage = async () => undefined;
    (vscode.window as { showWarningMessage: unknown }).showWarningMessage = async (title: string, _options: unknown, ...items: unknown[]) => {
      prompts.push(title);
      return items[0];
    };
    git('switch', '-q', '-c', 'sel-target', base);
    await vscode.commands.executeCommand('amonhen.refresh');
    await panel.history.handle({ type: 'scope', scope: 'all' });
    const again = await read(['s1', 's2', 's3', 's4']) as [number, number, number, number];
    await onSelection(8, [again[3], again[1]], 'cherry-pick したコミット',
      () => vscode.commands.executeCommand('amonhen.history.selection.cherryPick'),
      () => subjects(2).join('\n') === 's4\ns2');
    // メインビューが開いているので、確かめるのは重ねたシート（作るコミットの絵つき）
    const picked = sheets.at(-1);
    assert.equal(picked?.title, 'Cherry-pick 2 commits onto sel-target?', prompts.join(' / '));
    assert.match(drawnText(picked?.drawing), /After the cherry-pick:\n  s4′  \[sel-target\]\n  s2′\n/);
    assert.deepEqual(subjects(2), ['s4', 's2']);
    // 履歴には 1 回の操作として残り、Undo で戻る
    await repo.refresh();
    await vscode.commands.executeCommand('amonhen.undo');
    await until('Undo した HEAD', () => git('rev-parse', 'HEAD').trim() === base || undefined);

    // 新しい順に Revert する
    git('switch', '-q', 'sel-base');
    await vscode.commands.executeCommand('amonhen.refresh');
    const onBase = await read(['s3', 's4']) as [number, number];
    await onSelection(9, onBase, 'Revert したコミット',
      () => vscode.commands.executeCommand('amonhen.history.selection.revert'),
      () => subjects(1)[0] === 'Revert "s3"');
    assert.deepEqual(subjects(2), ['Revert "s3"', 'Revert "s4"']);
    git('reset', '-q', '--hard', 'HEAD~2');
    await vscode.commands.executeCommand('amonhen.refresh');

    // 続いたコミットを、メッセージを編集して 1 つにする
    const combine = await read(['s3', 's4']) as [number, number];
    const before = git('rev-parse', 'HEAD~2').trim();
    // 編集モードを、新しいほうを古いほうにまとめて開く
    const { value: combined } = await onSelection(10, combine, '編集モード',
      () => vscode.commands.executeCommand('amonhen.history.selection.combine'),
      (since) => posted.slice(since).find((m): m is Message<'editMode'> => m.type === 'editMode')?.rows);
    assert.deepEqual(combined.map((r) => [r.oid, r.action]), [
      [git('rev-parse', 'HEAD').trim(), 'squash'],
      [git('rev-parse', 'HEAD~1').trim(), 'pick'],
    ]);
    await applyEditMode([{ ...combined[0]!, newMessage: 's3 and s4' }, combined[1]!]);
    await until('まとめたコミット', () => git('log', '-1', '--format=%s').trim() === 's3 and s4' || undefined);
    assert.equal(git('rev-parse', 'HEAD~1').trim(), before);

    // すべてのファイル: 読み直しの途中（History を開き直している間）に求めても、答えが来る
    const reloading = posted.length;
    const reset = panel.history.reset();
    await panel.history.handle({ type: 'treeFile', oid: s4oid, path: 's4.txt' });
    await waitPosted('treeFile', reloading, (m) => m.oid === s4oid && m.path === 's4.txt');
    await reset;

  } finally {
    (vscode.window as { showWarningMessage: unknown }).showWarningMessage = warning;
    (vscode.window as { showInformationMessage: unknown }).showInformationMessage = information;
    await panel.history.handle({ type: 'scope', scope: 'head' });
    git('switch', '-q', branch);
    for (const name of ['sel-base', 'sel-target']) {
      if (git('branch', '--list', name).trim()) git('branch', '-q', '-D', name);
    }
    await vscode.commands.executeCommand('amonhen.refresh');
    await repo.refresh();
  }
}

async function stashFlow(): Promise<void> {
  const sidebar = api.sidebar;
  const repo = api.manager.current!;
  const current = git('symbolic-ref', '--short', 'HEAD').trim();
  const start = git('rev-parse', 'HEAD').trim();
  const stashesSection = () => sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'stashes');
  const file = join(root, 'st.txt');
  try {
    await vscode.commands.executeCommand('amonhen.refresh');
    await until('Stashes がない', () => git('stash', 'list').trim() === '' && !stashesSection());
    writeFileSync(file, 'untracked\n');
    git('stash', 'push', '-q', '-u', '-m', 'e2e stash');
    git('commit', '-q', '--allow-empty', '-m', 'after stash');
    await vscode.commands.executeCommand('amonhen.refresh');
    const section = await until('Stashes が出る', () => stashesSection());
    await repo.want('stashes');
    const row = await until('stash の行の様子', () => {
      const node = sidebar.getChildren(section).find((n) => n.kind === 'stash');
      const item = node && sidebar.getTreeItem(node);
      return item && /untracked/.test(String(item.description)) && /HEAD has 1 commit since/.test(String(item.tooltip)) && { node, item };
    });
    assert.match(String(row.item.tooltip), new RegExp(`Made on ${current}`));

    // stash からブランチを作ると、そこへ checkout して stash を当てて消す
    await withWindow({ showInputBox: inputs('e2e-stash-br') }, async () =>
      vscode.commands.executeCommand('amonhen.stash.branch', row.node),
    );
    assert.equal(git('symbolic-ref', '--short', 'HEAD').trim(), 'e2e-stash-br');
    assert.equal(git('rev-parse', 'HEAD').trim(), start);
    assert.equal(readFileSync(file, 'utf8').replaceAll('\r\n', '\n'), 'untracked\n');
    assert.equal(git('stash', 'list').trim(), '');

    // 新しい stash を確かめてから pop する
    git('stash', 'push', '-q', '-u', '-m', 'again');
    await vscode.commands.executeCommand('amonhen.refresh');
    await withWindow({ showInformationMessage: async (_m: string, ...rest: unknown[]) => (rest.includes('Pop') ? 'Pop' : undefined) }, async () =>
      vscode.commands.executeCommand('amonhen.stash.popLatest'),
    );
    assert.equal(git('stash', 'list').trim(), '');
    assert.equal(readFileSync(file, 'utf8').replaceAll('\r\n', '\n'), 'untracked\n');
  } finally {
    rmSync(file, { force: true });
    git('switch', '-q', current);
    git('reset', '-q', '--hard', start);
    if (git('branch', '--list', 'e2e-stash-br').trim()) git('branch', '-D', 'e2e-stash-br');
    while (git('stash', 'list').trim()) git('stash', 'drop', '-q');
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * サイドバーの上の Undo は、何を戻すかを見せて確かめてから戻す（やめれば戻さない）。Undo History… は記録を新しい
 * 順に並べ、選んだところまでまとめて戻す
 */
async function undoFlow(): Promise<void> {
  const sidebar = api.sidebar;
  const node = (name: string) => {
    const section = sidebar.getChildren().find((n) => n.kind === 'section' && n.section === 'branches')!;
    const find = (nodes: ReturnType<typeof sidebar.getChildren>): ReturnType<typeof sidebar.getChildren>[number] | undefined => {
      for (const n of nodes) {
        if (n.kind === 'branch' && n.ref.name === `refs/heads/${name}`) return n;
        const inner = n.kind === 'branch' || n.kind === 'branchGroup' || n.kind === 'branchFolder' ? find(sidebar.getChildren(n)) : undefined;
        if (inner) return inner;
      }
      return undefined;
    };
    return find(sidebar.getChildren(section));
  };
  const names = ['undo-a', 'undo-b'];
  try {
    for (const b of names) git('branch', b);
    await vscode.commands.executeCommand('amonhen.refresh');
    for (const b of names) {
      const n = await until(`${b} の行`, () => node(b));
      await withWindow({ showWarningMessage: async () => 'Delete' }, async () => vscode.commands.executeCommand('amonhen.nav.delete', n));
    }
    assert.equal(git('branch', '--list', ...names).trim(), '');

    // やめれば戻さない。尋ねる文に、戻す操作の名前と何を戻すかが出る
    let asked: { message: string; detail?: string } | undefined;
    await withWindow(
      {
        showWarningMessage: async (message: string, options: vscode.MessageOptions) => {
          asked = { message, ...(options.detail ? { detail: options.detail } : {}) };
          return undefined;
        },
      },
      async () => vscode.commands.executeCommand('amonhen.undoWithConfirmation'),
    );
    assert.match(String(asked?.message), /^Undo “Delete (branch )?undo-b”\?$/);
    assert.match(String(asked?.detail), /HEAD and the branches/);
    assert.equal(git('branch', '--list', ...names).trim(), '');

    // Undo History… で 2 つ目まで戻すと、2 つとも戻る
    await withWindow(
      {
        showQuickPick: async (items: readonly (vscode.QuickPickItem & { count: number })[]) => items.find((i) => i.count === 2),
        showWarningMessage: async () => 'Undo',
      },
      async () => vscode.commands.executeCommand('amonhen.undoHistory'),
    );
    assert.deepEqual(git('branch', '--list', '--format=%(refname:short)', ...names).trim().split('\n'), names);
  } finally {
    for (const b of names) if (git('branch', '--list', b).trim()) git('branch', '-D', b);
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * Repository Settings に、このリポジトリの git の設定（どこで決まっているか付き）と git の版が出て、行の値を
 * このリポジトリの設定に書き、↩︎ で上書きをやめる（daemon だけ）
 */
async function settingsFlow(): Promise<void> {
  await showView('amonhen.showHistory');
  const panel = api.panel()!;
  const config = (key: string) => {
    try {
      return git('config', '--local', key).trim();
    } catch {
      return undefined;
    }
  };
  const keys = ['fetch.prune', 'pull.rebase', 'pull.ff'];
  const excludeFile = join(git('rev-parse', '--absolute-git-dir').trim(), 'info', 'exclude');
  const exclude = existsSync(excludeFile) ? readFileSync(excludeFile, 'utf8') : '';
  const hadGitignore = existsSync(join(root, '.gitignore'));
  let sparseCommit = false;
  let hookFile: string | undefined;
  const gitattributes = existsSync(join(root, '.gitattributes')) ? readFileSync(join(root, '.gitattributes'), 'utf8') : undefined;
  // git lfs track はフック（post-checkout など）を入れ、lfs.repositoryformatversion を書く。残すと、この後の
  // checkout や rebase のたびに git-lfs が動き、Windows では .git/config を同時に読んだ git が失敗する
  const hooksDir = join(git('rev-parse', '--git-common-dir').trim().replace(/^(?![\\/]|[A-Za-z]:)/, `${root}/`), 'hooks');
  const hooksBefore = new Set(existsSync(hooksDir) ? readdirSync(hooksDir) : []);
  const lfsVersion = config('lfs.repositoryformatversion');
  try {
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.showRepositorySettings');
    await panel.settings.handle({ type: 'settingsLoad' });
    const first = await waitPosted('settings', mark, (m) => m.entries.length > 0);
    assert.match(String(first.facts.gitVersion), /^\d+\.\d+/);
    assert.ok(first.entries.some((e) => e.key === 'user.email' && e.scope === 'local'));

    mark = posted.length;
    await panel.settings.handle({ type: 'settingsSet', writes: [['fetch.prune', 'true'], ['pull.rebase', 'false'], ['pull.ff', 'only']] });
    const written = await waitPosted('settings', mark);
    assert.deepEqual(keys.map(config), ['true', 'false', 'only']);
    assert.ok(written.entries.some((e) => e.key === 'pull.ff' && e.value === 'only' && e.scope === 'local'));

    // ↩︎（上書きをやめる）
    mark = posted.length;
    await panel.settings.handle({ type: 'settingsSet', writes: keys.map((k): [string, null] => [k, null]) });
    await waitPosted('settings', mark);
    assert.deepEqual(keys.map(config), [undefined, undefined, undefined]);

    // Branches: 既定のブランチを選ぶ。Working Copy: .git/info/exclude を書く（.gitignore はそのまま）
    const branch = git('symbolic-ref', '--short', 'HEAD').trim();
    assert.ok(first.facts.branches.includes(branch));
    mark = posted.length;
    await panel.settings.handle({ type: 'settingsSet', writes: [['amonhen.defaultBranch', branch]] });
    assert.equal((await waitPosted('settings', mark)).facts.base, branch);
    assert.equal(config('amonhen.defaultBranch'), branch);
    const gitignore = existsSync(join(root, '.gitignore')) ? readFileSync(join(root, '.gitignore'), 'utf8') : undefined;
    mark = posted.length;
    await panel.settings.handle({ type: 'settingsSaveExclude', exclude: `${exclude}e2e-ignored\n` });
    assert.match((await waitPosted('settings', mark)).facts.exclude, /e2e-ignored/);
    assert.match(readFileSync(excludeFile, 'utf8'), /e2e-ignored/);
    assert.equal(existsSync(join(root, '.gitignore')) ? readFileSync(join(root, '.gitignore'), 'utf8') : undefined, gitignore ?? '');

    // Remotes: origin が表に出る。push の URL を別にして戻し、つながるか確かめる
    const origin = first.facts.remotes.find((r) => r.name === 'origin');
    assert.ok(origin, 'origin が Remotes にある');
    mark = posted.length;
    await withWindow({ showInputBox: inputs('../push-e2e') }, async () =>
      panel.settings.handle({ type: 'settingsRun', action: 'remote', op: 'editPushUrl', name: 'origin' }),
    );
    assert.equal((await waitPosted('settings', mark)).facts.remotes.find((r) => r.name === 'origin')?.pushUrl, '../push-e2e');
    assert.equal(config('remote.origin.pushurl'), '../push-e2e');
    await withWindow({ showInputBox: inputs('') }, async () =>
      panel.settings.handle({ type: 'settingsRun', action: 'remote', op: 'editPushUrl', name: 'origin' }),
    );
    assert.equal(config('remote.origin.pushurl'), undefined);
    let reached = '';
    await withWindow({ showInformationMessage: async (m: string) => void (reached = m) }, async () =>
      panel.settings.handle({ type: 'settingsRun', action: 'remote', op: 'check', name: 'origin' }),
    );
    assert.match(reached, /^origin: reachable, \d+ branches/);

    // Keys and Values: キーを足し、値を変え、消す。git が知っている名前も届く
    assert.ok(first.facts.knownKeys.includes('core.autocrlf'));
    mark = posted.length;
    await withWindow({ showInputBox: inputs('e2e.added', 'one') }, async () =>
      panel.settings.handle({ type: 'settingsRun', action: 'configEdit' }),
    );
    await waitPosted('settings', mark, (m) => m.entries.some((e) => e.key === 'e2e.added' && e.value === 'one'));
    await withWindow({ showInputBox: inputs('two') }, async () =>
      panel.settings.handle({ type: 'settingsRun', action: 'configEdit', key: 'e2e.added' }),
    );
    assert.equal(config('e2e.added'), 'two');
    await panel.settings.handle({ type: 'settingsSet', writes: [['e2e.added', null]] });
    assert.equal(config('e2e.added'), undefined);

    // Author and Signing: 名前を上書きし、SSH で署名するにすると、その形式の鍵を集める（e2e の HOME には鍵がない）
    mark = posted.length;
    await panel.settings.handle({ type: 'settingsSet', writes: [['user.name', 'E2E Author'], ['commit.gpgsign', 'true'], ['gpg.format', 'ssh']] });
    const signing = await waitPosted('settings', mark);
    assert.deepEqual(['user.name', 'commit.gpgsign', 'gpg.format'].map(config), ['E2E Author', 'true', 'ssh']);
    assert.ok(Array.isArray(signing.facts.signingKeys));
    await panel.settings.handle({ type: 'settingsSet', writes: [['user.name', 'a'], ['commit.gpgsign', null], ['gpg.format', null]] });
    assert.equal(config('user.name'), 'a');

    // Commits: このリポジトリ専用のテンプレートを書くと commit.template がそれを指し、None で外れる
    mark = posted.length;
    await panel.settings.handle({ type: 'settingsRun', action: 'templateSave', text: 'e2e: \n' });
    const templated = await waitPosted('settings', mark, (m) => m.facts.commitTemplate?.text === 'e2e: \n');
    assert.equal(config('commit.template'), templated.facts.commitTemplate?.path);
    await panel.settings.handle({ type: 'settingsSet', writes: [['commit.template', null]] });
    assert.equal(config('commit.template'), undefined);
    // ファイルのテンプレートは、その中身を Commits のページに出す（アプリと同じく 12 行まで）
    const templateFile = join(git('rev-parse', '--absolute-git-dir').trim(), 'e2e-template.txt');
    writeFileSync(templateFile, `${Array.from({ length: 14 }, (_, i) => `line ${i + 1}`).join('\n')}\n`);
    mark = posted.length;
    await panel.settings.handle({ type: 'settingsSet', writes: [['commit.template', templateFile]] });
    const previewed = await waitPosted('settings', mark, (m) => m.facts.templatePreview !== undefined);
    assert.equal(previewed.facts.templatePreview, `${Array.from({ length: 12 }, (_, i) => `line ${i + 1}`).join('\n')}…`);
    await panel.settings.handle({ type: 'settingsSet', writes: [['commit.template', null]] });
    rmSync(templateFile, { force: true });

    // Hooks and LFS: フックを作り（エディタで開く）、実行の許可を外す（Windows では外せない）。LFS は入っていれば
    const hook = join(git('rev-parse', '--git-common-dir').trim().replace(/^(?![\\/]|[A-Za-z]:)/, `${root}/`), 'hooks', 'pre-commit');
    hookFile = hook;
    mark = posted.length;
    await withWindow(
      { showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items.find((i) => i.label === 'pre-commit') },
      async () => panel.settings.handle({ type: 'settingsRun', action: 'hookCreate' }),
    );
    const created = await waitPosted('settings', mark, (m) => !!m.facts.hooksAndLfs?.hooks.some((h) => h.name === 'pre-commit'));
    assert.ok(existsSync(hook));
    assert.equal(vscode.window.activeTextEditor?.document.uri.fsPath.toLowerCase(), hook.toLowerCase());
    await vscode.commands.executeCommand('workbench.action.closeActiveEditor');
    if (process.platform !== 'win32') {
      mark = posted.length;
      await panel.settings.handle({ type: 'settingsRun', action: 'hookEnabled', name: 'pre-commit', enabled: false });
      const off = await waitPosted('settings', mark);
      assert.equal(off.facts.hooksAndLfs?.hooks.find((h) => h.name === 'pre-commit')?.enabled, false);
    }
    if (created.facts.hooksAndLfs?.lfs) {
      mark = posted.length;
      await panel.settings.handle({ type: 'settingsRun', action: 'lfsTrack', pattern: '*.e2e-bin', track: true });
      assert.ok((await waitPosted('settings', mark)).facts.hooksAndLfs?.lfsPatterns.includes('*.e2e-bin'));
      mark = posted.length;
      await panel.settings.handle({ type: 'settingsRun', action: 'lfsTrack', pattern: '*.e2e-bin', track: false });
      assert.ok(!(await waitPosted('settings', mark)).facts.hooksAndLfs?.lfsPatterns.includes('*.e2e-bin'));
    }

    // Fetching and Folders: HEAD の木からフォルダを選んで sparse checkout にし、すべてに戻す（git 2.25 から）。
    // maintenance は OS の予定に登録するので、ここでは試さない
    if (first.facts.repositoryForm?.canSparseCheckout) {
      mkdirSync(join(root, 'sp-dir'), { recursive: true });
      writeFileSync(join(root, 'sp-dir', 'a.txt'), 'a\n');
      writeFileSync(join(root, 'sp-top.txt'), 'top\n');
      git('add', 'sp-dir', 'sp-top.txt');
      git('commit', '-q', '-m', 'sparse e2e');
      sparseCommit = true;
      const picks = [/sp-dir/, /Check out sp-dir/];
      mark = posted.length;
      await withWindow(
        { showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items.find((i) => picks[0]!.test(i.label) && picks.shift()) },
        async () => panel.settings.handle({ type: 'settingsRun', action: 'addFolder' }),
      );
      const sparse = await waitPosted('settings', mark, (m) => !!m.facts.repositoryForm?.sparse);
      assert.deepEqual(sparse.facts.repositoryForm?.sparse, { cone: true, folders: ['sp-dir'] });
      assert.ok(existsSync(join(root, 'sp-dir', 'a.txt')));
      // サイドバーの Working Copy の行に、一部のフォルダだけだと出る
      const workingCopyRow = () => {
        const node = api.sidebar.getChildren().find((n) => n.kind === 'view' && n.view === 'workingCopy')!;
        return String((api.sidebar.getTreeItem(node) as vscode.TreeItem).description);
      };
      await until('Working Copy の行の印', async () => {
        await api.manager.current!.refresh();
        return workingCopyRow().endsWith(' · some folders');
      });
      mark = posted.length;
      await withWindow({ showWarningMessage: async () => 'Check Out All' }, async () =>
        panel.settings.handle({ type: 'settingsRun', action: 'checkOutAll' }),
      );
      assert.equal((await waitPosted('settings', mark)).facts.repositoryForm?.sparse, null);
      await until('Working Copy の行の印が消える', async () => {
        await api.manager.current!.refresh();
        return !workingCopyRow().includes('some folders');
      });
    }
  } finally {
    if (sparseCommit) {
      try {
        git('sparse-checkout', 'disable');
      } catch {
        // もうやめている
      }
      git('reset', '-q', '--hard', 'HEAD~1');
    }
    for (const k of [...keys, 'amonhen.defaultBranch', 'e2e.added', 'commit.template', 'commit.gpgsign', 'gpg.format']) {
      if (config(k) !== undefined) git('config', '--local', '--unset', k);
    }
    git('config', '--local', 'user.name', 'a');
    writeFileSync(excludeFile, exclude);
    if (hookFile) rmSync(hookFile, { force: true });
    if (existsSync(hooksDir)) for (const f of readdirSync(hooksDir)) if (!hooksBefore.has(f)) rmSync(join(hooksDir, f), { force: true });
    if (lfsVersion === undefined && config('lfs.repositoryformatversion') !== undefined) {
      git('config', '--local', '--unset', 'lfs.repositoryformatversion');
    }
    if (gitattributes === undefined) rmSync(join(root, '.gitattributes'), { force: true });
    else writeFileSync(join(root, '.gitattributes'), gitattributes);
    if (!hadGitignore) rmSync(join(root, '.gitignore'), { force: true });
  }
}

/** showInputBox の代わり。呼ばれるたびに values を順に返す */
function inputs(...values: string[]): () => Promise<string | undefined> {
  let i = 0;
  return async () => values[i++];
}

/**
 * Reflog に HEAD の動きが出る。今のブランチを reset（Mixed・Hard）すると、外れたコミットが「どのブランチにもない」と
 * 出て、Undo で戻る。Hard は作業中の変更を先に stash に残す。Reflog の行のコミットを checkout（detached）し、
 * History で見せる。どれもコアの命令（daemon だけ）
 */
/** Daemon: アプリの Daemon のタブと同じく、daemon の様子とこの窓のつながりを出し、出している間は読み直す */
async function daemonFlow(): Promise<void> {
  const mark = posted.length;
  await showView('amonhen.showDaemon');
  try {
    const shown = await waitPosted('daemonStatus', mark, (m) => m.status !== undefined && m.connections.length > 0);
    assert.equal(shown.enabled, true);
    assert.ok(shown.status!.pid > 0);
    const real = (p: string) => realpathSync.native(p);
    assert.ok(
      shown.status!.repos.some((r) => real(r.path) === real(root) && r.clients > 0),
      JSON.stringify(shown.status!.repos),
    );
    assert.ok(
      shown.connections.some((c) => real(c.path) === real(root) && c.closed === undefined && c.sent > 0 && c.received > 0),
      JSON.stringify(shown.connections),
    );
    // 2 秒ごとに読み直す
    const again = posted.length;
    await waitPosted('daemonStatus', again);
    // Stop でこの窓のつながりが切れ、Start でつなぎ直す（History も新しいつながりで読む）
    const panel = await until('メインビュー', () => api.panel());
    let mark2 = posted.length;
    await panel.daemon.handle({ type: 'daemonStop' });
    await waitPosted('daemonStatus', mark2, (m) => m.status === undefined && m.connections.some((c) => c.closed !== undefined));
    mark2 = posted.length;
    await panel.daemon.handle({ type: 'daemonStart' });
    await waitPosted(
      'daemonStatus',
      mark2,
      (m) =>
        m.status !== undefined &&
        m.connections.some((c) => real(c.path) === real(root) && c.closed === undefined) &&
        m.status.repos.some((r) => real(r.path) === real(root) && r.clients > 0),
    );
  } finally {
    await showView('amonhen.showHistory');
  }
  // ほかの画面に替えたら読み直さない
  const hidden = posted.length;
  await new Promise((r) => setTimeout(r, 2500));
  assert.equal(posted.slice(hidden).filter((m) => m.type === 'daemonStatus').length, 0);
}

async function reflogFlow(): Promise<void> {
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const rev = (r: string) => git('rev-parse', r).trim();
  const file = join(root, 'reflog-e2e.txt');
  const stashes = git('stash', 'list').split('\n').filter(Boolean).length;
  git('switch', '-q', '-c', 'reflog-e2e');
  writeFileSync(file, 'reflog\n');
  git('add', 'reflog-e2e.txt');
  git('commit', '-q', '-m', 'reflog e2e');
  const lost = rev('HEAD');
  const parent = rev('HEAD^');
  await vscode.commands.executeCommand('amonhen.refresh');
  const reflog = (since: number, match: (m: Message<'reflog'>) => boolean) => waitPosted('reflog', since, match);
  let answer = 'Mixed';
  const asked: { message: string; buttons: string[] }[] = [];
  const stubs = {
    showWarningMessage: async (message: string, ...rest: unknown[]) => {
      const options = rest[0] as { modal?: boolean } | undefined;
      if (!options?.modal) return undefined;
      asked.push({ message, buttons: rest.slice(1) as string[] });
      return answer;
    },
    showInformationMessage: async () => undefined,
  };
  // メインビューが開いていれば、動かし方は Reset のシートで選ぶ（外れるコミットの絵つき）
  const drawn: string[] = [];
  const resetSheet = (sheet: Omit<Sheet, 'id'>): SheetAnswer => {
    const modes = (sheet.choices ?? []).map((c) => c.label.split(':')[0]!);
    asked.push({ message: sheet.title, buttons: modes });
    drawn.push(drawnText(sheet.drawing));
    return { index: 0, choice: modes.indexOf(answer) };
  };
  try {
    let mark = posted.length;
    const panel = await showView('amonhen.showReflog');
    await panel.reflog.handle({ type: 'reflogLoad' });
    const first = await reflog(mark, (m) => m.entries[0]?.oid === lost);
    assert.equal(first.entries[0]!.selector, 'HEAD@{0}');
    assert.equal(first.entries[0]!.message, 'commit: reflog e2e');
    assert.ok(first.entries[0]!.reachable);

    // Mixed: 外れたコミットの変更は作業ツリーに残り、そのコミットはどのブランチにもなくなる
    mark = posted.length;
    await withSheets(resetSheet, () => withWindow(stubs, async () => vscode.commands.executeCommand('amonhen.resetToCommit', { oid: parent })));
    assert.equal(rev('HEAD'), parent, lastErrors());
    assert.match(asked.at(-1)!.message, new RegExp(`^Reset reflog-e2e to ${parent.slice(0, 8)}( “.*”)?\\?$`));
    assert.deepEqual(asked.at(-1)!.buttons, ['Soft', 'Mixed', 'Hard']);
    // 前と後: 外れるコミット
    assert.match(drawn.at(-1)!, /After the reset:\n  reflog e2e\n/);
    assert.equal(rev('HEAD'), parent);
    assert.equal(git('status', '--porcelain', '--', 'reflog-e2e.txt'), '?? reflog-e2e.txt\n');
    const after = await reflog(mark, (m) => m.entries[0]?.oid === parent);
    assert.equal(after.entries.find((e) => e.oid === lost)?.reachable, false);
    let undone = await undoWithDiagnosis();
    assert.equal(rev('HEAD'), lost, undone);
    assert.equal(git('status', '--porcelain'), '', undone);

    // Hard: 作業中の変更を stash に残してから、作業ツリーもそのコミットに合わせる
    writeFileSync(file, 'changed\n');
    answer = 'Hard';
    await withSheets(resetSheet, () => withWindow(stubs, async () => vscode.commands.executeCommand('amonhen.resetToCommit', { oid: parent })));
    assert.equal(rev('HEAD'), parent, lastErrors());
    assert.equal(existsSync(file), false);
    assert.match(git('stash', 'list', '-n', '1', '--format=%s'), /Before reset --hard to [0-9a-f]{8}/);
    undone = await undoWithDiagnosis();
    assert.equal(rev('HEAD'), lost, undone);
    assert.equal(readFileSync(file, 'utf8').replaceAll('\r\n', '\n'), 'reflog\n', undone);
    git('stash', 'drop', '-q');

    // 一覧の上のボタン: どのブランチからも辿れなくなったコミットから、ブランチを作って取り戻す
    git('reset', '-q', '--hard', parent);
    mark = posted.length;
    await panel.reflog.handle({ type: 'reflogLoad' });
    const unreachable = await reflog(mark, (m) => m.entries.some((e) => e.oid === lost && !e.reachable));
    const entry = unreachable.entries.find((e) => e.oid === lost)!;
    await withWindow({ showInputBox: async () => 'reflog-rescue' }, async () =>
      panel.reflog.handle({ type: 'reflogAction', action: 'newBranch', oid: entry.oid, selector: entry.selector }),
    );
    assert.equal(git('symbolic-ref', '--short', 'HEAD').trim(), 'reflog-rescue');
    assert.equal(rev('HEAD'), lost);

    // Checkout（detached）と、History で見せる
    // Checkout の前に確かめる（detached になる）
    let checkoutAsked = '';
    await withWindow(
      {
        showInformationMessage: async (message: string, ...rest: unknown[]) => {
          if (!rest.includes('Checkout')) return undefined;
          checkoutAsked = `${message} ${(rest[0] as { detail?: string }).detail ?? ''}`;
          return 'Checkout';
        },
      },
      async () => panel.reflog.handle({ type: 'reflogAction', action: 'checkout', oid: parent, selector: 'HEAD@{1}' }),
    );
    assert.match(checkoutAsked, /^Checkout [0-9a-f]{8}\? HEAD is detached/);
    assert.equal(rev('HEAD'), parent, lastErrors());
    assert.throws(() => git('symbolic-ref', '-q', 'HEAD'));
    git('switch', '-q', 'reflog-e2e');
    git('reset', '-q', '--hard', lost);
    await vscode.commands.executeCommand('amonhen.refresh');
    mark = posted.length;
    await vscode.commands.executeCommand('amonhen.reflog.showInHistory', { oid: parent });
    await waitPosted('reveal', mark);

    // 一番上でない行は、今の HEAD と Range Diff で比べられる（ここでは足したコミットが 1 つ）
    mark = posted.length;
    await vscode.commands.executeCommand('amonhen.reflog.rangeDiff', { oid: parent, reflogHead: lost });
    const compared = await waitPosted('rangeDiff', mark, (m) => m.pairs !== null);
    assert.deepEqual(compared.ranges, [`${parent}...${lost}`]);
    assert.deepEqual(compared.pairs!.map((p) => [p.status, p.subject]), [['added', 'reflog e2e']]);
    await panel.rangeDiff.handle({ type: 'rangeDiffClose' });
  } finally {
    // 途中で落ちても、作業ツリー・stash・ブランチを始めの形に戻す（1 つの失敗をほかの試験に広げない）。
    // 後片付けが失敗しても、元の失敗を隠さない
    try {
      git('reset', '-q', '--hard');
      git('switch', '-q', '--discard-changes', branch);
      rmSync(file, { force: true });
      while (git('stash', 'list').split('\n').filter(Boolean).length > stashes && /Before reset --hard to /.test(git('stash', 'list', '-n', '1', '--format=%s'))) {
        git('stash', 'drop', '-q');
      }
      for (const name of ['reflog-e2e', 'reflog-rescue']) {
        if (git('branch', '--list', name)) git('branch', '-D', name);
      }
    } catch (e) {
      console.error(`      reflog の後片付けに失敗: ${e}`);
    }
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/** vscode.window の関数を fn のあいだだけ差し替える（ダイアログに答える） */
/** 絵を、History と同じ並び（新しい順）の文にする: 列ごとに見出しと「件名  [札]」 */
function drawnText(d: Drawing | undefined): string {
  return (d?.columns ?? [])
    .map((c) =>
      [
        `${c.heading}:`,
        ...[...c.items, ...(c.base ? [c.base] : [])].map((i) =>
          'subject' in i ? `  ${i.subject}${i.labels.length > 0 ? `  [${i.labels.map((l) => l.name).join(', ')}]` : ''}` : '  …',
        ),
        ...(c.message ? [`  ${c.message}`] : []),
      ].join('\n'),
    )
    .join('\n');
}

interface Asked {
  message: string;
  detail: string;
  buttons: string[];
  drawing?: Drawing;
}

/** 確認のシートを modal と同じ形で asked に記録し、answer が選んだボタンを押す（なければやめる） */
const sheetLikeModal =
  (asked: Asked[], answer: (buttons: string[]) => string | undefined) =>
  (sheet: Omit<Sheet, 'id'>): SheetAnswer | undefined => {
    asked.push({
      message: sheet.title,
      detail: [...sheet.lines, ...(sheet.warnings ?? []).map((w) => `⚠︎ ${w}`)].join('\n'),
      buttons: sheet.buttons,
      drawing: sheet.drawing,
    });
    const index = sheet.buttons.indexOf(answer(sheet.buttons) ?? '');
    return index < 0 ? undefined : { index, choice: sheet.choice ?? 0 };
  };

/** fn の間、確認のシートに answer で答える */
async function withSheets<T>(answer: Answerer, fn: () => Promise<T>): Promise<T> {
  const before = sheetAnswer;
  sheetAnswer = answer;
  try {
    return await fn();
  } finally {
    sheetAnswer = before;
  }
}

async function withWindow<T>(stubs: Record<string, unknown>, fn: () => Promise<T>): Promise<T> {
  const window = vscode.window as unknown as Record<string, unknown>;
  const originals = Object.fromEntries(Object.keys(stubs).map((k) => [k, window[k]]));
  Object.assign(window, stubs);
  try {
    return await fn();
  } finally {
    Object.assign(window, originals);
  }
}

/**
 * コミットをパッチに保存して git am で当て、Undo で戻す。当たらずに止まった am を 3-way merge で当て直し、
 * 解決して Continue し、Undo で戻す。ただの diff を git apply で作業ツリーに当て、Undo で戻す
 */
async function patchFlow(label: string): Promise<void> {
  await showView('amonhen.showHistory');
  const repo = api.manager.current!;
  const name = `patch-${label}.txt`;
  const path = join(root, name);
  const out = join(dirname(root), `patches-${label}`);
  const diff = join(dirname(root), `change-${label}.diff`);
  // 作業中のファイルは CRLF になる（core.autocrlf=true）
  const text = () => readFileSync(path, 'utf8').replaceAll('\r\n', '\n');
  const head = () => git('rev-parse', 'HEAD').trim();
  const subject = () => git('log', '-1', '--format=%s').trim();
  const commitFile = (content: string, message: string) => {
    writeFileSync(path, content);
    git('add', name);
    git('commit', '-q', '-m', message);
    return head();
  };
  // 当てる前の確かめ（modal）には answer と答え、ほかの知らせは閉じる
  let answer = 'Apply';
  // Save as Patch の版（-v）。空なら付けない
  let version = '';
  const stubs = {
    showQuickPick: async (items: unknown) => ((await items) as unknown[])[0],
    showInputBox: async () => version,
    showOpenDialog: async () => [vscode.Uri.file(out)],
    showInformationMessage: async (_message: string, ...rest: unknown[]) =>
      (rest[0] as { modal?: boolean } | undefined)?.modal ? answer : undefined,
    showWarningMessage: async () => undefined,
    showErrorMessage: async (message: string) => void errors.push(message),
  };
  const errors: string[] = [];
  await withWindow(stubs, async () => {
    try {
      // 保存して、そのコミットを消してから am で当て直す
      commitFile('1\n2\n3\n', `base ${label}`);
      const change = commitFile('1\nx\n3\n', `change ${label}`);
      await vscode.commands.executeCommand('amonhen.history.savePatch', { oid: change });
      const patch = join(out, `0001-change-${label}.patch`);
      assert.ok(existsSync(patch), `${patch} がある`);
      // 2 版目は名前と件名に v2 が付く
      version = '2';
      await vscode.commands.executeCommand('amonhen.history.savePatch', { oid: change });
      version = '';
      const second = join(out, `v2-0001-change-${label}.patch`);
      assert.ok(existsSync(second) && readFileSync(second, 'utf8').includes('[PATCH v2]'), `${second} がある`);
      git('reset', '-q', '--hard', 'HEAD~1');
      const base = head();
      await vscode.commands.executeCommand('amonhen.applyPatch', vscode.Uri.file(patch));
      await until('am', () => subject() === `change ${label}` && git('rev-parse', 'HEAD~').trim() === base);
      await vscode.commands.executeCommand('amonhen.undo');
      await until('am の Undo', () => head() === base);

      // 当たらずに止まる → 3-way merge で当て直す → 解決して Continue → Undo で全体が戻る
      const other = commitFile('1\ny\n3\n', `other ${label}`);
      await vscode.commands.executeCommand('amonhen.applyPatch', vscode.Uri.file(patch));
      await until('am で止まる', () => repo.current.sequence === 'am' && repo.current.am?.retried === false);
      assert.equal(head(), other);
      await vscode.commands.executeCommand('amonhen.amRetryThreeWay');
      await until('3-way merge で当て直す', () => text().includes('<<<<<<<') && repo.current.am?.retried === true);
      writeFileSync(path, '1\nx\n3\n');
      git('add', name);
      await vscode.commands.executeCommand('amonhen.continueSequence');
      await until('Continue', () => !repo.current.sequence && subject() === `change ${label}`);
      assert.equal(git('rev-parse', 'HEAD~').trim(), other);
      await vscode.commands.executeCommand('amonhen.undo');
      await until('止まった am の Undo', () => head() === other && text() === '1\ny\n3\n');

      // ただの diff は作業ツリーだけに当てる（git apply の既定）
      writeFileSync(diff, `diff --git a/${name} b/${name}\n--- a/${name}\n+++ b/${name}\n@@ -1,3 +1,3 @@\n 1\n y\n-3\n+z\n`);
      await vscode.commands.executeCommand('amonhen.applyPatch', vscode.Uri.file(diff));
      await until('apply', () => text() === '1\ny\nz\n');
      assert.equal(git('diff', '--cached', '--name-only').trim(), '', 'index には触らない');
      assert.equal(head(), other);
      await vscode.commands.executeCommand('amonhen.undo');
      await until('apply の Undo', () => text() === '1\ny\n3\n' && git('status', '--porcelain').trim() === '');
      assert.deepEqual(errors, [], 'エラーは出ない');
    } finally {
      if (repo.current.sequence === 'am') {
        git('am', '--abort');
      }
      rmSync(out, { recursive: true, force: true });
      rmSync(diff, { force: true });
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });
}

/**
 * rerere が前の解決を当てたファイルと、ほかのエディタで直したファイルは、マーカーが残っていないコンフリクトとして
 * Webview に送られる（マーカーが残っているファイルとは分ける）。そうしたファイルで Accept を選ぶと、解決した内容が
 * 失われると確かめ、まとめて解決済みにできる
 */
async function conflictsWithoutMarkersFlow(): Promise<void> {
  const panel = await showView('amonhen.showWorkingCopy');
  const wc = panel.workingCopy;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const write = (file: string, text: string) => writeFileSync(join(root, file), text);
  const files = ['rerere.txt', 'hand.txt', 'open.txt'];
  const commitSide = (side: string) => {
    for (const f of files) write(f, `1\n${f} ${side}\n3\n`);
    git('add', ...files);
    git('commit', '-q', '-m', `conflict ${side}`);
  };
  git('config', 'rerere.enabled', 'true');
  git('switch', '-q', '-c', 'conflict-ours');
  commitSide('ours');
  git('switch', '-q', '-c', 'conflict-theirs', 'HEAD~');
  commitSide('theirs');
  git('switch', '-q', 'conflict-ours');
  const merge = () => assert.throws(() => childProcess.execFileSync('git', ['merge', '-q', 'conflict-theirs'], { cwd: root, stdio: 'ignore' }));
  try {
    // 1 回目: rerere.txt だけ解決し、rerere に覚えさせてやめる。2 回目は rerere が rerere.txt を解く
    merge();
    write('rerere.txt', '1\nrerere.txt both\n3\n');
    git('rerere');
    git('merge', '--abort');
    merge();
    assert.equal(readFileSync(join(root, 'rerere.txt'), 'utf8'), '1\nrerere.txt both\n3\n');
    write('hand.txt', '1\nhand.txt both\n3\n');
    const mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    const sent = await waitPosted('wcFiles', mark, (m) => m.files.filter((f) => f.group === 'conflicts').length === 3);
    const state = (path: string) => {
      const f = sent.files.find((x) => x.group === 'conflicts' && x.path === path)!;
      return { markers: f.markers, rerere: f.rerere };
    };
    assert.deepEqual(state('rerere.txt'), { markers: 0, rerere: true });
    assert.deepEqual(state('hand.txt'), { markers: 0, rerere: false });
    assert.deepEqual(state('open.txt'), { markers: 1, rerere: false });
    // サイドバーの Workspace に、コンフリクトの数を添えた Conflicts の行が出る
    const conflictsRow = api.sidebar.getChildren().find((n) => n.kind === 'conflicts');
    assert.ok(conflictsRow, 'Conflicts の行');
    assert.equal((api.sidebar.getTreeItem(conflictsRow) as vscode.TreeItem).description, '3');
    // 途中の行は、アプリの帯と同じくマーカーの残っていない数を添え、まとめて解決済みにするボタンを出す
    const sequenceItem = () => {
      const row = api.sidebar.getChildren().find((n) => n.kind === 'sequence');
      return row && (api.sidebar.getTreeItem(row) as vscode.TreeItem);
    };
    await until('マーカーのない数', () => String(sequenceItem()?.description ?? '').startsWith('2 without markers · '), undefined, () =>
      String(sequenceItem()?.description),
    );
    assert.equal(sequenceItem()?.contextValue, 'sequence.merge;unmarked');

    // Take Current File は、マーカーのないファイルでは解決した内容が失われると確かめる（ここでは断る）
    let detail: string | undefined;
    const showWarningMessage = async (_: string, options: { detail?: string }) => {
      detail = options.detail;
      return undefined;
    };
    await withWindow({ showWarningMessage }, () => wc.handle({ type: 'wcResolve', path: 'hand.txt', action: 'current' }));
    assert.match(detail ?? '', /may already be resolved/);
    assert.equal(readFileSync(join(root, 'hand.txt'), 'utf8'), '1\nhand.txt both\n3\n', '断れば変わらない');

    // ほかのエディタでマーカーを消すと、status は UU のままでも、取り直したときに数え直す（保存の通知は来ない）
    const withMarkers = readFileSync(join(root, 'open.txt'), 'utf8');
    const wcMark = posted.length;
    write('open.txt', '1\nopen.txt elsewhere\n3\n');
    await vscode.commands.executeCommand('amonhen.refresh');
    await until('外で消した分も数える', () => String(sequenceItem()?.description ?? '').startsWith('3 without markers · '), undefined, () =>
      String(sequenceItem()?.description),
    );
    await waitPosted('wcFiles', wcMark, (m) => m.files.some((f) => f.group === 'conflicts' && f.path === 'open.txt' && f.markers === 0));
    write('open.txt', withMarkers);
    await vscode.commands.executeCommand('amonhen.refresh');
    await until('戻せば数も戻る', () => String(sequenceItem()?.description ?? '').startsWith('2 without markers · '), undefined, () =>
      String(sequenceItem()?.description),
    );

    // 途中の行のボタン（Conflicts の見出しの Mark N as Resolved と同じ）は、マーカーのないものだけを解決済みにする
    await vscode.commands.executeCommand('amonhen.markResolvedWithoutMarkers');
    await until('解決済み', () => git('diff', '--name-only', '--diff-filter=U').trim() === 'open.txt');
    await until('数が消える', () => !String(sequenceItem()?.description ?? '').includes('without markers'));

    // エディタで直して保存していないファイルは、保存してから解決済みにする（マーカーが残っているとは聞かない）
    const doc = await vscode.workspace.openTextDocument(vscode.Uri.file(join(root, 'open.txt')));
    const editor = await vscode.window.showTextDocument(doc);
    await editor.edit((e) => e.replace(new vscode.Range(doc.positionAt(0), doc.positionAt(doc.getText().length)), '1\nopen.txt both\n3\n'));
    assert.ok(doc.isDirty);
    let asked: string | undefined;
    await withWindow(
      {
        showWarningMessage: async (message: string) => {
          asked = message;
          return undefined;
        },
      },
      () => wc.handle({ type: 'wcStageFiles', op: 'stage', files: [{ group: 'conflicts', path: 'open.txt' }] }),
    );
    assert.equal(asked, undefined, 'マーカーが残っているとは聞かない');
    assert.equal(doc.isDirty, false);
    // 文書の改行はファイルに合わせて保存する（CRLF のこともある）ので、改行をそろえて比べる
    assert.equal(readFileSync(join(root, 'open.txt'), 'utf8').replace(/\r\n/g, '\n'), '1\nopen.txt both\n3\n');
    await until('すべて解決済み', () => git('diff', '--name-only', '--diff-filter=U').trim() === '');
    await vscode.commands.executeCommand('workbench.action.closeActiveEditor');
  } finally {
    try {
      git('merge', '--abort');
    } catch {
      // もうやめている
    }
    git('switch', '-q', branch);
    git('branch', '-q', '-D', 'conflict-ours', 'conflict-theirs');
    git('config', '--unset', 'rerere.enabled');
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * History の編集（Reword・Squash・Fixup・並べ替え・Edit・Split）を、確かめてから行い、Undo で戻す。daemon ならコアの
 * `rewrite` で、git 実行層なら拡張の todo で行う。確認でやめれば何も変わらない。Edit と Split は止まったところから
 * サイドバーの Continue で続け、Undo 1 回で編集の前に戻る
 */
async function editFlow(label: string): Promise<void> {
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const work = `ed-${label}`;
  const rev = (r: string) => git('rev-parse', r).trim();
  const subjects = (n: number) => git('log', `-${n}`, '--format=%s', work).trim().split('\n');
  const name = (c: string) => `ed-${c}-${label}`;
  git('switch', '-q', '-c', work, branch);
  for (const c of ['a', 'b', 'c', 'd']) {
    writeFileSync(join(root, `${name(c)}.txt`), `${c}\n`);
    git('add', `${name(c)}.txt`);
    git('commit', '-q', '-m', name(c));
  }
  await vscode.commands.executeCommand('amonhen.refresh');
  const panel = await showView('amonhen.showHistory');
  const top = rev(work);
  const [d, c, b] = [rev(`${work}`), rev(`${work}~1`), rev(`${work}~2`)];
  const asked: string[] = [];
  let answer: string | undefined;
  const stubs = {
    showWarningMessage: async (message: string, ...rest: unknown[]) => {
      if (!(rest[0] as { modal?: boolean } | undefined)?.modal) return undefined;
      asked.push(message);
      return (rest.slice(1) as vscode.MessageItem[]).find((i) => i.title === answer);
    },
    showInformationMessage: async () => undefined,
  };
  // Webview からの編集は、受け取ったところで返る。終わり（busy が解ける）まで待つ
  const fromWebview = async (message: Parameters<typeof panel.history.handle>[0]) => {
    const mark = posted.length;
    await panel.history.handle(message);
    await waitPosted('busy', mark, (m) => !m.busy);
  };
  const undo = async (what: string) => {
    await vscode.commands.executeCommand('amonhen.undo');
    await until(`${what} の Undo`, () => rev(work) === top);
  };
  const mark = spawned.length;
  try {
    await withWindow(stubs, async () => {
      // やめれば何も変わらない。書いたメッセージのまま、編集欄を開き直す
      answer = undefined;
      const count = asked.length;
      const reopen = posted.length;
      await panel.history.handle({ type: 'saveMessage', oid: c, kind: 'reword', message: 'never' });
      await until('確認', () => asked.length > count);
      const again = await waitPosted('editMessage', reopen);
      assert.deepEqual([again.oid, again.kind, again.title, again.message], [c, 'reword', 'Reword', 'never']);
      assert.equal(rev(work), top);

      answer = 'Reword';
      await fromWebview({ type: 'saveMessage', oid: c, kind: 'reword', message: 'C2\n\nbody' });
      await until('reword', () => git('log', '-1', '--format=%B', `${work}~1`).trim() === 'C2\n\nbody');
      assert.deepEqual(subjects(3), [name('d'), 'C2', name('b')]);
      await undo('reword');

      answer = 'Squash';
      await fromWebview({ type: 'saveMessage', oid: c, kind: 'squash', message: 'B and C' });
      await until('squash', () => subjects(2).join() === [name('d'), 'B and C'].join());
      assert.equal(rev(`${work}~2`), rev(`${b}~1`));
      await undo('squash');

      answer = 'Fixup';
      if (label === 'daemon') {
        // エンジンがあれば、近道は編集モードをその変更を入れて開く（Apply まで何も変わらない）
        const rows = await openedEditMode(() => vscode.commands.executeCommand('amonhen.history.fixup', { oid: d }));
        assert.deepEqual(rows.map((r) => r.action), ['fixup', 'pick']);
        assert.equal(rev(work), top);
        await applyEditMode(rows);
      } else {
        await vscode.commands.executeCommand('amonhen.history.fixup', { oid: d });
      }
      await until('fixup', () => subjects(1)[0] === name('c') && rev(work) !== top);
      assert.ok(existsSync(join(root, `${name('d')}.txt`)), 'd の変更は c に入る');
      await undo('fixup');

      // Webview での並べ替え: d を 2 つ古い側へ
      answer = 'Move';
      if (label === 'daemon') {
        const rows = await openedEditMode(() => panel.history.handle({ type: 'move', oid: d, to: 2 }));
        assert.deepEqual(rows.map((r) => r.oid), [c, b, d]);
        await applyEditMode(rows);
      } else {
        await fromWebview({ type: 'move', oid: d, to: 2 });
      }
      await until('move', () => subjects(3).join() === [name('c'), name('b'), name('d')].join());
      await undo('move');

      if (label === 'daemon') {
        // 編集モードの範囲の境目を下へ引く: いちばん古い行より古いコミットが届く
        const opened = await openedEditMode(() => vscode.commands.executeCommand('amonhen.history.edit', { oid: c }));
        const oldest = opened.at(-1)!.oid;
        const at = posted.length;
        await panel.history.handle({ type: 'editExtend', oldest, count: 1 });
        const more = await waitPosted('editMore', at);
        assert.equal(more.rows.length, 1, JSON.stringify(more.rows.map((r) => r.oid)));
        assert.equal(more.rows[0]!.oid, rev(`${oldest}~1`));
      }

      if (label === 'daemon') {
        // Webview で d を b に重ねて落とす: d を b の上へ動かして squash にした編集モードが開く（Apply まで何も変わらない）
        const rows = await openedEditMode(() => panel.history.handle({ type: 'squashOnto', oid: d, onto: b }));
        assert.deepEqual(
          rows.map((r) => `${r.oid}:${r.action}`),
          [`${c}:pick`, `${d}:squash`, `${b}:pick`],
        );
        assert.equal(rev(work), top);
      }

      // Edit: b で止まり、変えて amend されるように stage してから Continue
      answer = 'Edit';
      if (label === 'daemon') {
        const rows = await openedEditMode(() => vscode.commands.executeCommand('amonhen.history.edit', { oid: b }));
        assert.deepEqual(rows.map((r) => r.action), ['pick', 'pick', 'edit']);
        await applyEditMode(rows);
      } else {
        await vscode.commands.executeCommand('amonhen.history.edit', { oid: b });
      }
      await until('edit で止まる', async () => (await api.manager.current!.backend.sequenceInProgress()) === 'rebase');
      writeFileSync(join(root, `${name('b')}.txt`), 'b edited\n');
      git('add', `${name('b')}.txt`);
      await vscode.commands.executeCommand('amonhen.refresh');
      await vscode.commands.executeCommand('amonhen.continueSequence');
      await until('edit の続き', async () => (await api.manager.current!.backend.sequenceInProgress()) === undefined && rev(work) !== top);
      assert.equal(git('show', `${work}~2:${name('b')}.txt`), 'b edited\n');
      assert.deepEqual(subjects(3), [name('d'), name('c'), name('b')]);
      await undo('edit');

      // Split: c を取り消して変更を作業ツリーに戻したところで止まる。2 つに分けてコミットしてから Continue
      answer = 'Split';
      await vscode.commands.executeCommand('amonhen.history.split', { oid: c });
      await until('split で止まる', async () => (await api.manager.current!.backend.sequenceInProgress()) === 'rebase');
      assert.equal(rev('HEAD'), b, 'c を取り消した');
      writeFileSync(join(root, `${name('c')}-2.txt`), 'more\n');
      git('add', `${name('c')}.txt`);
      git('commit', '-q', '-m', 'C part 1');
      git('add', `${name('c')}-2.txt`);
      git('commit', '-q', '-m', 'C part 2');
      await vscode.commands.executeCommand('amonhen.refresh');
      await vscode.commands.executeCommand('amonhen.continueSequence');
      await until('split の続き', async () => (await api.manager.current!.backend.sequenceInProgress()) === undefined && subjects(1)[0] === name('d'));
      assert.deepEqual(subjects(4), [name('d'), 'C part 2', 'C part 1', name('b')]);
      await undo('split');
      assert.ok(!existsSync(join(root, `${name('c')}-2.txt`)));
    });
    // 編集モードは確かめない（Apply Changes が確かめる代わり）
    assert.deepEqual(
      asked.map((m) => m.split(' ')[0]),
      label === 'daemon'
        ? ['Reword', 'Reword', 'Squash', 'Split']
        : ['Reword', 'Reword', 'Squash', 'Fixup', 'Move', 'Edit', 'Split'],
    );
    // daemon ならコアが rebase する（拡張は git の rebase を起動しない）
    assert.equal(
      spawned.slice(mark).some((p) => p.args.includes('rebase')),
      label === 'git',
      label === 'git' ? '拡張が git の rebase をする' : 'コアが rebase する',
    );
  } finally {
    if (git('status', '--porcelain', '--untracked-files=no').trim() || existsSync(join(root, '.git', 'rebase-merge'))) {
      try { git('rebase', '--abort'); } catch { /* 止まっていない */ }
    }
    git('switch', '-q', '-f', branch);
    git('branch', '-q', '-D', work);
    rmSync(join(root, `${name('c')}-2.txt`), { force: true });
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/**
 * Rebase と History の編集の前の確認。daemon なら見通し（積み重ねたブランチ・コンフリクトの見込み）を出し、今回だけ
 * 積み重ねたブランチも動かすボタンを選べば、そのブランチも一緒に動く（git 2.38 から）。Undo で全部戻る。
 * git 実行層では見通しなしで確かめる
 */
async function rewriteFlow(label: string): Promise<void> {
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const name = (b: string) => `rw-${b}-${label}`;
  const rev = (r: string) => git('rev-parse', r).trim();
  const commit = (file: string, subject: string) => {
    writeFileSync(join(root, file), `${subject}\n`);
    git('add', file);
    git('commit', '-q', '-m', subject);
  };
  git('switch', '-q', '-c', name('onto'), branch);
  commit(`rw-onto-${label}.txt`, name('onto'));
  git('switch', '-q', '-c', name('top'), branch);
  commit(`rw-one-${label}.txt`, name('one'));
  // 積み重ねたブランチ（top の書き換えるコミットに先頭がある）
  git('branch', name('mid'));
  commit(`rw-two-${label}.txt`, name('two'));
  await vscode.commands.executeCommand('amonhen.refresh');
  const before = { top: rev(name('top')), mid: rev(name('mid')) };

  const asked: Asked[] = [];
  let answer: (buttons: string[]) => string | undefined = () => undefined;
  const stubs = {
    showWarningMessage: async (message: string, ...rest: unknown[]) => {
      const options = rest[0] as { modal?: boolean; detail?: string } | undefined;
      if (!options?.modal) return undefined;
      const items = rest.slice(1) as vscode.MessageItem[];
      asked.push({ message, detail: options.detail ?? '', buttons: items.map((i) => i.title) });
      const pick = answer(items.map((i) => i.title));
      return items.find((i) => i.title === pick);
    },
    showInformationMessage: async () => undefined,
  };
  // 今回だけ積み重ねたブランチも動かす。git が古くてできなければ、そのまま
  const moveStacked = (ok: string) => (buttons: string[]) => buttons.find((b) => b.includes('Move the Stacked Branches Too')) ?? ok;
  // mid は「設定がオフ」か「git が古い」で動かない、と見通しに出る
  const stays = new RegExp(`${name('mid')} stays where it is \\((rebase\\.updateRefs is off|moving it needs git 2\\.38)\\)`);
  try {
    // エンジンがあれば、Rebase の確認はメインビューに重ねたシート（前と後の絵つき）
    await withSheets(sheetLikeModal(asked, (buttons) => answer(buttons)), () => withWindow(stubs, async () => {
      // 右クリックの Rebase。やめれば何も変わらない
      const node = { kind: 'branch', ref: { name: `refs/heads/${name('onto')}` } };
      await vscode.commands.executeCommand('amonhen.nav.rebase', node);
      const first = asked.at(-1)!;
      assert.equal(first.message, `Rebase ${name('top')} onto ${name('onto')}?`);
      assert.equal(rev(name('top')), before.top);
      if (label === 'daemon') {
        assert.match(first.detail, stays);
        // git 2.38 からは、今回だけ動かすこともできる
        if (first.detail.includes('is off')) {
          assert.deepEqual(first.buttons, ['Rebase', 'Rebase (Move the Stacked Branches Too)']);
        }
        // コンフリクトの見込みは git 2.40 から
        assert.doesNotMatch(first.detail, /Conflicts expected/);
        // 前と後: 今のブランチは載せ直したコミットへ、載せ先の札はそのまま
        const drawn = drawnText(first.drawing);
        assert.ok(drawn.includes(`Now:\n  ${name('two')}  [${name('top')}]\n  ${name('one')}  [${name('mid')}]\n  ${name('onto')}  [${name('onto')}]`), drawn);
        assert.ok(drawn.includes(`After the rebase:\n  ${name('two')}′  [${name('top')}]`), drawn);
      } else {
        assert.equal(first.detail, 'You can undo this.');
        assert.deepEqual(first.buttons, ['Rebase']);
      }

      // 今のブランチでないもの（mid）に onto を落として Rebase。見通しの代わりにコンフリクトの見込みを目安に出す（アプリと同じ）
      const data = new vscode.DataTransfer();
      data.set('application/vnd.code.tree.amonhen.sidebar', new vscode.DataTransferItem(node));
      await withWindow(
        { showQuickPick: async (items: readonly vscode.QuickPickItem[]) => items.find((i) => i.label.includes('Rebase')) },
        () => api.dragAndDrop.handleDrop({ kind: 'branch', ref: { name: `refs/heads/${name('mid')}` } } as never, data),
      );
      const other = asked.at(-1)!;
      assert.equal(other.message, `Rebase ${name('mid')} onto ${name('onto')}?`);
      assert.match(
        other.detail,
        /^(No conflicts expected\. Rebase applies the commits one at a time, so this is only an estimate\.|Can’t check for conflicts ahead \(needs git 2\.38 or newer\)\.)\nYou can undo this\.$/,
      );
      assert.equal(rev(name('mid')), before.mid);

      // 今回だけ積み重ねたブランチも動かして rebase する
      answer = moveStacked('Rebase');
      await vscode.commands.executeCommand('amonhen.nav.rebase', node);
      await until('rebase', () => rev(`${name('top')}~2`) === rev(name('onto')) && rev(name('top')), undefined, lastErrors);
      const moved = asked.at(-1)!.buttons.length > 1;
      assert.equal(moved, label === 'daemon' && asked.at(-1)!.buttons.includes('Rebase (Move the Stacked Branches Too)'));
      assert.equal(rev(name('mid')) === rev(`${name('top')}~1`), moved, moved ? 'mid も動く' : 'mid は残る');
      await vscode.commands.executeCommand('amonhen.undo');
      await until('rebase の Undo', () => rev(name('top')) === before.top && rev(name('mid')) === before.mid, undefined, lastErrors);

      // History の編集（Drop）。mid の先頭のコミットを取り除く
      await showView('amonhen.showHistory');
      const one = rev(`${name('top')}~1`);
      answer = moveStacked('Drop');
      let dropMoved: boolean;
      if (label === 'daemon') {
        // エンジンがあれば編集モードを開き、見通しは編集モードの下に出る。今回だけ積み重ねたブランチも動かせる
        const rows = await openedEditMode(() => vscode.commands.executeCommand('amonhen.history.drop', { oid: one }));
        assert.deepEqual(rows.map((r) => r.action), ['pick', 'drop']);
        const at = posted.length;
        await api.panel()!.history.handle({ type: 'editPreview', key: 1, steps: planSteps(rows) });
        const preview = await waitPosted('editPreview', at, (m) => m.key === 1);
        assert.match(preview.lines.join('\n'), stays);
        dropMoved = preview.stacked?.available === true && !preview.stacked.configured;
        await applyEditMode(rows, dropMoved ? true : undefined);
      } else {
        await vscode.commands.executeCommand('amonhen.history.drop', { oid: one });
        const drop = asked.at(-1)!;
        assert.match(drop.message, /^Drop .*\?$/);
        assert.ok(drop.detail.startsWith('Removes it from the history.'), drop.detail);
        assert.deepEqual(drop.buttons, ['Drop']);
        dropMoved = false;
      }
      await until('drop', () => git('log', '-1', '--format=%s', `${name('top')}~1`).trim() === branchSubject(branch) && rev(name('top')), undefined, lastErrors);
      assert.equal(rev(name('mid')) !== before.mid, dropMoved, dropMoved ? 'mid も動く' : 'mid は残る');
      await vscode.commands.executeCommand('amonhen.undo');
      await until('drop の Undo', () => rev(name('top')) === before.top && rev(name('mid')) === before.mid, undefined, lastErrors);
    }));
  } finally {
    git('switch', '-q', branch);
    git('branch', '-q', '-D', name('onto'), name('top'), name('mid'));
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

/** History の編集モードを開いて（trigger）、届いた行（新しい順）を返す */
async function openedEditMode(trigger: () => PromiseLike<unknown>): Promise<EditRow[]> {
  const at = posted.length;
  await trigger();
  // 開けなければ、拡張が知らせたエラーを添える
  const opened = await until(
    '編集モード',
    () => posted.slice(at).find((m): m is Extract<HostMessage, { type: 'editMode' }> => m.type === 'editMode'),
    undefined,
    lastErrors,
  );
  return opened.rows;
}

/** 編集モードの行を当てて、終わるまで待つ */
async function applyEditMode(rows: readonly EditRow[], updateRefs?: boolean): Promise<void> {
  const at = posted.length;
  // Apply Changes の前の確認（前と後の絵）は、そのまま当てる（受け取ったところで返るので、終わるまで答え方を保つ）
  await withSheets(pressDefault, async () => {
    await api.panel()!.history.handle({ type: 'editApply', steps: planSteps(rows), ...(updateRefs === undefined ? {} : { updateRefs }) });
    assert.ok((await waitPosted('editApplied', at)).ok, '編集モードの Apply');
  });
}

/** ブランチの先頭のコミットの件名 */
function branchSubject(branch: string): string {
  return git('log', '-1', '--format=%s', branch).trim();
}

/**
 * Merge Branches… でいくつものブランチを 1 つのコミットにまとめて merge し、Undo で戻す。最後より前のものが
 * コンフリクトして git が断ったら、勧めに従って 1 つずつ merge し、止まったところで中止して Undo で戻す
 */
async function mergeBranchesFlow(label: string): Promise<void> {
  const repo = api.manager.current!;
  const branch = git('symbolic-ref', '--short', 'HEAD').trim();
  const head = () => git('rev-parse', 'HEAD').trim();
  const name = (b: string) => `mb-${b}-${label}`;
  // a は自分のファイル、x と y は同じファイルの同じ行を変える（後のほうがぶつかる）
  for (const [b, file] of [['a', `mb-a-${label}.txt`], ['x', `mb-${label}.txt`], ['y', `mb-${label}.txt`]] as const) {
    git('switch', '-q', '-c', name(b), branch);
    writeFileSync(join(root, file), `${b}\n`);
    git('add', file);
    git('commit', '-q', '-m', name(b));
  }
  git('switch', '-q', branch);
  await vscode.commands.executeCommand('amonhen.refresh');
  const start = head();
  // 1 つ目の QuickPick（いくつも選ぶ）では order の順に選び、2 つ目（どう merge するか）では choose で選ぶ
  let order: string[] = [];
  let choose: (label: string) => boolean = () => false;
  let first = '';
  const placeHolders: string[] = [];
  const warned: string[] = [];
  const failed: string[] = [];
  const stubs = {
    showQuickPick: async (items: unknown, options?: { canPickMany?: boolean; placeHolder?: string; title?: string }) => {
      const list = (await items) as ({ label: string; ref?: string } & Record<string, unknown>)[];
      if (options?.canPickMany) {
        return order.map((b) => list.find((i) => i.ref === `refs/heads/${b}`)!);
      }
      // 順を決め直すときは first を先に
      if (options?.title?.startsWith('Change the Order')) return list.find((i) => i.label === first);
      // 3 つ目（取り込み方）は git の設定のとおり
      if (list.some((i) => 'mode' in i)) return list.find((i) => i['mode'] === 'git');
      placeHolders.push(options?.placeHolder ?? '');
      return list.find((i) => choose(i.label));
    },
    showInformationMessage: async () => undefined,
    // git が断ったら 1 つずつを選び、コンフリクトしたら中止する
    showWarningMessage: async (message: string, ...rest: unknown[]) => {
      if ((rest[0] as { modal?: boolean } | undefined)?.modal) return 'Merge One by One';
      warned.push(message);
      return 'Abort';
    },
    showErrorMessage: async (message: string) => void failed.push(message),
  };
  try {
    await withWindow(stubs, async () => {
      order = [name('a'), name('x')];
      choose = (l) => l.startsWith('$(git-merge)');
      await vscode.commands.executeCommand('amonhen.mergeBranches');
      await until('merge', () => git('log', '-1', '--format=%s').startsWith(`Merge branches '${name('a')}' and '${name('x')}'`));
      assert.equal(placeHolders.at(-1), `Merge 2 into ${branch} in one commit`);
      await vscode.commands.executeCommand('amonhen.undo');
      await until('merge の Undo', () => head() === start);

      // 順を決め直すと、その順で merge する（アプリのシートでドラッグして並べ替えるのと同じ）
      let reordered = false;
      first = name('x');
      choose = (l) => (reordered ? l.startsWith('$(git-merge)') : (reordered = l.startsWith('$(arrow-swap)')));
      await vscode.commands.executeCommand('amonhen.mergeBranches');
      await until('並べ替えた merge', () => git('log', '-1', '--format=%s').startsWith(`Merge branches '${name('x')}' and '${name('a')}'`));
      await vscode.commands.executeCommand('amonhen.undo');
      await until('並べ替えた merge の Undo', () => head() === start);
      choose = (l) => l.startsWith('$(git-merge)');

      // x の後の y はぶつかる。見込みが分かれば（git 2.38 以降）そう伝える。それでも 1 つにまとめると git は断る
      order = [name('x'), name('y'), name('a')];
      await vscode.commands.executeCommand('amonhen.mergeBranches');
      if (!placeHolders.at(-1)!.startsWith('Merge ')) {
        assert.match(placeHolders.at(-1)!, new RegExp(`${name('y')} conflicts, so git stops`));
      }
      // 1 つずつなら x は merge され、y で止まって中止する。残りの a を知らせる
      await until('1 つずつ', () => warned.some((m) => m.includes(`Not merged yet: ${name('a')}`)));
      await until('中止', async () => (await repo.backend.sequenceInProgress()) === undefined);
      // 止まったときにアプリと同じく開いたマージエディタを閉じる（後のテストに残さない）
      await vscode.window.tabGroups.close(mergeEditorTabs());
      // x は今のブランチの先にあるので、git の既定どおり fast-forward になる
      assert.equal(head(), git('rev-parse', name('x')).trim());
      await vscode.commands.executeCommand('amonhen.undo');
      await until('1 つずつの Undo', () => head() === start);

      // merge が止まっている間に始めた merge は、コンフリクトではなく、何の途中かを言って失敗する
      git('merge', '-q', name('x'));
      assert.throws(() => childProcess.execFileSync('git', ['merge', '-q', name('y')], { cwd: root, stdio: 'ignore' }));
      await vscode.commands.executeCommand('amonhen.refresh');
      const warnings = warned.length;
      order = [name('a')];
      await vscode.commands.executeCommand('amonhen.mergeBranches');
      // 文は daemon ならコアの訳（VSCode の表示言語）、git 実行層なら拡張の英語
      const busy = /merge (is )?in progress/;
      await until('途中なので断る', () => failed.some((m) => busy.test(m)));
      assert.equal(warned.length, warnings, 'コンフリクトとは知らせない');
      assert.equal(await repo.backend.sequenceInProgress(), 'merge');
      git('merge', '--abort');
      git('reset', '-q', '--hard', start);
    });
    assert.deepEqual(
      failed.filter((m) => !/merge (is )?in progress/.test(m)),
      [],
    );
  } finally {
    git('reset', '-q', '--hard', start);
    git('branch', '-q', '-D', name('a'), name('x'), name('y'));
    await vscode.commands.executeCommand('amonhen.refresh');
  }
}

suite('Amon Hen in VSCode', () => {
  suiteSetup(async () => {
    recordSpawns();
    recordErrors();
    api = await ext.activate();
  });

  // 前の試験の git 操作を知って遅れて始まる History の読み直しが、次の試験に入り込まないように、落ち着くまで待つ
  setup(async () => {
    const history = api.panel()?.history;
    if (!history) return;
    for (let i = 0; i < 10; i++) {
      await history.idle();
      const quiet = posted.length;
      await new Promise((r) => setTimeout(r, 700));
      if (!posted.slice(quiet).some((m) => m.type === 'reset' || m.type === 'rows')) return;
    }
  });

  test('activates with the bundled engine and the shared daemon', async () => {
    const repo = await until('リポジトリ', () => api.manager.current);
    assert.equal(repo.root.toLowerCase(), root.toLowerCase());
    // 同梱のエンジンが置き場所に置かれ、current がそれを指す
    const data =
      process.platform === 'win32'
        ? join(process.env['LOCALAPPDATA']!, 'amonhen')
        : join(process.env['XDG_DATA_HOME']!, 'amonhen');
    await until('エンジンの置き場所', () => existsSync(join(data, 'current')));
    const link =
      process.platform === 'win32' ? join(data, 'bin', 'amonhen.exe') : join(process.env['HOME']!, '.local', 'bin', 'amonhen');
    // install は current を書いてから CLI を写す（Windows では写すのに時間がかかる）
    await until(`${link} がある`, () => existsSync(link));
    // エンジンの用意（置いたエンジンを一度起動する。macOS では OS の確認で数十秒かかることがある）が済むと、
    // サイドバーに Reflog が出る。後のテストがこの待ちを負わないよう、ここで待つ
    await until('サイドバーの Reflog', () => api.sidebar.getChildren().some((n) => n.kind === 'view' && n.view === 'reflog'), 50_000);
  });

  test('merges with a merge commit or squashed, and continues a squash that stopped on conflicts', async () => {
    const repo = api.manager.current!;
    const branch = git('symbolic-ref', '--short', 'HEAD').trim();
    const start = git('rev-parse', 'HEAD').trim();
    const parents = () => git('rev-list', '--parents', '-n', '1', 'HEAD').trim().split(' ').length - 1;
    const node = (b: string) => ({ kind: 'branch', ref: { name: `refs/heads/${b}` } });
    // 取り込み方は、メインビューが開いていればシートで（コンフリクトで止まると拡張がメインビューを開く）、なければ Quick Pick で聞く
    const labels: Record<string, string> = { noFastForward: 'Always Create a Merge Commit', squash: 'Squash into One Commit' };
    const merge = (b: string, mode: string) => {
      const panel = api.panel();
      if (panel) answerSheets(panel);
      return withSheets(
        (sheet) => ({ index: 0, choice: sheet.choices?.findIndex((c) => c.label === labels[mode]) ?? -1 }),
        () =>
          withWindow(
            {
              showQuickPick: async (items: readonly (vscode.QuickPickItem & { mode?: string })[]) => items.find((i) => i.mode === mode),
              showInformationMessage: async () => undefined,
              showWarningMessage: async () => undefined,
            },
            async () => vscode.commands.executeCommand('amonhen.nav.merge', node(b)),
          ),
      );
    };
    git('switch', '-q', '-c', 'mm-topic');
    writeFileSync(join(root, 'mm.txt'), 'topic\n');
    git('add', 'mm.txt');
    git('commit', '-q', '-m', 'mm topic');
    git('switch', '-q', branch);
    try {
      await repo.refresh();
      // fast-forward で済んでも merge コミットを作る
      await merge('mm-topic', 'noFastForward');
      await until('--no-ff', () => parents() === 2 && git('rev-parse', 'HEAD').trim(), undefined, lastErrors);
      git('reset', '-q', '--hard', start);
      // squash は 1 つの普通のコミット
      await merge('mm-topic', 'squash');
      await until('squash', () => git('log', '-1', '--format=%s').startsWith('Squashed commit of the following:'), undefined, lastErrors);
      assert.equal(parents(), 1);
      assert.equal(git('rev-parse', 'HEAD~1').trim(), start);
      git('reset', '-q', '--hard', start);

      // ぶつかれば Squash の途中で止まり、解決して Continue するとコミットになる
      writeFileSync(join(root, 'mm.txt'), 'main\n');
      git('add', 'mm.txt');
      git('commit', '-q', '-m', 'mm main');
      const head = git('rev-parse', 'HEAD').trim();
      await repo.refresh();
      await merge('mm-topic', 'squash');
      await until('Squash の途中', async () => (await repo.backend.sequenceInProgress()) === 'squash', undefined, lastErrors);
      await repo.refresh();
      // アプリと同じく、止まったら Working Copy に切り替え、最初のコンフリクトのファイルをマージエディタで開く
      await until('マージエディタ', () => mergeEditorTabs('mm.txt').length > 0, undefined, lastErrors);
      // Abort でやめると、アプリと同じく開いていたマージエディタを閉じる。もう一度 squash して続きを試す
      await vscode.commands.executeCommand('amonhen.abortSequence');
      // 一度だけ CI で閉じずに残った。残ったら、閉じる処理の経過を添える
      await until('Abort でマージエディタを閉じる', () => mergeEditorTabs('mm.txt').length === 0, undefined, () =>
        `${lastErrors()}、閉じる処理: ${api.mergeEditorCloses().join(' / ') || 'なし'}`,
      );
      await repo.refresh();
      await merge('mm-topic', 'squash');
      await until('もう一度 Squash の途中', async () => (await repo.backend.sequenceInProgress()) === 'squash', undefined, lastErrors);
      await until('マージエディタ（2 回目）', () => mergeEditorTabs('mm.txt').length > 0, undefined, lastErrors);
      await vscode.window.tabGroups.close(mergeEditorTabs());
      // エンジンがあれば、アプリの帯と同じく何をどこへしている途中かと、なぜ止まったか（コンフリクト）を言う
      const row = await until('サイドバーの Squash の行', () =>
        api.sidebar.getChildren().map((n) => (n.kind === 'sequence' ? api.sidebar.getTreeItem(n) : undefined)).find((i) => /^Squash/.test(String(i?.label))),
      );
      if (process.env.AMONHEN_E2E_ENGINE && /^Squashing /.test(String(row.label))) {
        assert.match(String(row.description), /conflicts/, String(row.description));
      }
      writeFileSync(join(root, 'mm.txt'), 'both\n');
      git('add', 'mm.txt');
      await withWindow({ showInformationMessage: async () => undefined }, async () => vscode.commands.executeCommand('amonhen.continueSequence'));
      await until('Continue', () => git('rev-parse', 'HEAD~1').trim() === head, undefined, lastErrors);
      assert.equal(await repo.backend.sequenceInProgress(), undefined);
    } finally {
      git('reset', '-q', '--hard', start);
      git('branch', '-q', '-D', 'mm-topic');
      await repo.refresh();
    }
  });

  test('writes the commit-graph when it’s on and the remote branches move', async () => {
    const info = join(git('rev-parse', '--absolute-git-dir').trim(), 'objects', 'info');
    const graph = () => existsSync(join(info, 'commit-graph')) || existsSync(join(info, 'commit-graphs', 'commit-graph-chain'));
    const clear = () => {
      rmSync(join(info, 'commit-graph'), { force: true });
      rmSync(join(info, 'commit-graphs'), { recursive: true, force: true });
    };
    const config = () => vscode.workspace.getConfiguration('amonhen');
    clear();
    // fetch でリモートのブランチが動いた代わりに、リモートのブランチを足す
    const [off, on] = ['refs/remotes/origin/commit-graph-off', 'refs/remotes/origin/commit-graph-on'];
    try {
      // 切ってあれば、リモートのブランチが動いても書かない
      git('update-ref', off, 'HEAD');
      await api.manager.current!.refresh();
      assert.equal(graph(), false, '切ってあれば書かない');
      await config().update('writeCommitGraph', true, vscode.ConfigurationTarget.Global);
      git('update-ref', on, 'HEAD');
      await api.manager.current!.refresh();
      await until('commit-graph', () => graph(), undefined, lastErrors);
    } finally {
      await config().update('writeCommitGraph', false, vscode.ConfigurationTarget.Global);
      for (const ref of [off, on]) git('update-ref', '-d', ref);
      clear();
      await api.manager.current!.refresh();
    }
  });

  test('speeds up status with git’s fsmonitor when it’s on', async function () {
    // git の fsmonitor--daemon は macOS と Windows だけ（Linux・BSD は Watchman で、CI にはない）
    if (process.platform !== 'darwin' && process.platform !== 'win32') this.skip();
    // 起こすのと、止まったままを確かめる待ち（下）を合わせても足りるように
    this.timeout(WAIT * 5);
    const config = () => vscode.workspace.getConfiguration('amonhen');
    const watching = () => {
      try {
        return git('fsmonitor--daemon', 'status').includes('watching');
      } catch {
        return false;
      }
    };
    assert.equal(watching(), false, '切ってあれば常駐しない');
    await config().update('fsmonitor', true, vscode.ConfigurationTarget.Global);
    try {
      // 点けると、status が fsmonitor--daemon を起こす
      await until('fsmonitor--daemon', async () => {
        await vscode.commands.executeCommand('amonhen.refresh');
        return watching();
      });
    } finally {
      await config().update('fsmonitor', false, vscode.ConfigurationTarget.Global);
      // 設定は daemon に後から届く。届く前の status は fsmonitor--daemon を起こし直すので、止めて、読み直しても
      // 起きないところまで待つ（残ると、Windows では一時ディレクトリを掴んだままになり、消せない）。混んだ CI の
      // Windows では stop の 1 回に 40 秒かかったことがあるので、ほかより長く待つ
      await until(
        'fsmonitor--daemon が止まったまま',
        async () => {
          try {
            git('fsmonitor--daemon', 'stop');
          } catch {
            // 起きていなかった
          }
          await vscode.commands.executeCommand('amonhen.refresh');
          await vscode.commands.executeCommand('amonhen.refresh');
          return !watching();
        },
        WAIT * 3,
      );
    }
  });

  test('asks for the user name and password git wants in VSCode, through the daemon', async function () {
    assert.ok(api.askpass(), 'askpass のスクリプト');
    // http を使えない git（CI の最低版は curl なしで作る）では試せない
    if (!readdirSync(git('--exec-path').trim()).some((f) => f.startsWith('git-remote-http'))) this.skip();
    // 認証を求める HTTP のサーバー。答えが届いたかだけ見る（リポジトリはないので、届いた後は 404）
    const seen: string[] = [];
    const server = http.createServer((req, res) => {
      const auth = req.headers.authorization;
      if (auth) seen.push(Buffer.from(auth.replace(/^Basic /, ''), 'base64').toString('utf8'));
      res.writeHead(auth ? 404 : 401, auth ? {} : { 'WWW-Authenticate': 'Basic realm="e2e"' }).end();
    });
    await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()));
    const port = (server.address() as { port: number }).port;
    const asked: vscode.InputBoxOptions[] = [];
    git('remote', 'add', 'e2e-auth', `http://127.0.0.1:${port}/r.git`);
    git('config', 'credential.helper', '');
    try {
      await withWindow(
        {
          showInformationMessage: async (_m: string, ...rest: unknown[]) => (rest.includes('Fetch') ? 'Fetch' : undefined),
          showQuickPick: async (items: readonly (vscode.QuickPickItem & { remote?: string })[]) => items.find((i) => i.remote === 'e2e-auth'),
          showInputBox: async (options: vscode.InputBoxOptions) => {
            asked.push(options);
            return /^Username/.test(options.prompt ?? '') ? 'alice' : 'secret';
          },
          showErrorMessage: async () => undefined,
        },
        async () => vscode.commands.executeCommand('amonhen.fetch'),
      );
      assert.deepEqual(seen, ['alice:secret']);
      assert.deepEqual(
        asked.map((o) => [o.title, o.prompt, o.password]),
        [
          ['Amon Hen', `Username for 'http://127.0.0.1:${port}':`, false],
          ['Amon Hen', `Password for 'http://alice@127.0.0.1:${port}':`, true],
        ],
      );
    } finally {
      git('remote', 'remove', 'e2e-auth');
      git('config', '--unset', 'credential.helper');
      server.close();
    }
  });

  test('shows History, commit details and diffs through the daemon', async () => {
    const mark = posted.length;
    const panel = await showView('amonhen.showHistory');
    // 開いたときの読み直しは、記録を始める前に送り終えていることがある
    await panel.history.reset();
    // Webview は開いた直後に最初の行を頼む。読み直しが HEAD と読み方を決める前に届いても、History は空にならない
    await until('リポジトリ', () => panel.history.repository);
    void panel.history.handle({ type: 'more' });
    const rows = await waitPosted('rows', mark, (m) => m.rows.some((r) => r.subject === 'add crlf.txt'));
    const commit = rows.rows.find((r) => r.subject === 'add crlf.txt')!;
    await panel.history.handle({ type: 'select', oid: commit.oid });
    const { details } = await waitPosted('details', mark, (m) => m.details.oid === commit.oid);
    assert.deepEqual(
      details.files.map((f) => f.path),
      [FILE],
    );
    await panel.history.handle({ type: 'commitDiff', oid: commit.oid, path: FILE });
    const { diff } = await waitPosted('commitDiff', mark, (m) => m.oid === commit.oid);
    assert.deepEqual(
      diff.hunks.flatMap((h) => h.lines).map((l) => [l.kind, l.text]),
      ['one', 'two', 'three', 'four', 'five'].map((t) => ['+', t]),
    );
    // History は共有の daemon が読んでいる
    const status = await until('daemon', () => daemonStatus());
    assert.ok(
      status.repos.some((r) => r.path.toLowerCase() === root.toLowerCase()),
      `daemon が ${root} を開いている: ${JSON.stringify(status.repos.map((r) => r.path))}`,
    );
  });

  test('selects several commits in History: their diff and the actions on them, through the daemon', async () => {
    await historySelectionFlow();
  });

  test('searches History through the daemon, and shows only the matches keeping the selection', async () => {
    const mark = posted.length;
    const panel = await showView('amonhen.showHistory');
    await panel.history.reset();
    await waitPosted('searchable', mark, (m) => m.searchable);
    const total = (await waitPosted('rows', mark, (m) => m.total !== undefined)).total!;
    const query = 'subject:crlf';
    await panel.history.handle({ type: 'search', query, matchingOnly: false, selected: 0 });
    const { state } = await waitPosted('search', mark, (m) => m.state.query === query && !m.state.searching);
    assert.ok(state.rows.length > 0 && !state.error, JSON.stringify(state));
    // 行は飛び飛びに頼める（離れた一致へ移るとき）
    const last = state.rows[state.rows.length - 1]!;
    let at = posted.length;
    await panel.history.handle({ type: 'range', start: last, count: 1 });
    assert.match((await waitPosted('rows', at, (m) => m.start === last)).rows[0]!.subject, /crlf/i);
    // 一致だけの History にしても、選んでいたコミットを選んだまま
    at = posted.length;
    await panel.history.handle({ type: 'search', query, matchingOnly: true, selected: last });
    const switched = await waitPosted('reset', at, (m) => m.select !== undefined);
    assert.equal(switched.select, state.rows.length - 1);
    // 一致だけの行は、切り替えの reset の後から（History の読み直しが間に入っても取り違えない）
    const only = await waitPosted('rows', posted.indexOf(switched), (m) => m.total !== undefined);
    assert.equal(only.total, state.rows.length);
    assert.ok(only.rows.every((r) => /crlf/i.test(r.subject)));
    assert.ok((await waitPosted('search', at, (m) => !m.state.searching)).state.matchingOnly);
    // 検索をやめると、もとの History の同じコミットに戻る
    at = posted.length;
    await panel.history.handle({ type: 'search', query: '', matchingOnly: true, selected: state.rows.length - 1 });
    assert.equal((await waitPosted('reset', at, (m) => m.select !== undefined)).select, last);
    assert.equal((await waitPosted('rows', at, (m) => m.total !== undefined)).total, total);
    // 構文の誤りは件数の欄に出す
    at = posted.length;
    await panel.history.handle({ type: 'search', query: 'after:someday', matchingOnly: false, selected: 0 });
    assert.ok((await waitPosted('search', at, (m) => !m.state.searching)).state.error);
    await panel.history.handle({ type: 'search', query: '', matchingOnly: false, selected: 0 });
  });

  test('searches author emails, committers and whole messages through the daemon', async () => {
    // 作者とコミッターが違い、本文にトレーラーがあるコミット
    const subject = 'search people and body';
    childProcess.execFileSync(
      'git',
      ['commit', '-q', '--allow-empty', '-m', subject, '-m', 'Reported-by: E2E Reporter <reporter@e2e.example>'],
      {
        cwd: root,
        env: {
          ...process.env,
          GIT_AUTHOR_NAME: 'Search Author',
          GIT_AUTHOR_EMAIL: 'search-author@e2e.example',
          GIT_COMMITTER_NAME: 'Search Committer',
          GIT_COMMITTER_EMAIL: 'search-committer@e2e.example',
        },
      },
    );
    await vscode.commands.executeCommand('amonhen.refresh');
    const mark = posted.length;
    const panel = await showView('amonhen.showHistory');
    await panel.history.reset();
    await waitPosted('searchable', mark, (m) => m.searchable);
    await waitPosted('rows', mark, (m) => m.rows.some((r) => r.subject === subject));
    /** query に合う行の件名 */
    const search = async (query: string): Promise<string[]> => {
      const at = posted.length;
      await panel.history.handle({ type: 'search', query, matchingOnly: false, selected: 0 });
      const { state } = await waitPosted('search', at, (m) => m.state.query === query && !m.state.searching);
      assert.ok(!state.error, `${query}: ${state.error}`);
      const subjects: string[] = [];
      for (const row of state.rows) {
        const got = posted.length;
        await panel.history.handle({ type: 'range', start: row, count: 1 });
        subjects.push((await waitPosted('rows', got, (m) => m.start === row)).rows[0]!.subject);
      }
      return subjects;
    };
    try {
      // author: はメールでも合う（ただの語はメールを見ない）
      assert.deepEqual(await search('author:search-author@e2e'), [subject]);
      assert.deepEqual(await search('search-author@e2e'), []);
      assert.deepEqual(await search('committer:"Search Committer"'), [subject]);
      assert.deepEqual(await search('committer:search-committer@e2e'), [subject]);
      // message: は本文も、subject: は件名だけ
      assert.deepEqual(await search('message:"reported-by: e2e reporter"'), [subject]);
      assert.deepEqual(await search('subject:"reported-by: e2e"'), []);
    } finally {
      await panel.history.handle({ type: 'search', query: '', matchingOnly: false, selected: 0 });
    }
  });

  test('keeps the History open when an older reload finishes after a newer one', async () => {
    const panel = await showView('amonhen.showHistory');
    const repo = api.manager.current!;
    const want = repo.want;
    let release = () => {};
    const gate = new Promise<void>((r) => (release = r));
    // 古い読み直しだけ、新しい読み直しが終わるまで止める
    repo.want = async function (this: typeof repo, ...args: Parameters<typeof want>) {
      repo.want = want;
      await gate;
      return want.apply(this, args);
    };
    try {
      const older = panel.history.reset();
      await panel.history.reset();
      release();
      await older;
    } finally {
      repo.want = want;
      release();
    }
    // ほかの読み直し（前の試験の git の変化を知って始まるもの）が途中だと、その History の行は送られない。落ち着くのを待つ
    for (;;) {
      const quiet = posted.length;
      await new Promise((r) => setTimeout(r, 800));
      if (!posted.slice(quiet).some((m) => m.type === 'reset' || m.type === 'rows')) break;
    }
    const at = posted.length;
    // 読み直しが頼むのは最初の行なので、2 行目の答えは、この頼みへの答えだけ
    await panel.history.handle({ type: 'range', start: 1, count: 1 });
    assert.equal((await waitPosted('rows', at, (m) => m.start === 1)).rows.length, 1);
  });

  test('shows the History of several selected refs through the daemon', async () => {
    const branch = git('symbolic-ref', '--short', 'HEAD').trim();
    const start = git('rev-parse', 'HEAD').trim();
    const make = (name: string) => {
      git('switch', '-q', '-c', name, start);
      git('commit', '-q', '--allow-empty', '-m', name);
    };
    make('several-a');
    make('several-b');
    make('several-c');
    git('switch', '-q', branch);
    try {
      await vscode.commands.executeCommand('amonhen.refresh');
      const mark = posted.length;
      const node = (name: string) => ({ ref: { name: `refs/heads/${name}` } });
      await vscode.commands.executeCommand('amonhen.showRefs', node('several-a'), [node('several-a'), node('several-b')]);
      const { scope } = await waitPosted('reset', mark, (m) => m.scope.startsWith('refs:'));
      assert.equal(scope, 'refs:refs/heads/several-a\nrefs/heads/several-b');
      const { rows } = await waitPosted('rows', mark, (m) => m.rows.some((r) => r.subject === 'several-a'));
      const subjects = rows.map((r) => r.subject);
      assert.ok(subjects.includes('several-b'), subjects.join(', '));
      assert.ok(!subjects.includes('several-c'), subjects.join(', '));
    } finally {
      await showView('amonhen.showHistory');
      await vscode.commands.executeCommand('amonhen.showHistory');
      api.panel()?.history.showScope('head');
      git('branch', '-q', '-D', 'several-a', 'several-b', 'several-c');
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });

  test('marks the HEAD of each worktree in History through the daemon', async () => {
    const extra = join(root, '..', `wt-label-${process.pid}`);
    git('worktree', 'add', '-q', '--detach', extra);
    try {
      writeFileSync(join(extra, 'dirty.txt'), 'x\n');
      const mark = posted.length;
      const panel = await showView('amonhen.showHistory');
      await panel.history.reset();
      const { rows } = await waitPosted('rows', mark, (m) => m.rows.some((r) => r.refs.some((l) => l.kind === 'worktree')));
      const labels = rows.flatMap((r) => r.refs).filter((l) => l.kind === 'worktree').map((l) => l.name);
      assert.ok(labels.some((l) => l.startsWith('✎ ')), labels.join(', '));
      assert.ok(labels.includes(`⑂ wt-label-${process.pid} · 1`), labels.join(', '));
    } finally {
      git('worktree', 'remove', '--force', extra);
      await api.panel()?.history.reset();
    }
  });

  test('keeps the order and items chosen for History through the daemon', async () => {
    const panel = await showView('amonhen.showHistory');
    const quickPick = vscode.window.showQuickPick;
    let picks: string[] = [];
    const choose = (label: string) => {
      (vscode.window as { showQuickPick: unknown }).showQuickPick = async (items: vscode.QuickPickItem[]) => {
        picks = items.map((i) => i.label);
        return items.find((i) => i.label.endsWith(label) && i.kind !== vscode.QuickPickItemKind.Separator);
      };
    };
    try {
      choose('Author');
      let at = posted.length;
      await panel.history.handle({ type: 'displayMenu' });
      // 読み直し（git の変化を知って始まるもの）も項目を送るので、変えた答えを待つ
      await waitPosted('historyDisplay', at, (m) => m.hidden.join() === 'author');
      assert.ok(picks.includes('$(check) Date'), picks.join(', '));
      choose('Author');
      at = posted.length;
      await panel.history.handle({ type: 'displayMenu' });
      await waitPosted('historyDisplay', at, (m) => m.hidden.length === 0);
      // 既定は 2 行。One Line per Commit で 1 行にし、戻す
      assert.ok(picks.includes('$(blank) One Line per Commit'), picks.join(', '));
      choose('One Line per Commit');
      at = posted.length;
      await panel.history.handle({ type: 'displayMenu' });
      await waitPosted('historyDisplay', at, (m) => m.oneLine);
      choose('One Line per Commit');
      at = posted.length;
      await panel.history.handle({ type: 'displayMenu' });
      await waitPosted('historyDisplay', at, (m) => !m.oneLine);
      // 並び順を変えると読み直す。読み直しても項目は送り直す
      choose('Topological');
      at = posted.length;
      await panel.history.handle({ type: 'displayMenu' });
      await waitPosted('reset', at);
      await waitPosted('historyDisplay', at);
      choose('Date');
      await panel.history.handle({ type: 'displayMenu' });
    } finally {
      (vscode.window as { showQuickPick: unknown }).showQuickPick = quickPick;
    }
  });

  test('folds what merges brought in, and opens or folds one merge, through the daemon', async () => {
    const panel = await showView('amonhen.showHistory');
    const branch = git('symbolic-ref', '--short', 'HEAD').trim();
    const start = git('rev-parse', 'HEAD').trim();
    const quickPick = vscode.window.showQuickPick;
    // 待ちきれなかったときに、メニューに何が並び、何を選んだかを添える
    const menus: string[] = [];
    const pick = async (label: string) => {
      (vscode.window as { showQuickPick: unknown }).showQuickPick = async (items: vscode.QuickPickItem[]) => {
        const picked = items.find((i) => i.label.endsWith(label));
        menus.push(`[${items.map((i) => i.label).join(' | ')}] → ${picked?.label ?? 'none'}`);
        return picked;
      };
      await panel.history.handle({ type: 'displayMenu' });
    };
    git('switch', '-q', '-c', 'fold-side');
    git('commit', '-q', '--allow-empty', '-m', 'fold side one');
    git('commit', '-q', '--allow-empty', '-m', 'fold side two');
    git('switch', '-q', branch);
    git('merge', '-q', '--no-ff', '-m', 'fold merge', 'fold-side');
    try {
      // git の変化を知ってからの読み直しが遅れて届くことがある（CI）。落ち着いてからの行の数を基準にし、そのあとは
      // 最初に届いた行ではなく、期待する数の行を待つ
      await vscode.commands.executeCommand('amonhen.refresh');
      let at = posted.length;
      await panel.history.reset();
      for (;;) {
        const quiet = posted.length;
        await new Promise((r) => setTimeout(r, 800));
        if (!posted.slice(quiet).some((m) => m.type === 'reset' || m.type === 'rows')) break;
      }
      const open = (posted.slice(at).filter((m): m is Extract<HostMessage, { type: 'rows' }> => m.type === 'rows' && m.total !== undefined).at(-1) ??
        (await waitPosted('rows', at, (m) => m.total !== undefined))).total!;
      assert.ok(posted.slice(at).some((m) => m.type === 'rows' && m.rows.some((r) => r.subject === 'fold merge')), 'merge が History にある');
      at = posted.length;
      await pick('Fold All Merged Commits');
      const folded = await waitPosted('rows', at, (m) => m.total === open - 2);
      const merge = folded.rows.find((r) => r.subject === 'fold merge')!;
      assert.equal(merge.hidden, 2);
      assert.ok(!folded.rows.some((r) => r.subject === 'fold side one'));
      // 1 つだけ開くと、その merge が取り込んだコミットが出て、選んだまま
      at = posted.length;
      await panel.history.handle({ type: 'toggleFold', oid: merge.oid });
      const opened = await waitPosted('rows', at, (m) => m.total === open && m.rows.some((r) => r.oid === merge.oid && r.expanded));
      assert.ok(opened.rows.some((r) => r.subject === 'fold side one'));
      await waitPosted('reveal', at, (m) => opened.rows[m.row]?.oid === merge.oid);
      at = posted.length;
      await pick('Show All Merged Commits');
      await until(
        'merge を畳まない行',
        () => posted.slice(at).find((m) => m.type === 'rows' && m.total === open && !m.rows.some((r) => r.hidden)),
        undefined,
        () => `open ${open}; menus ${menus.join(' / ')}; ${posted.slice(at).map((m) => (m.type === 'rows' ? `rows[${m.start}+${m.rows.length}/${m.total}${m.rows.some((r) => r.hidden) ? ' hidden' : ''}]` : m.type)).join(', ')}`,
      );
      // すべて開いたままでも、1 つだけ畳める。畳み方はリポジトリに覚える（アプリ・TUI と同じファイル）
      at = posted.length;
      await panel.history.handle({ type: 'toggleFold', oid: merge.oid });
      const one = await waitPosted('rows', at, (m) => m.total === open - 2);
      assert.equal(one.rows.find((r) => r.oid === merge.oid)?.hidden, 2);
      const saved = JSON.parse(readFileSync(join(git('rev-parse', '--git-common-dir').trim().replace(/^(?![\\/]|[A-Za-z]:)/, `${root}/`), 'amonhen', 'fold.json'), 'utf8'));
      assert.deepEqual(saved.except, [merge.oid]);
    } finally {
      await pick('Show All Merged Commits').catch(() => undefined);
      (vscode.window as { showQuickPick: unknown }).showQuickPick = quickPick;
      git('reset', '-q', '--hard', start);
      git('branch', '-q', '-D', 'fold-side');
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });

  test('edits several commits at once, across a merge that is kept, through the daemon', async () => {
    await showView('amonhen.showHistory');
    const branch = git('symbolic-ref', '--short', 'HEAD').trim();
    const start = git('rev-parse', 'HEAD').trim();
    const commit = (subject: string) => {
      writeFileSync(join(root, `em-${subject}.txt`), `${subject}\n`);
      git('add', `em-${subject}.txt`);
      git('commit', '-q', '-m', `em ${subject}`);
    };
    commit('a');
    commit('b');
    git('switch', '-q', '-c', 'em-side');
    commit('side');
    git('switch', '-q', branch);
    git('merge', '-q', '--no-ff', '-m', 'em merge', 'em-side');
    commit('c');
    commit('d');
    const subjects = () => git('log', '--first-parent', '-6', '--format=%s').trim().split('\n');
    try {
      await vscode.commands.executeCommand('amonhen.refresh');
      const a = git('rev-parse', 'HEAD~4').trim();
      // a から HEAD まで（merge の行も。merge は作り直すだけで、することは選べない）
      const rows = await openedEditMode(() => vscode.commands.executeCommand('amonhen.history.editFrom', { oid: a }));
      assert.deepEqual(rows.map((r) => r.message.split('\n')[0]), ['em d', 'em c', 'em merge', 'em b', 'em a']);
      assert.deepEqual(rows.map((r) => r.merge === true), [false, false, true, false, false]);
      // b を落とし、d のメッセージを直す（git の --rebase-merges で merge を作り直す）
      const edited: EditRow[] = [
        { ...rows[0]!, action: 'reword', newMessage: 'em d2' },
        rows[1]!,
        rows[2]!,
        { ...rows[3]!, action: 'drop' },
        rows[4]!,
      ];
      await applyEditMode(edited);
      assert.deepEqual(subjects().slice(0, 4), ['em d2', 'em c', 'em merge', 'em a']);
      assert.equal(git('rev-list', '--parents', '-1', 'HEAD~2').trim().split(' ').length, 3, 'merge は merge のまま');
      assert.ok(!existsSync(join(root, 'em-b.txt')));
      assert.ok(existsSync(join(root, 'em-side.txt')));
      // Undo 1 回で全部戻る
      await vscode.commands.executeCommand('amonhen.undo');
      await until('編集の Undo', () => subjects()[0] === 'em d' && existsSync(join(root, 'em-b.txt')) || undefined, undefined, lastErrors);
    } finally {
      git('reset', '-q', '--hard', start);
      git('branch', '-q', '-D', 'em-side');
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });

  test('sends the ancestors of the selected commit through the daemon', async () => {
    const panel = await showView('amonhen.showHistory');
    const start = git('rev-parse', 'HEAD').trim();
    const branch = git('symbolic-ref', '--short', 'HEAD').trim();
    const quickPick = vscode.window.showQuickPick;
    // 祖先を目立たせるを on か off にする（今の印を見て、違うときだけ押す。最初はアプリと同じく on）
    const highlight = async (on: boolean) => {
      (vscode.window as { showQuickPick: unknown }).showQuickPick = async (items: vscode.QuickPickItem[]) => {
        const item = items.find((i) => i.label.endsWith('Highlight Ancestors'));
        return item && item.label.startsWith('$(check)') !== on ? item : undefined;
      };
      await panel.history.handle({ type: 'displayMenu' });
    };
    // 2 つのコミットの時刻を 1 秒ずらす。同じ秒だと、日付順の History で同じ時刻のものの並びが読み方（キャッシュ
    // からか、作り直しか）で入れ替わり、試験が覚えた行の番号と祖先の印の行が合わなくなる
    const now = Math.floor(Date.now() / 1000);
    const commitAt = (seconds: number, message: string) => {
      const date = `@${seconds} +0000`;
      childProcess.execFileSync('git', ['commit', '-q', '--allow-empty', '-m', message], {
        cwd: root,
        env: { ...process.env, GIT_AUTHOR_DATE: date, GIT_COMMITTER_DATE: date },
      });
    };
    git('switch', '-q', '-c', 'lineage-side');
    commitAt(now, 'lineage side');
    const side = git('rev-parse', 'HEAD').trim();
    git('switch', '-q', branch);
    commitAt(now + 1, 'lineage main');
    const tip = git('rev-parse', 'HEAD').trim();
    try {
      await vscode.commands.executeCommand('amonhen.refresh');
      await panel.history.handle({ type: 'scope', scope: 'all' });
      let at = posted.length;
      await panel.history.reset();
      // 祖先の印は行の番号なので、落ち着いた History の行で見る（後から届く読み直しで、並びが変わることがある）
      for (;;) {
        const quiet = posted.length;
        await new Promise((r) => setTimeout(r, 800));
        if (!posted.slice(quiet).some((m) => m.type === 'reset' || m.type === 'rows')) break;
      }
      const shown = posted.slice(at).filter((m): m is Extract<HostMessage, { type: 'rows' }> => m.type === 'rows' && m.total !== undefined);
      const rows = shown.at(-1)?.rows ?? (await waitPosted('rows', at, (m) => m.total !== undefined)).rows;
      assert.ok(rows.some((r) => r.oid === tip) && rows.some((r) => r.oid === side), 'tip と side が History にある');
      const rowOf = (oid: string) => rows.findIndex((r) => r.oid === oid);
      // 一度切ってから入れる（入れたときに祖先を送る）
      await highlight(false);
      at = posted.length;
      await highlight(true);
      await panel.history.handle({ type: 'select', oid: tip });
      // Webview が最初の行を選んだ分が先に届くことがあるので、tip を選んだ答えを待つ
      const isAncestor = (bits: string, oid: string) => {
        const row = rowOf(oid);
        return !!(Buffer.from(bits, 'base64')[row >> 3]! & (1 << (row & 7)));
      };
      const { rows: bits, edges } = await waitPosted('lineage', at, (m) => !!m.rows && isAncestor(m.rows, tip));
      assert.ok(isAncestor(bits!, start));
      // 線ごとに光らせるかも届き、行の線分にはその番号がある
      assert.ok(edges && Buffer.from(edges, 'base64').length > 0);
      assert.ok(rows.every((r) => r.graph.edges?.length === r.graph.segs.length / 5));
      assert.ok(!isAncestor(bits!, side));
      // 切る前に頼んだ分の答えが後から届くことがある。切った答え（null）を待つ
      at = posted.length;
      await highlight(false);
      await waitPosted('lineage', at, (m) => m.rows === null);
      await highlight(true);
    } finally {
      (vscode.window as { showQuickPick: unknown }).showQuickPick = quickPick;
      await panel.history.handle({ type: 'scope', scope: 'head' });
      git('reset', '-q', '--hard', start);
      git('branch', '-q', '-D', 'lineage-side');
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });

  test('sends the density strip of History through the daemon', async () => {
    const panel = await showView('amonhen.showHistory');
    const at = posted.length;
    await panel.history.reset();
    await waitPosted('rows', at, (m) => m.total !== undefined);
    const asked = posted.length;
    await panel.history.handle({ type: 'density', buckets: 4 });
    const { values } = await waitPosted('density', asked);
    const bytes = Buffer.from(values, 'base64');
    const density = new Float32Array(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
    assert.ok(density.length > 0 && density.length % 2 === 0, String(density.length));
    assert.ok([...density].every((v) => v >= 0 && v <= 1), String([...density]));
  });

  test('shows names from the mailmap through the daemon and reloads them when it changes', async () => {
    await mailmapFlow();
  });

  test('compares a branch with its previous version through the daemon', async () => {
    await rangeDiffFlow('daemon');
  });

  test('stages, undoes, discards lines and commits on a CRLF file through the daemon', async () => {
    const mark = spawned.length;
    await workingCopyFlow('daemon');
    // 行の stage は daemon がする（拡張は git の update-index を起動しない）
    assert.deepEqual(
      spawned.slice(mark).filter((s) => s.args.includes('update-index')),
      [],
    );
  });

  test('saves commits as patches and applies them through the daemon', async () => {
    await patchFlow('daemon');
  });

  test('merges several branches in one commit through the daemon', async () => {
    await mergeBranchesFlow('daemon');
  });

  test('previews a rebase and a History edit through the daemon', async () => {
    await rewriteFlow('daemon');
  });

  test('edits History through the daemon', async () => {
    await editFlow('daemon');
  });

  test('shows the shared daemon and this window’s connections, as the app’s Daemon tab does', async () => {
    await daemonFlow();
  });

  test('shows the reflog and resets to a commit through the daemon', async () => {
    await reflogFlow();
  });

  test('marks tags by remote and signature, and pushes, replaces and deletes tags and changes remotes through the daemon', async () => {
    await tagsAndRemotesFlow();
  });

  test('lists worktrees under Working Copy, edits, creates, removes and prunes them through the daemon', async () => {
    await worktreeFlow();
  });

  test('shows a file’s history across a rename through the daemon', async () => {
    await fileHistoryFlow();
  });

  test('blames a file in the working tree and at a commit through the daemon', async () => {
    await blameFlow();
  });

  test('arranges branches with favorites, Inactive and Archived through the daemon', async () => {
    await branchArrangeFlow();
  });

  test('marks signed commits in History and goes to HEAD, a parent and a child through the daemon', async () => {
    await historySignatureFlow();
  });

  test('shows a shallow partial clone in History and fetches more of it through the daemon', async () => {
    await shallowFlow();
  });

  test('adds, changes, updates and removes a submodule through the daemon', async () => {
    await submoduleFlow();
  });

  test('adds, pulls, splits and pushes a subtree through the daemon', async () => {
    await subtreeFlow();
  });

  test('restores a file to the version before a commit through the daemon', async () => {
    await restoreFlow();
  });

  test('stashes only the staged changes, keeping them, or one file through the daemon', async () => {
    await stashOptionsFlow();
  });

  test('locks, unlocks, moves and locates a moved worktree through the daemon', async () => {
    await worktreeMoreFlow();
  });

  test('moves a submodule’s repository data into .git/modules and runs a command in each through the daemon', async () => {
    await submoduleMoreFlow();
  });

  test('forgets one rerere resolution and all of them through the daemon', async () => {
    await rerereForgetFlow();
  });

  test('exports an archive, saves and fetches bundles and clones from one through the daemon', async () => {
    await bundleArchiveFlow();
  });

  test('switches to a new, a recent and a remote branch from Switch Branch', async () => {
    await branchSwitcherFlow();
  });

  test('fetches from all remotes or one, saying which prune', async () => {
    await fetchSheetFlow();
  });

  test('pulls after showing how each way integrates, choosing the upstream when there is none', async () => {
    await pullSheetFlow();
  });

  test('pushes after showing the commits and warnings, and force pushes only over what it showed', async () => {
    await pushSheetFlow();
  });

  test('rebuilds History from scratch through the daemon', async () => {
    await showView('amonhen.showHistory');
    const at = posted.length;
    await vscode.commands.executeCommand('amonhen.rebuildHistory');
    await waitPosted('reset', at);
    const head = git('rev-parse', 'HEAD').trim();
    await waitPosted('rows', at, (m) => m.rows.some((r) => r.oid === head));
  });

  test('colors diffs and Blame with the engine’s syntax highlighting', async () => {
    await syntaxFlow();
  });

  test('ignores whitespace in the Working Copy diff through the daemon', async () => {
    await workingWhitespaceFlow();
  });

  test('shows the Unstaged, Staged or All side of the Working Copy diff through the daemon', async () => {
    await workingSidesFlow();
  });

  test('folds unchanged lines in the Working Copy diff and stages lines of an opened one through the daemon', async () => {
    await workingFoldFlow();
  });

  test('stacks the diffs of several selected files in Working Copy and stages lines of one of them through the daemon', async () => {
    await workingStackFlow();
  });

  test('shows every file of the working tree in Working Copy’s All Files and stages lines of a changed one through the daemon', async () => {
    await workingAllFilesFlow();
  });

  test('opens a commit’s first files, up to Files to open together, in History', async () => {
    await historyFirstOpenFlow();
  });

  test('shows git notes in the details through the daemon', async () => {
    await notesFlow();
  });

  test('runs the app menu’s commands from the Command Palette', async () => {
    await menuCommandsFlow();
  });

  test('copies from the commit details’ right-click', async () => {
    await detailsCopyFlow();
  });

  test('shows the tags on a commit in the details through the daemon', async () => {
    await tagRowsFlow();
  });

  test('opens a changed file at the commit from its header menu', async () => {
    await fileHeaderMenuFlow();
  });

  test('creates an orphan branch, empty or keeping the files, through the daemon', async () => {
    await orphanFlow();
  });

  test('lists ignored files and deletes the ones chosen through the daemon', async () => {
    await deleteIgnoredFlow();
  });

  test('cleans up merged branches and ones whose upstream is gone, with one Undo, through the daemon', async () => {
    await branchCleanupFlow();
  });

  test('marks a branch merged by a pull request and deletes it with one confirmation through the daemon', async () => {
    await pullRequestMarkFlow();
  });

  test('shows stash details, branches from a stash and pops the latest through the daemon', async () => {
    await stashFlow();
  });

  test('asks before Undo and undoes several operations from Undo History', async () => {
    await undoFlow();
  });

  test('shows and writes this repository’s settings through the daemon', async () => {
    await settingsFlow();
  });

  test('keeps the commit message as a draft for each repository, and starts from the template', async () => {
    const panel = await showView('amonhen.showWorkingCopy');
    const wc = panel.workingCopy;
    const reopen = async () => {
      const mark = posted.length;
      wc.setRepository(panel.repository);
      return waitPosted('wcMessage', mark, () => true);
    };
    const template = join(root, '..', `amonhen-template-${process.pid}.txt`);
    writeFileSync(template, '# say why\nfeat: from the template\n\nDetails\n');
    git('config', 'commit.template', template);
    try {
      const fromTemplate = await reopen();
      assert.deepEqual([fromTemplate.summary, fromTemplate.body], ['feat: from the template', 'Details']);
      await wc.handle({ type: 'wcDraft', summary: 'my draft', body: 'my body' });
      const fromDraft = await reopen();
      assert.deepEqual([fromDraft.summary, fromDraft.body], ['my draft', 'my body']);
      // 空にすると下書きを忘れ、テンプレートに戻る
      await wc.handle({ type: 'wcDraft', summary: ' ', body: '' });
      assert.equal((await reopen()).summary, 'feat: from the template');
    } finally {
      git('config', '--unset', 'commit.template');
      rmSync(template, { force: true });
    }
    assert.equal((await reopen()).summary, '');
  });

  test('sends the messages of recent commits to the commit box', async () => {
    const panel = await showView('amonhen.showWorkingCopy');
    const mark = posted.length;
    panel.workingCopy.setRepository(panel.repository);
    const { messages } = await waitPosted('wcRecent', mark, (m) => m.messages.length > 0);
    assert.ok(messages.length <= 30);
    assert.equal(messages[0], git('log', '-1', '--format=%B').trim());
  });

  test('commits and pushes from the commit box', async () => {
    const panel = await showView('amonhen.showWorkingCopy');
    const branch = git('symbolic-ref', '--short', 'HEAD').trim();
    const bare = join(root, '..', `amonhen-push-${process.pid}.git`);
    git('init', '-q', '--bare', bare);
    git('remote', 'add', 'wc-push', bare);
    git('switch', '-q', '-c', 'wc-push-branch');
    git('push', '-q', '-u', 'wc-push', 'wc-push-branch');
    try {
      const file = join(root, 'wc-push.txt');
      writeFileSync(file, 'pushed\n');
      git('add', 'wc-push.txt');
      const mark = posted.length;
      await vscode.commands.executeCommand('amonhen.refresh');
      await waitPosted('wcFiles', mark, (m) => m.files.some((f) => f.group === 'staged' && f.path === 'wc-push.txt'));
      // 終わりの知らせが閉じられるまで待つことがあるので、ここでは待たない
      void panel.workingCopy.handle({ type: 'wcCommit', message: 'pushed from the commit box\n', amend: false, push: true });
      await until('push したコミット', () => {
        const remote = git('ls-remote', bare, 'refs/heads/wc-push-branch').split('\t')[0];
        return remote === git('rev-parse', 'HEAD').trim() && git('log', '-1', '--format=%s').trim() === 'pushed from the commit box';
      });
    } finally {
      git('switch', '-q', branch);
      git('branch', '-q', '-D', 'wc-push-branch');
      git('remote', 'remove', 'wc-push');
      rmSync(bare, { recursive: true, force: true });
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });

  test('shows what the hooks wrote when committing, and why a commit failed', async () => {
    const panel = await showView('amonhen.showWorkingCopy');
    const hooks = git('rev-parse', '--git-path', 'hooks').trim();
    const hook = resolve(root, hooks, 'pre-commit');
    mkdirSync(dirname(hook), { recursive: true });
    const start = git('rev-parse', 'HEAD').trim();
    const stage = async (name: string) => {
      writeFileSync(join(root, name), `${name}\n`);
      git('add', name);
      const mark = posted.length;
      await vscode.commands.executeCommand('amonhen.refresh');
      await waitPosted('wcFiles', mark, (m) => m.files.some((f) => f.group === 'staged' && f.path === name));
    };
    try {
      await stage('hook-ok.txt');
      // 前の試験のファイルが残っていれば、書くだけでは実行できるようにならない
      writeFileSync(hook, '#!/bin/sh\necho said by the hook\n');
      chmodSync(hook, 0o755);
      let at = posted.length;
      await panel.workingCopy.handle({ type: 'wcCommit', message: 'with a hook\n', amend: false });
      const said = await waitPosted('wcCommitOutput', at);
      assert.equal(said.title, 'Committed (hooks output)');
      assert.match(said.text, /said by the hook/);
      await stage('hook-no.txt');
      writeFileSync(hook, '#!/bin/sh\necho refused by the hook\nexit 1\n');
      at = posted.length;
      await panel.workingCopy.handle({ type: 'wcCommit', message: 'stopped by a hook\n', amend: false });
      const failed = await waitPosted('wcCommitOutput', at);
      assert.equal(failed.title, 'Couldn’t Commit');
      assert.match(failed.text, /refused by the hook/);
      assert.ok(!posted.slice(at).some((m) => m.type === 'wcCommitted'));
      // 断られても、コミット中のままにしない
      assert.deepEqual(
        posted.slice(at).flatMap((m) => (m.type === 'wcCommitting' ? [m.committing] : [])),
        [true, false],
      );
    } finally {
      rmSync(hook, { force: true });
      git('reset', '-q', '--hard', start);
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });

  test('counts the changed lines of each file through the daemon', async () => {
    const panel = await showView('amonhen.showWorkingCopy');
    const file = join(root, 'wc-stat.txt');
    writeFileSync(file, 'one\ntwo\n');
    git('add', 'wc-stat.txt');
    git('commit', '-q', '-m', 'wc-stat');
    try {
      writeFileSync(file, 'one\nchanged\nthree\n');
      const mark = posted.length;
      panel.workingCopy.setRepository(panel.repository);
      // コミットの前に読み始めた分が先に届くことがあるので、合うものを待つ
      const stat = (s: FileStat) => s.path === 'wc-stat.txt' && s.added === 2 && s.removed === 1;
      await waitPosted('wcStats', mark, (m) => m.stats.some(stat));
    } finally {
      git('reset', '-q', '--hard', 'HEAD~1');
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });

  test('adds a file to .gitignore, and notes a sparse checkout, through the daemon', async () => {
    const panel = await showView('amonhen.showWorkingCopy');
    const gitignore = join(root, '.gitignore');
    const had = existsSync(gitignore) ? readFileSync(gitignore) : undefined;
    const [major = 0, minor = 0] = (git('version').match(/(\d+)\.(\d+)/) ?? []).slice(1).map(Number);
    const sparseCheckout = major > 2 || (major === 2 && minor >= 25);
    try {
      // 右クリックの 2 つの項目: そのパスと、拡張子のパターン
      await vscode.commands.executeCommand('amonhen.addToGitignore', { path: 'dir/path.ignored-e2e' });
      assert.match(readFileSync(gitignore, 'utf8'), /^dir\/path\.ignored-e2e$/m);
      await vscode.commands.executeCommand('amonhen.addExtensionToGitignore', { path: 'dir/new.ignored-e2e' });
      assert.match(readFileSync(gitignore, 'utf8'), /^\*\.ignored-e2e$/m);
      await vscode.commands.executeCommand('amonhen.addExtensionToGitignore', { path: 'other.ignored-e2e' });
      assert.equal(readFileSync(gitignore, 'utf8').match(/\*\.ignored-e2e/g)?.length, 1);
      let mark = posted.length;
      panel.workingCopy.setRepository(panel.repository);
      assert.equal((await waitPosted('wcSparse', mark)).sparse, null);
      // git sparse-checkout は git 2.25 から
      if (sparseCheckout) {
        git('sparse-checkout', 'set', '--cone', 'e2e-only-folder');
        mark = posted.length;
        panel.workingCopy.setRepository(panel.repository);
        assert.deepEqual((await waitPosted('wcSparse', mark, (m) => m.sparse !== null)).sparse?.folders, ['e2e-only-folder']);
      }
    } finally {
      if (sparseCheckout) git('sparse-checkout', 'disable');
      if (had) writeFileSync(gitignore, had);
      else rmSync(gitignore, { force: true });
      await vscode.commands.executeCommand('amonhen.refresh');
    }
  });

  test('drops the selection of a file whose changes went away before its diff is read', async () => {
    const panel = await showView('amonhen.showWorkingCopy');
    const path = join(root, FILE);
    const before = readFileSync(path);
    writeFileSync(path, Buffer.concat([before, Buffer.from('more\r\n')]));
    let mark = posted.length;
    await vscode.commands.executeCommand('amonhen.refresh');
    await waitPosted('wcFiles', mark, (m) => m.files.some((f) => f.group === 'unstaged' && f.path === FILE));
    // 拡張が知る前に元に戻す。daemon は新しい status を読むので、このファイルの差分を断る
    writeFileSync(path, before);
    mark = posted.length;
    await panel.workingCopy.handle({ type: 'wcSelect', group: 'unstaged', path: FILE });
    await waitPosted('wcDiff', mark, (m) => m.diff === undefined);
    await waitPosted('wcFiles', mark, (m) => !m.files.some((f) => f.path === FILE));
  });

  test('shares one daemon with another window and the CLI', async () => {
    const engine = process.env['AMONHEN_E2E_ENGINE']!;
    const before = await until('daemon', () => daemonStatus());
    // もう 1 つの窓の拡張と同じつなぎ方で、同じリポジトリを開く
    const other = await DaemonClient.open(engine, root);
    try {
      const during = daemonStatus()!;
      assert.equal(during.pid, before.pid, '新しい daemon を起動しない');
      assert.equal(during.connections, before.connections + 1);
      // CLI も同じ daemon を通して読む
      const log = JSON.parse(
        childProcess.execFileSync(engine, ['log', '-C', `daemon:${root}`, '-n', '1', '--no-graph', '--json'], {
          encoding: 'utf8',
        }),
      ) as { id: string }[];
      assert.equal(log[0]!.id, git('rev-parse', 'HEAD').trim());
      assert.equal(daemonStatus()!.pid, before.pid, 'CLI も同じ daemon を使う');
    } finally {
      other.dispose();
    }
  });

  test('does the same on the git execution layer with the daemon off', async () => {
    await vscode.workspace.getConfiguration('amonhen').update('daemon.enabled', false, vscode.ConfigurationTarget.Global);
    const mark = spawned.length;
    await workingCopyFlow('git');
    assert.ok(
      spawned.slice(mark).some((s) => s.args.includes('update-index')),
      '行の stage は拡張が git の update-index でする',
    );
  });

  test('saves commits as patches and applies them on the git execution layer', async () => {
    await patchFlow('git');
  });

  test('merges several branches in one commit on the git execution layer', async () => {
    await mergeBranchesFlow('git');
  });

  test('confirms a rebase and a History edit on the git execution layer', async () => {
    await rewriteFlow('git');
  });

  test('edits History on the git execution layer', async () => {
    await editFlow('git');
  });

  test('has no History search on the git execution layer', async () => {
    const mark = posted.length;
    const panel = await showView('amonhen.showHistory');
    await panel.history.reset();
    await waitPosted('searchable', mark, (m) => !m.searchable);
    const rows = await waitPosted('rows', mark);
    assert.equal(rows.total, undefined);
  });

  test('has no Reflog on the git execution layer', async () => {
    const reflogRow = () => api.sidebar.getChildren().some((n) => n.kind === 'view' && n.view === 'reflog');
    await until('Reflog の行が消える', () => !reflogRow());
  });

  test('shows names from the mailmap on the git execution layer', async () => {
    await mailmapFlow();
  });

  test('compares a branch with its previous version on the git execution layer', async () => {
    await rangeDiffFlow('git');
  });

  test('runs the git chosen in Amon Hen’s settings, and stops when it isn’t there', async () => {
    const repo = api.manager.current!;
    const settings = settingsFile();
    const choose = (git: string) => {
      mkdirSync(dirname(settings), { recursive: true });
      writeFileSync(settings, JSON.stringify({ git }));
    };
    const pathGit =
      process.platform === 'win32'
        ? childProcess.execFileSync('where', ['git'], { encoding: 'utf8' }).split(/\r?\n/)[0]!
        : childProcess.execFileSync('sh', ['-c', 'command -v git'], { encoding: 'utf8' }).trim();
    const missing = join(dirname(settings), 'no-such-git');
    try {
      for (const daemon of [false, true]) {
        await vscode.workspace.getConfiguration('amonhen').update('daemon.enabled', daemon, vscode.ConfigurationTarget.Global);
        const via = daemon ? 'daemon' : 'git';
        // 選んだ git がなければ、ほかの git で動かさずに止まる
        choose(missing);
        await assert.rejects(repo.backend.createBranch(`missing-${via}`, 'HEAD', false), (e: Error) => e.message.includes(missing));
        assert.equal(git('branch', '--list', `missing-${via}`), '');
        // 選び直せば、再起動もつなぎ直しもなく、その git で動く
        choose(pathGit);
        await repo.backend.createBranch(`chosen-${via}`, 'HEAD', false);
        assert.notEqual(git('branch', '--list', `chosen-${via}`), '');
      }
    } finally {
      rmSync(settings, { force: true });
      await vscode.workspace.getConfiguration('amonhen').update('daemon.enabled', false, vscode.ConfigurationTarget.Global);
    }
  });

  test('follows a change to git.path at once, through the daemon too', async () => {
    const repo = api.manager.current!;
    const gitConfig = vscode.workspace.getConfiguration('git');
    const pathGit =
      process.platform === 'win32'
        ? childProcess.execFileSync('where', ['git'], { encoding: 'utf8' }).split(/\r?\n/)[0]!
        : childProcess.execFileSync('sh', ['-c', 'command -v git'], { encoding: 'utf8' }).trim();
    const missing = join(dirname(settingsFile()), 'no-such-git');
    // 設定を変えたあと、拡張が読み直して daemon に送るまでを待つ
    const settle = () => new Promise((resolve) => setTimeout(resolve, 300));
    try {
      for (const daemon of [false, true]) {
        await vscode.workspace.getConfiguration('amonhen').update('daemon.enabled', daemon, vscode.ConfigurationTarget.Global);
        const via = daemon ? 'daemon' : 'git';
        // Amon Hen の設定で選んでいなければ git.path の git。変えれば、開き直さずに次の操作から使う
        await gitConfig.update('path', missing, vscode.ConfigurationTarget.Global);
        await settle();
        await assert.rejects(repo.backend.createBranch(`path-missing-${via}`, 'HEAD', false), (e: Error) => e.message.includes(missing));
        await gitConfig.update('path', pathGit, vscode.ConfigurationTarget.Global);
        await settle();
        await repo.backend.createBranch(`path-chosen-${via}`, 'HEAD', false);
        assert.notEqual(git('branch', '--list', `path-chosen-${via}`), '');
      }
    } finally {
      await gitConfig.update('path', undefined, vscode.ConfigurationTarget.Global);
      await vscode.workspace.getConfiguration('amonhen').update('daemon.enabled', false, vscode.ConfigurationTarget.Global);
    }
  });

  test('tells conflicts without markers and marks them resolved', async () => {
    await conflictsWithoutMarkersFlow();
  });

  test('starts every process without a console window', () => {
    assert.ok(spawned.length > 0);
    const shown = spawned.filter((s) => s.options.windowsHide !== true);
    assert.deepEqual(
      shown.map((s) => s.args.join(' ')),
      [],
      'Windows でコンソールの窓が出る',
    );
  });

  test('stops its git processes when the repositories are closed', async () => {
    api.manager.dispose();
    // daemon は拡張と切り離して起動するので除く。常駐の cat-file が残ると、Windows ではリポジトリを消せない（EPERM）
    const own = spawned.filter((s) => !s.options.detached);
    await until(
      'git の終了',
      () => own.every((s) => s.child.exitCode !== null || s.child.signalCode !== null),
      5_000,
    ).catch(() => {
      const alive = own.filter((s) => s.child.exitCode === null && s.child.signalCode === null);
      assert.fail(`終わっていない: ${alive.map((s) => s.args.join(' ')).join(', ')}`);
    });
  });
});
