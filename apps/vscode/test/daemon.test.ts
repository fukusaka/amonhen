import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import { after, before, test } from 'node:test';
import { Changes, clientEnv, controlDaemon, DaemonClient, startDaemon } from '../src/daemon/client.ts';
import { readWorkingDiff, selectedRows } from '../src/daemon/diff.ts';
import { platformName, prepareEngine } from '../src/daemon/engine.ts';
import { readRows } from '../src/daemon/history.ts';
import { contentsToFetch, searchesContents, searchHistory } from '../src/daemon/search.ts';
import { CliBackend } from '../src/git/backend.ts';
import { GitExecutor } from '../src/git/exec.ts';
import { UndoLog } from '../src/state/undo.ts';
import { withDaemonWrites } from '../src/daemon/writes.ts';
import { mergeSeveral } from '../src/state/operations.ts';
import { initMain } from './git.ts';

// このリポジトリのエンジン（ルートで `cargo build -p amonhen-cli`。CLI と daemon を兼ねる）。なければ飛ばす
const exe = process.platform === 'win32' ? '.exe' : '';
const daemon = process.env['AMONHEN_DAEMON'] ?? join(import.meta.dirname, `../../../target/debug/amonhen${exe}`);
const skip = existsSync(daemon) ? false : `エンジンがありません: ${daemon}`;

let dir = '';
let repo = '';

function git(...args: string[]): string {
  return execFileSync('git', args, { cwd: repo, encoding: 'utf8' });
}

before(() => {
  // ソケットのパス（このフォルダ/s/amonhend-<指紋の頭 8 文字>.sock）は macOS では 103 バイトまで。macOS の一時フォルダ
  // （/private/var/folders/…/T/）は長いので、名前は短くする
  dir = realpathSync.native(mkdtempSync(join(tmpdir(), 'ah-')));
  // daemon のソケットと History のキャッシュは試験の中に置く（手元の daemon とアプリに混ぜない）
  process.env['AMONHEN_DAEMON_DIR'] = join(dir, 's');
  process.env['HOME'] = dir;
  process.env['LOCALAPPDATA'] = dir;
  delete process.env['XDG_DATA_HOME'];
  repo = join(dir, 'repo');
  initMain(repo);
  git('config', 'user.name', 'a');
  git('config', 'user.email', 'a@example.com');
  writeFileSync(join(repo, 'a.txt'), 'first\n');
  git('add', '.');
  git('commit', '-q', '-m', 'first');
  git('switch', '-q', '-c', 'topic');
  writeFileSync(join(repo, 't.txt'), 'topic\n');
  git('add', '.');
  git('commit', '-q', '-m', 'topic work');
  git('switch', '-q', 'main');
  writeFileSync(join(repo, 'm.txt'), 'main\n');
  git('add', '.');
  git('commit', '-q', '-m', 'main work');
  git('merge', '-q', '--no-ff', '-m', 'merge topic', 'topic');
});

after(async () => {
  if (!skip) {
    await controlDaemon(daemon, 'stop').catch(() => undefined);
  }
  rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 });
});

test('reads History rows and the graph through the daemon', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  try {
    const history = await client.call({ op: 'history' });
    assert.equal(history.json['rows'], 4);
    const reply = await client.call({ op: 'historyRows', history: history.json['history'], start: 0, count: 10 });
    const rows = readRows(reply);
    assert.deepEqual(
      rows.map((r) => r.subject),
      ['merge topic', 'main work', 'topic work', 'first'],
    );
    assert.equal(rows[0]!.author, 'a');
    assert.equal(rows[0]!.oid, git('rev-parse', 'HEAD').trim());
    // merge は 2 つの親を持ち、topic の側は別のレーンに出る
    assert.equal(rows[0]!.parents.length, 2);
    // 署名の有無（コミットの gpgsig）も届き、署名のない行は確かめない
    assert.ok(rows.every((r) => r.signed === false));
    assert.notEqual(rows[2]!.graph.col, rows[1]!.graph.col);
    assert.ok(rows.every((r) => r.graph.segs.length % 5 === 0));
    assert.ok(rows[0]!.graph.segs.length > 0);
    // 線分ごとにコアの線の番号があり、祖先の強調はそれで線ごとに光らせる
    assert.ok(rows.every((r) => r.graph.edges?.length === r.graph.segs.length / 5));
    const lineage = await client.call({ op: 'historyLineage', history: history.json['history'], row: 1 });
    const from = lineage.u32('edgeFrom');
    const lit = (row: number) => rows[row]!.graph.edges!.map((id) => from[id]! <= row);
    // main work（1）から first（3）への線は光り、merge から topic work（2）への線は光らない
    assert.ok(lit(3).includes(true));
    assert.ok(lit(2).includes(false));

    const found = await client.call({ op: 'historySearch', history: history.json['history'], query: 'topic' });
    assert.deepEqual(Array.from(found.u32('rows')), [0, 2]);
  } finally {
    client.dispose();
  }
});

