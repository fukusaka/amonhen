/**
 * メインビューの stash の画面。サイドバーの stash（Show Stash）を、コミットと同じ詳細の欄で見せる: 上に名前とメッセージと
 * Apply・Pop・Drop・Branch…、下に中身（stash のコミットと最初の親との差分。Markdown・SVG・VectorDrawable のプレビューと
 * 画像の比較も History と同じ。アプリの Stashes と同じ）
 */
import type { HostMessage } from '../view/protocol.ts';
import { el, post, type View } from './api.ts';
import { createDetailsPane } from './details.ts';

export function createStashView(): View {
  const root = el('div', 'view stash');
  const toolbar = el('div', 'toolbar');
  const title = el('span', 'title', 'Stash');
  const subject = el('span', 'status');
  const buttons: HTMLButtonElement[] = [];
  const button = (label: string, tip: string, action: 'apply' | 'pop' | 'drop' | 'branch') => {
    const b = el('button', 'secondary', label);
    b.title = tip;
    b.addEventListener('click', () => {
      if (shown) post({ type: 'stashAction', action, oid: shown.oid });
    });
    buttons.push(b);
    return b;
  };
  toolbar.append(
    title,
    subject,
    button('Apply', 'Apply the stash to the working tree and keep it', 'apply'),
    button('Pop', 'Apply the stash and drop it', 'pop'),
    button('Drop', 'Delete the stash', 'drop'),
    button('Branch…', 'Create a branch at the stash’s base, check it out and apply the stash there', 'branch'),
  );
  const details = createDetailsPane();
  root.append(toolbar, details.root);

  /** 出している stash（なければ、選んでいない・消えた） */
  let shown: { name: string; oid: string; subject: string } | undefined;

  function render(): void {
    title.textContent = shown?.name ?? 'Stash';
    subject.textContent = shown ? shown.subject : 'No stash selected';
    for (const b of buttons) b.disabled = !shown;
    if (!shown) details.clear();
  }

  function onMessage(message: HostMessage): void {
    switch (message.type) {
      case 'stashShow':
        shown = message.stash ?? undefined;
        render();
        if (shown) {
          details.forget();
          post({ type: 'select', oid: shown.oid });
        }
        break;
      case 'details':
        if (root.classList.contains('active') && message.details.oid === shown?.oid) details.show(message.details, undefined, message.choices);
        break;
      case 'commitDiff':
        details.showDiff(message.oid, message.path, message.diff);
        break;
      case 'commitPreview':
        details.showPreview(message.oid, message.path, message.choice, message.view);
        break;
      case 'commitImage':
        details.showImage(message.oid, message.path, message.before, message.after, message.error);
        break;
      case 'detailsExtras':
        details.showExtras(message.extras);
        break;
    }
  }

  render();
  return {
    root,
    onMessage,
    onShow() {
      // 見えていない間に届いた詳細は出していないので、求め直す
      details.forget();
      if (shown) post({ type: 'select', oid: shown.oid });
    },
  };
}
