import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

type Entry = { command?: string; title?: unknown; submenu?: string; when?: string; group?: string };
const manifest = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as {
  contributes: { commands: Entry[]; menus: Record<string, Entry[]>; submenus: { id: string; label: string }[] };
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

const when = (menu: string, command: string) => (menus[menu] ?? []).find((i) => i.command === command)?.when ?? '';

/** when の viewItem の条件に viewItem が合うか（条件がなければ合う） */
function matchesViewItem(when: string, viewItem: string): boolean {
  const regex = when.match(/viewItem =~ \/(.+?)\/(?= |$)/)?.[1];
  const equal = when.match(/viewItem == ([\w.;-]+)/)?.[1];
  if (regex !== undefined) return new RegExp(regex).test(viewItem);
  return equal === undefined || equal === viewItem;
}

/**
 * サイドバーの右クリックで、viewItem の行に出るもの（when の viewItem の条件だけを見る）。サブメニューは中の項目に
 * 開き、group は親の group と中の group をつないだもの（並びを比べるため）
 */
function sidebarEntries(viewItem: string, multi?: boolean): { id: string; group: string }[] {
  const shown = (i: Entry) => {
    const when = i.when ?? '';
    if (multi !== undefined && /(^|[^!])listMultiSelection/.test(when) !== multi && /listMultiSelection/.test(when)) return false;
    return matchesViewItem(when, viewItem);
  };
  return (menus['view/item/context'] ?? [])
    .filter((i) => (i.when ?? '').includes('view == amonhen.sidebar') && shown(i))
    .flatMap((i) =>
      i.submenu !== undefined
        ? (menus[i.submenu] ?? []).filter(shown).map((c) => ({ id: c.command ?? '', group: `${i.group} ${c.group}` }))
        : [{ id: i.command ?? '', group: i.group ?? '' }],
    );
}

function sidebarItems(viewItem: string, multi?: boolean): string[] {
  return sidebarEntries(viewItem, multi).map((e) => e.id);
}

/** 右クリックのメニューでの並び（VSCode と同じく group の名前の順、同じ group の中は @ の数の順） */
function menuOrder(viewItem: string, multi?: boolean): string[] {
  const key = (group: string): [string, number][] =>
    group.split(' ').map((g) => {
      const [name = '', order = '0'] = g.split('@');
      return [name, Number(order)];
    });
  return sidebarEntries(viewItem, multi)
    .filter((e) => !e.group.startsWith('inline'))
    .map((e, i) => ({ ...e, i }))
    .sort((a, b) => {
      const [ka, kb] = [key(a.group), key(b.group)];
      for (let n = 0; n < Math.max(ka.length, kb.length); n++) {
        const x: [string, number] = ka[n] ?? ['', 0];
        const y: [string, number] = kb[n] ?? ['', 0];
        if (x[0] !== y[0]) return x[0] < y[0] ? -1 : 1;
        if (x[1] !== y[1]) return x[1] - y[1];
      }
      return a.i - b.i;
    })
    .map((e) => e.id);
}

/** ids が order の中でこの順に並ぶ */
function assertInOrder(order: string[], ids: string[], label: string): void {
  const at = ids.map((id) => order.indexOf(id));
  assert.ok(at.every((n) => n >= 0), `${label}: missing ${ids.filter((_, i) => at[i]! < 0).join(', ')}`);
  assert.deepEqual([...at].sort((x, y) => x - y), at, `${label}: ${order.join(', ')}`);
}

// アプリのサイドバーの右クリックと同じ項目（SidebarViewController の menuNeedsUpdate）
test('the sidebar offers the app’s items on branches, remote branches and tags', () => {
  for (const tag of ['tag', 'tag;push']) {
    const items = sidebarItems(tag);
    for (const id of ['amonhen.nav.checkout', 'amonhen.nav.merge', 'amonhen.nav.rebase', 'amonhen.nav.reset', 'amonhen.worktree.new']) {
      assert.ok(items.includes(id), `${tag}: ${id}`);
    }
    for (const id of ['amonhen.newTag', 'amonhen.nav.pull', 'amonhen.setUpstream', 'amonhen.nav.mergeCurrentInto']) {
      assert.ok(!items.includes(id), `${tag}: ${id}`);
    }
  }
  const remote = sidebarItems('remoteBranch');
  for (const id of ['amonhen.nav.rebase', 'amonhen.nav.reset', 'amonhen.newTag', 'amonhen.worktree.new', 'amonhen.nav.deleteFromRemote']) {
    assert.ok(remote.includes(id), id);
  }
  for (const id of ['amonhen.nav.delete', 'amonhen.nav.pull', 'amonhen.setUpstream', 'amonhen.nav.mergeCurrentInto']) {
    assert.ok(!remote.includes(id), id);
  }
  for (const branch of ['branch', 'branch.current', 'branch;ahead']) {
    const items = sidebarItems(branch);
    for (const id of ['amonhen.newBranch', 'amonhen.newTag', 'amonhen.setUpstream', 'amonhen.exportArchive', 'amonhen.saveBundle']) {
      assert.ok(items.includes(id), `${branch}: ${id}`);
    }
    assert.ok(!items.includes('amonhen.nav.deleteFromRemote'), branch);
  }
  // 今のブランチには、今のブランチを書き換える項目も、ほかの worktree も出さない
  const current = sidebarItems('branch.current;ahead');
  for (const id of ['amonhen.nav.merge', 'amonhen.nav.rebase', 'amonhen.nav.reset', 'amonhen.nav.mergeCurrentInto', 'amonhen.worktree.new']) {
    assert.ok(!current.includes(id), id);
  }
  // checkout していないローカルブランチは、そのまま新しい worktree に
  assert.ok(sidebarItems('branch').includes('amonhen.worktree.new'));
  assert.ok(!sidebarItems('branch;elsewhere').includes('amonhen.worktree.new'));
});

// アプリと同じ並び: コピー・移る・今のブランチに・書き換える・上流と・新規・書き出す・管理・消す
test('ref menus follow the app’s order', () => {
  assertInOrder(
    menuOrder('branch;ahead;behind', false),
    [
      'amonhen.branch.copyName',
      'amonhen.nav.checkout',
      'amonhen.nav.merge',
      'amonhen.nav.rebase',
      'amonhen.nav.reset',
      'amonhen.nav.mergeCurrentInto',
      'amonhen.nav.rebaseOntoCurrent',
      'amonhen.nav.pull',
      'amonhen.nav.push',
      'amonhen.setUpstream',
      'amonhen.newBranch',
      'amonhen.newTag',
      'amonhen.worktree.new',
      'amonhen.exportArchive',
      'amonhen.saveBundle',
      'amonhen.compareWithPrevious',
      'amonhen.renameBranch',
      'amonhen.nav.delete',
    ],
    'branch',
  );
  assertInOrder(
    menuOrder('remoteBranch', false),
    [
      'amonhen.branch.copyName',
      'amonhen.nav.checkoutAsLocal',
      'amonhen.nav.merge',
      'amonhen.nav.reset',
      'amonhen.newBranch',
      'amonhen.exportArchive',
      'amonhen.nav.deleteFromRemote',
    ],
    'remoteBranch',
  );
  assertInOrder(
    menuOrder('tag;push;onRemote', false),
    [
      'amonhen.tag.copyName',
      'amonhen.nav.checkout',
      'amonhen.nav.merge',
      'amonhen.nav.reset',
      'amonhen.newBranch',
      'amonhen.worktree.new',
      'amonhen.exportArchive',
      'amonhen.tag.push',
      'amonhen.tag.delete',
      'amonhen.tag.deleteFromRemote',
    ],
    'tag',
  );
  // Delete はいつも最後
  for (const item of ['branch', 'branch;pinned;archived']) assert.equal(menuOrder(item, false).at(-1), 'amonhen.nav.delete', item);
  assert.equal(menuOrder('remoteBranch', false).at(-1), 'amonhen.nav.deleteFromRemote');
});

// 見出しは出せないので、群の区切りとサブメニュー（Rewrite・New・Export）で分ける
test('ref menus use submenus for Rewrite, New and Export', () => {
  const labels = new Map(manifest.contributes.submenus.map((s) => [s.id, s.label]));
  assert.equal(labels.get('amonhen.sidebar.rewrite'), 'Rewrite This Branch');
  assert.equal(labels.get('amonhen.sidebar.new'), 'New');
  assert.equal(labels.get('amonhen.sidebar.export'), 'Export');
  const top = (menus['view/item/context'] ?? []).map((i) => i.command);
  for (const id of ['amonhen.nav.mergeCurrentInto', 'amonhen.nav.rebaseOntoCurrent', 'amonhen.exportArchive', 'amonhen.saveBundle']) {
    assert.ok(!top.includes(id), id);
  }
  // Rewrite This Branch は、今のブランチでなく、ほかの worktree が checkout していないローカルブランチだけ
  const rewrite = (item: string) => sidebarItems(item).includes('amonhen.nav.mergeCurrentInto');
  assert.ok(rewrite('branch'));
  assert.ok(rewrite('branch;ahead;pinned'));
  for (const item of ['branch.current', 'branch;elsewhere', 'remoteBranch', 'tag']) assert.ok(!rewrite(item), item);
});

// 上流と: Pull は後ろにあるとき、Push は先にあるとき、Publish は上流がないとき、Set Upstream はいつも
test('upstream items follow the branch’s state', () => {
  const has = (viewItem: string, id: string) => sidebarItems(viewItem, false).includes(id);
  for (const item of ['branch;behind', 'branch.current;behind', 'branch;ahead;behind;pinned']) assert.ok(has(item, 'amonhen.nav.pull'), item);
  for (const item of ['branch', 'branch;ahead', 'branch;behind;elsewhere', 'branch;unpublished']) assert.ok(!has(item, 'amonhen.nav.pull'), item);
  for (const item of ['branch;ahead', 'branch.current;ahead', 'branch;ahead;behind']) assert.ok(has(item, 'amonhen.nav.push'), item);
  assert.ok(!has('branch;behind', 'amonhen.nav.push'));
  assert.ok(has('branch;unpublished', 'amonhen.nav.publish'));
  assert.ok(!has('branch;ahead', 'amonhen.nav.publish'));
  assert.ok(!sidebarItems('branch', false).includes('amonhen.nav.fastForward'));
  // いくつも選んだ、先にだけあるブランチは、まとめて Push
  const many = (item: string) => sidebarItems(item, true).includes('amonhen.nav.pushBranches');
  assert.ok(many('branch;ahead'));
  assert.ok(many('branch.current;ahead;pinned'));
  for (const item of ['branch;ahead;behind', 'branch;behind', 'branch;unpublished', 'branch']) assert.ok(!many(item), item);
  assert.ok(!sidebarItems('branch;ahead', false).includes('amonhen.nav.pushBranches'));
  // Reset は History の Reset（エンジン）を使う
  assert.match(when('view/item/context', 'amonhen.nav.reset'), /amonhen\.engine/);
});

// worktree・Working Copy・リモート・submodule・subtree・見出し（アプリの右クリックと同じ並び）
test('the other rows follow the app’s menus', () => {
  assertInOrder(
    menuOrder('worktree;locked'),
    [
      'amonhen.worktree.copyPath',
      'amonhen.worktree.edit',
      'amonhen.worktree.openInNewWindow',
      'amonhen.worktree.reveal',
      'amonhen.worktree.openInTerminal',
      'amonhen.worktree.unlock',
      'amonhen.worktree.unlockAndRemove',
    ],
    'worktree',
  );
  assertInOrder(menuOrder('worktree'), ['amonhen.worktree.lock', 'amonhen.worktree.move', 'amonhen.worktree.remove'], 'worktree');
  assertInOrder(
    menuOrder('view.workingCopy;prunable'),
    [
      'amonhen.worktree.copyPath',
      'amonhen.worktree.reveal',
      'amonhen.worktree.openInTerminal',
      'amonhen.stash',
      'amonhen.worktree.new',
      'amonhen.worktree.prune',
    ],
    'Working Copy',
  );
  assert.ok(!sidebarItems('view.workingCopy').includes('amonhen.worktree.prune'));
  assert.deepEqual(menuOrder('remote').slice(0, 2), ['amonhen.sidebar.copyUrl', 'amonhen.remote.fetch']);
  assertInOrder(menuOrder('remote'), ['amonhen.remote.fetch', 'amonhen.remote.rename', 'amonhen.remote.prune', 'amonhen.remote.remove'], 'remote');
  assert.equal(menuOrder('remote').at(-1), 'amonhen.remote.remove');
  for (const item of ['submodule;checkedOut', 'subtree']) {
    assert.deepEqual(menuOrder(item).slice(0, 2), ['amonhen.sidebar.copyPath', 'amonhen.sidebar.copyUrl'], item);
  }
  assertInOrder(menuOrder('section.branches'), ['amonhen.newBranch', 'amonhen.branches.cleanUp'], 'Branches');
  assertInOrder(menuOrder('section.remotes'), ['amonhen.remotes.fetchAll', 'amonhen.remote.add'], 'Remotes');
  assert.deepEqual(menuOrder('section.tags'), ['amonhen.newTag']);
  const titles = new Map(commands.map((c) => [c.command, c.title]));
  assert.equal(titles.get('amonhen.worktree.edit'), 'Switch to This Worktree');
  assert.equal(titles.get('amonhen.remote.fetch'), 'Fetch');
  assert.equal(titles.get('amonhen.remotes.fetchAll'), 'Fetch All');
  // すぐ動くものと、選んでから動くものを「…」だけで分けない
  assert.equal(titles.get('amonhen.submodule.update'), 'Update');
  assert.equal(titles.get('amonhen.submodule.updateWith'), 'Update with Options…');
  assert.equal(titles.get('amonhen.submodules.updateAll'), 'Update All Submodules');
  assert.equal(titles.get('amonhen.submodules.update'), 'Update Submodules with Options…');
});

// サイドバーだけのコマンドはコマンドパレットに出さない（行を渡さないと何もしない）
test('sidebar-only commands are hidden from the command palette', () => {
  for (const id of [
    'amonhen.nav.reset',
    'amonhen.nav.mergeCurrentInto',
    'amonhen.nav.rebaseOntoCurrent',
    'amonhen.nav.pull',
    'amonhen.nav.pushBranches',
    'amonhen.nav.deleteFromRemote',
    'amonhen.remote.fetch',
    'amonhen.sidebar.copyPath',
    'amonhen.sidebar.copyUrl',
  ]) {
    assert.equal(when('commandPalette', id), 'false', id);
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