test('tells which queries search the contents', () => {
  assert.ok(searchesContents('contents:foo'));
  assert.ok(searchesContents('fix (content:"a b" OR author:x)'));
  assert.ok(!searchesContents('mycontents:foo'));
  assert.ok(!searchesContents('contents: foo'));
});

test('searches contents through the daemon, counting what a partial clone must fetch first', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  const partial = join(dir, 'partial');
  try {
    // ふつうのリポジトリでは取るものがない
    const history = await client.call({ op: 'history' });
    assert.deepEqual(await contentsToFetch(client, history.json['history'], 'contents:topic'), { count: 0, more: false });
    const seen: number[][] = [];
    const rows = await searchHistory(client, history.json['history'], 'contents:topic', new AbortController().signal, (r) =>
      seen.push(r),
    );
    assert.deepEqual(rows, [2]);
    assert.ok(seen.every((r) => r.every((row) => rows.includes(row))), 'partial results are part of the answer');
    // 探していない問い合わせの途中の答えは空
    const other = await client.call({ op: 'historySearchPartial', history: history.json['history'], query: 'other' });
    assert.equal(other.u32('rows').length, 0);
    const matching = await client.call({ op: 'historyMatching', history: history.json['history'], rows });
    assert.equal(matching.json['rows'], 1);
  } finally {
    client.dispose();
  }

  // blobless clone では、要る中身を数えてから、まとめて取って探す
  // protocol v2 が既定でない git（2.26 より前）は、`allowAnySHA1InWant` がないと手元にない blob を取れない
  git('config', 'uploadpack.allowFilter', 'true');
  git('config', 'uploadpack.allowAnySHA1InWant', 'true');
  execFileSync('git', ['clone', '-q', '--filter=blob:none', '--no-checkout', `file://${repo}`, partial]);
  const remote = await DaemonClient.open(daemon, partial);
  try {
    const history = await remote.call({ op: 'history', tips: [git('rev-parse', 'HEAD').trim()] });
    const need = await contentsToFetch(remote, history.json['history'], 'contents:topic');
    assert.ok(need.count > 0 && !need.more, JSON.stringify(need));
    const rows = await searchHistory(remote, history.json['history'], 'contents:topic', new AbortController().signal, () => undefined);
    assert.deepEqual(rows, [2]);
    assert.deepEqual(await contentsToFetch(remote, history.json['history'], 'contents:topic'), { count: 0, more: false });
  } finally {
    remote.dispose();
  }
});

test('shows names from the mailmap through the daemon', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  writeFileSync(join(repo, '.mailmap'), 'Ann Example <ann@example.com> <a@example.com>\n');
  try {
    // History は作り直さずに、行の作者名・検索・詳細が置き換わる
    const history = await client.call({ op: 'history' });
    const reply = await client.call({ op: 'historyRows', history: history.json['history'], start: 0, count: 1 });
    assert.equal(readRows(reply)[0]!.author, 'Ann Example');
    for (const query of ['author:ann', 'author:a']) {
      const found = await client.call({ op: 'historySearch', history: history.json['history'], query });
      assert.equal(found.u32('rows').length, 4, query);
    }
    const oid = git('rev-parse', 'HEAD').trim();
    const info = (await client.call({ op: 'run', command: { op: 'commitInfo', oid } })).json['info'] as Record<string, unknown>;
    assert.deepEqual([info['author'], info['authorEmail']], ['Ann Example', 'ann@example.com']);
    assert.deepEqual(info['recordedAuthor'], { name: 'a', email: 'a@example.com' });
  } finally {
    rmSync(join(repo, '.mailmap'));
    client.dispose();
  }
});

