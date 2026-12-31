#!/usr/bin/env bash
# to-phone.sh — put a Taskwarrior from ~/dev/taskwarrior-2.x on the phone: pack, copy, build there, try, install.
#
#   termux/to-phone.sh [REF]         # a branch, tag or commit; default 2.7-dev
#
# Committed work only. The phone needs to be awake, with sshd running (ssh s5, or s5-lan).
# The first build takes about 20 minutes, a small change after that two. Ctrl-C stops the
# watching, not the build: run it again to pick it up. The phone has this version already: nothing to do.
#
# Before installing, the new task must read a throwaway database there. Your tasks are counted
# before and after. The debs stay in the phone's ~/downloads, to go back with dpkg -i.
#
# PHONE=s5  the ssh host ("-lan" is tried too)     TW_SRC=~/dev/taskwarrior-2.x  the source
set -euo pipefail

REF=${1:-2.7-dev}
PHONE=${PHONE:-s5}
TW_SRC=${TW_SRC:-$HOME/dev/taskwarrior-2.x}
HERE=$(cd "$(dirname "$(realpath "$0")")" && pwd)
case "$REF" in -*) sed -n '2,/^set /{/^set /d;s/^# \{0,1\}//;p}' "$0"; exit ;; esac

say()  { printf '%s\n' "$*"; }
fail() { printf 'to-phone: %s\n' "$*" >&2; exit 1; }
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
phone() { ssh -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=4 "$HOST" "$@"; }

# 1. Which version is it? As its CMakeLists.txt works it out
sha=$(git -C "$TW_SRC" rev-parse --verify -q "$REF^{commit}") || fail "no branch, tag or commit '$REF' in $TW_SRC"
version=$(git -C "$TW_SRC" show "$sha:CMakeLists.txt" | sed -n 's/^set (PROJECT_VERSION "\(.*\)")$/\1/p')
[ -n "$version" ] || fail "no version in the CMakeLists.txt of $REF"
if [[ $version == *-dev ]]; then
    git -C "$TW_SRC" cat-file -e "$sha:cmake/commit.txt" 2>/dev/null \
        || fail "$REF is a $version that can't say which one it is (no cmake/commit.txt): take a later commit, or a release"
    version+=".$(git -C "$TW_SRC" log -1 --format=%cs "$sha" | tr -d -)+${sha:0:7}"
fi
say "Taskwarrior $version ($REF)"
[ -z "$(git -C "$TW_SRC" status --porcelain)" ] || say "  note: $TW_SRC has changes that aren't committed; they aren't in this"

# 2. The phone
HOST=""
for h in "$PHONE" "$PHONE-lan" "$PHONE"; do
    if now=$(ssh -o ConnectTimeout=10 "$h" 'task --version 2>/dev/null || echo none' 2>/dev/null); then HOST=$h; break; fi
done
[ -n "$HOST" ] || fail "$PHONE doesn't answer: wake it up, open Termux, and run this again"
say "  $HOST has $now"
[ "$now" != "$version" ] || { say "  nothing to do"; exit 0; }

