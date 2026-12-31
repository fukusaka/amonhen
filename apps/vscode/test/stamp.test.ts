import assert from 'node:assert/strict';
import { mkdtemp, rm, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { worktreeStamp } from '../src/git/stamp.ts';

test('worktreeStamp changes only when a listed file changes', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'amonhen-stamp-'));
  try {
    await writeFile(join(dir, 'a'), 'one\n');
    await writeFile(join(dir, 'b'), 'one\n');
    const before = await worktreeStamp(dir, ['b', 'a', 'gone']);
    // 並びと重複（一部だけ stage したファイルは 2 度ある）によらない
    assert.equal(await worktreeStamp(dir, ['a', 'gone', 'b', 'a']), before);
    // 長さが同じでも、書いた時刻で分かる
    await writeFile(join(dir, 'a'), 'two\n');
    await utimes(join(dir, 'a'), new Date(1000), new Date(1000));
    const edited = await worktreeStamp(dir, ['b', 'a', 'gone']);
    assert.notEqual(edited, before);
    // なかったファイルができた
    await writeFile(join(dir, 'gone'), '');
    assert.notEqual(await worktreeStamp(dir, ['b', 'a', 'gone']), edited);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