test('stages lines, commits and hears changes through the daemon', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  try {
    const heard = new Promise<number>((resolve) => {
      const d = client.onDidChange((c) => {
        if (c & Changes.worktree) {
          d.dispose();
          resolve(c);
        }
      });
    });
    writeFileSync(join(repo, 'a.txt'), 'FIRST\nsecond\n');
    await heard;
    const status = await client.call({ op: 'status' });
    assert.deepEqual(
      (status.json['entries'] as { path: string }[]).map((e) => e.path),
      ['a.txt'],
    );
    const diff = await client.call({ op: 'workingDiff', path: 'a.txt', mode: 'combined' });
    const rows = diff.u32('rows');
    const lengths = diff.u32('textLengths');
    const text = diff.bytes('text');
    const line = (i: number) => new TextDecoder().decode(text.subarray(rows[i * 4 + 3]!, rows[i * 4 + 3]! + lengths[i]!));
    const picked = [];
    for (let i = 0; i < lengths.length; i++) {
      if (line(i) === 'second') picked.push(i);
    }
    assert.equal(picked.length, 1);
    await client.call({ op: 'stageRows', diff: diff.json['diff'], rows: picked, stage: true });
    assert.match(git('diff', '--cached'), /\+second/);
    assert.doesNotMatch(git('diff', '--cached'), /FIRST/);
    await client.call({ op: 'commit', message: 'add second' });
    assert.equal(git('log', '-1', '--format=%s').trim(), 'add second');
    // Undo はコアの操作ログで（アプリ・CLI と同じ）
    const undo = await client.call({ op: 'run', command: { op: 'undo' } });
    assert.equal(undo.json['ok'], true);
    assert.equal(git('log', '-1', '--format=%s').trim(), 'merge topic');
  } finally {
    client.dispose();
  }
});

test('shows working diffs as hunks and discards lines that the extension can undo', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  try {
    writeFileSync(join(repo, 'm.txt'), 'MAIN\nmore\n');
    const d = readWorkingDiff(await client.call({ op: 'workingDiff', path: 'm.txt', mode: 'unstaged' }));
    assert.equal(d.diff.hunks.length, 1);
    assert.equal(d.diff.hunks[0]!.header, '@@ -1 +1,2 @@');
    assert.deepEqual(
      d.diff.hunks[0]!.lines.map((l) => `${l.kind}${l.text}`),
      ['-main', '+MAIN', '+more'],
    );
    // 改行の情報も届く（普段のファイルなので見せない）
    assert.equal(d.diff.lineEndings?.worktree, 'lf');
    assert.equal(d.diff.lineEndings?.notable, false);
    // open を渡すと、見出しの代わりに隙間の行（kind 3、old は隠した行数、new は見せている行数、文字は関数名）。
    // 頭から変わっているので、最初の hunk に隠した行が 0 の隙間の行がある
    const folded = await client.call({ op: 'workingDiff', path: 'm.txt', mode: 'unstaged', open: [] });
    const fr = folded.u32('rows');
    const hunks = [];
    for (let i = 0; i < fr.length / 4; i++) {
      if ((fr[i * 4]! & 0xff) === 3) hunks.push([i, fr[i * 4 + 1], fr[i * 4 + 2], folded.u32('textLengths')[i]]);
    }
    assert.deepEqual(hunks, [[0, 0, 0, 0]]);
    // 「more」の行だけを捨てる。記録は拡張と同じ undo.json に入り、拡張の Undo で戻せる
    const rows = selectedRows(d.rows, [{ kind: '+', new: 2 }]);
    assert.equal(rows.length, 1);
    await client.call({ op: 'discardRows', diff: d.handle, rows });
    assert.equal(git('show', ':m.txt'), 'main\n');
    assert.equal(readFileSync(join(repo, 'm.txt'), 'utf8'), 'MAIN\n');
    const backend = await CliBackend.open(new GitExecutor('git'), repo);
    try {
      const entry = await new UndoLog(backend).undo();
      assert.ok(entry, '拡張の Undo で、daemon の操作が戻せる');
    } finally {
      await backend.dispose();
    }
    assert.equal(readFileSync(join(repo, 'm.txt'), 'utf8'), 'MAIN\nmore\n');
  } finally {
    client.dispose();
    git('checkout', '--', 'm.txt');
  }
});

