/**
 * Verify Signatures Again（アプリの Refresh の ▾）: 覚えていた署名の検証の結果を捨て、History の見えている行・
 * 出している詳細・タグの署名を検証し直す。VSCode の外で鍵を足したり信用度を変えたりしても知らせは来ないので、手で
 */
import * as vscode from 'vscode';
import { daemonFor } from '../daemon/connection.ts';
import type { RepositoryManager } from '../state/manager.ts';
import { signaturesShouldBeVerifiedAgain } from './signatureConfig.ts';
import { showError } from './stageCommands.ts';

export function registerVerifySignaturesAgain(manager: RepositoryManager): vscode.Disposable {
  return vscode.commands.registerCommand('amonhen.verifySignaturesAgain', async () => {
    const repo = manager.current;
    if (!repo) return;
    try {
      // コアの分を先に捨てる（タグの署名はすぐ確かめ直すので、捨てる前の結果を読まないように）。エンジンを
      // 使わないときは、拡張の git 実行層で検証し直す
      await (await daemonFor(repo.root))?.call({ op: 'run', command: { op: 'forgetSignatures' } }).catch(() => undefined);
      signaturesShouldBeVerifiedAgain();
    } catch (err) {
      showError(err);
    }
  });
}
