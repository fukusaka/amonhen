# iOS

iOS のアプリ（`apps/ios`）は試作。組み込みの SSH クライアントと、SSH 先で動くエンジンでリポジトリを開く。端末では git
を動かさない。英語版: [../ios.md](../ios.md)。

## Mac とのペアリング

電話で `ssh://` の場所を打つのは手間なので、Amon Hen の入った Mac と QR コードで一度だけペアリングし、その後は一覧を
新しくするたびに SSH でその Mac のリポジトリを読み直す。

- 端末の鍵: 最初に要るときに 2 つ作る。`ssh-mldsa44-ed25519`（耐量子のハイブリッド。OpenSSH 10.6 以降が受け付ける）と、
  まだ受け付けない SSH 先のための `ssh-ed25519`。この端末の Keychain だけに置き（iCloud に同期しない）、この順に試す。
  Settings > SSH Hosts > この端末の SSH の鍵 で公開鍵をコピー・共有できる。
- Mac で ファイル > iPhone・iPad とペアリング… を選ぶと QR コードが出る（リモートログインが要る。切れていれば窓が
  案内する）。コードには Mac の Bonjour の名前・ホスト名・ユーザー・ポート、32 バイトの秘密と期限が入る。1 回だけ、
  5 分間使える。
- 端末で + > Mac とペアリング… から読む。端末は Bonjour（`_amonhen-pair._tcp`）で Mac を見つけ、秘密を事前共有鍵に
  した TLS（TLS-PSK）でつなぐので、コードを見た人しか Mac と話せない。名前と公開鍵を送り（長さを前に付けた JSON）、
  待つ。
- Mac は端末の名前と鍵の指紋を見せて、許可するかを聞く。許可すると、Mac の sshd が使える種類の鍵（`ssh -Q key`）を
  `~/.ssh/authorized_keys` にコメント `amonhen:<名前>` で足し、ユーザー・ホスト・ポートと Mac のホストの鍵を返す。
  端末はホストの鍵を known hosts に足す。
- 端末はそのまま SSH でログインして `amonhen places` を動かす（先にいつもの承認でエンジンを送る）。ブックマーク
  （お気に入りが先）と最近開いたもののうち今もあるものを、Repositories の `user@host` の下に並べ、検索にも含める。
- Mac の探すフォルダは、Mac の深さと除外の名前で端末から探し、Mac の節の下にフォルダごとの節で並べる（Mac の
  フォルダは Mac で、Mac から見た SSH 先のフォルダは下のとおり Mac を中継して探す）。節のメニューの Scan Again で
  Mac を読み直す。メニューの Depth は Mac の設定の深さを変える（`amonhen places set-depth`。Mac もその深さで探す）。
  フォルダを足す・外すのは Mac で行う。
- Mac から見た SSH 先のブックマーク（`ssh://…`、`daemon:ssh://…` も）も並べ、Mac を中継して開く。場所の終わりに
  `?via=user@mac` を付ける（`ssh://build/srv/repo?via=me@mac.local`。OpenSSH の `-J` にあたる）。端末は自分の鍵で
  Mac にログインし、Mac のエンジンを `amonhen relay ssh://build <コマンド>` で動かす。これが Mac の `~/.ssh` の設定・
  鍵・known hosts で Mac の `ssh` を起動し、標準入出力をそのまま渡す。SSH のセッションには agent がないので、macOS
  では Mac の画面のログインの agent（`launchctl print gui/<uid>`）を渡す。端末のエンジンは、いつもの承認で Mac を
  通して SSH 先に送る（Windows の SSH 先には送れないので、PATH に amonhen が要る）。中継できる Mac は 1 台だけで、
  Windows の機械は中継にならない。
- Mac 側の記録は `authorized_keys` だけ。Settings > Git > ローカル > iPhone・iPad で端末を並べて外せる（その行を消す）。
  手で行を消しても同じ。複数の端末と複数の Mac も、1 組ずつ同じようにペアリングできる。端末で SSH 先を忘れると一覧から
  消える。