test('reads a folded working diff with the top of the file opened, and stages its rows', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  const lines = Array.from({ length: 30 }, (_, i) => `l${i + 1}`);
  const start = git('rev-parse', 'HEAD').trim();
  try {
    writeFileSync(join(repo, 'f.txt'), `${lines.join('\n')}\n`);
    git('add', 'f.txt');
    git('commit', '-q', '-m', 'add f.txt');
    writeFileSync(join(repo, 'f.txt'), `${lines.map((l) => (l === 'l25' ? 'L25' : l)).join('\n')}\n`);
    // 頭の隙間（0 番、21 行）を上から 2 行開く: 開いた 2 行は最初の隙間の行の前にあり、捨てない。関数名は git の
    // 既定の見方（txt では hunk の手前の行）
    const reply = await client.call({ op: 'workingDiff', path: 'f.txt', mode: 'unstaged', open: [{ gap: 0, top: 2 }] });
    const d = readWorkingDiff(reply, true);
    assert.equal(d.diff.folded, true);
    assert.deepEqual(d.diff.hunks[0]!.lines.map((l) => l.text), ['l1', 'l2']);
    assert.equal(d.diff.hunks[0]!.gap, undefined);
    assert.deepEqual(d.diff.hunks[1]!.gap, { index: 0, hidden: 19, shown: 2, function: 'l21', leading: true, trailing: false });
    // 開いていない差分と version は同じ（隙間を開いても選んだ行が残る）
    const closed = readWorkingDiff(await client.call({ op: 'workingDiff', path: 'f.txt', mode: 'unstaged', open: [] }), true);
    assert.equal(closed.diff.version, d.diff.version);
    // たたんだ差分の行の番号で stage する
    const rows = selectedRows(d.rows, [{ kind: '-', old: 25 }, { kind: '+', new: 25 }]);
    assert.equal(rows.length, 2);
    await client.call({ op: 'stageRows', diff: d.handle, rows });
    assert.match(git('diff', '--cached', '--', 'f.txt'), /\+L25/);
  } finally {
    client.dispose();
    git('reset', '-q', '--hard', start);
  }
});

test('saves and applies patches through the daemon, recording one undo entry each', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  const inner = await CliBackend.open(new GitExecutor('git'), repo);
  const backend = withDaemonWrites(inner, async () => client);
  const undo = new UndoLog(backend);
  const count = () => {
    try {
      return (JSON.parse(readFileSync(join(repo, '.git/amonhen/undo.json'), 'utf8')) as unknown[]).length;
    } catch {
      return 0;
    }
  };
  // Windows の runner は core.autocrlf=true なので、checkout したファイルは CRLF になる
  const text = (path: string) => readFileSync(path, 'utf8').replaceAll('\r\n', '\n');
  // 途中で止まっても、あとの試験のために元の HEAD に戻す
  const start = git('rev-parse', 'HEAD').trim();
  try {
    writeFileSync(join(repo, 'p.txt'), 'p\n');
    git('add', 'p.txt');
    git('commit', '-q', '-m', 'patch me');
    const oid = git('rev-parse', 'HEAD').trim();
    const files = await backend.formatPatch([oid], {}, { dir: join(dir, 'patches') });
    assert.deepEqual(files.map((f) => basename(f)), ['0001-patch-me.patch']);
    git('reset', '-q', '--hard', 'HEAD~1');
    const before = count();
    // am（コアが記録する）→ 拡張の記録は増やさない
    const result = await undo.record('Apply 1 patch', ['refs/heads/main'], 'keep', () => backend.am(files, false), {
      pending: (r) => r !== 'done',
    });
    assert.equal(result, 'done');
    assert.equal(git('log', '-1', '--format=%s').trim(), 'patch me');
    // diff を作業ツリーに（コアがファイルの前の内容を記録する）
    const diff = join(dir, 'p.diff');
    writeFileSync(diff, 'diff --git a/p.txt b/p.txt\n--- a/p.txt\n+++ b/p.txt\n@@ -1 +1 @@\n-p\n+P\n');
    assert.equal(await undo.recordFiles('Apply p.diff', ['p.txt'], () => backend.applyPatch([diff], {})), 'done');
    assert.equal(text(join(repo, 'p.txt')), 'P\n');
    assert.equal(count(), before + 2, 'am と apply の 2 つだけ（二重に記録しない）');
    await undo.undo();
    assert.equal(text(join(repo, 'p.txt')), 'p\n');
    await undo.undo();
    assert.equal(git('log', '-1', '--format=%s').trim(), 'merge topic');
  } finally {
    await inner.dispose();
    client.dispose();
    git('reset', '-q', '--hard', start);
  }
});

