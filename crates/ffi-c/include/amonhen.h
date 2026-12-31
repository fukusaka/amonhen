/* cbindgen が生成する。手で編集しないこと。
 *
 * ハンドル・文字列・コミットの ID（20 バイト）の引数に NULL を渡すと、関数は何もせず、理由を
 * `amonhen_last_error` に残して失敗を返す（NULL・false・0・-1、ビューは空のもの。解放する関数は何もしない）。
 * 書く先（`out` など）が NULL なら書かない（配列は 0 個として、全体の数だけ返す）。読む配列は個数が 0 なら NULL で
 * よく、個数があるのに NULL なら失敗を返す。
 * NULL でないハンドルは、それを返した関数のもので、まだ解放していないこと。 */

#ifndef AMONHEN_H
#define AMONHEN_H

#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>

/**
 * 変化の種類（`amonhen_repo_watch` のコールバックに渡すビット）。
 */
#define AMONHEN_CHANGE_REFS (1 << 0)

#define AMONHEN_CHANGE_INDEX (1 << 1)

#define AMONHEN_CHANGE_WORKTREE (1 << 2)

#define AMONHEN_CHANGE_CONFIG (1 << 3)

/**
 * ASCII 以外の文字列の符号化。
 */
enum AmonhenEncoding
#if defined(__cplusplus) || __STDC_VERSION__ >= 202311L
  : uint8_t
#endif // defined(__cplusplus) || __STDC_VERSION__ >= 202311L
 {
  AmonhenEncoding_Utf16 = 0,
  AmonhenEncoding_Utf8 = 1,
};
#ifndef __cplusplus
#if __STDC_VERSION__ >= 202311L
typedef enum AmonhenEncoding AmonhenEncoding;
#else
typedef uint8_t AmonhenEncoding;
#endif // __STDC_VERSION__ >= 202311L
#endif // __cplusplus

/**
 * コミットで変わったファイルの一覧。
 */
typedef struct AmonhenChanges AmonhenChanges;

/**
 * History の連続した行の、FE 向けの列。
 */
typedef struct AmonhenChunk AmonhenChunk;

/**
 * ファイル 1 つの差分。
 */
typedef struct AmonhenDiff AmonhenDiff;

/**
 * History のスナップショット。
 */
typedef struct AmonhenHistory AmonhenHistory;

typedef struct AmonhenLineageWindow AmonhenLineageWindow;

#if defined(AMONHEN_NATIVE_SSH)
/**
 * プロセスの中の SSH。開いたリポジトリより長く持っておくこと（つながりはこの中の非同期の実行環境で動く）。
 */
typedef struct AmonhenNativeSsh AmonhenNativeSsh;
#endif

/**
 * まだ差分を取っていないファイルの変更と、裏で取った差分（「差分をすべて開く」）。
 */
typedef struct AmonhenPendingDiffs AmonhenPendingDiffs;

/**
 * ref の一覧。
 */
typedef struct AmonhenRefs AmonhenRefs;

/**
 * 開いたリポジトリ。
 */
typedef struct AmonhenRepo AmonhenRepo;

/**
 * 行番号の並び（検索の結果）。
 */
typedef struct AmonhenRows AmonhenRows;

/**
 * コミットの全ファイルの差分（畳むファイルを変えて表示を作り直す）。
 */
typedef struct AmonhenStacked AmonhenStacked;

/**
 * 作業ツリーと index の状態。
 */
typedef struct AmonhenStatus AmonhenStatus;

/**
 * 差分の構文の色付け。
 */
typedef struct AmonhenSyntax AmonhenSyntax;

/**
 * リポジトリの監視。
 */
typedef struct AmonhenWatch AmonhenWatch;

/**
 * Working Copy の 1 ファイルの差分。
 */
typedef struct AmonhenWorkingDiff AmonhenWorkingDiff;

/**
 * 画像の読み手が中身を渡す先（`amonhen_markdown_parse_with_images` の `read` が、読めたときだけ呼ぶ）。
 * `sink_context` は `read` に渡されたもの、`data` は `len` バイト（呼んでいる間だけ読めればよい）。
 */
typedef void (*AmonhenImageSink)(void *sink_context, const uint8_t *data, uintptr_t len);

/**
 * グラフの点（コミット 1 つ）。
 */
typedef struct {
  uint32_t row;
  uint16_t lane;
  uint16_t color;
  uint16_t flags;
  uint16_t _pad;
} AmonhenNode;
#define AmonhenNode_MERGE (1 << 0)
#define AmonhenNode_HEAD (1 << 1)
#define AmonhenNode_STASH (1 << 2)
/**
 * 未コミットの変更を表す仮の点。
 */
#define AmonhenNode_WORKING_COPY (1 << 3)
/**
 * まだレイアウトしていない行（開いた直後、裏で計算している間）。レーンと色は決まっていないので描かない。
 * `MERGE` は付いている。
 */
#define AmonhenNode_PENDING (1 << 4)

/**
 * グラフの線 1 本。長い縦線も行ごとに分けず、区間 1 つで表す。
 */
typedef struct {
  uint32_t row_start;
  uint32_t row_end;
  uint16_t lane_start;
  uint16_t lane_end;
  uint16_t color;
  uint16_t kind;
  /**
   * この線がつなぐ子と親の行（祖先の強調に使う）。縦線と終わりの曲線はレーンの持ち主の子のもの。
   */
  uint32_t child;
  uint32_t parent;
} AmonhenEdge;
/**
 * first-parent の線（幹線として太く描く）。
 */
#define AmonhenEdge_FIRST_PARENT (1 << 0)
/**
 * ほかの線が待っている親に合流する線の、始まりの曲線。そこから先の縦線と終わりの曲線は、
 * 合流先のレーンの持ち主が描く。
 */
#define AmonhenEdge_RIDER (1 << 1)

typedef struct {
  uint64_t generation;
  uint32_t row_count;
  uint16_t lane_count;
  /**
   * 行ごとの点。`row_count` 個。
   */
  const AmonhenNode *nodes;
  const AmonhenEdge *edges;
  uint32_t edge_count;
  /**
   * 上からレイアウトの済んだ行の数（キャッシュから開いた直後は `row_count` より少なく、下の行は
   * `Node::PENDING`）。
   */
  uint32_t laid_out_rows;
} AmonhenHistoryView;

/**
 * レーンの幅の決め方（`amonhen_history_lane_positions`）。単位は FE の座標。
 */
typedef struct {
  /**
   * 点のあるレーンの幅。
   */
  float full;
  /**
   * 線だけのレーンの幅。
   */
  float thin;
  float min_full;
  float min_thin;
  /**
   * 使える幅。
   */
  float available;
} AmonhenLaneMetrics;

typedef struct {
  const uint32_t *rows;
  uint32_t count;
} AmonhenRowsView;

/**
 * 文字列置き場の中の 1 つの文字列。
 *
 * ASCII の文字列は全 FE で共通のバイト列を指し、`len` はバイト数。
 * ASCII 以外は FE の好む符号化（UTF-8 か UTF-16）の領域を指し、`len` はその符号単位の数。
 *
 * `buf` は文字列置き場の番号、`off` はその中のバイト位置。同じプロセス内では、ASCII の文字列は
 * git オブジェクトを展開したバッファをそのまま指す（集め直さない）。共有メモリ・ファイル・
 * ネットワークに出すときは 1 つの領域に集め、`buf` はすべて 0 にする。
 */
typedef struct {
  uint32_t buf;
  uint32_t off;
  /**
   * 最上位ビットが立っていれば ASCII 以外。残りの 31 ビットが長さ。
   */
  uint32_t len_and_kind;
} AmonhenStrRef;

typedef struct {
  uint32_t start_row;
  uint32_t row_count;
  /**
   * 選んだ列だけ `row_count` 個。選ばなかった列は NULL。
   */
  const AmonhenStrRef *subjects;
  const AmonhenStrRef *author_names;
  const int64_t *author_times;
  /**
   * 行ごとの署名の種類（0 はなし、1 GPG、2 SSH、3 X.509）。`row_count` 個。検証の結果ではない。
   */
  const uint8_t *signatures;
  /**
   * 文字列置き場の先頭アドレス。`StrRef::buf` で引き、`off` バイト進めた所から読む。
   */
  const uint8_t *const *bases;
  uint32_t base_count;
} AmonhenChunkView;

/**
 * ref の 1 項目。文字列は `AmonhenRefsView::strings` の中の UTF-8。
 */
typedef struct {
  /**
   * 0: ローカルブランチ、1: リモートブランチ、2: タグ、3: stash、4: サブモジュール。
   */
  uint8_t kind;
  uint8_t has_target;
  uint8_t _pad[2];
  uint32_t name_off;
  uint32_t name_len;
  /**
   * 上流ブランチ・stash のメッセージ。なければ `detail_len` が `u32::MAX`。
   */
  uint32_t detail_off;
  uint32_t detail_len;
  uint8_t target[20];
  /**
   * ローカルブランチの、上流より先・後ろにあるコミットの数。
   */
  uint32_t ahead;
  uint32_t behind;
  /**
   * 上流のリモートブランチがもうない。
   */
  uint8_t gone;
  uint8_t _pad2[3];
} AmonhenRefEntry;

typedef struct {
  uint64_t generation;
  const AmonhenRefEntry *entries;
  uint32_t count;
  const uint8_t *strings;
  /**
   * チェックアウト中のブランチ。detached HEAD なら `head_branch_len` が `u32::MAX`。
   */
  uint32_t head_branch_off;
  uint32_t head_branch_len;
  /**
   * HEAD のコミット。まだなければ `has_head` が 0。
   */
  uint8_t has_head;
  uint8_t head[20];
} AmonhenRefsView;

/**
 * 変わったファイル 1 つ。文字列は `AmonhenChangesView::strings` の中の UTF-8。
 */
typedef struct {
  /**
   * 0: 追加、1: 削除、2: 変更、3: 名前の変更、4: コピー。
   */
  uint8_t kind;
  uint8_t submodule;
  uint8_t _pad[2];
  uint32_t path_off;
  uint32_t path_len;
  /**
   * 名前を変えた・コピーしたときの元のパス。なければ `old_path_len` が `u32::MAX`。
   */
  uint32_t old_path_off;
  uint32_t old_path_len;
} AmonhenChangeEntry;

typedef struct {
  const AmonhenChangeEntry *entries;
  uint32_t count;
  const uint8_t *strings;
} AmonhenChangesView;

/**
 * 差分の 1 行。
 */
typedef struct {
  uint8_t kind;
  /**
   * `STAGED` など。
   */
  uint8_t flags;
  uint8_t _pad[2];
  /**
   * 変更前・変更後の行番号（1 始まり）。その側にない行は 0。
   */
  uint32_t old_no;
  uint32_t new_no;
  AmonhenStrRef text;
} AmonhenDiffRow;
#define AmonhenDiffRow_CONTEXT 0
#define AmonhenDiffRow_ADDED 1
#define AmonhenDiffRow_REMOVED 2
/**
 * `@@ -1,3 +1,4 @@`
 */
#define AmonhenDiffRow_HUNK 3
/**
 * コンフリクトの Current 側。
 */
#define AmonhenDiffRow_OURS 4
/**
 * コンフリクトの Incoming 側。
 */
#define AmonhenDiffRow_THEIRS 5
/**
 * コンフリクトの共通の祖先（diff3）。
 */
