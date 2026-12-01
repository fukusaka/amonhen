/**
 * サイドバーの行の Copy Path・Copy URL（アプリの右クリックの先頭と同じ）。submodule・subtree のフォルダ（リポジトリの
 * 中の場所）と、リモート・submodule・subtree の URL
 */
import * as vscode from 'vscode';
import type { RepositoryManager } from '../state/manager.ts';
import type { Node, SidebarProvider } from './sidebar.ts';
import { showError } from './stageCommands.ts';

async function copy(text: string): Promise<void> {
  await vscode.env.clipboard.writeText(text);
  vscode.window.setStatusBarMessage(`$(copy) ${text}`, 3000);
}

export function registerCopyCommands(manager: RepositoryManager, sidebar: SidebarProvider): vscode.Disposable {
  return vscode.Disposable.from(
    vscode.commands.registerCommand('amonhen.sidebar.copyPath', async (node?: Node) => {
      if (node?.kind === 'submodule') await copy(node.submodule.path);
      else if (node?.kind === 'subtree') await copy(node.subtree.dir);
    }),
    vscode.commands.registerCommand('amonhen.sidebar.copyUrl', async (node?: Node) => {
      const repo = manager.current;
      if (!repo || !node) return;
      try {
        let url: string | null | undefined;
        if (node.kind === 'remote') url = node.remote.fetchUrl;
        else if (node.kind === 'subtree') url = (sidebar.subtreeFacts.get(node.subtree.dir) ?? node.subtree).url;
        else if (node.kind === 'submodule') {
          // エンジンがなければ、git の設定（init した submodule）か .gitmodules から
          url =
            sidebar.submoduleFacts.get(node.submodule.path)?.url ??
            (await repo.backend.config(`submodule.${node.submodule.name}.url`));
        }
        if (url) await copy(url);
        else vscode.window.setStatusBarMessage('No URL to copy', 3000);
      } catch (err) {
        showError(err);
      }
    }),
  );
}
