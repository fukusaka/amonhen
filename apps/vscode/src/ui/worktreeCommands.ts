/**
 * worktree の操作（アプリの Working Copy の下の worktree と同じ）。選んだ worktree を書き込む先（今のリポジトリ）に
 * する、新しい worktree を作る、消す、片付ける、フォルダを開く。一覧と作る・消すは共有の daemon のコアで行う
 * （エンジンがなければメニューに出さない）
 */
import { basename, dirname, join } from 'node:path';
import * as vscode from 'vscode';
import { OperationError } from '../failure/kind.ts';
import type { Json } from '../daemon/client.ts';
import { closeDaemonClient, daemonFor } from '../daemon/connection.ts';
import { samePath, worktreeName, type Worktree } from '../git/worktrees.ts';
import type { RepositoryManager } from '../state/manager.ts';
import { shortName } from '../state/operations.ts';
import type { Repository } from '../state/repository.ts';
import { localBranchOf, type Node, type SidebarProvider } from './sidebar.ts';
import { showError } from './stageCommands.ts';

/** コアの命令を実行する。うまくいかなければ投げる */
async function run(repo: Repository, command: Json, title: string): Promise<Json> {
  const client = await daemonFor(repo.root);
  if (!client) throw new Error(`${title} needs the Amon Hen engine (amonhen.daemon.enabled)`);
  const reply = await vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title }, async () =>
    (await client.call({ op: 'run', command })).json,
  );
  if (reply['ok'] !== true) throw new OperationError(String(reply['error'] ?? `${title} failed`), command['op']);
  return reply;
}

/** 新しい worktree の起点: サイドバーのブランチ・タグ、History の行のコミット（data-vscode-context）、なければ HEAD */
function startOf(arg: unknown): { rev: string; label: string } {
  const node = arg as Node | undefined;
  if (node?.kind === 'branch' || node?.kind === 'tag') return { rev: shortName(node.ref.name), label: shortName(node.ref.name) };
  const oid = (arg as { oid?: unknown } | undefined)?.oid;
  if (typeof oid === 'string') return { rev: oid, label: oid.slice(0, 8) };
  return { rev: 'HEAD', label: 'HEAD' };
}

