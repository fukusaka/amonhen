#!/bin/sh
# GTK4 のアプリ（apps/gtk4）を配る形にまとめる。Linux のそのマシンの CPU 向けに作る。
#   scripts/package-gtk4.sh [<版>]
# 出力: dist/amonhen-gtk-<版>-linux-<arch>.tar.gz（中身は amonhen-gtk-linux-<arch>/ に、実行ファイル、engines/、
# .desktop、icons/（hicolor の大きさごとのアイコン）、install.sh）。<版> がなければ snapshot の版
# （scripts/version.sh）で、About に出す。
# engines/ には dist/engine の Linux のエンジン（scripts/build-engine.sh が作る）を入れ、SSH 先に送るのに使う
# （なければ入れない。そのときは SSH 先に amonhen が要る）。ほかの CPU のものは gzip で圧縮して入れる。手元の CPU のものは、アプリが起動するたびに
# `amonhen install` で置き場所（~/.local/share/amonhen）に置き、`amonhen engine` の選んだものを共有の daemon に
# する（macOS 版の Contents/Helpers のエンジンと同じ）。
# GTK は同梱せず、そのマシンの GTK 4.14 以降を使う（Ubuntu 24.04 以降・Debian 13 以降など）。
# 同じ中身から、/usr に入れる .deb と .rpm も作る（dist/amonhen-gtk-<版>-linux-<arch>.deb・.rpm）。実行ファイルと
# engines/ は /usr/lib/amonhen-gtk に置き、/usr/bin/amonhen-gtk はそこへのリンク。依存は、.deb は dpkg-shlibdeps、
# .rpm は rpmbuild がリンクしているライブラリから決め、git を足す。署名はしない（確かめるのは Release のビルドの
# 由来の証明）。dpkg-deb・dpkg-shlibdeps（dpkg-dev）と rpmbuild（Ubuntu では rpm）が要る。
set -eu
cd "$(dirname "$0")/.."
version=${1:-}
AMONHEN_VERSION=${version:-$(scripts/version.sh snapshot)}
export AMONHEN_VERSION
arch=$(uname -m | sed 's/arm64/aarch64/')
name="amonhen-gtk-linux-$arch"
# 配るものからはデバッグ情報（DWARF）を外す。194MB のうち 130MB ほどがそれで、外すと 64MB ほどになる。関数名の表は
# 残すので、パニックのバックトレースに関数名は出る（ファイルと行は出ない）。手元のビルドは line-tables-only のまま。
CARGO_PROFILE_RELEASE_STRIP=debuginfo cargo build --release --manifest-path apps/gtk4/Cargo.toml
out="dist/$name"
rm -rf "$out"
mkdir -p "$out"
cp apps/gtk4/target/release/amonhen-gtk "$out/"
cp apps/gtk4/data/io.github.fukusaka.amonhen.desktop "$out/"
cp -R apps/gtk4/data/icons "$out/icons"
cp apps/gtk4/data/install.sh "$out/"
chmod +x "$out/install.sh"
cp LICENSE-MIT LICENSE-APACHE NOTICE "$out/"
# 手元の CPU のものはそのまま（共有の daemon・`amonhen install` が使う）。ほかの CPU のものは SSH 先に送るときに
# しか要らないので、gzip で圧縮して置く（40M ほどが 9M ほどに。送るときに展開する。amonhen_remote::engines::read）。
for engine in dist/engine/amonhen-linux-*; do
    [ -f "$engine" ] || continue
    mkdir -p "$out/engines"
    file=$(basename "$engine")
    if [ "$file" = "amonhen-linux-$arch" ]; then
        cp "$engine" "$out/engines/"
        chmod 755 "$out/engines/$file"
    else
        gzip -9 -n -c "$engine" > "$out/engines/$file.gz"
    fi
done
base="dist/amonhen-gtk-$AMONHEN_VERSION-linux-$arch"
tar -C dist -czf "$base.tar.gz" "$name"