#define AmonhenDiffRow_BASE 6
/**
 * `<<<<<<<` などのマーカーの行。
 */
#define AmonhenDiffRow_MARKER 7
/**
 * コミットの全ファイルを並べた差分の、ファイルの見出し（文字列はパス、`old_no`・`new_no` は削除・追加の行数）。
 */
#define AmonhenDiffRow_FILE 8
/**
 * `flags`: Working Copy の HEAD と作業ツリーの差分で、この行の変更が index に入っている（次のコミットに含める）。
 */
#define AmonhenDiffRow_STAGED (1 << 0)
/**
 * `flags`: ファイルの見出しで、そのファイルの行を畳んでいる。
 */
#define AmonhenDiffRow_COLLAPSED (1 << 1)
/**
 * `flags`: ファイルの見出しで、バイナリのファイル（行の差分はない）。
 */
#define AmonhenDiffRow_BINARY (1 << 2)
/**
 * `flags`: ファイルの見出しで、まだ差分を取っていない（ファイルの多いコミット。開いたときに取る）。行数は 0。
 */
#define AmonhenDiffRow_PENDING (1 << 3)
/**
 * `flags`: ファイルの見出しで、partial clone で中身が手元にない（取りに行っていない。利用者が頼んだら取る）。
 * 行数は 0。
 */
#define AmonhenDiffRow_MISSING (1 << 4)

/**
 * 差分の行の中で強調する範囲（単語単位の変更）。位置は FE の文字列の符号単位。
 */
typedef struct {
  uint32_t row;
  uint32_t start;
  uint32_t end;
} AmonhenHighlight;

typedef struct {
  const AmonhenDiffRow *rows;
  uint32_t row_count;
  /**
   * 文字列置き場の先頭アドレス。`StrRef::buf` で引く。
   */
  const uint8_t *const *bases;
  uint32_t base_count;
  uint8_t binary;
  uint32_t added;
  uint32_t removed;
  /**
   * 削除行と追加行の組の中で、変わった単語の範囲（行の順）。
   */
  const AmonhenHighlight *highlights;
  uint32_t highlight_count;
} AmonhenDiffView;

/**
 * 差分の行の中の、構文の色付けの範囲。位置は FE の文字列の符号単位。
 */
typedef struct {
  uint32_t row;
  uint32_t start;
  uint32_t end;
  uint8_t kind;
  uint8_t _pad[3];
} AmonhenSyntaxSpan;
#define AmonhenSyntaxSpan_KEYWORD 1
#define AmonhenSyntaxSpan_STRING 2
#define AmonhenSyntaxSpan_COMMENT 3
#define AmonhenSyntaxSpan_NUMBER 4
#define AmonhenSyntaxSpan_FUNCTION 5
#define AmonhenSyntaxSpan_TYPE 6
#define AmonhenSyntaxSpan_CONSTANT 7
#define AmonhenSyntaxSpan_PROPERTY 8
#define AmonhenSyntaxSpan_ATTRIBUTE 9
#define AmonhenSyntaxSpan_TAG 10
#define AmonhenSyntaxSpan_OPERATOR 11
/**
 * `self`・`this` などの組み込みの変数や、引数。
 */
#define AmonhenSyntaxSpan_VARIABLE 12
/**
 * 文字列の中のエスケープや正規表現など。
 */
#define AmonhenSyntaxSpan_ESCAPE 13
#define AmonhenSyntaxSpan_MODULE 14

typedef struct {
  /**
   * 行の順、行の中では位置の順。
   */
  const AmonhenSyntaxSpan *spans;
  uint32_t span_count;
} AmonhenSyntaxView;

/**
 * status の 1 項目。文字列は `AmonhenStatusView::strings` の中の UTF-8。
 */
typedef struct {
  /**
   * 0: 変更、1: 名前の変更、2: コンフリクト、3: untracked。
   */
  uint8_t kind;
  /**
   * git の XY。変更なしは `.`、untracked は `?`。
   */
  uint8_t index;
  uint8_t worktree;
  uint8_t submodule;
  uint32_t path_off;
  uint32_t path_len;
  /**
   * 名前を変えたときの元のパス。なければ `orig_path_len` が `u32::MAX`。
   */
  uint32_t orig_path_off;
  uint32_t orig_path_len;
} AmonhenStatusEntry;

typedef struct {
  uint64_t generation;
  const AmonhenStatusEntry *entries;
  uint32_t count;
  const uint8_t *strings;
  /**
   * チェックアウト中のブランチ。detached HEAD なら `branch_len` が `u32::MAX`。
   */
  uint32_t branch_off;
  uint32_t branch_len;
  /**
   * 上流ブランチ（`origin/main`）。なければ `upstream_len` が `u32::MAX`。
   */
  uint32_t upstream_off;
  uint32_t upstream_len;
  uint32_t ahead;
  uint32_t behind;
} AmonhenStatusView;

/**
 * Working Copy の差分のファイルの改行（`amonhen_working_diff_line_endings`）。改行は 0: なし、1: LF、2: CRLF、
 * 3: 混在。`present` が false なら情報がない（stage 済みの差分・サブモジュール・消したファイル）。
 */
typedef struct {
  bool present;
  /**
   * git（index）に入っている形。
   */
  uint8_t index;
  uint8_t worktree;
  /**
   * index の内容を checkout したときの形。
   */
  uint8_t checkout;
  /**
   * 見せる値打ちがある（改行を変換している、または `warning`）。
   */
  bool notable;
  /**
   * 改行が混ざっている、または作業ツリーが CRLF なのに checkout すると LF になる。
   */
  bool warning;
} AmonhenLineEndings;

