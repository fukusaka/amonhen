/**
 * メインビュー。Working Copy・History・Reflog・Range Diff・File History・Blame・Daemon などのどれかを出す。どれを出すかはサイドバーのナビ
 * （File History・Blame はファイルの右クリック）で選ぶ。
 * どの画面も作っておき、表示だけを切り替えるので、切り替えたときに作り直さない。
 */
import type { HostMessage, ViewName } from '../view/protocol.ts';
import { el, getState, post, updateState, type View } from './api.ts';
import { createBlameView } from './blame.ts';
import { createDaemonView } from './daemon.ts';
import { setDetailsLayout, showWholeFile, fileAction, openAtCommit, setDetailsStyle, detailsViewAction, setFilesToOpenTogether } from './details.ts';
import { setWrapLines } from './diffView.ts';
import { redrawPictures } from './allFiles.ts';
import { setPreviewChoices } from './preview.ts';
import { createFileHistoryView } from './fileHistory.ts';
import { createHistoryView } from './history.ts';
import { createRangeDiffView } from './rangeDiff.ts';
import { createReflogView } from './reflog.ts';
import { createSettingsView } from './settings.ts';
import { openSheet, sheetChecked } from './sheet.ts';
import { createWorkingCopyView } from './workingCopy.ts';
import { createStashView } from './stash.ts';

const views: Record<ViewName, View> = {
  workingCopy: createWorkingCopyView(),
  history: createHistoryView(),
  reflog: createReflogView(),
  rangeDiff: createRangeDiffView(),
  fileHistory: createFileHistoryView(),
  blame: createBlameView(),
  settings: createSettingsView(),
  daemon: createDaemonView(),
  stash: createStashView(),
};

const content = el('div', 'content');
for (const view of Object.values(views)) {
  content.append(view.root);
}
document.body.append(content);

let current: ViewName | undefined;

function show(view: ViewName): void {
  if (view === current) {
    return;
  }
  current = view;
  for (const [name, v] of Object.entries(views)) {
    v.root.classList.toggle('active', name === view);
  }
  updateState({ view });
  post({ type: 'view', view });
  views[view].onShow();
}

window.addEventListener('message', (event: MessageEvent<HostMessage>) => {
  const message = event.data;
  if (message.type === 'show') {
    show(message.view);
    return;
  }
  if (message.type === 'sheet') {
    openSheet(message);
    return;
  }
  if (message.type === 'sheetChecked') {
    sheetChecked(message.id, message.text, message.ok);
    return;
  }
  if (message.type === 'detailsLayout') {
    setDetailsLayout(message.layout);
    return;
  }
  if (message.type === 'wrapLines') {
    setWrapLines(message.wrap);
    return;
  }
  if (message.type === 'filesToOpenTogether') {
    setFilesToOpenTogether(message.count);
    return;
  }
  if (message.type === 'previewChoices') {
    setPreviewChoices(message.choices);
    return;
  }
  if (message.type === 'pictureSettings') {
    redrawPictures();
    return;
  }
  if (message.type === 'messageFont') {
    document.body.classList.toggle('monospace-message', message.monospace);
    return;
  }
  if (message.type === 'detailsStyle') {
    setDetailsStyle(message.style);
    return;
  }
  if (message.type === 'detailsView') {
    detailsViewAction(message.action);
    return;
  }
  if (message.type === 'wholeFile') {
    showWholeFile(message.oid, message.path);
    return;
  }
  if (message.type === 'fileAction') {
    fileAction(message.oid, message.path, message.action);
    return;
  }
  if (message.type === 'openAtCommit') {
    openAtCommit(message.oid, message.path, message.line);
    return;
  }
  for (const v of Object.values(views)) {
    v.onMessage(message);
  }
});

show(getState().view ?? 'workingCopy');
post({ type: 'ready' });