# パッケージの版: snapshot の「-」を「~」に（0.2.20~snapshot.5+abc1234）。.deb でも .rpm でも、~ の付いた版は
# 0.2.20 より前に並ぶ（scripts/version.sh の新旧の順と同じ）。ファイル名は tar.gz と同じ版のまま。
package_version=$(echo "$AMONHEN_VERSION" | sed 's/-/~/')
summary="A low-latency Git client"
description="Amon Hen is a native Git client that puts low latency first."
homepage="https://github.com/fukusaka/amonhen"
here=$(pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# /usr の下に置く形（.deb と .rpm で同じ。ライセンスの置き場所だけは形式ごと）。
root="$work/root"
mkdir -p "$root/usr/lib/amonhen-gtk" "$root/usr/bin" "$root/usr/share/applications" "$root/usr/share/icons/hicolor"
cp "$out/amonhen-gtk" "$root/usr/lib/amonhen-gtk/"
if [ -d "$out/engines" ]; then
    cp -R "$out/engines" "$root/usr/lib/amonhen-gtk/engines"
fi
ln -s ../lib/amonhen-gtk/amonhen-gtk "$root/usr/bin/amonhen-gtk"
cp "$out/io.github.fukusaka.amonhen.desktop" "$root/usr/share/applications/"
cp -R "$out/icons/." "$root/usr/share/icons/hicolor/"
chmod -R u+rwX,go+rX,go-w "$root"

# .deb
case $arch in
x86_64) deb_arch=amd64 ;;
aarch64) deb_arch=arm64 ;;
*) deb_arch=$arch ;;
esac
deb="$work/deb"
cp -R "$root" "$deb"
mkdir -p "$deb/DEBIAN" "$deb/usr/share/doc/amonhen-gtk"
cp LICENSE-MIT LICENSE-APACHE NOTICE "$deb/usr/share/doc/amonhen-gtk/"
chmod -R u+rwX,go+rX,go-w "$deb"
# dpkg-shlibdeps は debian/control のある場所で動く。
mkdir -p "$work/shlibs/debian"
printf 'Source: amonhen-gtk\n\nPackage: amonhen-gtk\nArchitecture: any\n' >"$work/shlibs/debian/control"
shlibs=$(cd "$work/shlibs" && dpkg-shlibdeps -O "$deb/usr/lib/amonhen-gtk/amonhen-gtk" | sed -n 's/^shlibs:Depends=//p')
if [ -z "$shlibs" ]; then
    echo "dpkg-shlibdeps found no dependencies" >&2
    exit 1
fi
cat >"$deb/DEBIAN/control" <<CONTROL
Package: amonhen-gtk
Version: $package_version
Architecture: $deb_arch
Maintainer: Amon Hen <$homepage>
Installed-Size: $(du -sk --apparent-size "$deb/usr" | cut -f1)
Depends: $shlibs, git
Section: vcs
Priority: optional
Homepage: $homepage
Description: $summary
 $description
CONTROL
dpkg-deb --root-owner-group -Zxz --build "$deb" "$base.deb" >/dev/null

# .rpm（ライブラリの依存は rpmbuild が決める。glibc の版で、GTK 4.14 より古い配布には入らない）。
rpm="$work/rpm"
mkdir -p "$rpm/SPECS"
cat >"$rpm/SPECS/amonhen-gtk.spec" <<SPEC
Name: amonhen-gtk
Version: $package_version
Release: 1
Summary: $summary
License: MIT OR Apache-2.0
URL: $homepage
Requires: git
# 作ったものをそのまま入れる（strip・debuginfo・build-id のリンクを作らない）。
%global debug_package %{nil}
%global __os_install_post %{nil}
%global __arch_install_post %{nil}
%global _build_id_links none
# .deb と同じ xz で縮める（Ubuntu の rpmbuild の既定は gzip）。
%global _binary_payload w6.xzdio

%description
$description

%install
cp -a "$root/." %{buildroot}/
mkdir -p -m 755 %{buildroot}/usr/share/licenses/amonhen-gtk
cp "$here/LICENSE-MIT" "$here/LICENSE-APACHE" "$here/NOTICE" %{buildroot}/usr/share/licenses/amonhen-gtk/

%files
/usr/bin/amonhen-gtk
/usr/lib/amonhen-gtk
/usr/share/applications/io.github.fukusaka.amonhen.desktop
/usr/share/icons/hicolor/*/apps/io.github.fukusaka.amonhen.png
%license /usr/share/licenses/amonhen-gtk
SPEC
rpmbuild --quiet -bb --target "$arch" --define "_topdir $rpm" "$rpm/SPECS/amonhen-gtk.spec"
cp "$rpm"/RPMS/*/amonhen-gtk-*.rpm "$base.rpm"

echo "$base.tar.gz"
echo "$base.deb"
echo "$base.rpm"