#ifdef __cplusplus
extern "C" {
#endif // __cplusplus

/**
 * このスレッドで最後に失敗した関数の理由（UTF-8）。次に失敗するまで有効。
 */
const char *amonhen_last_error(void);

/**
 * このスレッドで最後に失敗した関数が、partial clone で中身が手元になくて断ったのなら、その中身の ID（20 バイトずつ
 * 並べたもの。`amonhen_blob_free` で解放する）を返し、数を `count` に書く（読む画面は取りに行かない。FE は
 * 「取ってくる」を出し、押されたら `amonhen_fetch_contents` で取ってから読み直す）。ほかの理由の失敗なら NULL で、
 * `count` は 0。
 *
 * # Safety
 * `count` は書ける領域であること（NULL でもよい）。
 */
uint8_t *amonhen_last_missing(uint32_t *count);

/**
 * 手元のリポジトリの status で、git の fsmonitor（`git fsmonitor--daemon`）を使うか（macOS と Windows）。
 * リポジトリごとに daemon が常駐し、`.git` にソケットを作る。
 */
void amonhen_set_fsmonitor(bool enabled);

/**
 * 名前を変えたファイルの見せ方（git の `--stat` と同じく、共通の前と後ろをくくり出す: `src/{old.rs → new.rs}`）。
 * `amonhen_string_free` で解放する。引数が読めなければ NULL。
 *
 * # Safety
 * `old`・`new` は NUL 終端の UTF-8 であること。
 */
char *amonhen_rename_label(const char *old,
                           const char *new_);

/**
 * 共通のアイコン（`amonhen-icons`、どの FE でも同じ形）`name`（NUL 終わり）の線の数。ないアイコンなら -1。
 *
 * # Safety
 * `name` は NUL 終わりの文字列であること。
 */
int32_t amonhen_icon_shape_count(const char *name);

/**
 * 共通のアイコン `name` の `index` 本目の線。移動・直線・3 次ベジェ・閉じるの列（`amonhen_icons::Shape::segments`:
 * 操作の番号 0・1・2・3 に続けて、移動と直線は x y、ベジェは x1 y1 x2 y2 x y）を返し、その長さを `len` に、破線の
 * 長さ（なければ NULL と 0）を `dash`・`dash_len` に入れる。座標は 16×16 の格子で、線の太さは
 * `amonhen_icon_stroke_width`。返す列はプログラムが終わるまで有効で、解放しない。ないときは NULL。
 *
 * # Safety
 * `name` は NUL 終わりの文字列、`len`・`dash`・`dash_len` は書けること。
 */
const float *amonhen_icon_shape(const char *name,
                                uintptr_t index,
                                uintptr_t *len,
                                const float **dash,
                                uintptr_t *dash_len);

/**
 * 共通のアイコン `name` を、一辺 `size`（描く単位）の正方形に太さ `stroke` で描く線。縦・横の線は画素
 * （`pixel_scale` は描く単位あたりの画素の数）に合わせてある（`amonhen_icons::Icon::strokes`）。返す列は
 * `[線の数, (列の長さ, 破線の長さの数, 列…, 破線…) × 線の数]`（列は `amonhen_icon_shape` と同じ形、座標は描く単位）
 * で、長さを `len` に入れる。`amonhen_icon_strokes_free` で解放する。ないアイコンなら NULL。
 *
 * # Safety
 * `name` は NUL 終わりの文字列、`len` は書けること。
 */
float *amonhen_icon_strokes(const char *name,
                            float size,
                            float pixel_scale,
                            float stroke,
                            uintptr_t *len);

/**
 * `amonhen_icon_strokes` が返した列を解放する。
 *
 * # Safety
 * `ptr` と `len` は `amonhen_icon_strokes` が返したものであること（NULL なら何もしない）。
 */
void amonhen_icon_strokes_free(float *ptr,
                               uintptr_t len);

/**
 * 共通のアイコンの線の太さ（16×16 の格子の単位）。
 */
float amonhen_icon_stroke_width(void);

/**
 * SVG（`data` の `len` バイト）の、モバイル向けの描画部品で崩れる機能（JSON の配列。要素は
 * `{"targets": ["android"|"ios"|"flutter"|"reactNative", …], "feature", "message", "count"}`）。
 * `amonhen_string_free` で解放する。
 *
 * # Safety
 * `data` は `len` バイト読めること（`len` が 0 なら NULL でもよい）。
 */
char *amonhen_svg_lint(const uint8_t *data,
                       uintptr_t len);

/**
 * Markdown（`text`、UTF-8）を、FE が組み立てて見せるブロックの並びにした JSON（`amonhen_core::markdown::Block` の
 * 配列）。`github`（`https://github.com/owner/repo`、NULL か空なら使わない）があれば `#123`・`@user`・コミットの ID も
 * リンクにする。`amonhen_string_free` で解放する。
 *
 * # Safety
 * `text` は `len` バイト読めること、`github` は NULL か NUL 終わりの文字列であること。
 */
char *amonhen_markdown_parse(const uint8_t *text,
                             uintptr_t len,
                             const char *github);

/**
 * Markdown の図の SVG（`MarkdownBlock` の `diagram` の `svg`）に配色を当て、CoreSVG で描ける SVG にする。`scheme` は
 * 設定の「図の配色」の鍵（`syntax`・`pele`・`mermaid`・`mermaid-forest`・`mermaid-import:名前` など）、`dark` は
 * 暗い表示か、`theme` は構文の色のテーマの JSON `{"text": "#rrggbb", "background": "#rrggbb", "kinds": {…}}`
 * （`syntax` のときだけ使う）、`own` は図の中で指定したテーマ（`diagram` の `config` の JSON。設定より先）、
 * `imported` は `scheme` が読み込んだテーマのときの中身（mermaid-cli の設定の JSON）。`theme`・`own`・
 * `imported` は NULL でもよい。読めなければ NULL。`amonhen_string_free` で解放する。
 *
 * # Safety
 * `svg`・`scheme` は NUL 終わりの文字列であること、ほかは NULL か NUL 終わりの文字列であること。
 */
char *amonhen_diagram_colorize(const char *svg,
                               const char *scheme,
                               bool dark,
                               const char *theme,
                               const char *own,
                               const char *imported);

/**
 * Markdown の数式の SVG（`MarkdownBlock` の `math` の `svg`、文中の式の `math` の `svg`）に文字の色 `fg`
 * （`#rrggbb`）を当て、CoreSVG で描ける SVG にする。`\color` で決めた色はそのまま。読めなければ NULL。
 * `amonhen_string_free` で解放する。
 *
 * # Safety
 * `svg`・`fg` は NUL 終わりの文字列であること。
 */
char *amonhen_math_colorize(const char *svg,
                            const char *fg);

/**
 * 1 つの Markdown のファイルで数式を描く時間の上限を、`seconds` 秒にする（0 は上限なし）。次に読む Markdown から効く
 * （Settings > テーマ > 数式）。
 */
void amonhen_math_set_time_limit(uint64_t seconds);

/**
 * 設定の見本の図の SVG（色は `amonhen_diagram_colorize` で当てる）。描けなければ NULL。`amonhen_string_free` で
 * 解放する。
 */
char *amonhen_diagram_sample(void);

/**
 * mermaid-cli の設定ファイル（`{"theme": …, "themeVariables": {…}}`）を読み、アプリが覚える形の JSON にする
 * （`amonhen_diagram_colorize` の `imported` に渡す）。読めなければエラーを置いて NULL。`amonhen_string_free` で
 * 解放する。
 *
 * # Safety
 * `text` は NUL 終わりの文字列であること。
 */
char *amonhen_mermaid_theme_parse(const char *text);

/**
 * `amonhen_markdown_parse` と同じで、図（gantt）の日付を FE の時間帯で数える。`offset` が NULL なら UTC。
 * `context` は `offset` に渡す（この関数から戻るまで使う。どのスレッドから呼んでもよいものにする）。
 *
 * # Safety
 * `amonhen_markdown_parse` と同じ。`offset` は、`context` を渡してどのスレッドから呼んでもよいこと。
 */
char *amonhen_markdown_parse_in_zone(const uint8_t *text,
                                     uintptr_t len,
                                     const char *github,
                                     const void *context,
                                     double (*offset)(const void *context, double utc_ms));

/**
 * `amonhen_markdown_parse_in_zone` と同じで、DOT の図の画像（ノードの `image`・表の `<IMG>`）を FE から読む。
 * `path` は Markdown のファイルのパス（リポジトリの根から、NUL 終わり）。図の中の画像は、そのファイルのフォルダ
 * からの相対パスだけを読む（URL・絶対パス・根より上は読まない）。`read` は、リポジトリの根からのパスの中身を、
 * そのファイルと同じコミットから読み、読めれば `sink(sink_context, data, len)` を 1 回呼ぶ（読めなければ呼ばずに
 * 戻る）。`read` は図を描くスレッド（メインではない）から、この関数から戻るまでに呼ばれる。`path` か `read` が
 * NULL なら画像は読まない。
 *
 * # Safety
 * `amonhen_markdown_parse_in_zone` と同じ。`path` は NULL か NUL 終わりの文字列、`read` は `image_context` を
 * 渡してどのスレッドから呼んでもよいこと。
 */
char *amonhen_markdown_parse_with_images(const uint8_t *text,
                                         uintptr_t len,
                                         const char *github,
                                         const void *context,
                                         double (*offset)(const void *context, double utc_ms),
                                         const char *path,
                                         const void *image_context,
                                         void (*read)(const void *context,
                                                      const char *path,
                                                      AmonhenImageSink sink,
                                                      void *sink_context));

/**
 * 前 `before`（`before_len` バイト）から後 `after` への、整形した Markdown の差分（Working Copy の差分の
 * プレビュー）。コアの `markdown::diff_json_with_images` の JSON（`{change, block, before?}` の配列。`change` は
 * same・added・removed・changed）を返す（`amonhen_string_free` で解放する）。ほかの引数は
 * `amonhen_markdown_parse_with_images` と同じ。
 *
 * # Safety
 * `amonhen_markdown_parse_with_images` と同じ。`before`・`after` はそれぞれの長さだけ読めること（長さ 0 なら NULL でよい）。
 */
char *amonhen_markdown_diff_with_images(const uint8_t *before,
                                        uintptr_t before_len,
                                        const uint8_t *after,
                                        uintptr_t after_len,
                                        const char *github,
                                        const void *context,
                                        double (*offset)(const void *context, double utc_ms),
                                        const char *path,
                                        const void *image_context,
                                        void (*read)(const void *context,
                                                     const char *path,
                                                     AmonhenImageSink sink,
                                                     void *sink_context));

/**
 * この機械の git の版（`2.39.5`）。読めなければ NULL。`amonhen_string_free` で解放する。git を起動する
 * ことがあるので（初めの 1 回だけ）、裏のスレッドで呼ぶ。
 */
char *amonhen_git_version(void);

/**
 * この機械で署名に使える鍵（`format` は `openpgp`・`ssh`・`x509`）。JSON の配列（`id`・`label`・`emails`）。
 * 読めなければ NULL（`amonhen_last_error` に理由）。`amonhen_string_free` で解放する。gpg などを起動するので、
 * 裏のスレッドで呼ぶ。
 *
 * # Safety
 * `format` は NUL 終端の UTF-8 文字列であること。
 */
char *amonhen_signing_keys(const char *format);

/**
 * この機械の `path` のフォルダの中身（`~` 可）。JSON（`path`・`home`・`entries`。コアの `listDirectory` と同じ形）。
 * 読めなければ NULL（`amonhen_last_error` に理由）。`amonhen_string_free` で解放する。
 *
 * # Safety
 * `path` は NUL 終端の UTF-8 文字列であること。
 */
char *amonhen_list_directory(const char *path);

/**
 * この機械のユーザー全体（`git config --global`）の `key` の値。なければ、または読めなければ NULL（読めなければ
 * `amonhen_last_error` に理由）。`amonhen_string_free` で解放する。git を起動するので、裏のスレッドで呼ぶ。
 *
 * # Safety
 * `key` は NUL 終端の UTF-8 文字列であること。
 */
char *amonhen_global_config(const char *key);

/**
 * この機械のユーザー全体（`git config --global`）の `key` を変える。`value` が NULL なら消す。失敗したら false
 * （理由は `amonhen_last_error`）。git を起動するので、裏のスレッドで呼ぶ。
 *
 * # Safety
 * `key` は NUL 終端の UTF-8 文字列、`value` は NULL か NUL 終端の UTF-8 文字列であること。
 */
bool amonhen_set_global_config(const char *key,
                               const char *value);

/**
 * SSH 先のフォルダの下のリポジトリを探す（リポジトリの一覧の、SSH 先のスキャンするフォルダ）。`location` は
 * `ssh://[user@]host[:port]/path`。エンジンの用意は SSH 先のリポジトリを開くときと同じ（`daemon`・`daemons_dir`）。
 * `excludes` は入らないフォルダの名前を改行でつないだもの。見つけたリポジトリの場所（`ssh://host/path`）を改行で
 * つないで返す（`amonhen_string_free` で解放）。失敗したら NULL（`amonhen_last_error`）。
 *
 * `host_options` は、SSH 先ごとの選択（エンジンと、その起動のしかた。`HostOptions` の JSON）。NULL か空なら何も選んでいない。
 *
 * # Safety
 * `location`・`daemon`・`daemons_dir`・`excludes` は NUL 終端の UTF-8、`host_options` は NULL か NUL 終端の UTF-8
 * であること。
 */
char *amonhen_find_remote_repositories(const char *location,
                                       uint32_t depth,
                                       const char *excludes,
                                       const char *daemon,
                                       const char *daemons_dir,
                                       const char *host_options);

/**
 * daemon 越しのリポジトリを開く。`location` は `daemon:/path`（手元の共有の daemon。いなければ `daemon` を起動）か
 * `ssh://[user@]host[:port]/path`（SSH 先に daemon を送り込んで起動）。SSH 先に送る daemon は
 * `daemons_dir` の `amonhend-<os>-<arch>`（SSH 先が手元と同じ OS と CPU なら `daemon`）。ssh のコマンドは
 * 環境変数 `AMONHEN_SSH` で差し替えられる。`cache_dir` を渡すと History を永続化する。
 *
 * `host_options` は、SSH 先ごとの選択（エンジンと、その起動のしかた。`HostOptions` の JSON）。NULL か空なら何も選んでいない。
 * `daemon:ssh://…` なら共有の daemon に送り、daemon がエンジンを起動するときに使う。
 *
 * # Safety
 * `location`・`daemon`・`daemons_dir` は NUL 終端の UTF-8、`cache_dir`・`host_options` は NULL か NUL 終端の UTF-8
 * であること。
 */
AmonhenRepo *amonhen_repo_open_location(const char *location,
                                        const char *daemon,
                                        const char *daemons_dir,
                                        const char *cache_dir,
                                        const char *host_options);

/**
 * `path`（UTF-8）を含むリポジトリを開く。`cache_dir` を渡すと、History をそこに永続化する。
 *
 * # Safety
 * `path` は NUL 終端の文字列、`cache_dir` は NULL か NUL 終端の文字列であること。
 */
AmonhenRepo *amonhen_repo_open(const char *path,
                               const char *cache_dir);

/**
 * # Safety
 * `repo` は `amonhen_repo_open` が返したもので、まだ解放していないこと。
 */
void amonhen_repo_free(AmonhenRepo *repo);

/**
 * History を読み直して公開し、そのスナップショットを返す（`amonhen_history_release` で手放す）。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
const AmonhenHistory *amonhen_history_load(const AmonhenRepo *repo_ptr);

/**
 * History の並び順を変える（`order` は 0 が日付順、1 がトポロジー順）。公開している History があれば、
 * git を読み直さずにその順に並べ直して公開し直す（大きなリポジトリでは秒単位。裏のスレッドから呼ぶこと）。
 * 手元の共有の daemon につないでいれば、daemon の分も変える。失敗なら false。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
bool amonhen_history_set_order(const AmonhenRepo *repo_ptr,
                               uint32_t order);

/**
 * History を最初から作り直して公開し、そのスナップショットを返す（`amonhen_history_release` で手放す）。
 * 永続キャッシュを捨てる（手元の共有の daemon につないでいれば、daemon の分も）。裏のスレッドから呼ぶこと。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
const AmonhenHistory *amonhen_history_rebuild(const AmonhenRepo *repo_ptr);

/**
 * 永続キャッシュにある前回の History を公開して返す。キャッシュがなければ NULL。
 * mmap するだけなので、起動直後にメインスレッドから呼んでよい。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
const AmonhenHistory *amonhen_history_load_cached(const AmonhenRepo *repo_ptr);

/**
 * mailmap と `log.mailmap` の指紋。リポジトリが変わったときにこれが変わっていたら、作者名を出し直す（History の
 * 行を読み直す。History を作り直す必要はない）。daemon 越しなら、その側で読んだもの。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
uint64_t amonhen_repo_mailmap_fingerprint(const AmonhenRepo *repo_ptr);

/**
 * commit-graph を最新にする（`git commit-graph write --reachable`）。なければ全体を書き出して 1、
 * あれば後から増えたコミットだけを書き足して（`--split`）0、失敗したら -1 を返す。git maintenance に
 * 登録してあれば（そちらが毎時書く）何もせずに 0。利用者が設定で選んだときだけ、裏のスレッドから呼ぶこと。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
int32_t amonhen_repo_update_commit_graph(const AmonhenRepo *repo_ptr);

/**
 * 最新のスナップショット。まだ読んでいなければ NULL。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
const AmonhenHistory *amonhen_history_acquire(const AmonhenRepo *repo_ptr);

/**
 * # Safety
 * `history` は `amonhen_history_load` / `amonhen_history_acquire` が返したもので、まだ手放していないこと。
 */
void amonhen_history_release(const AmonhenHistory *history);

/**
 * # Safety
 * `history` は有効なスナップショットであること。返したポインタは手放すまで有効。
 */
AmonhenHistoryView amonhen_history_view(const AmonhenHistory *history_ptr);

/**
 * `[start, end)` 行に重なる線の添字を `out` に最大 `capacity` 個書き、全体の個数を返す。
 *
 * # Safety
 * `history` は有効なスナップショット、`out` は `capacity` 個の `u32` を書ける領域であること。
 */
uint32_t amonhen_history_edges_in(const AmonhenHistory *history_ptr,
                                  uint32_t start,
                                  uint32_t end,
                                  uint32_t *out,
                                  uint32_t capacity);

/**
 * `row` 行目のコミットの祖先を、描く範囲だけ求めるもの（`amonhen_lineage_window_extend` で伸ばし、
 * `amonhen_lineage_window_free` で解放する）。まだ何も求めていない。
 *
 * # Safety
 * `history` は有効なスナップショットであること。
 */
AmonhenLineageWindow *amonhen_lineage_window_new(const AmonhenHistory *history_ptr,
                                                 uint32_t row);

/**
 * `end` 行の手前まで求める。かかる時間は伸ばした行と線の数に比例する。
 *
 * # Safety
 * `history` は `window` を作ったときのスナップショット、`window` は有効であること。
 */
void amonhen_lineage_window_extend(AmonhenLineageWindow *window,
                                   const AmonhenHistory *history_ptr,
                                   uint32_t end);

/**
 * ここまで求めた行（含まない）。
 *
 * # Safety
 * `window` は有効であること。
 */
uint32_t amonhen_lineage_window_end(AmonhenLineageWindow *window);

/**
 * `row` 行目のコミットが祖先か（求めた範囲の外なら false）。
 *
 * # Safety
 * `window` は有効であること。
 */
bool amonhen_lineage_window_contains(AmonhenLineageWindow *window, uint32_t row);

/**
 * `edge` 番目の線を光らせ始める行（`u32::MAX` なら光らせない）。
 *
 * # Safety
 * `window` は有効であること。
 */
uint32_t amonhen_lineage_window_edge_from(AmonhenLineageWindow *window, uint32_t edge);

/**
 * # Safety
 * `window` は `amonhen_lineage_window_new` が返したもので、まだ解放していないこと。
 */
void amonhen_lineage_window_free(AmonhenLineageWindow *window);

/**
 * `start..end` 行を表示するときの、レーンごとの中心の横位置（魚眼）を `out` に書く。見えている範囲に点の
 * あるレーンを広く、線だけのレーンを細く、何もないレーンを幅 0 にする。
 * レーンの数を返す（`capacity` を超えた分は書かない）。`width` が NULL でなければ、レーン全体の幅を書く。
 *
 * # Safety
 * `history` は有効なスナップショット、`out` は `capacity` 個の `float` を書ける領域、`width` は NULL か
 * `float` を 1 つ書ける領域であること。
 */
uint32_t amonhen_history_lane_positions(const AmonhenHistory *history_ptr,
                                        uint32_t start,
                                        uint32_t end,
                                        AmonhenLaneMetrics metrics,
                                        float *out,
                                        uint32_t capacity,
                                        float *width);

/**
 * `query` に合うコミットの行（昇順、`amonhen_rows_free` で解放する）。構文は `amonhen-core` の
 * `query`（`author:` `committer:` `subject:` `message:` `commit:` `path:` `contents:` `after:` `before:`、AND・OR・括弧）。すべてのコミットを読むので
 * 裏のスレッドで呼ぶ（linux の 148 万コミットで約 1.2 秒）。新しい検索を始めるか `amonhen_search_cancel` を
 * 呼ぶと、走っている検索は NULL を返す。
 *
 * # Safety
 * `repo` と `history` は有効、`query` は NUL 終端の UTF-8 であること。
 */
AmonhenRows *amonhen_history_search(const AmonhenRepo *repo_ptr,
                                    const AmonhenHistory *history_ptr,
                                    const char *query);

/**
 * partial clone で、`query` の内容の条件（`contents:`）を探す前に取る、手元にない中身の数。取るものがあれば 1
 * を返して `count` と `more`（上限を超えたので数えるのをやめた）を書き、なければ 0、失敗（取り消しも）なら -1。
 * 履歴を辿るので裏のスレッドで呼ぶ。`amonhen_search_cancel` でやめられる。
 *
 * # Safety
 * `repo` と `history` は有効、`query` は NUL 終端の UTF-8、`count` と `more` は書けること。
 */
int32_t amonhen_history_contents_to_fetch(const AmonhenRepo *repo_ptr,
                                          const AmonhenHistory *history_ptr,
                                          const char *query,
                                          uint32_t *count,
                                          bool *more);

/**
 * 走っている検索（`amonhen_history_search`）の、そこまでに分かった行（昇順、`amonhen_rows_free` で解放する）。
 * `done` に探し終えた割合（0〜1。内容の条件がなければ 0 のまま）を書く。
 *
 * # Safety
 * `repo` は有効、`done` は書けること。
 */
AmonhenRows *amonhen_search_partial(const AmonhenRepo *repo_ptr,
                                    float *done);

/**
 * 走っている検索をやめる。
 *
 * # Safety
 * `repo` は有効であること。
 */
void amonhen_search_cancel(const AmonhenRepo *repo_ptr);

/**
 * # Safety
 * `rows` は有効であること。返したポインタは解放するまで有効。
 */
AmonhenRowsView amonhen_rows_view(const AmonhenRows *rows);

/**
 * # Safety
 * `rows` は `amonhen_history_search` が返したもので、まだ解放していないこと。
 */
void amonhen_rows_free(AmonhenRows *rows);

/**
 * `start` 行から `count` 行分の列を作る（`amonhen_chunk_free` で解放する）。
 *
 * # Safety
 * `repo` と `history` は有効であること。
 */
AmonhenChunk *amonhen_history_chunk(const AmonhenRepo *repo_ptr,
                                    const AmonhenHistory *history_ptr,
                                    uint32_t start,
                                    uint32_t count,
                                    AmonhenEncoding encoding);

/**
 * # Safety
 * `chunk` は有効であること。返したポインタは解放するまで有効。
 */
AmonhenChunkView amonhen_chunk_view(const AmonhenChunk *chunk);

/**
 * # Safety
 * `chunk` は `amonhen_history_chunk` が返したもので、まだ解放していないこと。
 */
void amonhen_chunk_free(AmonhenChunk *chunk);

/**
 * `history` で `oid`（20 バイト）が何行目か。なければ -1。
 *
 * # Safety
 * `history` は有効なスナップショット、`oid` は 20 バイト読める領域であること。
 */
int64_t amonhen_history_row_of(const AmonhenHistory *history_ptr,
                               const uint8_t *oid);

/**
 * ref の一覧を読み直して返す（`amonhen_refs_release` で手放す）。前回と同じなら同じ世代。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
const AmonhenRefs *amonhen_refs_load(const AmonhenRepo *repo_ptr);

/**
 * # Safety
 * `refs` は `amonhen_refs_load` が返したもので、まだ手放していないこと。
 */
void amonhen_refs_release(const AmonhenRefs *refs);

/**
 * # Safety
 * `refs` は有効であること。返したポインタは手放すまで有効。
 */
AmonhenRefsView amonhen_refs_view(const AmonhenRefs *refs);

/**
 * リポジトリの監視を始める。変化があると、短い間の変化をまとめてから `callback(context, 変化の種類)`
 * を監視用のスレッドから呼ぶ。`amonhen_watch_free` で止める。
 *
 * # Safety
 * `repo` は有効なリポジトリ。`callback` は `amonhen_watch_free` まで、どのスレッドから呼んでもよいこと。
 */
AmonhenWatch *amonhen_repo_watch(const AmonhenRepo *repo_ptr,
                                 void (*callback)(void*, uint32_t),
                                 void *context);

/**
 * # Safety
 * `watch` は `amonhen_repo_watch` が返したもので、まだ止めていないこと。
 */
void amonhen_watch_free(AmonhenWatch *watch);

/**
 * `commit`（20 バイト）で変わったファイル（`amonhen_changes_free` で解放する）。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`commit` は 20 バイト読める領域であること。
 */
AmonhenChanges *amonhen_commit_changes(const AmonhenRepo *repo_ptr,
                                       const uint8_t *commit);

/**
 * stash（20 バイト）の中身。untracked のファイルを含めていればそれも（`amonhen_changes_free` で解放する）。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`stash` は 20 バイト読める領域であること。
 */
AmonhenChanges *amonhen_stash_changes(const AmonhenRepo *repo_ptr,
                                      const uint8_t *stash);

/**
 * コミット `base`（20 バイト。NULL なら全ファイルの追加）から `tip`（20 バイト）への変更で変わったファイル。
 * push で送る範囲（upstream..HEAD）などに（`amonhen_changes_free` で解放する）。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`base` は NULL か 20 バイト読める領域、`tip` は 20 バイト読める領域であること。
 */
AmonhenChanges *amonhen_range_changes(const AmonhenRepo *repo_ptr,
                                      const uint8_t *base,
                                      const uint8_t *tip);

/**
 * # Safety
 * `changes` は有効であること。返したポインタは解放するまで有効。
 */
AmonhenChangesView amonhen_changes_view(const AmonhenChanges *changes);

/**
 * # Safety
 * `changes` は `amonhen_commit_changes` が返したもので、まだ解放していないこと。
 */
void amonhen_changes_free(AmonhenChanges *changes);

/**
 * `changes` の `index` 番目のファイルの差分（`amonhen_diff_free` で解放する）。
 *
 * # Safety
 * `repo` と `changes` は有効であること。
 */
AmonhenDiff *amonhen_file_diff(const AmonhenRepo *repo_ptr,
                               const AmonhenChanges *changes,
                               uint32_t index,
                               AmonhenEncoding encoding);

/**
 * blob `oid`（20 バイト）の中身。長さを `len` に書く（`amonhen_blob_free` で解放する）。読めなければ NULL
 * （`amonhen_last_error`）。画像の比較や、その時点の画像を見せるのに使う。
 *
 * # Safety
 * `repo` は有効、`oid` は 20 バイトを読める領域、`len` は書ける領域であること。
 */
uint8_t *amonhen_blob_read(const AmonhenRepo *repo_ptr,
                           const uint8_t *oid,
                           uintptr_t *len);

/**
 * 作業ツリーの `path`（リポジトリの根から、NUL 終わりの UTF-8）のファイルの中身。長さを `len` に書く
 * （`amonhen_blob_free` で解放する）。読めなければ NULL（`amonhen_last_error`）。裏のスレッドで呼ぶ。
 *
 * # Safety
 * `repo` は有効、`path` は NUL 終わりの文字列、`len` は書ける領域であること。
 */
uint8_t *amonhen_worktree_file(const AmonhenRepo *repo_ptr,
                               const char *path,
                               uintptr_t *len);

/**
 * `changes` の `index` 番目のファイルの、変更前（`after` が false）か変更後の中身（`amonhen_blob_free` で解放
 * する）。その側にない（追加の前・削除の後）なら NULL で、`len` は 0。
 *
 * # Safety
 * `repo` と `changes` は有効、`len` は書ける領域であること。
 */
uint8_t *amonhen_change_blob(const AmonhenRepo *repo_ptr,
                             const AmonhenChanges *changes,
                             uint32_t index,
                             bool after,
                             uintptr_t *len);

/**
 * SVG（`data` の `len` バイト）が、モバイル向けの描画部品 `target`（0 Android・1 iOS・2 flutter_svg・
 * 3 react-native-svg）でどう見えるか（コアの `svgmobile::preview`）。描ける SVG を返し、長さを `out_len` に書く
 * （`amonhen_blob_free` で解放する）。部品が読めない SVG なら NULL。`info` に JSON
 * `{"title", "caption", "messages": [...], "error": 文字列か null, "exact": bool}` を書く（`amonhen_string_free`
 * で解放する）。
 *
 * # Safety
 * `data` は `len` バイト読めること（`len` が 0 なら NULL でもよい）。`out_len` と `info` は書けること（NULL でもよい）。
 */
uint8_t *amonhen_svg_preview(const uint8_t *data,
                             uintptr_t len,
                             uint8_t target,
                             uintptr_t *out_len,
                             char **info);

/**
 * 透けた絵の下の市松模様を暗くするのが既定か（コアの `checker::Tone`）。`pixels` は `height` 行 × `stride` バイトの、
 * 不透明度を掛けた RGBA（`bgra` なら BGRA）の画素。比べる 2 枚は 1 つの画素の並びに並べて渡す。`transparent` に
 * 透けた画素があったか（なければ市松模様は見えない）を書く。
 *
 * # Safety
 * `pixels` は `height * stride` バイト読めること（NULL なら何も数えない）。`transparent` は書けること（NULL でもよい）。
 */
bool amonhen_checker_dark(const uint8_t *pixels,
                          uintptr_t width,
                          uintptr_t height,
                          uintptr_t stride,
                          bool bgra,
                          bool *transparent);

/**
 * `path`（NUL で終わる UTF-8）の中身（`data` の `len` バイト）が、History の「すべてのファイル」で絵にする Android の
 * VectorDrawable か（`.xml` で、根が `<vector>` か `<animated-vector>`。頭だけを見る）。
 *
 * # Safety
 * `path` は NUL で終わる文字列、`data` は `len` バイト読めること（`len` が 0 なら NULL でもよい）。
 */
bool amonhen_is_vector_drawable(const char *path,
                                const uint8_t *data,
                                uintptr_t len);

/**
 * コミット `commit`（20 バイト）の `path` の Android の VectorDrawable（中身 `data` の `len` バイト）を、描ける SVG
 * にする（コアの `Repository::vector_drawable`。色の参照は同じコミットのリソースから引く）。SVG を返し、長さを
 * `out_len` に書く（`amonhen_blob_free` で解放する）。描けなければ NULL で、理由は `amonhen_last_error`。`notes` に
 * 絵の下に添える説明の JSON の配列（文字列）を書く（`amonhen_string_free` で解放する）。引けない色は `fallback`
 * （画面の文字の色の `#rrggbb`。NULL なら灰色）で描く。`dark` なら暗い外観の資源（`values-night` など）を先に
 * 引く。裏のスレッドで呼ぶ。
 *
 * # Safety
 * `repo` は有効、`commit` は 20 バイトを読める領域、`path` は NUL で終わる UTF-8、`data` は `len` バイト読めること。
 * `fallback` は NULL か NUL で終わる UTF-8。`out_len` と `notes` は書けること（NULL でもよい）。
 */
uint8_t *amonhen_vector_drawable(const AmonhenRepo *repo_ptr,
                                 const uint8_t *commit,
                                 const char *path,
                                 const uint8_t *data,
                                 uintptr_t len,
                                 const char *fallback,
                                 bool dark,
                                 uintptr_t *out_len,
                                 char **notes);

/**
 * `amonhen_vector_drawable` の、色の参照などを作業ツリーのファイルから引くもの（Working Copy。コアの
 * `Repository::vector_drawable_in_worktree`）。`head` は HEAD（20 バイト。フォルダの中はその木で数える）。
 *
 * # Safety
 * `amonhen_vector_drawable` と同じ（`commit` の代わりに `head`）。
 */
uint8_t *amonhen_vector_drawable_in_worktree(const AmonhenRepo *repo_ptr,
                                             const uint8_t *head,
                                             const char *path,
                                             const uint8_t *data,
                                             uintptr_t len,
                                             const char *fallback,
                                             bool dark,
                                             uintptr_t *out_len,
                                             char **notes);

/**
 * `amonhen_blob_read`・`amonhen_change_blob` が返したものを解放する。
 *
 * # Safety
 * `data` と `len` は、それらが返した組であること（NULL ならなにもしない）。
 */
void amonhen_blob_free(uint8_t *data,
                       uintptr_t len);

/**
 * `amonhen_file_diff` の、前後 `context` 行のもの（`UINT32_MAX` ならファイル全体）。`whitespace` は行を比べるときに
 * 無視する空白（0 無視しない・1 行末・2 量の違い（`-b`）・3 すべて（`-w`））。
 *
 * # Safety
 * `repo` と `changes` は有効であること。
 */
AmonhenDiff *amonhen_file_diff_context(const AmonhenRepo *repo_ptr,
                                       const AmonhenChanges *changes,
                                       uint32_t index,
                                       uint32_t context,
                                       uint8_t whitespace,
                                       AmonhenEncoding encoding);

/**
 * `changes` のすべてのファイルの差分（`amonhen_stacked_free` で解放する）。ファイルの数だけ blob を読むので、
 * 裏のスレッドで呼ぶ。`whitespace` は `amonhen_file_diff_context` と同じ。
 *
 * # Safety
 * `repo` と `changes` は有効であること。
 */
AmonhenStacked *amonhen_stacked_diff(const AmonhenRepo *repo_ptr,
                                     const AmonhenChanges *changes,
                                     uint8_t whitespace);

/**
 * Working Copy で選んだ `count` 個のファイルの差分を、見出しの行（`DiffRow::FILE`）でつないだ表示
 * （`amonhen_diff_free` で解放する）。`collapsed` の i 番目が true のファイルは見出しだけ。HEAD と作業ツリーの
 * 差分の行には `STAGED` の印が付く。ファイルの行は、見出しの次の行からそのファイルの差分の行と同じ順。
 *
 * # Safety
 * `diffs` は `count` 個の有効な `amonhen_working_diff` の結果、`collapsed` は `count` 個の `bool` を読めること。
 */
AmonhenDiff *amonhen_working_stacked_view(const AmonhenWorkingDiff *const *diffs,
                                          const bool *collapsed,
                                          uint32_t count,
                                          AmonhenEncoding encoding);

/**
 * 全ファイルを見出しの行（`DiffRow::FILE`）でつないだ差分の表示（`amonhen_diff_free` で解放する。
 * `amonhen_diff_view`・`amonhen_diff_syntax` が使える）。`collapsed` の i 番目が true のファイルは見出しだけ。
 *
 * # Safety
 * `stacked` は有効、`collapsed` は `count` 個の `bool` を読める領域（`count` が 0 なら NULL でもよい）であること。
 */
AmonhenDiff *amonhen_stacked_view(const AmonhenStacked *stacked,
                                  const bool *collapsed,
                                  uint32_t count,
                                  AmonhenEncoding encoding);

/**
 * `stacked` の `file` 番目のファイルの差分を、前後 `context` 行で取り直す（`UINT32_MAX` ならファイル全体）。
 * まだ差分を取っていないファイル（見出しの `PENDING`）なら、ここで取る。表示は `amonhen_stacked_view` で作り直す。
 * 読めなければ false（`amonhen_last_error`）。
 *
 * # Safety
 * `repo` と `stacked` は有効で、`stacked` をほかのスレッドで同時に使っていないこと。
 */
bool amonhen_stacked_set_context(const AmonhenRepo *repo_ptr,
                                 AmonhenStacked *stacked,
                                 uint32_t file,
                                 uint32_t context);

/**
 * `stacked` の `files`（`count` 個）のうち、まだ差分を取っていないファイルの変更を写す（`amonhen_pending_diffs_free`
 * で解放する）。なければ NULL。`amonhen_pending_diffs_load` で裏のスレッドで取り、`amonhen_stacked_fill` で入れる。
 *
 * # Safety
 * `stacked` は有効、`files` は `count` 個の `u32` であること。
 */
AmonhenPendingDiffs *amonhen_stacked_pending(const AmonhenStacked *stacked,
                                             const uint32_t *files,
                                             uint32_t count);

/**
 * `pending` の差分を、頼んだ順に前から取る（共有の daemon につないでいれば要求は 1 回で、daemon ができたファイルから
 * 少しずつ返す）。終わるまで戻らないので、裏のスレッドで呼ぶ。差分が届くと `ready(context)` で知らせる（呼ぶのは
 * 裏のスレッド。入れるまで知らせは 1 回だけ）。届いた差分は `amonhen_stacked_fill` で入れる。読めない・取り消したら false
 * （`amonhen_last_error`。それまでに届いた差分は入れられる）。
 *
 * # Safety
 * `repo` と `pending` は有効で、終わるまで解放しないこと。`ready` は `context` とともに、ほかのスレッドから呼べること。
 */
bool amonhen_pending_diffs_load(const AmonhenRepo *repo_ptr,
                                const AmonhenPendingDiffs *pending,
                                void (*ready)(void *context),
                                void *context);

/**
 * `amonhen_pending_diffs_load` を取り消す（残りのファイルは取らない。daemon にも取り消しを送る）。どのスレッドから
 * 呼んでもよい。
 *
 * # Safety
 * `pending` は有効であること。
 */
void amonhen_pending_diffs_cancel(const AmonhenPendingDiffs *pending);

/**
 * `amonhen_pending_diffs_load` で届いた差分を `stacked` に入れ（その間にほかで取ったファイルはそのまま）、入れた
 * ファイルの番号を `out`（`capacity` 個まで）に書いて、その数を返す。表示は `amonhen_stacked_view` で作り直す。
 *
 * # Safety
 * `stacked` と `pending` は有効で、`stacked` をほかのスレッドで同時に使っていないこと。`out` は `capacity` 個の
 * `u32` を書ける所であること。
 */
uint32_t amonhen_stacked_fill(AmonhenStacked *stacked,
                              const AmonhenPendingDiffs *pending,
                              uint32_t *out,
                              uint32_t capacity);

/**
 * `amonhen_stacked_pending` で写したものを解放する。
 *
 * # Safety
 * `pending` は `amonhen_stacked_pending` が返したもので、まだ解放していないこと（NULL は何もしない）。
 */
void amonhen_pending_diffs_free(AmonhenPendingDiffs *pending);

/**
 * コミット `commit`（20 バイト）の `path` の中身を、変わっていない行として並べた表示（`amonhen_diff_free` で
 * 解放する）。History の「すべてのファイル」で、このコミットで変えていないファイルを開く。
 *
 * # Safety
 * `repo` は有効、`commit` は 20 バイトを読める領域、`path` は NUL で終わる UTF-8 であること。
 */
AmonhenDiff *amonhen_tree_file(const AmonhenRepo *repo_ptr,
                               const uint8_t *commit,
                               const char *path,
                               AmonhenEncoding encoding);

/**
 * History で選んだコミット（`rows` は行、順不同）の全ファイルの差分（`amonhen_stacked_free` で解放する）。
 * `kind` に見せ方を書く: 0 は first-parent でつながる範囲（一番古いものの親から一番新しいものまで）、1 はつながって
 * いない 2 つ（古いほうから新しいほうまで）、2 はとびとびの 3 つ以上（コミットごとの差分を、見出し
 * 「パス — 短い ID」でパス順に）。`pair` は 2 つのときの取り方: 0 は古いほうから新しいほう、1 は逆、2 は共通の
 * 祖先から新しいほう（A...B）。`whitespace` は `amonhen_file_diff_context` と同じ。裏のスレッドで呼ぶ。
 *
 * # Safety
 * `repo` と `history` は有効、`rows` は `count` 個の `u32`、`kind` は書き込める `u8` であること。
 */
AmonhenStacked *amonhen_selection_diff(const AmonhenRepo *repo_ptr,
                                       const AmonhenHistory *history_ptr,
                                       const uint32_t *rows,
                                       uint32_t count,
                                       uint8_t pair,
                                       uint8_t whitespace,
                                       uint8_t *kind);

/**
 * ファイルの数。
 *
 * # Safety
 * `stacked` は有効であること。
 */
uint32_t amonhen_stacked_count(const AmonhenStacked *stacked);

/**
 * `file` 番目のファイルの、差分の前（`after` が false）か後の中身（`amonhen_blob_free` で解放する。画像の比較・
 * 差分のプレビュー）。その側にない・まだ差分を取っていない・中身が手元にないなら NULL で、`len` は 0。
 *
 * # Safety
 * `stacked` は有効、`len` は書ける領域であること。
 */
uint8_t *amonhen_stacked_blob(const AmonhenStacked *stacked,
                              uint32_t file,
                              bool after,
                              uintptr_t *len);

/**
 * partial clone で読む画面が取りに行かなかった中身（`amonhen_last_missing` の ID、`count` 個の 20 バイト）を、
 * 利用者が頼んだので取ってくる（まとめて 1 回で）。裏のスレッドで呼ぶ。取れなければ false（`amonhen_last_error`）。
 *
 * # Safety
 * `repo` は有効、`ids` は `count` × 20 バイトを読める領域であること（`count` が 0 なら NULL でもよい）。
 */
bool amonhen_fetch_contents(const AmonhenRepo *repo_ptr,
                            const uint8_t *ids,
                            uint32_t count);

/**
 * partial clone で中身が手元になく、差分を取っていないファイルの数（見出しの `MISSING`。FE は「取ってくる」の
 * 帯を出す）。
 *
 * # Safety
 * `stacked` は有効であること。
 */
uint32_t amonhen_stacked_missing(const AmonhenStacked *stacked);

/**
 * `stacked` の手元になかった中身を取ってきて、それらのファイルの差分を取る（利用者が「取ってくる」を押した
 * とき。まとめて 1 回で取る）。表示は `amonhen_stacked_view` で作り直す。裏のスレッドで呼ぶ。取れなければ false
 * （`amonhen_last_error`）。
 *
 * # Safety
 * `repo` と `stacked` は有効で、`stacked` をほかのスレッドで同時に使っていないこと。
 */
bool amonhen_stacked_fetch_missing(const AmonhenRepo *repo_ptr,
                                   AmonhenStacked *stacked);

/**
 * `stacked` の、中身が手元になかったファイルのうち、その後ほかの画面で取って手元にそろったものの差分を取る（取り
 * には行かない。すべてのファイルから変更に戻ったとき）。表示は `amonhen_stacked_view` で作り直す。裏のスレッドで
 * 呼ぶ。読めなければ false（`amonhen_last_error`）。
 *
 * # Safety
 * `repo` と `stacked` は有効で、`stacked` をほかのスレッドで同時に使っていないこと。
 */
bool amonhen_stacked_refresh_missing(const AmonhenRepo *repo_ptr,
                                     AmonhenStacked *stacked);

/**
 * `file` 番目のファイルが生成物か（最初は畳む）。`.gitattributes` の `linguist-generated`、なければ lock ファイルなど。
 *
 * # Safety
 * `stacked` は有効であること。
 */
bool amonhen_stacked_generated(const AmonhenStacked *stacked,
                               uint32_t file);

/**
 * # Safety
 * `stacked` は `amonhen_stacked_diff` が返したもので、まだ解放していないこと。
 */
void amonhen_stacked_free(AmonhenStacked *stacked);

/**
 * # Safety
 * `diff` は有効であること。返したポインタは解放するまで有効。
 */
AmonhenDiffView amonhen_diff_view(const AmonhenDiff *diff);

/**
 * # Safety
 * `diff` は `amonhen_file_diff` が返したもので、まだ解放していないこと。
 */
void amonhen_diff_free(AmonhenDiff *diff);

/**
 * 差分の構文の色付け（`amonhen_syntax_free` で解放する）。ファイル全体を解析するので、差分を表示してから
 * 裏のスレッドで呼ぶ。言語がわからなければ空。
 *
 * # Safety
 * `diff` は `amonhen_file_diff`・`amonhen_conflict_view` が返したもので、まだ解放していないこと。
 */
AmonhenSyntax *amonhen_diff_syntax(const AmonhenDiff *diff);

/**
 * # Safety
 * `diff` は `amonhen_working_diff` が返したもので、まだ解放していないこと。
 */
AmonhenSyntax *amonhen_working_diff_syntax(const AmonhenWorkingDiff *diff);

/**
 * テキスト全体の構文の色付け（`amonhen_syntax_free` で解放する）。範囲はテキストの先頭からの UTF-16 の
 * 位置で、`row` は 0。言語は `path` の拡張子で決め、わからなければ空。時間がかかるので裏のスレッドで呼ぶ。
 *
 * # Safety
 * `path` は NUL 終端の UTF-8、`text` は `len` バイト読める（`len` が 0 なら NULL でもよい）こと。
 */
AmonhenSyntax *amonhen_text_syntax(const char *path,
                                   const uint8_t *text,
                                   uintptr_t len);

/**
 * # Safety
 * `syntax` は有効であること。返したポインタは解放するまで有効。
 */
AmonhenSyntaxView amonhen_syntax_view(const AmonhenSyntax *syntax);

/**
 * # Safety
 * `syntax` は `amonhen_diff_syntax`・`amonhen_working_diff_syntax`・`amonhen_text_syntax` が返したもので、
 * まだ解放していないこと。
 */
void amonhen_syntax_free(AmonhenSyntax *syntax);

/**
 * `history` の `row` 行目のコミット ID を `out`（20 バイト）に書く。範囲外なら false。
 *
 * # Safety
 * `history` は有効なスナップショット、`out` は 20 バイト書ける領域であること。
 */
bool amonhen_history_commit_id(const AmonhenHistory *history_ptr,
                               uint32_t row,
                               uint8_t *out);

/**
 * 作業ツリーと index の状態を読み直す（`amonhen_status_release` で手放す）。前回と同じなら同じ世代。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
const AmonhenStatus *amonhen_status_load(const AmonhenRepo *repo_ptr);

/**
 * # Safety
 * `status` は `amonhen_status_load` が返したもので、まだ手放していないこと。
 */
void amonhen_status_release(const AmonhenStatus *status);

/**
 * # Safety
 * `status` は有効であること。返したポインタは手放すまで有効。
 */
AmonhenStatusView amonhen_status_view(const AmonhenStatus *status);

/**
 * `status` の `index` 番目のファイルの差分。`staged` なら HEAD と index、そうでなければ index と作業ツリー
 * （`amonhen_working_diff_free` で解放する）。`whitespace` は `amonhen_file_diff_context` と同じで、無視した差分は
 * 行ごとの stage・破棄に使えない。`context` は前後の行数（`u32::MAX` ならファイル全体）。`open` が NULL でなければ、
 * 変更のない所を少しずつ開いたり閉じたりできる形にする。`open` は `open_count` 組の「隙間の番号・上から見せる
 * 行数・下から見せる行数」（hunk の見出しの行は置かず、隙間ごとに隙間の行を置く。`old_no` が隠している行数、
 * `new_no` が見せている行数、文字は関数名）。
 *
 * # Safety
 * `repo` と `status` は有効であること。`open` は NULL か、`open_count * 3` 個の値を読めること。
 */
AmonhenWorkingDiff *amonhen_working_diff(const AmonhenRepo *repo_ptr,
                                         const AmonhenStatus *status,
                                         uint32_t index,
                                         bool staged,
                                         uint32_t context,
                                         const uint32_t *open,
                                         uint32_t open_count,
                                         uint8_t whitespace,
                                         AmonhenEncoding encoding);

/**
 * `status` の `index` 番目のファイルの、HEAD と作業ツリーの差分。変更の行ごとに、index に入っているかを
 * `DiffRow` の `flags`（`STAGED`）で示す（`amonhen_working_diff_free` で解放する）。index がその形で表せない
 * ファイルでは、`amonhen_last_error` を空にして NULL を返す（FE は `amonhen_working_diff` で 2 つに分けて見せる）。
 * `context` は前後の行数（`u32::MAX` ならファイル全体）。`open` と `open_count` は `amonhen_working_diff` と同じ。
 *
 * # Safety
 * `repo` と `status` は有効であること。`open` は NULL か、`open_count * 3` 個の値を読めること。
 */
AmonhenWorkingDiff *amonhen_working_diff_combined(const AmonhenRepo *repo_ptr,
                                                  const AmonhenStatus *status,
                                                  uint32_t index,
                                                  uint32_t context,
                                                  const uint32_t *open,
                                                  uint32_t open_count,
                                                  AmonhenEncoding encoding);

/**
 * Working Copy の差分の、前（`after` が false）か後の中身（`amonhen_blob_free` で解放する。画像の比較など）。
 * 空なら NULL で、`len` は 0。
 *
 * # Safety
 * `diff` は `amonhen_working_diff` が返したもので、まだ解放していないこと。`len` は書ける領域であること。
 */
uint8_t *amonhen_working_diff_blob(const AmonhenWorkingDiff *diff,
                                   bool after,
                                   uintptr_t *len);

/**
 * # Safety
 * `diff` は `amonhen_working_diff` が返したもので、まだ解放していないこと。
 */
AmonhenLineEndings amonhen_working_diff_line_endings(const AmonhenWorkingDiff *diff);

/**
 * かかっている改行の変換（`text=auto eol=crlf`・`core.autocrlf=true` など。`amonhen_string_free` で解放する）。
 * 見せる値打ちがないとき・変換がないときは NULL。
 *
 * # Safety
 * `diff` は `amonhen_working_diff` が返したもので、まだ解放していないこと。
 */
char *amonhen_working_diff_line_ending_rule(const AmonhenWorkingDiff *diff);

/**
 * # Safety
 * `diff` は有効であること。返したポインタは解放するまで有効。
 */
AmonhenDiffView amonhen_working_diff_view(const AmonhenWorkingDiff *diff);

/**
 * # Safety
 * `diff` は `amonhen_working_diff` が返したもので、まだ解放していないこと。
 */
void amonhen_working_diff_free(AmonhenWorkingDiff *diff);

/**
 * `paths` の変更（追加・削除を含む）を stage する。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`paths` は NUL 終端の文字列 `count` 個の配列であること。
 */
bool amonhen_stage(const AmonhenRepo *repo_ptr,
                   const char *const *paths_ptr,
                   uint32_t count);

/**
 * `paths` を unstage する（index を HEAD の状態に戻す）。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`paths` は NUL 終端の文字列 `count` 個の配列であること。
 */
bool amonhen_unstage(const AmonhenRepo *repo_ptr,
                     const char *const *paths_ptr,
                     uint32_t count);

/**
 * `diff` の `rows` 行目の変更だけを stage する（stage 済みの差分なら unstage する）。
 *
 * # Safety
 * `repo` と `diff` は有効、`rows` は `count` 個の `u32` を読める領域であること。
 */
bool amonhen_stage_rows(const AmonhenRepo *repo_ptr,
                        const AmonhenWorkingDiff *diff,
                        const uint32_t *rows,
                        uint32_t count);

/**
 * `amonhen_working_diff_combined` の差分の `rows` 行目の変更を、`staged` なら index に入れ、そうでなければ外す。
 *
 * # Safety
 * `repo` と `diff` は有効、`rows` は `count` 個の `u32` を読める領域であること。
 */
bool amonhen_set_rows_staged(const AmonhenRepo *repo_ptr,
                             const AmonhenWorkingDiff *diff,
                             const uint32_t *rows,
                             uint32_t count,
                             bool staged);

/**
 * stage した変更をコミットする。`amend` なら直前のコミットを作り直す。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`message` は NUL 終端の文字列であること。
 */
bool amonhen_commit(const AmonhenRepo *repo_ptr, const char *message, bool amend);

/**
 * JSON の命令（`{"op":"merge","rev":"topic"}` など）を実行し、JSON の結果
 * （`{"ok":true,"outcome":"done"}` か `{"ok":false,"error":"…"}`）を返す。結果は
 * `amonhen_string_free` で解放する。頻度の低い操作はすべてここを通す。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`command` は NUL 終端の UTF-8 文字列であること。
 */
char *amonhen_command(const AmonhenRepo *repo_ptr,
                      const char *command);

/**
 * Activity の記録（git の起動とコマンドの実行、古い順、最大 1000 件）の JSON の配列。`amonhen_string_free` で
 * 解放する。
 */
char *amonhen_activity(void);

/**
 * 手元で走っている操作（Activity の記録の番号 `seq`）を取り消す。取り消せれば true。
 */
bool amonhen_activity_cancel(uint64_t seq);

/**
 * `url` を `dest`（まだないフォルダ）に clone する。`filter`（NULL・空でなければ `--filter`。`blob:none` など）、
 * `depth`（0 でなければ `--depth`）、`sparse`（`--sparse`。根のファイルだけを取り出す。git 2.27 から）で取得する
 * 範囲と取り出すものを決め、`branch`（NULL・空でなければ `-b`）で取り出すブランチを決める（`url` が HEAD のない
 * bundle なら、決めなくても main・master・最初のブランチ）。`recurse_submodules` なら submodule も取り出す
 * （`--recurse-submodules`）。失敗したら false（理由は `amonhen_last_error`）。
 * 時間がかかるので裏のスレッドで呼ぶ。
 *
 * # Safety
 * `url` と `dest` は NUL 終端の UTF-8 文字列、`filter` と `branch` は NULL か NUL 終端の UTF-8 文字列であること。
 */
bool amonhen_clone(const char *url,
                   const char *dest,
                   const char *filter,
                   uint32_t depth,
                   bool sparse,
                   const char *branch,
                   bool recurse_submodules);

/**
 * `path` が bundle のファイルなら、その見出しの JSON（`refs`: 入っている ref、`head`: HEAD が入っているか、
 * `prerequisites`: 前提のコミットの数（あれば clone できない）、`branch`: HEAD がないとき取り出すブランチ）。
 * bundle でなければ NULL。解放は `amonhen_string_free`。
 *
 * # Safety
 * `path` は NUL 終端の UTF-8 文字列であること。
 */
char *amonhen_bundle_info(const char *path);

/**
 * `path` のリポジトリの軽い状態（リポジトリの一覧に出す）。行に分けた文字列で、順にブランチ（detached なら
 * 空）、上流があれば 1、ahead、behind、変更のあるファイルの数（untracked も数える）。読めなければ NULL。
 * `amonhen_string_free` で解放する。git を 1 回起動するので、裏のスレッドで呼ぶ。
 *
 * # Safety
 * `path` は NUL 終端の UTF-8 文字列であること。
 */
char *amonhen_peek(const char *path);

/**
 * # Safety
 * `s` は `amonhen_command`・`amonhen_peek` が返したもので、まだ解放していないこと。
 */
void amonhen_string_free(char *s);

/**
 * `diff` の `rows` 行目の変更を作業ツリーから取り除く（Undo できる）。stage していない差分にだけ使える。
 *
 * # Safety
 * `repo` と `diff` は有効、`rows` は `count` 個の `u32` を読める領域であること。
 */
bool amonhen_discard_rows(const AmonhenRepo *repo_ptr,
                          const AmonhenWorkingDiff *diff,
                          const uint32_t *rows,
                          uint32_t count);

/**
 * 作業ツリーのルート（`amonhen_string_free` で解放する）。bare リポジトリなら NULL。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
char *amonhen_repo_workdir(const AmonhenRepo *repo_ptr);

/**
 * 覚えていた署名の検証の結果を捨てる（ほかのリポジトリや Settings > Git・SSH Hosts で検証の設定 `gpg.*` を
 * 書いたとき。次に頼まれたら検証し直す）。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
void amonhen_repo_forget_signatures(const AmonhenRepo *repo_ptr);

/**
 * daemon 越しのリポジトリのコミットの署名を、手元の鍵で検証するか（false なら SSH 先の git と鍵で検証する）。
 * 手元のリポジトリには効かない（いつも手元で検証する）。変えると、覚えていた検証の結果は捨てる。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
void amonhen_repo_set_local_signature_check(const AmonhenRepo *repo_ptr,
                                            bool local);

/**
 * daemon とのつながりの様子。手元のリポジトリなら -1、つながっていれば 0、切れていれば 1 を返す。
 * `received`・`sent` が NULL でなければ、これまでに受け取った・送ったバイト数を書く。切れた理由は
 * `amonhen_repo_disconnect_reason` で読む。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`received`・`sent` は NULL か書き込める `u64` を指すこと。
 */
int32_t amonhen_repo_connection(const AmonhenRepo *repo_ptr,
                                uint64_t *received,
                                uint64_t *sent);

/**
 * SSH 先で使っているエンジンと、その用意のしかた（`amonhen_string_free` で解放する）。SSH のつながりでなければ NULL。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
char *amonhen_repo_remote_engine(const AmonhenRepo *repo_ptr);

/**
 * daemon との接続が切れた理由（`amonhen_string_free` で解放する）。切れていなければ NULL。
 *
 * # Safety
 * `repo` は有効なリポジトリであること。
 */
char *amonhen_repo_disconnect_reason(const AmonhenRepo *repo_ptr);

/**
 * コンフリクトのある作業ツリーのファイルを、差分と同じ形の行にする（`amonhen_diff_free` で解放する）。
 * 行の `kind` は Current・Incoming・Base・マーカーを表し、コンフリクトの行の `old_no` はその番号 + 1。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`path` は NUL 終端の UTF-8 文字列であること。
 */
AmonhenDiff *amonhen_conflict_view(const AmonhenRepo *repo_ptr,
                                   const char *path,
                                   AmonhenEncoding encoding);

/**
 * `git range-diff` の差分の差分（`rangeDiff` の答えの `diff` の行を `\n` でつないだもの）を、差分と同じ形の行に
 * する（`amonhen_diff_free` で解放する）。外側の記号で行の種類を決め、文字列はそれぞれの版のパッチの行。
 *
 * # Safety
 * `text` は NUL 終端の UTF-8 文字列であること。
 */
AmonhenDiff *amonhen_range_diff_view(const char *text,
                                     AmonhenEncoding encoding);

/**
 * `tips`（20 バイトの ID が `count` 個）から辿れるコミットだけの History（ブランチで絞り込む）。
 * `amonhen_history_release` で手放す。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`tips` は `count * 20` バイト読める領域であること。
 */
const AmonhenHistory *amonhen_history_filtered(const AmonhenRepo *repo_ptr,
                                               const uint8_t *tips,
                                               uint32_t count);

/**
 * マージ済みブランチを折りたたんだ History。`all` なら全ブランチ、そうでなければ `tips`（20 バイトの ID が
 * `count` 個）から辿れるものだけ。`folded` なら merge を既定でたたみ、`except`（20 バイトの ID が
 * `except_count` 個）の merge はその逆にする。`amonhen_history_release` で手放す。
 *
 * # Safety
 * `repo` は有効なリポジトリ、`tips` は `count * 20` バイト、`except` は `except_count * 20` バイト読める
 * 領域であること（個数が 0 なら NULL でよい）。
 */
const AmonhenHistory *amonhen_history_folded(const AmonhenRepo *repo_ptr,
                                             bool all,
                                             const uint8_t *tips,
                                             uint32_t count,
                                             bool folded,
                                             const uint8_t *except,
                                             uint32_t except_count);

/**
 * 折りたたんだ History で、`row` の merge が隠しているコミットの数（隠していなければ 0）。
 *
 * # Safety
 * `history` は有効な History であること。
 */
uint32_t amonhen_history_hidden(const AmonhenHistory *history_ptr,
                                uint32_t row);

/**
 * shallow clone の History か（境界より古いコミットを取得していない）。
 *
 * # Safety
 * `history` は有効な History であること。
 */
bool amonhen_history_is_shallow(const AmonhenHistory *history_ptr);

/**
 * shallow clone の境界のコミット（親を取得していない）の行を、昇順に `out` へ最大 `capacity` 個書き、全体の
 * 個数を返す。全行を見るので、大きな History では裏のスレッドで呼ぶ。
 *
 * # Safety
 * `history` は有効な History、`out` は `capacity` 個の `u32` を書ける領域であること（0 個なら NULL でよい）。
 */
uint32_t amonhen_history_boundary_rows(const AmonhenHistory *history_ptr,
                                       uint32_t *out,
                                       uint32_t capacity);

/**
 * スクロールバーに描く密度。`out` に区間ごとの [頻度, 活動量]（0〜1）を `buckets * 2` 個書き、書いた区間の数を
 * 返す（行が区間より少なければ行の数）。
 *
 * # Safety
 * `history` は有効な History、`out` は `buckets * 2` 個の float を書ける領域であること。
 */
uint32_t amonhen_history_density(const AmonhenHistory *history_ptr,
                                 uint32_t buckets,
                                 float *out);

/**
 * `history` の `rows`（行が `count` 個）のコミットだけの History（検索で一致したものだけを出す）。線は最初の親を
 * たどって次に一致したコミットへつなぐ。`amonhen_history_release` で手放す。
 *
 * # Safety
 * `repo`・`history` は有効なもの、`rows` は `count` 個の u32 を読める領域であること（0 個なら NULL でよい）。
 */
const AmonhenHistory *amonhen_history_matching(const AmonhenRepo *repo_ptr,
                                               const AmonhenHistory *history_ptr,
                                               const uint32_t *rows,
                                               uint32_t count);

/**
 * 手元の共有の daemon の様子（JSON。`amonhen_string_free` で解放する）。動いていなければ NULL。
 */
char *amonhen_daemon_status(void);

/**
 * 手元の共有の daemon を止める。動いていなければ false。
 */
bool amonhen_daemon_stop(void);

/**
 * 利用者に見せる文（エラーなど）の言語を決める（`ja`・`en` など。訳のない言語は英語）。アプリの画面と同じ言語を
 * 起動したときに渡す。daemon・SSH 先にも、つなぐときにこの言語を伝える。
 *
 * # Safety
 * `language` は NUL 終端の UTF-8 であること。
 */
void amonhen_set_language(const char *language);

/**
 * この FE は、リポジトリ自身の設定やフックのプログラムを動かす前に利用者に確かめる（確認の画面がある）。リポジトリを
 * 開く前に 1 回呼ぶ。許可されるまで、見るだけの git はそれらを止めて動き、ほかは断られる（`errorKind` が
 * `programsHeld`）。
 */
void amonhen_set_asks_programs(bool asks);

/**
 * `message`（エラーの文）が、リポジトリのプログラムを許可していないために断ったことを表すか（どの言語の文でも）。
 *
 * # Safety
 * `message` は NUL 終端の UTF-8 であること。
 */
bool amonhen_is_programs_held(const char *message);

/**
 * FE が手元の作業ツリー `workdir` で自分で起動する、中で git を使うプログラム（gh・AI の CLI）に足す環境変数
 * （JSON のオブジェクト。止めるものがなければ `{}`）。`amonhen_string_free` で解放する。止められないときは NULL で、
 * 起動しないこと。
 *
 * # Safety
 * `workdir` は NUL 終端の UTF-8 であること。
 */
char *amonhen_held_environment(const char *workdir);

/**
 * SSH 先へ送るエンジン（`amonhen-<os>-<arch>`）の置き場所（`.app` なら `Contents/Resources/engines`、開発中は
 * このビルドのチェックアウトの `dist/engine`。`amonhen_remote::engines::bundled_dir`）。`amonhen_string_free` で解放する。
 */
char *amonhen_engines_dir(void);

/**
 * 開発中に共有の daemon にするエンジン（このビルドのチェックアウトの `target/release/amonhen`）。`.app` の中・
 * まだ作っていなければ NULL。`amonhen_string_free` で解放する。
 */
char *amonhen_development_engine(void);

/**
 * 環境変数 `name` を、git と ssh がいつも使うものとして、いつも渡すか（`amonhen_model::process::always_passed`）。
 * 設定の「環境変数」の表で、外せない行にする。
 *
 * # Safety
 * `name` は NUL 終端の UTF-8 であること。
 */
bool amonhen_env_always(const char *name);

/**
 * git と ssh にいつも渡す名前を改行で区切って（設定の「環境変数」に出す。`GIT_*` は `GIT_*` と書き、このアプリが
 * 決める `AMONHEN_*` は除く）。`amonhen_string_free` で解放する。
 */
char *amonhen_env_always_names(void);

/**
 * 環境変数 `name` を渡さない理由（足しても断る）。渡してよければ NULL。`amonhen_string_free` で解放する。
 *
 * # Safety
 * `name` は NUL 終端の UTF-8 であること。
 */
char *amonhen_env_refusal(const char *name);

/**
 * この機械で使う git と、それをどこで決めたか（JSON。コアの `machineGit` の `info` と同じ形）。この機械の
 * Amon Hen の設定（`settings.json`）を読むだけで、git は起動しない。`amonhen_string_free` で解放する。
 */
char *amonhen_machine_git(void);

/**
 * この機械の Amon Hen の設定（`settings.json`）に、使う git を書く。NULL・空なら消す（自動）。書けなければ理由、
 * 書けたら NULL。`amonhen_string_free` で解放する。
 *
 * # Safety
 * `git` は NULL か、NUL 終端の UTF-8 であること。
 */
char *amonhen_set_machine_git(const char *git);

/**
 * このプロセスの環境が変わったとき（設定・シェルの読み直し）に、共有の daemon への今のつながりに送り直す
 * （`amonhen_remote::local::update_environment`。つなぎ直さずに、この先の git・ssh に効く）。通信するので裏の
 * スレッドで呼ぶ。
 */
void amonhen_update_environment(void);

/**
 * このログインの SSH の agent のソケット（アプリが起動したときの `SSH_AUTH_SOCK`）。コアが起動する ssh・git に渡す
 * `SSH_AUTH_SOCK` が死んでいれば（前回の起動で読んだシェルの環境が古いなど）、代わりにこれを渡す。起動したときに 1 回。
 *
 * # Safety
 * `path` は NUL 終端の UTF-8 であること。
 */
void amonhen_set_ssh_agent(const char *path);

/**
 * `message`（`amonhen_last_error` や操作の記録の文）が、取り消したことを表すか（どの言語の文でも）。
 *
 * # Safety
 * `message` は NUL 終端の UTF-8 であること。
 */
bool amonhen_is_cancelled(const char *message);

/**
 * 手元の共有の daemon を起動する（`daemon` は `amonhend` のパス）。失敗したら false（理由は `amonhen_last_error`）。
 *
 * # Safety
 * `daemon` は NUL 終端の UTF-8 であること。
 */
bool amonhen_daemon_start(const char *daemon);

#if defined(AMONHEN_NATIVE_SSH)
/**
 * 秘密鍵 `key`（OpenSSH の形の文字列。いくつか続けて書けば、その順に試す。NULL なら ssh-agent。agent は試しの用で、iOS のシミュレータに手元の
 * `SSH_AUTH_SOCK` を渡して使う）、パスフレーズ `passphrase`（NULL ならなし）、SSH 先の鍵を確かめる
 * known_hosts の形のファイル `known_hosts`、場所に利用者名がないときの利用者名 `user` で、SSH を用意する。
 *
 * # Safety
 * `known_hosts`・`user` は NUL 終端の UTF-8、`key`・`passphrase` は NULL か NUL 終端の UTF-8 であること。
 */
AmonhenNativeSsh *amonhen_native_ssh_new(const char *key,
                                         const char *passphrase,
                                         const char *known_hosts,
                                         const char *user);
#endif

#if defined(AMONHEN_NATIVE_SSH)
/**
 * 端末の鍵を作る。`kind` は `ssh-mldsa44-ed25519` か `ssh-ed25519`、`comment` は公開鍵の行の終わりに付ける
 * 名前。`{"private": "…", "public": "…", "fingerprint": "SHA256:…"}` の JSON を返す（`amonhen_string_free` で
 * 解放）。失敗したら NULL（`amonhen_last_error`）。
 *
 * # Safety
 * `kind`・`comment` は NUL 終端の UTF-8 であること。
 */
char *amonhen_ssh_generate_key(const char *kind,
                               const char *comment);
#endif

#if defined(AMONHEN_NATIVE_SSH)
/**
 * # Safety
 * `ssh` は `amonhen_native_ssh_new` が返したもので、まだ解放していないこと。これで開いたリポジトリを先に解放すること。
 */
void amonhen_native_ssh_free(AmonhenNativeSsh *ssh);
#endif

#if defined(AMONHEN_NATIVE_SSH)
/**
 * `location`（`ssh://…`）の SSH 先の今の鍵を known_hosts に足し、その指紋（`SHA256:…`）を返す
 * （`amonhen_string_free` で解放）。利用者が指紋を確かめた後に呼ぶ。
 *
 * # Safety
 * `ssh` は有効なもの、`location` は NUL 終端の UTF-8 であること。
 */
char *amonhen_native_ssh_trust_host(const AmonhenNativeSsh *ssh,
                                    const char *location);
#endif

#if defined(AMONHEN_NATIVE_SSH)
/**
 * `location`（`ssh://[user@]host[:port]/path`）のリポジトリを、プロセスの中の SSH で開く。SSH 先に送るエンジンは
 * `daemons_dir` の `amonhen-<os>-<arch>`。`cache_dir`・`host_options` は `amonhen_repo_open_location` と同じ。
 * 知らない SSH 先なら、指紋を添えた失敗を返す。
 *
 * # Safety
 * `ssh` は有効なもの、`location`・`daemons_dir` は NUL 終端の UTF-8、`cache_dir`・`host_options` は NULL か
 * NUL 終端の UTF-8 であること。
 */
AmonhenRepo *amonhen_repo_open_native_ssh(const AmonhenNativeSsh *ssh,
                                          const char *location,
                                          const char *daemons_dir,
                                          const char *cache_dir,
                                          const char *host_options);
#endif

#if defined(AMONHEN_NATIVE_SSH)
/**
 * `location`（`ssh://[user@]host[:port]/path`）の下を `depth` 段まで探し、見つけたリポジトリの場所を改行でつないで
 * 返す（`amonhen_find_remote_repositories` の、プロセスの中の SSH を使う形。`amonhen_string_free` で解放）。
 * `excludes` は入らないフォルダの名前を改行でつないだもの。失敗したら NULL（`amonhen_last_error`）。
 *
 * # Safety
 * `ssh` は有効なもの、`location`・`excludes`・`daemons_dir` は NUL 終端の UTF-8、`host_options` は NULL か
 * NUL 終端の UTF-8 であること。
 */
char *amonhen_find_remote_repositories_native_ssh(const AmonhenNativeSsh *ssh,
                                                  const char *location,
                                                  uint32_t depth,
                                                  const char *excludes,
                                                  const char *daemons_dir,
                                                  const char *host_options);
#endif

#if defined(AMONHEN_NATIVE_SSH)
/**
 * `location`（`ssh://[user@]host[:port]/…`。パスは使わない）の SSH 先の探すフォルダ `folder`（その機械から見た場所。
 * `amonhen places` の `scanRoots` の `path`）の深さを `depth` に変える。ペアリングした Mac のフォルダの深さを変える
 * のに使う。できたら 0、失敗したら -1（`amonhen_last_error`）。
 *
 * # Safety
 * `ssh` は有効なもの、`location`・`folder`・`daemons_dir` は NUL 終端の UTF-8、`host_options` は NULL か NUL 終端の
 * UTF-8 であること。
 */
int32_t amonhen_host_set_scan_depth_native_ssh(const AmonhenNativeSsh *ssh,
                                               const char *location,
                                               const char *folder,
                                               uint32_t depth,
                                               const char *daemons_dir,
                                               const char *host_options);
#endif

#if defined(AMONHEN_NATIVE_SSH)
/**
 * `location`（`ssh://[user@]host[:port]/…`。パスは使わない）の SSH 先の、アプリ・TUI のブックマーク・探すフォルダ・
 * 最近開いたもの（`amonhen places` の JSON）を返す（`amonhen_string_free` で解放）。ペアリングした Mac を開くときの
 * 候補。失敗したら NULL（`amonhen_last_error`）。
 *
 * # Safety
 * `ssh` は有効なもの、`location`・`daemons_dir` は NUL 終端の UTF-8、`host_options` は NULL か NUL 終端の UTF-8 で
 * あること。
 */
char *amonhen_host_places_native_ssh(const AmonhenNativeSsh *ssh,
                                     const char *location,
                                     const char *daemons_dir,
                                     const char *host_options);
#endif

#ifdef __cplusplus
}  // extern "C"
#endif  // __cplusplus

#endif  /* AMONHEN_H */
