#!/data/data/com.termux/files/usr/bin/bash
# build-task2.sh — build the task2 deb on a phone, in Termux, from a release tarball.
#
#   pkg install cmake clang make libgnutls libuuid libandroid-glob
#   bash build-task2.sh task-2.6.4.tar.gz [REVISION]      # → ./task2_2.6.4-1_aarch64.deb
#   (a task-2.7.0-dev.tar.gz gives 2.7.0~dev)
#
# The files and dependencies are those of Termux's own last 2.6 package (build.sh, its recipe). It's
# named task2 and conflicts with taskwarrior, so pkg never "upgrades" it to 3.x.
# Works in a temp folder; installs nothing.
set -euo pipefail

TARBALL=$(realpath "${1:?Usage: $0 task-VERSION.tar.gz [REVISION]}")
REVISION=${2:-1}
VERSION=$(basename "$TARBALL" .tar.gz); VERSION=${VERSION#task-}
DEBVERSION="${VERSION/-dev/\~dev}-$REVISION"     # ~ sorts before the release: 2.7.0~dev < 2.7.0
ARCH=$(dpkg --print-architecture)
OUT="$PWD/task2_${DEBVERSION}_${ARCH}.deb"
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

tar xzf "$TARBALL" -C "$WORK"
SRC="$WORK/task-$VERSION" PKG="$WORK/pkg"
cd "$SRC"
cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
      -DCMAKE_EXE_LINKER_FLAGS="-landroid-glob" .
make -j"$(nproc)"
make install DESTDIR="$PKG"

P="$PKG$PREFIX"
strip "$P/bin/task"
install -Dm600 scripts/bash/task.sh   "$P/share/bash-completion/completions/task"
install -Dm600 scripts/fish/task.fish "$P/share/fish/vendor_completions.d/task.fish"
install -Dm600 scripts/zsh/_task      "$P/share/zsh/site-functions/_task"
install -Dm600 LICENSE                "$P/share/doc/taskwarrior/LICENSE"
find "$P/share/man" -name '*.[1-9]' -exec gzip -9n {} +

mkdir -p "$PKG/DEBIAN"
cat > "$PKG/DEBIAN/control" <<CONTROL
Package: task2
Architecture: $ARCH
Installed-Size: $(du -sk "$PKG/data" | cut -f1)
Maintainer: linuxcaffe <https://github.com/linuxcaffe/taskwarrior-2.6>
Version: $DEBVERSION
Homepage: https://github.com/linuxcaffe/taskwarrior-2.x
Depends: libc++, libgnutls, libuuid, libandroid-glob
Conflicts: taskwarrior
Description: Taskwarrior $VERSION for Termux (packaged as task2 to coexist with TW3)
CONTROL
chmod 755 "$PKG/DEBIAN"
dpkg-deb -b "$PKG" "$OUT"
sha256sum "$OUT"