test('writes through the daemon record one undo entry each', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  const inner = await CliBackend.open(new GitExecutor('git'), repo);
  const backend = withDaemonWrites(inner, async () => client);
  const undo = new UndoLog(backend);
  const count = () => {
    try {
      return (JSON.parse(readFileSync(join(repo, '.git/amonhen/undo.json'), 'utf8')) as unknown[]).length;
    } catch {
      return 0;
    }
  };
  try {
    const before = count();
    // ブランチを作る（コアが記録する）→ 拡張の記録は増やさない
    await undo.record('Create branch side', ['refs/heads/side'], 'keep', () => backend.createBranch('side', 'main', false));
    assert.equal(git('rev-parse', 'side').trim(), git('rev-parse', 'main').trim());
    // checkout（コアは記録しない）→ 拡張の側で記録しないまま
    await backend.switchBranch('side');
    assert.equal(git('branch', '--show-current').trim(), 'side');
    await backend.switchBranch('main');
    // コミット（コアが記録する）
    writeFileSync(join(repo, 'w.txt'), 'w\n');
    await backend.stage(['w.txt']);
    await undo.record('Commit "w"', ['refs/heads/main'], 'soft', () => backend.commit('w'));
    assert.equal(git('log', '-1', '--format=%s').trim(), 'w');
    assert.equal(count(), before + 2, 'ブランチとコミットの 2 つだけ（二重に記録しない）');
    // 拡張の Undo で、コアが記録したコミットとブランチを順に戻せる
    await undo.undo();
    assert.equal(git('log', '-1', '--format=%s').trim(), 'merge topic');
    await undo.undo();
    assert.equal(git('branch', '--list', 'side').trim(), '');
  } finally {
    await inner.dispose();
    client.dispose();
    git('reset', '-q');
    rmSync(join(repo, 'w.txt'), { force: true });
  }
});

// リモートのブランチを消す（サイドバーの Delete from Remote…）。daemon でも git 実行層でも、見せたときのコミットの
// ときだけ消す（--force-with-lease）
test('deletes a branch from a remote only while it is where it was shown', { skip }, async () => {
  const remote = join(dir, 'remote.git');
  execFileSync('git', ['init', '-q', '--bare', remote]);
  git('remote', 'add', 'origin', remote);
  const client = await DaemonClient.open(daemon, repo);
  const inner = await CliBackend.open(new GitExecutor('git'), repo);
  const viaDaemon = withDaemonWrites(inner, async () => client);
  const onRemote = (branch: string) => execFileSync('git', ['branch', '--list', branch], { cwd: remote, encoding: 'utf8' }).trim();
  try {
    git('push', '-q', 'origin', 'main', 'topic', 'main:gone');
    const shown = git('rev-parse', 'origin/topic').trim();
    // 見せた後にリモートのブランチが動いていれば、消さない
    git('push', '-q', '--force', 'origin', 'main:topic');
    await assert.rejects(viaDaemon.deleteRemoteBranch('origin', 'topic', shown));
    await assert.rejects(inner.deleteRemoteBranch('origin', 'topic', shown));
    assert.equal(onRemote('topic'), 'topic');
    git('fetch', '-q', 'origin');
    await viaDaemon.deleteRemoteBranch('origin', 'topic', git('rev-parse', 'origin/topic').trim());
    assert.equal(onRemote('topic'), '');
    await inner.deleteRemoteBranch('origin', 'gone', git('rev-parse', 'origin/gone').trim());
    assert.equal(onRemote('gone'), '');
    // 手元のブランチは残る
    assert.equal(git('branch', '--list', 'topic').trim(), 'topic');
  } finally {
    await inner.dispose();
    client.dispose();
    git('remote', 'remove', 'origin');
  }
});