export function registerWorktreeCommands(manager: RepositoryManager, sidebar: SidebarProvider): vscode.Disposable {
  /** worktree の行のもの。Working Copy の行なら、書き込む先の worktree（一覧になければその場所だけ） */
  const worktreeOf = (arg: unknown): Worktree | undefined => {
    const node = arg as Node | undefined;
    if (node?.kind === 'worktree') return node.worktree;
    const repo = manager.current;
    if (node?.kind !== 'view' || node.view !== 'workingCopy' || !repo) return undefined;
    return (
      sidebar.worktrees.worktrees.find((w) => samePath(w.path, repo.root)) ?? {
        path: repo.root,
        head: null,
        branch: null,
        detached: false,
        bare: false,
        locked: null,
        prunable: null,
        main: true,
      }
    );
  };
  /** worktree を書き込む先にする（Working Copy・History・操作がその worktree のものになる） */
  const edit = async (path: string): Promise<void> => {
    const repo = await manager.openPath(path);
    if (!repo) throw new Error(`Can’t open the worktree ${path}`);
    manager.select(repo);
    vscode.window.setStatusBarMessage(`$(edit) Editing the worktree ${basename(path)}`, 5000);
  };
  /** ブランチの行（リモートブランチなら同じ名前のローカルブランチ）を checkout している、書き込む先以外の worktree */
  const elsewhere = (node?: Node): Worktree | undefined => {
    const repo = manager.current;
    if (!repo || node?.kind !== 'branch') return undefined;
    const local = localBranchOf(node, repo.current.branches);
    return local && sidebar.worktrees.checkedOutElsewhere(shortName(local.name), repo.root);
  };
  /** worktree を消す。ロックしてあれば、その理由と、外してから消すことを確かめる */
  const remove = async (w: Worktree, repo: Repository): Promise<void> => {
    if (w.main) return;
    // 消すと戻せないので、覚えている数ではなく、今の数を数えて確かめる
    const changes = await sidebar.worktrees.freshChanges(w);
    const lock =
      w.locked === null
        ? ''
        : `${w.locked ? `This worktree is locked: “${w.locked}”.` : 'This worktree is locked.'} Removing it unlocks it first. `;
    const button = w.locked !== null ? 'Unlock and Remove' : 'Remove Worktree';
    const answer = await vscode.window.showWarningMessage(
      `Remove the worktree “${worktreeName(w)}”?`,
      {
        modal: true,
        detail:
          lock +
          (changes > 0
            ? `${w.path} has uncommitted changes in ${changes} files. They are lost with the folder. The branch stays. This can’t be undone.`
            : `Removes the folder ${w.path}. The branch stays.`),
      },
      button,
    );
    if (answer !== button) return;
    // 書き込む先を消すなら、先にメインの作業ツリー（なければほかのリポジトリ）に戻る
    let from = repo;
    if (samePath(w.path, repo.root)) {
      const main = sidebar.worktrees.worktrees.find((m) => m.main);
      const back = (main && (await manager.openPath(main.path))) ?? manager.repositories.find((r) => r !== repo);
      if (!back) throw new Error('Open another worktree before removing this one');
      manager.select(back);
      from = back;
    }
    // 開いていれば閉じる（git の常駐の cat-file と daemon へのつながり。Windows では、使っているフォルダーを消せない）
    const opened = manager.repositories.find((r) => samePath(r.root, w.path));
    await manager.forget(w.path);
    if (opened) closeDaemonClient(opened.root);
    await run(from, { op: 'worktreeRemove', path: w.path, force: changes > 0 || w.locked !== null }, `Remove worktree ${worktreeName(w)}`);
    await sidebar.worktrees.reload();
  };
  const command = (id: string, fn: (w: Worktree, repo: Repository) => Promise<void> | void) =>
    vscode.commands.registerCommand(id, async (arg?: unknown) => {
      const w = worktreeOf(arg);
      const repo = manager.current;
      if (!w || !repo) return;
      try {
        await fn(w, repo);
      } catch (err) {
        showError(err);
      }
    });

  return vscode.Disposable.from(
    // ほかの worktree が checkout しているブランチは、ここでは checkout できない（git が断る）。その worktree を開く。
    // リモートブランチの行なら、同じ名前のローカルブランチの worktree
    vscode.commands.registerCommand('amonhen.branch.openWorktree', async (node?: Node) => {
      const other = elsewhere(node);
      if (other && other.prunable === null) await edit(other.path).catch(showError);
    }),
    // その worktree のフォルダが消えていれば開けない。移したフォルダを探す（worktree の行の Locate Moved Folder…）
    vscode.commands.registerCommand('amonhen.branch.locateWorktree', async (node?: Node) => {
      const other = elsewhere(node);
      if (other) await vscode.commands.executeCommand('amonhen.worktree.repair', { kind: 'worktree', worktree: other });
    }),
    command('amonhen.worktree.edit', (w) => edit(w.path)),
    command('amonhen.worktree.openInNewWindow', async (w) => {
      await vscode.commands.executeCommand('vscode.openFolder', vscode.Uri.file(w.path), { forceNewWindow: true });
    }),
    command('amonhen.worktree.reveal', async (w) => {
      await vscode.commands.executeCommand('revealFileInOS', vscode.Uri.file(w.path));
    }),
    command('amonhen.worktree.openInTerminal', (w) => {
      vscode.window.createTerminal({ name: worktreeName(w), cwd: w.path }).show();
    }),
    command('amonhen.worktree.copyPath', async (w) => {
      await vscode.env.clipboard.writeText(w.path);
      vscode.window.setStatusBarMessage(`$(copy) ${w.path}`, 3000);
    }),
    // 変更が残っていれば、それも捨てると確かめてから --force（ロックしたものも）。ブランチは残る
    command('amonhen.worktree.remove', (w, repo) => remove(w, repo)),
    // ロックしたものは題を変える（ロックは消されないための印。外して消すことをはっきりさせる）
    command('amonhen.worktree.unlockAndRemove', (w, repo) => remove(w, repo)),
    // ロックすると、git は prune・remove・move で消さない（理由は書いても書かなくてもよい）
    command('amonhen.worktree.lock', async (w, repo) => {
      const reason = await vscode.window.showInputBox({
        title: `Lock ${worktreeName(w)}`,
        prompt: 'Reason (optional). A locked worktree isn’t pruned, removed or moved',
      });
      if (reason === undefined) return;
      await run(repo, { op: 'worktreeLock', path: w.path, reason: reason.trim() || null }, `Lock ${worktreeName(w)}`);
      await sidebar.worktrees.reload();
    }),
    command('amonhen.worktree.unlock', async (w, repo) => {
      await run(repo, { op: 'worktreeUnlock', path: w.path }, `Unlock ${worktreeName(w)}`);
      await sidebar.worktrees.reload();
    }),
    // フォルダを移す（git worktree move）。開いていれば閉じてから（Windows では、使っているフォルダーを移せない）
    command('amonhen.worktree.move', async (w, repo) => {
      const to = (
        await vscode.window.showInputBox({
          title: `Move ${worktreeName(w)}`,
          prompt: 'New folder',
          value: w.path,
          validateInput: (v) => (!v.trim() ? 'Enter a folder' : samePath(v.trim(), w.path) ? 'Choose another folder' : undefined),
        })
      )?.trim();
      if (!to) return;
      const opened = manager.repositories.find((r) => samePath(r.root, w.path));
      await manager.forget(w.path);
      if (opened) closeDaemonClient(opened.root);
      await run(repo, { op: 'worktreeMove', path: w.path, to }, `Move ${worktreeName(w)}`);
      await sidebar.worktrees.reload();
    }),
    // 手で移した worktree の、今の場所を教える（git worktree repair、git 2.29 から）
    command('amonhen.worktree.repair', async (w, repo) => {
      const picked = await vscode.window.showOpenDialog({
        title: `Where is ${worktreeName(w)} now?`,
        canSelectFiles: false,
        canSelectFolders: true,
        openLabel: 'Locate',
        defaultUri: vscode.Uri.file(dirname(w.path)),
      });
      if (!picked?.[0]) return;
      await run(repo, { op: 'worktreeRepair', paths: [picked[0].fsPath] }, `Locate ${worktreeName(w)}`);
      await sidebar.worktrees.reload();
    }),
    vscode.commands.registerCommand('amonhen.worktree.prune', async () => {
      const repo = manager.current;
      if (!repo) return;
      try {
        await run(repo, { op: 'worktreePrune' }, 'Prune worktrees');
        await sidebar.worktrees.reload();
      } catch (err) {
        showError(err);
      }
    }),
    // ブランチを作り、それを checkout した worktree を作って、書き込む先にする（アプリの New Worktree…）。サイドバーの
    // ローカルブランチ（どこにも checkout していないもの）からなら、ブランチを作らずにそれをそのまま checkout する
    vscode.commands.registerCommand('amonhen.worktree.new', async (arg?: unknown) => {
      const repo = manager.current;
      if (!repo) return;
      const start = startOf(arg);
      const node = arg as Node | undefined;
      const existing = node?.kind === 'branch' && node.remote === undefined && !node.ref.isHead ? shortName(node.ref.name) : undefined;
      try {
        const branches = new Set((repo.current.branches ?? []).map((b) => shortName(b.name)));
        const name =
          existing ??
          (
            await vscode.window.showInputBox({
              title: 'New Worktree',
              prompt: `Creates a branch from ${start.label} and checks it out in a new folder.`,
              placeHolder: 'Branch name',
              validateInput: (v) => (!v.trim() ? 'Enter a branch name' : branches.has(v.trim()) ? `${v.trim()} already exists` : undefined),
            })
          )?.trim();
        if (!name) return;
        // フォルダの既定は、メインの作業ツリーの隣の「<名前>-<ブランチ>」（git の worktree でよくある置き方）
        const main = sidebar.worktrees.worktrees.find((w) => w.main)?.path ?? repo.root;
        const suggested = join(dirname(main), `${basename(main)}-${name.replaceAll('/', '-')}`);
        const folder = (
          await vscode.window.showInputBox({
            title: `New Worktree ${name}`,
            prompt: existing ? `Checks out ${existing} in a new folder.` : 'Folder',
            value: suggested,
            validateInput: (v) => (v.trim() ? undefined : 'Enter a folder'),
          })
        )?.trim();
        if (!folder) return;
        const add: Json = existing
          ? { op: 'worktreeAdd', path: folder, start: existing }
          : { op: 'worktreeAdd', path: folder, newBranch: name, start: start.rev };
        await run(repo, add, `New worktree ${name}`);
        await sidebar.worktrees.reload();
        await edit(folder);
      } catch (err) {
        showError(err);
      } finally {
        await repo.refresh();
      }
    }),
  );
}
