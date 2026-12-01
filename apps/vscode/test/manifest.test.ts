import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

type Entry = { command?: string; title?: unknown; submenu?: string; when?: string; group?: string };
const manifest = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as {
  contributes: { commands: Entry[]; menus: Record<string, Entry[]> };
};
const { commands, menus } = manifest.contributes;

// VSCode は題のないコマンドを起動のたびにエラーで知らせる（メニューの項目が紛れ込んだとき）
test('every contributed command has a title', () => {
  const bad = commands.filter((c) => typeof c.title !== 'string' || c.title === '').map((c) => c.command);
  assert.deepEqual(bad, []);
});

test('commands are declared once', () => {
  const seen = new Set<string>();
  const twice = commands.map((c) => c.command ?? '').filter((id) => seen.size === seen.add(id).size);
  assert.deepEqual(twice, []);
});

test('menu items name a declared command', () => {
  const declared = new Set(commands.map((c) => c.command));
  const unknown = Object.entries(menus).flatMap(([menu, items]) =>
    items.filter((i) => i.command !== undefined && !declared.has(i.command)).map((i) => `${menu}: ${i.command}`),
  );
  assert.deepEqual(unknown, []);
});

/** サイドバーの右クリックで、viewItem の行に出るコマンド（when の viewItem の条件だけを見る） */
function sidebarItems(viewItem: string): string[] {
  return (menus['view/item/context'] ?? [])
    .filter((i) => {
      const when = i.when ?? '';
      if (!when.includes('view == amonhen.sidebar')) return false;
      const regex = when.match(/viewItem =~ \/(.+?)\/(?= |$)/)?.[1];
      const equal = when.match(/viewItem == ([\w.;-]+)/)?.[1];
      return regex !== undefined ? new RegExp(regex).test(viewItem) : equal === viewItem;
    })
    .map((i) => i.command ?? '');
}

// アプリのサイドバーの右クリックと同じ項目（SidebarViewController の menu(for:)）
test('the sidebar offers the app’s items on branches, remote branches and tags', () => {
  for (const tag of ['tag', 'tag;push']) {
    const items = sidebarItems(tag);
    assert.ok(items.includes('amonhen.nav.merge'), tag);
    for (const id of ['amonhen.nav.rebase', 'amonhen.newTag', 'amonhen.worktree.new']) assert.ok(!items.includes(id), `${tag}: ${id}`);
  }
  const remote = sidebarItems('remoteBranch');
  assert.ok(remote.includes('amonhen.nav.rebase'));
  for (const id of ['amonhen.newTag', 'amonhen.worktree.new']) assert.ok(!remote.includes(id), id);
  for (const branch of ['branch', 'branch.current', 'branch;ahead']) {
    const items = sidebarItems(branch);
    assert.ok(items.includes('amonhen.newTag'), branch);
    assert.ok(!items.includes('amonhen.worktree.new'), branch);
  }
});

