/**
 * Working Copy と History の変更の、Markdown・SVG・VectorDrawable のプレビュー: 帯の切り替え（Diff | Preview、SVG は
 * Diff | Picture | Mobile など）と、拡張ホストが作ったプレビューの組み立て。選びは種類ごとに拡張ホストが覚え、両方の
 * 画面で同じ（アプリと同じ）
 */
import { DEFAULT_PREVIEW_CHOICES, previewLabels } from '../history/previewKind.ts';
import type { PreviewChoice, PreviewChoices, PreviewKind, PreviewView } from '../history/protocol.ts';
import { renderMarkdownDiff, renderSvgCheck, setMathScale } from './allFiles.ts';
import { el, post } from './api.ts';
import { renderImageDiff } from './imageDiff.ts';

let choices: PreviewChoices = { ...DEFAULT_PREVIEW_CHOICES };
const listeners = new Set<(kind: PreviewKind | undefined) => void>();

/** 覚えた選び（拡張ホストから。開いたとき・どちらかの画面で選んだとき） */
export function setPreviewChoices(next: PreviewChoices): void {
  const changed = (Object.keys(next) as PreviewKind[]).filter((k) => next[k] !== choices[k]);
  choices = { ...next };
  for (const kind of changed) for (const listener of listeners) listener(kind);
}

export function previewChoice(kind: PreviewKind): PreviewChoice {
  return choices[kind];
}

/** 選びが変わったら呼ぶ（History の変更の欄は、その種類のファイルを出し直す） */
export function onPreviewChoice(listener: (kind: PreviewKind | undefined) => void): void {
  listeners.add(listener);
}

/** 帯で選んだ: すぐ覚え（この画面の分）、拡張ホストに覚えさせる */
function pick(kind: PreviewKind, choice: PreviewChoice): void {
  if (choices[kind] === choice) return;
  choices = { ...choices, [kind]: choice };
  post({ type: 'previewChoice', kind, choice });
  for (const listener of listeners) listener(kind);
}

/**
 * 帯の切り替え。`changed` なら文字の側は Diff（変えていないファイルは Text）。`onPick` があれば、選びを覚えたうえで
 * その場で切り替える（変えていないファイル）。なければ選びの知らせで出し直す
 */
export function previewSwitch(kind: PreviewKind, changed: boolean, current: PreviewChoice, onPick?: (choice: PreviewChoice) => void): HTMLElement {
  const switcher = el('span', 'segmented preview-switch');
  for (const { choice, label, tip } of previewLabels(kind, changed)) {
    const b = el('button', 'bar-button', label);
    b.title = tip;
    b.classList.toggle('on', choice === current);
    b.addEventListener('click', () => {
      for (const other of switcher.children) other.classList.toggle('on', other === b);
      onPick?.(choice);
      pick(kind, choice);
    });
    switcher.append(b);
  }
  return switcher;
}

/** 変えたファイルのプレビューを組み立てる（`text`・`none` は呼ぶ側が差分で出す）。`onOpen` は Markdown の中のリンク */
export function renderPreview(view: PreviewView, path: string, onOpen?: (path: string) => void): HTMLElement {
  switch (view.kind) {
    case 'markdown':
      setMathScale(view.mathScale);
      return renderMarkdownDiff(view.entries, path, onOpen);
    case 'pictures': {
      const notes = view.notes?.length ? el('div', 'image-footnote', view.notes.join('\n')) : undefined;
      return renderImageDiff(view.before, view.after, notes ? { notes } : {});
    }
    case 'mobile':
      return renderSvgCheck(view.image, view.check);
    case 'text':
    case 'none':
      return el('div', 'empty', '');
  }
}
