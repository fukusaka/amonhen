/**
 * リポジトリの設定のページと行（アプリの Repository Settings と同じ質問・説明・選択肢）。Webview はこれを描き、
 * 値は拡張ホストが `configSet` で書く。vscode に依存しない
 */

/** 行。`switch` ははい／いいえ、`choice` は選ぶもの、`pull` は Pull の取り込み方（2 つのキーで決まる） */
export type SettingRow =
  | { kind: 'switch'; question: string; help?: string; key: string; defaultOn: boolean | 'rerereCache'; needs?: Needs }
  | {
      kind: 'choice';
      question: string;
      help?: string;
      key: string;
      options: { value: string; label: string }[];
      defaultValue: string;
      bool?: boolean;
      needs?: Needs;
      /** 古い git では選べない値がある（その値を灰色にし、理由を出す） */
      limitedBy?: 'autoSetupMerge';
      /** 値ごとの説明（選んでいる値のものを説明に添える） */
      valueHelp?: Record<string, string>;
    }
  | { kind: 'pull'; question: string }
  /** rerere が覚えた解決（すべて忘れる） */
  | { kind: 'rerereCache' }
  /** 既定のブランチ（Amon Hen の `amonhen.defaultBranch`。なければ判定したもの） */
  | { kind: 'defaultBranch' }
  /** `.git/info/exclude` の中身を書く欄 */
  | { kind: 'exclude' }
  /** リポジトリの形（shallow・partial・sparse・maintenance）に合わせた、取得とフォルダの行（Fetching and Folders） */
  | { kind: 'fetching' }
  /** リモートの表（Add・Edit URL・Push URL・Check・Prune・Rename・Remove） */
  | { kind: 'remotes' }
  /** git の設定の表（Keys and Values） */
  | { kind: 'config' }
  /** フックの表と Git LFS（Hooks and LFS） */
  | { kind: 'hooks' }
  /** コミットのメッセージのテンプレート（なし・このリポジトリ専用・ファイル）と、専用のものの中身 */
  | { kind: 'template' }
  /** 文字の設定（欄から離れたときか Enter で書く。空にすると上書きを消す） */
  | { kind: 'text'; question: string; help?: string; key: string; placeholder?: string }
  /** 署名（しない・OpenPGP・SSH・X.509。commit.gpgsign と gpg.format を一緒に書く）と、その鍵 */
  | { kind: 'signing' }
  | { kind: 'signingKey' }
  /** SSH の署名を検証する公開鍵の一覧（gpg.ssh.allowedSignersFile。なし・ファイル） */
  | { kind: 'allowedSigners' }
  /** mailmap のファイル（mailmap.file。なし・ファイル） */
  | { kind: 'mailmapFile' };

/** 使えるのに要る git（無ければ欄を灰色にし、理由を出す） */
export type Needs = 'updateRefs';

export interface SettingSection {
  title: string;
  rows: SettingRow[];
}

export interface SettingPage {
  id: string;
  title: string;
  sections: SettingSection[];
}