# 3. Pack it with its submodule, and start the build, unless it's there already
name="task-$version"
case "$(phone "cd ~/.cache/t2build/to-phone 2>/dev/null || exit 0
              ls task2_*.deb >/dev/null 2>&1 && [ \"\$(cat name 2>/dev/null)\" = '$name' ] && echo built && exit
              [ -f pid ] && kill -0 \$(cat pid) 2>/dev/null && { [ \"\$(cat name)\" = '$name' ] && echo building || echo other; }; true")" in
built)    say "  built already" ;;
building) say "  a build of it is running" ;;
other)    fail "the phone is still building another version; try again when it's done" ;;
*)
    mkdir "$WORK/$name"
    git -C "$TW_SRC" archive "$sha" | tar x -C "$WORK/$name"
    sub=$(git -C "$TW_SRC" rev-parse "$sha:src/libshared")
    git -C "$TW_SRC/src/libshared" cat-file -e "$sub" 2>/dev/null || fail "libshared $sub isn't here: git submodule update, in $TW_SRC"
    git -C "$TW_SRC/src/libshared" archive "$sub" | tar x -C "$WORK/$name/src/libshared"
    tar czf "$WORK/$name.tar.gz" -C "$WORK" "$name"
    phone 'mkdir -p ~/.cache/t2build/to-phone && cd ~/.cache/t2build/to-phone && rm -f task-*.tar.gz task2_*.deb name pid build.log'
    scp -q "$WORK/$name.tar.gz" "$HERE/build-task2.sh" "$HOST:.cache/t2build/to-phone/"
    # The wake lock stays: tw-web's launcher holds the same one
    phone "cd ~/.cache/t2build/to-phone; echo '$name' > name; timeout 10 termux-wake-lock 2>/dev/null
           TASK2_SRC=\$PWD/src nohup nice -n 10 bash build-task2.sh '$name.tar.gz' > build.log 2>&1 < /dev/null & echo \$! > ~/.cache/t2build/to-phone/pid"
    say "  copied $(du -h "$WORK/$name.tar.gz" | cut -f1); building there"
    ;;
esac

# 4. Watch it. A dropped connection isn't a failed build
last="" misses=0
while :; do
    if out=$(phone 'cd ~/.cache/t2build/to-phone; if kill -0 $(cat pid) 2>/dev/null; then echo running; else echo ended; fi
                    grep -oE "^\[ *[0-9]+%\]" build.log | tail -1' 2>/dev/null); then
        misses=0
        pct=$(sed -n 2p <<<"$out" | tr -d '[] ')
        [ -z "$pct" ] || [ "$pct" = "$last" ] || { say "  $(date +%H:%M:%S)  $pct"; last=$pct; }
        [ "${out%%$'\n'*}" = running ] || break
    else
        misses=$((misses + 1))
        [ $misses -lt 20 ] || fail "lost the phone; its build may still be going. Run this again to pick it up"
    fi
    sleep 10
done

# 5. Try it on a throwaway database, then install
phone "bash -s '$version'" <<'PHONE_SIDE'
set -euo pipefail
cd ~/.cache/t2build/to-phone
version=$1
fail() { echo "  FAIL  $*" >&2; exit 1; }
deb=$(ls task2_*.deb 2>/dev/null) || { tail -20 build.log; fail "the build failed (~/.cache/t2build/to-phone/build.log)"; }
rm -rf try; mkdir -p try/data; trap 'rm -rf ~/.cache/t2build/to-phone/try' EXIT
dpkg-deb -x "$deb" try
new=$(find try -path '*/bin/task' -type f)
[ "$("$new" --version)" = "$version" ] || fail "the new task says it's $("$new" --version); not installed"
printf 'data.location=%s\nnews.version=2.6.0\n' "$PWD/try/data" > try/rc
TASKRC=$PWD/try/rc "$new" rc.verbose=nothing add trying it out
[ "$(TASKRC=$PWD/try/rc "$new" rc.verbose=nothing count)" = 1 ] || fail "the new task can't read what it wrote; not installed"

count() { task rc.hooks=0 rc.gc=0 rc.context= rc.verbose=nothing count 2>/dev/null || echo '?'; }
old=$(dpkg-query -W -f '${Version}' task2 2>/dev/null || true)
before=$(count)
dpkg -i "$deb" >/dev/null || fail "dpkg -i failed"
mkdir -p ~/downloads; mv "$deb" ~/downloads/; rm -f name
hash -r
[ "$(task --version)" = "$version" ] || fail "installed, but $(command -v task) says $(task --version)"
echo "  installed: Taskwarrior $(task --version)"
after=$(count)
[ "$before" = "$after" ] && echo "  tasks: $after, as before" || echo "  warn  $before tasks before, $after after"
back=$(ls ~/downloads/task2_"$old"_*.deb 2>/dev/null | head -1 || true)
[ -z "$back" ] || echo "  to go back, there: dpkg -i ~/downloads/$(basename "$back")"
PHONE_SIDE