test('merges several branches in one commit through the daemon, with one undo entry', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  const inner = await CliBackend.open(new GitExecutor('git'), repo);
  const backend = withDaemonWrites(inner, async () => client);
  const undo = new UndoLog(backend);
  const count = () => {
    try {
      return (JSON.parse(readFileSync(join(repo, '.git/amonhen/undo.json'), 'utf8')) as unknown[]).length;
    } catch {
      return 0;
    }
  };
  const head = git('rev-parse', 'HEAD').trim();
  // o-a は自分のファイル、o-x と o-y は同じファイルの同じ行を変える（後のほうがぶつかる）
  for (const [name, file] of [['o-a', 'oa.txt'], ['o-x', 'c.txt'], ['o-y', 'c.txt']] as const) {
    git('switch', '-q', '-c', name, 'main');
    writeFileSync(join(repo, file), `${name}\n`);
    git('add', file);
    git('commit', '-q', '-m', name);
  }
  git('switch', '-q', 'main');
  try {
    const steps = await backend.predictMerge(['o-a', 'o-x', 'o-y']);
    const version = git('version').match(/(\d+)\.(\d+)/);
    if (Number(version?.[1]) * 100 + Number(version?.[2]) >= 238) {
      assert.deepEqual(steps, [[], [], ['c.txt']]);
    } else {
      assert.equal(steps, undefined);
    }

    const before = count();
    assert.equal((await mergeSeveral(backend, undo, ['refs/heads/o-a', 'refs/heads/o-x'], false)).result, 'done');
    // main は両方の祖先なので、git の既定どおり main を親から外して先へ進む
    assert.match(git('log', '-1', '--format=%s'), /^Merge branches 'o-a' and 'o-x'/);
    assert.equal(count(), before + 1, '二重に記録しない');
    await undo.undo();
    assert.equal(git('rev-parse', 'HEAD').trim(), head);

    // 最後より前でぶつかると git は断り、何も変わらない
    await assert.rejects(mergeSeveral(backend, undo, ['o-x', 'o-y', 'o-a'], false), /octopus/);
    assert.equal(git('status', '--porcelain').trim(), '');
    assert.equal(count(), before);

    // 1 つずつなら o-x まで済んで o-y で止まり、Undo 1 回で戻る
    const result = await mergeSeveral(backend, undo, ['o-x', 'o-y', 'o-a'], true);
    assert.deepEqual(result, { result: 'conflict', remaining: ['o-a'] });
    // 止まっている間に始めた merge は、コンフリクトではなく、何の途中かを言って失敗する
    await assert.rejects(backend.merge('o-a'), /merge (in progress|の途中)/);
    assert.equal(await backend.sequenceInProgress(), 'merge');
    await backend.abort('merge');
    assert.equal(count(), before + 1);
    await undo.undo();
    assert.equal(git('rev-parse', 'HEAD').trim(), head);
  } finally {
    await inner.dispose();
    client.dispose();
    git('reset', '-q', '--hard', head);
    git('branch', '-q', '-D', 'o-a', 'o-x', 'o-y');
  }
});

test('takes a new environment on an open connection from the next command', { skip }, async () => {
  const client = await DaemonClient.open(daemon, repo);
  const missing = process.platform === 'win32' ? 'C:\\no\\such\\git.exe' : '/no/such/git';
  const setName = { op: 'run', command: { op: 'configSet', key: 'amonhen.test', value: 'x' } };
  // `run` は失敗を `{ ok: false, error }` で返す
  const result = async (): Promise<unknown> => (await client.call(setName)).json['error'] ?? 'ok';
  try {
    assert.equal(await result(), 'ok');
    process.env['AMONHEN_GIT'] = missing;
    await client.sendEnvironment();
    assert.ok(String(await result()).includes(missing));
    delete process.env['AMONHEN_GIT'];
    await client.sendEnvironment();
    assert.equal(await result(), 'ok');
  } finally {
    delete process.env['AMONHEN_GIT'];
    client.dispose();
  }
});

