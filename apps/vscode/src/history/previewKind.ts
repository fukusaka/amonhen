/**
 * Working Copy と History の変更の、プレビューのあるファイル（Markdown・SVG・VectorDrawable）と、帯の切り替えの選び。
 * 選びは種類ごとに覚え、既定はプレビュー（アプリと同じ）。vscode に依存しない
 */
import type { PreviewChoice, PreviewChoices, PreviewKind } from './protocol.ts';

/** Markdown の拡張子（コアの `markdown::is_markdown` と同じ） */
const MARKDOWN_PATH = /\.(md|markdown|mdown|mkd|mkdn)$/i;

/**
 * パス（詳細の欄のファイルの名前でもよい）から決まるプレビューの種類。`.xml` は VectorDrawable の候補（中身の根の要素で決める: `isVectorDrawable`）
 */
export function previewKindOf(name: string): PreviewKind | undefined {
  // いくつも選んだ行のとびとびの差分は、ファイルの名前に「 — 短い ID」が付く
  const path = name.replace(/ — [0-9a-f]{7,40}$/, '');
  if (MARKDOWN_PATH.test(path)) return 'markdown';
  if (/\.svg$/i.test(path)) return 'svg';
  if (/\.xml$/i.test(path)) return 'drawable';
  return undefined;
}

/** 種類ごとに選べる見せ方（帯の並び） */
export const PREVIEW_CHOICES: Record<PreviewKind, readonly PreviewChoice[]> = {
  markdown: ['text', 'preview'],
  svg: ['text', 'picture', 'mobile'],
  drawable: ['text', 'picture'],
};

/** 既定（プレビュー） */
export const DEFAULT_PREVIEW_CHOICES: PreviewChoices = { markdown: 'preview', svg: 'picture', drawable: 'picture' };

/** 覚えた値（読んだまま）を確かめる。知らない値・その種類で選べない値は既定に */
export function previewChoices(stored: unknown): PreviewChoices {
  const raw = stored && typeof stored === 'object' ? (stored as Record<string, unknown>) : {};
  const out = { ...DEFAULT_PREVIEW_CHOICES };
  for (const kind of Object.keys(PREVIEW_CHOICES) as PreviewKind[]) {
    const value = raw[kind];
    if (PREVIEW_CHOICES[kind].includes(value as PreviewChoice)) out[kind] = value as PreviewChoice;
  }
  return out;
}

/** 帯の切り替えの札と説明（`changed` なら、文字の側は差分。でなければ中身の文字。アプリと同じ） */
export function previewLabels(kind: PreviewKind, changed: boolean): { choice: PreviewChoice; label: string; tip: string }[] {
  const text = changed ? 'Diff' : 'Text';
  switch (kind) {
    case 'markdown':
      return [
        { choice: 'text', label: text, tip: changed ? 'Show the Markdown’s diff' : 'Show the Markdown source' },
        { choice: 'preview', label: 'Preview', tip: changed ? 'Show the Markdown formatted, with the changed blocks marked' : 'Show the Markdown formatted' },
      ];
    case 'drawable':
      return [
        { choice: 'text', label: text, tip: changed ? 'Show the XML’s diff' : 'Show the XML source' },
        { choice: 'picture', label: 'Picture', tip: 'Draw the VectorDrawable' },
      ];
    case 'svg':
      return [
        { choice: 'text', label: text, tip: changed ? 'Show the SVG’s diff' : 'Show the SVG source' },
        { choice: 'picture', label: 'Picture', tip: 'Draw the SVG' },
        { choice: 'mobile', label: 'Mobile', tip: 'Check for mobile: list what breaks on Android, iOS, Flutter and React Native' },
      ];
  }
}
