/**
 * Markdown・SVG・VectorDrawable のプレビューを作る（History の「すべてのファイル」、Working Copy、History の変更）。
 * 変えたファイルは前と後から作る: Markdown は差分のプレビュー（エンジンの `markdownDiff`）、SVG・VectorDrawable の絵は
 * 前後の比較、SVG のモバイルは後の版の確認。図・数式・VectorDrawable の絵とモバイルの確認は絵の手伝い
 * （`amonhen-render`）で描く（エンジンには絵の機能を入れない）。描けなければ差分のまま（アプリと同じ）
 */
import { readFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import * as vscode from 'vscode';
import { daemonLanguage, type DaemonClient } from '../daemon/client.ts';
import { renderPath } from '../daemon/connection.ts';
import { RenderSession, type RenderFiles } from '../daemon/render.ts';
import type { TreeEntry } from '../history/protocol.ts';
import { textSyntaxByLine } from '../daemon/diff.ts';
import { repositorySlug } from '../git/github.ts';
import { drawMarkdownPictures, type Render } from '../history/markdownPictures.ts';
import { pictureSettings as checkedSettings, type PictureSettings } from '../history/pictureSettings.ts';
import type { FileView, ImageBlob, PictureColors, PreviewChoice, PreviewKind, PreviewView, SvgCheckView } from '../history/protocol.ts';
import { isVectorDrawable } from '../history/vectorDrawable.ts';
import type { Repository } from '../state/repository.ts';

/** 詳細で比べる画像の、片側の大きさの上限（Working Copy の画像も） */
export const MAX_IMAGE_BYTES = 20 * 1024 * 1024;

/** 画像の拡張子の MIME の型 */
export function imageType(path: string): string {
  const ext = path.slice(path.lastIndexOf('.') + 1).toLowerCase();
  const types: Record<string, string> = { jpg: 'image/jpeg', jpeg: 'image/jpeg', svg: 'image/svg+xml', ico: 'image/x-icon' };
  return types[ext] ?? `image/${ext}`;
}

/** `a/./b/../c` を `a/c` に。根より上に出れば undefined */
export function normalizePath(path: string): string | undefined {
  const out: string[] = [];
  for (const part of path.split('/')) {
    if (part === '' || part === '.') continue;
    if (part === '..') {
      if (out.length === 0) return undefined;
      out.pop();
    } else {
      try {
        out.push(decodeURIComponent(part));
      } catch {
        out.push(part);
      }
    }
  }
  return out.join('/');
}

function hasDiagrams(blocks: readonly unknown[]): boolean {
  return JSON.stringify(blocks).includes('"kind":"diagram"');
}

/** 図と数式の設定（アプリの Settings > Theme の Diagrams・Math と同じ） */
export async function pictureSettings(root: string, localZone: string | undefined): Promise<PictureSettings> {
  const config = vscode.workspace.getConfiguration('amonhen');
  return checkedSettings(
    {
      colors: config.get('diagrams.colors'),
      mermaidTheme: config.get('diagrams.mermaidTheme'),
      timeZone: config.get('diagrams.timeZone'),
      formulaSize: config.get('math.formulaSize'),
      timeLimit: config.get('math.timeLimit'),
    },
    { root, home: homedir(), read: (file) => readFile(file, 'utf8'), ...(localZone ? { localZone } : {}) },
  );
}

let themeWarned: string | undefined;

/** 読み込んだ Mermaid のテーマが使えないわけを知らせる（同じわけは 1 度だけ） */
function warnTheme(error: string): void {
  if (themeWarned === error) return;
  themeWarned = error;
  void vscode.window.showWarningMessage(`${error}. Diagrams use the syntax colors.`);
}

/**
 * Markdown のブロックの、相対パスの絵を data URL に置き換える（`read` で読む。外からは読まない。大きすぎるもの・読め
 * ないものはそのまま）。`path` は Markdown のファイル（相対パスの起点）
 */
export async function inlineImages(blocks: unknown[], path: string, read: (target: string) => Promise<Uint8Array | undefined>): Promise<unknown[]> {
  const dir = path.includes('/') ? path.slice(0, path.lastIndexOf('/') + 1) : '';
  let budget = MAX_IMAGE_BYTES;
  const visit = async (value: unknown): Promise<void> => {
    if (Array.isArray(value)) {
      for (const v of value) await visit(v);
      return;
    }
    if (!value || typeof value !== 'object') return;
    const run = value as Record<string, unknown>;
    // `<picture>` の暗い外観・明るい外観の画像も
    for (const key of ['image', 'image_dark', 'image_light']) {
      const image = run[key];
      if (typeof image !== 'string' || /^[a-z][a-z0-9+.-]*:|^\/\//i.test(image)) continue;
      const target = normalizePath(image.startsWith('/') ? image.slice(1) : `${dir}${image}`.split(/[?#]/)[0]!);
      if (!target || !/\.(png|jpe?g|gif|webp|bmp|ico|avif|svg)$/i.test(target)) continue;
      const data = await read(target).catch(() => undefined);
      if (data && data.length <= budget) {
        budget -= data.length;
        run[key] = `data:${imageType(target)};base64,${Buffer.from(data).toString('base64')}`;
      }
    }
    for (const v of Object.values(run)) if (typeof v === 'object') await visit(v);
  };
  await visit(blocks);
  return blocks;
}

/** Markdown のコードブロックに、フェンスの言葉の構文の色を付ける（`syntax`: 行ごと。読めなければ色なし） */
export async function colorCode(client: DaemonClient, blocks: unknown[]): Promise<unknown[]> {
  const visit = async (value: unknown): Promise<void> => {
    if (Array.isArray(value)) {
      for (const v of value) await visit(v);
      return;
    }
    if (!value || typeof value !== 'object') return;
    const block = value as Record<string, unknown>;
    if (block['kind'] === 'code' && typeof block['language'] === 'string' && block['language'] && typeof block['text'] === 'string') {
      const texts = block['text'].replace(/\n$/, '').split('\n');
      const colored = await client.call({ op: 'textSyntax', path: `code.${block['language']}`, text: texts.join('\n') }).catch(() => undefined);
      if (colored) block['syntax'] = textSyntaxByLine(colored, texts);
      return;
    }
    for (const v of Object.values(block)) if (typeof v === 'object') await visit(v);
  };
  await visit(blocks);
  return blocks;
}

/** 図と数式を手伝いで描き、相対パスの絵を埋め、コードに色を付ける（Markdown のブロック・差分のブロック） */
export async function finishMarkdown(
  client: DaemonClient,
  blocks: unknown[],
  path: string,
  pictures: { colors: PictureColors | undefined; settings: PictureSettings; render: Render; read: (target: string) => Promise<Uint8Array | undefined> },
): Promise<unknown[]> {
  // 図と数式は絵の手伝いで描く（描けなかったものはコードのまま、構文の色を付ける）
  if (pictures.colors) {
    const drawn = await drawMarkdownPictures(blocks, path, pictures.colors, pictures.settings.options, pictures.render);
    const themeError = pictures.settings.themeError ?? drawn.themeError;
    if (themeError && hasDiagrams(blocks)) warnTheme(themeError);
  }
  return colorCode(client, await inlineImages(blocks, path, pictures.read));
}

/**
 * 要るときに 1 度だけ起動する絵の手伝い（`files` は手伝いが求める、同じ版のほかのファイル）。`close` で終える
 */
export function lazyRender(files: RenderFiles): { render: Render; close: () => void } {
  let helper: Promise<RenderSession | undefined> | undefined;
  return {
    render: async (op, fields) => {
      helper ??= renderPath()
        .catch(() => undefined)
        .then((program) => (program ? new RenderSession(program, files, { language: daemonLanguage() }) : undefined));
      const session = await helper;
      if (!session) throw new Error('No drawing helper');
      return session.request(op, fields);
    },
    close: () => void helper?.then((session) => session?.close()),
  };
}

/** コミット `oid` の木のフォルダの中身（エンジンの `treeEntries`。読めなければ空） */
async function treeFolder(client: DaemonClient, oid: string, folder: string): Promise<{ name: string; folder: boolean }[]> {
  const reply = await client.call({ op: 'run', command: { op: 'treeEntries', oid, path: folder } });
  const entries = (reply.json['info'] as { entries?: TreeEntry[] } | undefined)?.entries ?? [];
  return entries.map((e) => ({ name: e.name, folder: e.kind === 'folder' }));
}

/** コミット `oid` のファイル（partial clone で中身が手元になければ、取りに行かずに undefined。大きすぎる絵も） */
export async function commitFile(client: DaemonClient, repo: Repository, oid: string, path: string): Promise<Uint8Array | undefined> {
  const missing = (await client.call({ op: 'run', command: { op: 'fileContentsMissing', oid, path } }).catch(() => undefined))?.json;
  if (missing?.['ok'] === true && ((missing['info'] as { missing?: string[] } | undefined)?.missing?.length ?? 0) > 0) return undefined;
  const data = (await repo.backend.object(`${oid}:${path}`).catch(() => undefined))?.data;
  return data && data.length <= MAX_IMAGE_BYTES ? data : undefined;
}

/** 手伝いに渡す、コミット `oid` のファイルとフォルダ */
export function commitFiles(client: DaemonClient, repo: Repository, oid: string): RenderFiles {
  return { read: (file) => commitFile(client, repo, oid, file), list: (folder) => treeFolder(client, oid, folder) };
}

/** 作業ツリーのファイル（なければ HEAD `head` から。Working Copy） */
export async function worktreeFile(client: DaemonClient, repo: Repository, head: string | undefined, path: string): Promise<Uint8Array | undefined> {
  const data = await readFile(join(repo.root, path)).catch(() => undefined);
  if (data) return data.length <= MAX_IMAGE_BYTES ? data : undefined;
  return head ? commitFile(client, repo, head, path) : undefined;
}

/**
 * 手伝いに渡す、作業ツリーの版のファイルとフォルダ（Working Copy の今の版。コアの `vector_drawable_in_worktree` と
 * 同じく、中身は作業ツリーから・なければ HEAD から、フォルダの中は HEAD の木で数える）
 */
export function worktreeFiles(client: DaemonClient, repo: Repository, head: string | undefined): RenderFiles {
  return {
    read: (file) => worktreeFile(client, repo, head, file),
    list: async (folder) => (head ? treeFolder(client, head, folder) : []),
  };
}

/** `#123`・`@user` をリンクにする GitHub のリポジトリ（なければ undefined） */
export async function gitHubOf(repo: Repository): Promise<string | undefined> {
  const slug = repositorySlug(await repo.backend.remotes());
  return slug ? `https://github.com/${slug}` : undefined;
}

/** 手伝いで描いた VectorDrawable の絵（描けなければ undefined） */
async function drawable(render: Render, path: string, data: Uint8Array, colors: PictureColors | undefined): Promise<{ image: ImageBlob; notes: string[] } | undefined> {
  const reply = await render('vectorDrawable', {
    path,
    data: Buffer.from(data).toString('base64'),
    ...(colors ? { fallback: colors.text, dark: colors.dark } : {}),
  }).catch(() => undefined);
  const info = reply as { svg?: string; notes?: string[] } | undefined;
  if (typeof info?.svg !== 'string') return undefined;
  return { image: { url: `data:image/svg+xml;base64,${Buffer.from(info.svg).toString('base64')}`, bytes: data.length }, notes: info.notes ?? [] };
}

/** 手伝いの SVG のモバイルの確認（できなければ undefined） */
async function svgCheck(render: Render, data: Uint8Array): Promise<SvgCheckView | undefined> {
  if (data.length > MAX_IMAGE_BYTES) return undefined;
  const reply = await render('svgCheck', { data: Buffer.from(data).toString('base64') }).catch(() => undefined);
  return reply && Array.isArray(reply['issues'])
    ? { issues: reply['issues'] as SvgCheckView['issues'], previews: (reply['previews'] ?? {}) as SvgCheckView['previews'] }
    : undefined;
}

function svgBlob(data: Uint8Array | undefined): ImageBlob | undefined {
  if (!data || data.length > MAX_IMAGE_BYTES) return undefined;
  return { url: `data:image/svg+xml;base64,${Buffer.from(data).toString('base64')}`, bytes: data.length };
}

/** 見せる中身（`markdownBlocks` などに渡す前の、ファイル 1 つの分） */
export interface TextPictures {
  client: DaemonClient;
  repo: Repository;
  path: string;
  data: Uint8Array;
  /** Markdown のブロックを読むコミット（`markdownBlocks`）。なければ整形しない */
  markdownAt: string | undefined;
  render: Render;
  colors: PictureColors | undefined;
  settings: PictureSettings;
  /** Markdown の中の相対パスの絵を読む */
  readImage: (target: string) => Promise<Uint8Array | undefined>;
}

/**
 * 変えていないファイルの中身（テキスト）に、整形した Markdown・SVG の絵とモバイルの確認・VectorDrawable の絵を足す
 * （「すべてのファイル」。History と Working Copy）
 */
export async function addPictures(view: FileView & { kind: 'text' }, p: TextPictures): Promise<void> {
  if (/\.(md|markdown|mdown|mkd|mkdn)$/i.test(p.path) && p.markdownAt) {
    const github = await gitHubOf(p.repo);
    const reply = await p.client.call({ op: 'run', command: { op: 'markdownBlocks', oid: p.markdownAt, path: p.path, ...(github ? { github } : {}) } });
    const blocks = (reply.json['info'] as { blocks?: unknown[] } | undefined)?.blocks;
    if (blocks) {
      view.markdown = await finishMarkdown(p.client, blocks, p.path, { colors: p.colors, settings: p.settings, render: p.render, read: p.readImage });
      view.mathScale = p.settings.mathScale;
    }
  }
  // Android の VectorDrawable は絵にする（引けない色は画面の文字の色で。描けなければテキストだけ。アプリと同じ）
  if (isVectorDrawable(p.path, p.data)) {
    const picture = await drawable(p.render, p.path, p.data, p.colors);
    if (picture) view.drawable = picture;
  }
  const image = /\.svg$/i.test(p.path) ? svgBlob(p.data) : undefined;
  if (image) {
    const check = await svgCheck(p.render, p.data);
    view.svg = { image, ...(check ? { check } : {}) };
  }
}

/** 変えたファイルの前と後（足したファイルの前・消したファイルの後はない） */
export interface ChangedPictures {
  /** エンジン（Markdown の差分に要る。なければ Markdown はプレビューにならない） */
  client: DaemonClient | undefined;
  repo: Repository;
  path: string;
  before: Uint8Array | undefined;
  after: Uint8Array | undefined;
  /** 前の版・後の版を描く手伝い（VectorDrawable の色の資源は、それぞれの版のもの） */
  renderBefore: Render;
  renderAfter: Render;
  colors: PictureColors | undefined;
  settings: PictureSettings;
  /** Markdown の中の相対パスの絵を読む（後の版の場所から） */
  readImage: (target: string) => Promise<Uint8Array | undefined>;
}

/** 中身が文字か（頭に NUL がなければ。git と同じ見方） */
function isText(data: Uint8Array | undefined): boolean {
  return !data || !data.subarray(0, 8000).includes(0);
}

/**
 * 変えたファイルのプレビュー（`kind` の `choice`）。文字の差分を選んでいる・描けない（文字でない・大きすぎる・手伝いが
 * ない）ときは `text`（帯の切り替えは出す）、プレビューのないファイル（VectorDrawable でない `.xml`）は `none`
 */
export async function changedPreview(kind: PreviewKind, choice: PreviewChoice, p: ChangedPictures): Promise<PreviewView> {
  const shown = p.after ?? p.before;
  if (!shown) return { kind: kind === 'drawable' ? 'none' : 'text' };
  switch (kind) {
    case 'markdown': {
      if (choice !== 'preview' || !p.client || !isText(p.before) || !isText(p.after)) return { kind: 'text' };
      const github = await gitHubOf(p.repo);
      const text = (data: Uint8Array | undefined) => (data ? new TextDecoder().decode(data) : '');
      const reply = await p.client.call({
        op: 'run',
        command: { op: 'markdownDiff', before: text(p.before), after: text(p.after), ...(github ? { github } : {}) },
      });
      const entries = (reply.json['info'] as { blocks?: unknown[] } | undefined)?.blocks;
      if (reply.json['ok'] !== true || !entries) return { kind: 'text' };
      await finishMarkdown(p.client, entries, p.path, { colors: p.colors, settings: p.settings, render: p.renderAfter, read: p.readImage });
      return { kind: 'markdown', entries, mathScale: p.settings.mathScale };
    }
    case 'svg': {
      if (choice === 'mobile') {
        const image = svgBlob(shown);
        const check = await svgCheck(p.renderAfter, shown);
        return image && check ? { kind: 'mobile', image, check } : { kind: 'text' };
      }
      if (choice !== 'picture') return { kind: 'text' };
      const before = svgBlob(p.before);
      const after = svgBlob(p.after);
      return before || after ? { kind: 'pictures', ...(before ? { before } : {}), ...(after ? { after } : {}) } : { kind: 'text' };
    }
    case 'drawable': {
      if (!isVectorDrawable(p.path, shown)) return { kind: 'none' };
      if (choice !== 'picture') return { kind: 'text' };
      const [before, after] = await Promise.all([
        p.before ? drawable(p.renderBefore, p.path, p.before, p.colors) : undefined,
        p.after ? drawable(p.renderAfter, p.path, p.after, p.colors) : undefined,
      ]);
      // 描けなければ XML の差分で（アプリと同じ）
      if (!before && !after) return { kind: 'text' };
      return {
        kind: 'pictures',
        ...(before ? { before: before.image } : {}),
        ...(after ? { after: after.image } : {}),
        unit: 'dp',
        notes: (after ?? before)!.notes,
      };
    }
  }
}