/** ページの並び（アプリと同じ順。まだ作っていないページは入れない） */
export const PAGES: SettingPage[] = [
  {
    id: 'author',
    title: 'Author and Signing',
    sections: [
      {
        title: 'Author',
        rows: [
          { kind: 'text', question: 'Name', key: 'user.name' },
          { kind: 'text', question: 'Email', key: 'user.email' },
        ],
      },
      { title: 'Signing', rows: [{ kind: 'signing' }, { kind: 'signingKey' }, { kind: 'allowedSigners' }] },
      {
        title: 'mailmap',
        rows: [
          {
            kind: 'switch',
            question: 'Use the mailmap',
            help: 'History, the details, File History and search show people by the mailmap’s names and emails, as git log does. Blame always does.',
            key: 'log.mailmap',
            defaultOn: true,
          },
          { kind: 'mailmapFile' },
        ],
      },
    ],
  },
  {
    id: 'commits',
    title: 'Commits',
    sections: [{ title: 'Message', rows: [{ kind: 'template' }] }],
  },
  {
    id: 'operations',
    title: 'Operations',
    sections: [
      {
        title: 'Branch',
        rows: [
          {
            kind: 'choice',
            question: 'Upstream of a new branch',
            help: 'Whether and which upstream git sets when you create a branch (branch.autoSetupMerge).',
            key: 'branch.autoSetupMerge',
            options: ['true', 'simple', 'false', 'inherit', 'always'].map((v) => ({ value: v, label: v })),
            defaultValue: 'true',
            limitedBy: 'autoSetupMerge',
            valueHelp: {
              true: 'A branch made from a remote branch gets it as the upstream, even under another name; one made from a local branch gets none.',
              simple: 'Only a branch made from a remote branch under the same name gets it as the upstream.',
              false: 'No upstream is set.',
              inherit: 'The new branch takes the upstream of the branch it is made from; one made from a remote branch gets none.',
              always: 'The branch it is made from, local or remote, becomes the upstream.',
            },
          },
        ],
      },
      { title: 'Pull', rows: [{ kind: 'pull', question: 'When pulling, how are the changes brought in?' }] },
      {
        title: 'Fetch',
        rows: [{ kind: 'switch', question: 'Remove remote-tracking branches deleted on the remote', key: 'fetch.prune', defaultOn: false }],
      },
      {
        title: 'Rebase',
        rows: [
          {
            kind: 'switch',
            question: 'Stash changes before rebasing',
            help: 'History edits always stash, whatever this says.',
            key: 'rebase.autoStash',
            defaultOn: false,
          },
          {
            kind: 'choice',
            question: 'Move stacked branches along when rebasing or editing History',
            help: 'Branches whose tips are among the rewritten commits. Undo puts them back.',
            key: 'rebase.updateRefs',
            options: [
              { value: 'false', label: 'Leave them' },
              { value: 'true', label: 'Move them along' },
            ],
            defaultValue: 'false',
            bool: true,
            needs: 'updateRefs',
          },
        ],
      },
      {
        title: 'Merge',
        rows: [
          {
            kind: 'choice',
            question: 'How conflicts are written in files',
            help: 'With the base (diff3, zdiff3), the merge editor resolves one-sided conflicts by itself.',
            key: 'merge.conflictStyle',
            options: [
              { value: 'merge', label: 'Both sides' },
              { value: 'diff3', label: 'Both sides and the common base' },
              { value: 'zdiff3', label: 'Both sides and the base, shortened' },
            ],
            defaultValue: 'merge',
          },
          {
            kind: 'switch',
            question: 'Reuse how conflicts were resolved before',
            help: 'When the same conflict comes back, git puts the earlier resolution in the file (rerere).',
            key: 'rerere.enabled',
            defaultOn: 'rerereCache',
          },
          {
            kind: 'switch',
            question: 'Stage files resolved that way',
            help: 'Only while the switch above is on.',
            key: 'rerere.autoUpdate',
            defaultOn: false,
          },
          { kind: 'rerereCache' },
        ],
      },
    ],
  },
  {
    id: 'branches',
    title: 'Branches',
    sections: [{ title: 'Default branch', rows: [{ kind: 'defaultBranch' }] }],
  },
  {
    id: 'workingCopy',
    title: 'Working Copy',
    sections: [
      {
        title: 'Files',
        rows: [
          {
            kind: 'choice',
            question: 'Line endings',
            key: 'core.autocrlf',
            options: [
              { value: 'false', label: 'Keep as committed' },
              { value: 'true', label: 'CRLF in the working tree, LF in commits' },
              { value: 'input', label: 'LF in commits, no change on checkout' },
            ],
            defaultValue: 'false',
          },
          { kind: 'switch', question: 'Track changes to the executable bit', key: 'core.fileMode', defaultOn: true },
        ],
      },
      { title: 'Ignore in this repository only', rows: [{ kind: 'exclude' }] },
    ],
  },
  {
    id: 'fetching',
    title: 'Fetching and Folders',
    sections: [{ title: '', rows: [{ kind: 'fetching' }] }],
  },
  {
    id: 'remotes',
    title: 'Remotes',
    sections: [{ title: '', rows: [{ kind: 'remotes' }] }],
  },
  {
    id: 'hooks',
    title: 'Hooks and LFS',
    sections: [{ title: '', rows: [{ kind: 'hooks' }] }],
  },
  {
    id: 'config',
    title: 'Keys and Values',
    sections: [{ title: '', rows: [{ kind: 'config' }] }],
  },
];