// git が断る・何もしない項目を出さない（アプリの SidebarViewController と同じ）
test('branch and worktree menus offer only what git can do', () => {
  const has = (viewItem: string, id: string) => sidebarItems(viewItem).includes(id);
  // ほかの worktree が checkout しているブランチは消せない・checkout できない。その worktree を開く
  for (const item of ['branch;elsewhere', 'branch;ahead;pinned;elsewhere']) {
    assert.ok(!has(item, 'amonhen.nav.delete'), item);
    assert.ok(!has(item, 'amonhen.nav.checkout'), item);
    assert.ok(has(item, 'amonhen.branch.openWorktree'), item);
    assert.ok(!has(item, 'amonhen.branch.locateWorktree'), item);
  }
  assert.ok(has('branch', 'amonhen.nav.delete'));
  // その worktree のフォルダが消えていれば、開く代わりに移したフォルダを探す
  for (const item of ['branch;elsewhere;prunable', 'remoteBranch;local;elsewhere;prunable']) {
    assert.ok(!has(item, 'amonhen.branch.openWorktree'), item);
    assert.ok(has(item, 'amonhen.branch.locateWorktree'), item);
    assert.ok(!has(item, 'amonhen.nav.delete'), item);
  }
  // 同じ名前のローカルブランチがあるリモートブランチは、追跡するブランチを作らず、そのブランチへ移る
  const moves = ['amonhen.nav.checkoutAsLocal', 'amonhen.nav.checkoutLocal', 'amonhen.branch.openWorktree', 'amonhen.branch.locateWorktree'];
  const offered = (item: string) => moves.filter((id) => has(item, id));
  assert.deepEqual(offered('remoteBranch'), ['amonhen.nav.checkoutAsLocal']);
  assert.deepEqual(offered('remoteBranch;local'), ['amonhen.nav.checkoutLocal']);
  assert.deepEqual(offered('remoteBranch;local;current'), []);
  assert.deepEqual(offered('remoteBranch;local;elsewhere'), ['amonhen.branch.openWorktree']);
  assert.deepEqual(offered('remoteBranch;local;elsewhere;prunable'), ['amonhen.branch.locateWorktree']);
  for (const item of ['remoteBranch;local', 'remoteBranch;local;current']) {
    assert.ok(has(item, 'amonhen.nav.merge'), item);
    assert.ok(has(item, 'amonhen.branch.copyName'), item);
  }
  // ロックした worktree は、外してから消すと題で言う
  assert.ok(has('worktree', 'amonhen.worktree.remove'));
  assert.ok(!has('worktree', 'amonhen.worktree.unlockAndRemove'));
  for (const item of ['worktree;locked', 'worktree;editing;locked']) {
    assert.ok(!has(item, 'amonhen.worktree.remove'), item);
    assert.ok(has(item, 'amonhen.worktree.unlockAndRemove'), item);
  }
  assert.ok(!has('worktree;main;locked', 'amonhen.worktree.unlockAndRemove'));
  // 今編集している worktree には切り替えない
  assert.ok(has('worktree', 'amonhen.worktree.edit'));
  assert.ok(!has('worktree;editing', 'amonhen.worktree.edit'));
});

const when = (menu: string, command: string) => (menus[menu] ?? []).find((i) => i.command === command)?.when ?? '';

// リモートがなければ Publish の先がない（アプリは押せなくし、ブランチの行には出さない）
test('Publish is offered only when there is a remote', () => {
  assert.match(when('view/item/context', 'amonhen.nav.publish'), /amonhen\.hasRemote/);
  assert.match(when('commandPalette', 'amonhen.publish'), /amonhen\.hasRemote/);
});

// アプリと同じく、Continue・Abort は途中の操作があるときだけ、Skip は rebase・cherry-pick・am だけ、Pull・Merge…・
// Rebase…・Apply Patch… は途中の操作がないときだけ
test('commands follow the operation in progress', () => {
  for (const id of ['amonhen.continueSequence', 'amonhen.abortSequence']) {
    assert.match(when('commandPalette', id), /&& amonhen\.sequence(?! =~)/, id);
  }
  assert.match(when('commandPalette', 'amonhen.skipSequence'), /amonhen\.sequence =~ \/\^\(rebase\|cherry-pick\|am\)\$\//);
  for (const id of ['amonhen.pull', 'amonhen.mergeBranches', 'amonhen.rebase', 'amonhen.applyPatch']) {
    assert.match(when('commandPalette', id), /!amonhen\.sequence/, id);
  }
  assert.match(when('explorer/context', 'amonhen.applyPatch'), /!amonhen\.sequence/);
});

// 先に確かめるものは、共有のコマンドの表（crates/commands）と同じく「…」で終わる
test('commands that ask first end with an ellipsis', () => {
  const titles = new Map(commands.map((c) => [c.command, c.title]));
  for (const [id, title] of [
    ['amonhen.fetch', 'Fetch…'],
    ['amonhen.pull', 'Pull…'],
    ['amonhen.push', 'Push…'],
    ['amonhen.forcePush', 'Force Push…'],
    ['amonhen.publish', 'Publish Branch…'],
  ]) {
    assert.equal(titles.get(id), title);
  }
});