test('starts, reports and stops the shared daemon for the Daemon page', { skip }, async () => {
  await controlDaemon(daemon, 'stop').catch(() => undefined);
  assert.equal(await controlDaemon(daemon, 'status'), undefined);
  await startDaemon(daemon);
  const client = await DaemonClient.open(daemon, repo);
  try {
    const status = JSON.parse((await controlDaemon(daemon, 'status')) ?? '{}') as {
      pid?: number;
      connections?: number;
      repos?: { path: string; clients: number }[];
    };
    assert.ok(status.pid, JSON.stringify(status));
    assert.equal(status.connections, 1);
    assert.equal(status.repos?.find((r) => r.path === repo)?.clients, 1, JSON.stringify(status));
  } finally {
    client.dispose();
  }
  await controlDaemon(daemon, 'stop');
  assert.equal(await controlDaemon(daemon, 'status'), undefined);
});

test('names the host platform like the engine files', () => {
  assert.equal(platformName('darwin', 'arm64'), 'darwin-aarch64');
  assert.equal(platformName('linux', 'x64'), 'linux-x86_64');
  assert.equal(platformName('win32', 'x64'), 'windows-x86_64');
  assert.equal(platformName('freebsd', 'x64'), undefined);
  assert.equal(platformName('linux', 'ia32'), undefined);
});

test('installs the bundled engine and picks it for the daemon', { skip }, async () => {
  // 拡張の bin と同じ形（amonhen-<os>-<arch>）に、試験の amonhen を置く
  const bin = join(dir, 'ext-bin');
  mkdirSync(bin, { recursive: true });
  copyFileSync(daemon, join(bin, `amonhen-${platformName()}${exe}`));
  const path = await prepareEngine(bin);
  // 置き場所は OS ごと（Windows は %LOCALAPPDATA%\\amonhen で、current はハッシュを書いたファイル）
  if (process.platform === 'win32') {
    assert.match(path!, /amonhen[\\/]engine[\\/][0-9a-f]{16}[\\/]amonhen\.exe$/);
  } else {
    assert.equal(path, join(dir, '.local/share/amonhen/current/amonhen'));
  }
  assert.match(execFileSync(path!, ['--version'], { encoding: 'utf8' }), /\(build [0-9a-f]{16}\)/);
});

test('sends the daemon only the environment git and ssh use', () => {
  const env = clientEnv({ PATH: '/bin', HOME: '/home/x', GIT_SSH_COMMAND: 'ssh -v', SECRET_TOKEN: 'x', SSH_AUTH_SOCK: '/a.sock' });
  assert.deepEqual(env.split('\0').sort(), ['GIT_SSH_COMMAND=ssh -v', 'PATH=/bin', 'SSH_AUTH_SOCK=/a.sock']);
  // Windows では PATH が `Path` で入っている
  assert.equal(clientEnv({ Path: 'C:\\fe', HOME: 'x' }, true), 'Path=C:\\fe');
  assert.equal(clientEnv({ Path: 'C:\\fe' }, false), '');
  // AMONHEN_PASS_ENV で足した名前も送る
  const added = clientEnv({ PATH: '/bin', AMONHEN_PASS_ENV: 'GH_HOST, HTTPS_PROXY', GH_HOST: 'example.com', NO_PROXY: 'x' }, false);
  assert.deepEqual(added.split('\0').sort(), ['AMONHEN_PASS_ENV=GH_HOST, HTTPS_PROXY', 'GH_HOST=example.com', 'PATH=/bin']);
  // git.path は、Amon Hen の設定で git を決めていないときの git として送る
  assert.equal(clientEnv({ AMONHEN_FALLBACK_GIT: '/vscode/git' }, false), 'AMONHEN_FALLBACK_GIT=/vscode/git');
});
