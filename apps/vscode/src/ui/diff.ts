import { isAbsolute, join, relative } from 'node:path';
import * as vscode from 'vscode';
import type { Sequence } from '../git/backend.ts';
import { conflictSides } from '../git/status.ts';
import type { Change } from '../state/changes.ts';
import { gitUri } from './uri.ts';

/** コンフリクトしたファイルを開く。マージエディタで開けなければ、ファイルをそのまま開く */
export async function openConflict(root: string, change: Change, sequence?: Sequence): Promise<void> {
  if (!(await openMergeEditor(root, change, sequence))) {
    // 片側が削除されたコンフリクトなど。Take Current File・Take Incoming File で解決する
    await vscode.commands.executeCommand('vscode.open', vscode.Uri.file(join(root, change.path)));
  }
}

/**
 * 標準の 3-way マージエディタで開く。base・current・incoming は index の stage 1・2・3。
 * マージエディタを開く公開 API は無いので、組み込みの Git 拡張と同じ内部コマンドを使う。
 * 開けなかったら false
 */
async function openMergeEditor(root: string, change: Change, sequence: Sequence | undefined): Promise<boolean> {
  const sides = conflictSides(change.conflict ?? 'UU');
  if (!sides.current || !sides.incoming) {
    return false;
  }
  // rebase では HEAD が rebase 先で、取り込む側が自分のコミットになる
  const [current, incoming] =
    sequence === 'rebase'
      ? ['Rebasing onto (HEAD)', 'Commit being applied']
      : ['Current branch (HEAD)', `Incoming (${sequence ?? 'merge'})`];
  try {
    await vscode.commands.executeCommand('_open.mergeEditor', {
      base: sides.base ? gitUri(root, change.path, 'rev', ':1') : gitUri(root, change.path, 'empty'),
      input1: { uri: gitUri(root, change.path, 'rev', ':2'), title: 'Current', description: current },
      input2: { uri: gitUri(root, change.path, 'rev', ':3'), title: 'Incoming', description: incoming },
      output: vscode.Uri.file(join(root, change.path)),
    });
    return true;
  } catch {
    return false;
  }
}

/**
 * root の中のファイルを開いているマージエディタを閉じる（途中の操作をやめたあと。アプリも Abort でマージエディタを
 * 閉じる）。保存していない Result は、保存せずにやめた後の中身へ戻してから閉じる（古い Result で上書きしない・保存を聞かない）。
 * `note` には経過を 1 行ずつ渡す（閉じずに残った件を後から調べるため。CI で一度だけ残ったことがある）
 */
export async function closeMergeEditors(root: string, note: (line: string) => void = () => {}): Promise<void> {
  // root と fsPath は大文字小文字（Windows のドライブ名など）や区切りが違うことがあるので、同じ形にしてから比べる
  const base = vscode.Uri.file(root).fsPath;
  const fold = (p: string) => (process.platform === 'win32' || process.platform === 'darwin' ? p.toLowerCase() : p);
  const inside = (uri: vscode.Uri) => {
    if (uri.scheme !== 'file') return false;
    const rel = relative(fold(base), fold(uri.fsPath));
    return rel !== '' && !rel.startsWith('..') && !isAbsolute(rel);
  };
  // TabInputTextMerge（base・input1・input2・result を持つ）の Result
  const resultOf = (t: vscode.Tab) => {
    const input = t.input as { result?: vscode.Uri; input1?: vscode.Uri } | undefined;
    return input?.result && input.input1 ? input.result : undefined;
  };
  const results = new Set(
    vscode.window.tabGroups.all
      .flatMap((g) => g.tabs)
      .map(resultOf)
      .filter((uri) => uri !== undefined && inside(uri))
      .map((uri) => uri!.toString()),
  );
  if (results.size === 0) return;
  const start = Date.now();
  const say = (what: string) => note(`+${Date.now() - start}ms ${what}: ${open().map((t) => (dirty(t) ? 'dirty' : 'clean')).join(',') || 'none'}`);
  // やめた時に開いていたマージエディタ（タブは閉じると無効になるので、毎回探し直す）
  const open = () => vscode.window.tabGroups.all.flatMap((g) => g.tabs).filter((t) => results.has(resultOf(t)?.toString() ?? ''));
  const dirty = (t: vscode.Tab) => vscode.workspace.textDocuments.some((d) => d.isDirty && d.uri.toString() === resultOf(t)?.toString());
  const revert = async (list: readonly vscode.Tab[]) => {
    for (const uri of new Set(list.map((t) => resultOf(t)!.toString()))) {
      await Promise.resolve(vscode.commands.executeCommand('workbench.action.files.revert', vscode.Uri.parse(uri))).catch(() => undefined);
    }
  };
  // マージエディタは、タブを出した後で差分を計算し、それから Result に最初の中身を入れる（そこで保存していない扱いに
  // なる）。その前に戻しても、後から入る中身で保存していない扱いに戻り、閉じると保存を聞かれて止まる。開いた直後に
  // やめたとき（遅い機械ではよくある）は、まず中身が入るのを待つ。入らないこともあるので、待つのは少しの間だけ
  say('found');
  await settled(() => open().every(dirty), 2000);
  say('ready');
  // 保存せずにファイルの中身（やめた後のもの）へ戻し、戻ったのを確かめてから閉じる。戻らない（やめた直後でファイルが
  // まだ読めない、やめてファイルが消えた）ものは、閉じると保存を聞かれて止まるので、戻るまで繰り返し、時間内に戻らな
  // ければ開いたままにする
  const deadline = Date.now() + 5000;
  for (;;) {
    await revert(open().filter(dirty));
    await settled(() => !open().some(dirty), 1000);
    say('reverted');
    const clean = open().filter((t) => !dirty(t));
    if (clean.length > 0) note(`close ${clean.length}: ${await vscode.window.tabGroups.close(clean, true)}`);
    if (open().length === 0) return say('done');
    if (Date.now() > deadline) return say('left open');
    await new Promise((r) => setTimeout(r, 100));
  }
}

/** `done` が真になるまで（文書の変化・タブの変化のたびに確かめる）、または `ms` たつまで待つ */
function settled(done: () => boolean, ms: number): Promise<void> {
  if (done()) return Promise.resolve();
  return new Promise((resolve) => {
    const check = () => done() && finish();
    const subs = [vscode.workspace.onDidChangeTextDocument(check), vscode.window.tabGroups.onDidChangeTabs(check)];
    const timer = setTimeout(() => finish(), ms);
    function finish() {
      clearTimeout(timer);
      for (const s of subs) s.dispose();
      resolve();
    }
  });
}
