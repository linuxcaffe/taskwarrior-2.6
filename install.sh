#!/usr/bin/env bash
# Taskwarrior 2.6.4 on this machine: Termux gets the task2 deb, Linux builds the release into
# ~/.local (no sudo).
#
#   curl -fsSL https://raw.githubusercontent.com/linuxcaffe/taskwarrior-2.6/main/install.sh | bash
#
# An older 2.x this installed (or the task2 deb): updated. An older 2.x from elsewhere: left alone, and
# says how to get this one. This version or a newer 2.x: nothing to do. 3.x there: removes nothing without a yes, and saves
# your tasks (task export) before it removes anything. Missing build tools: prints the one line that
# installs them. Run it again any time; it only acts when there's something to do.
#
# TASK_PREFIX=/somewhere builds into /somewhere instead of ~/.local (it must be writable by you).
#
# TASK_REF=2.6-dev (a branch or tag of linuxcaffe/taskwarrior-2.x) builds that instead of the
# release, Linux only: for living on the next 2.6.x before it's released. The ref is remembered: run
# this again (~/.task/scripts/taskwarrior-2.6) and it rebuilds only when the ref has moved.
# TASK_REF=release goes back to the release, and installs it beside a 2.x from elsewhere.
# Questions are read from the terminal; with none, each takes its default (no).
# Everything runs from main, called on the last line: a download cut short runs nothing.

set -euo pipefail

RAW="https://raw.githubusercontent.com/linuxcaffe/taskwarrior-2.6/main"
REPO="https://github.com/linuxcaffe/taskwarrior-2.6"
VERSION="2.6.4"
DEB="task2_2.6.4-1_aarch64.deb"
DEB_SHA256="feb1e5b7094d29b21f79aa30d7f690c240b836f2926acf4458752ab8178c4d10"
SRC="task-$VERSION.tar.gz"
SRC_SHA256="6a6e3a19aeb16f973f9e570653b84557f94d7c9017240751e219069493c3ce0b"
PREFIX_DIR="${TASK_PREFIX:-$HOME/.local}"
SRC_REPO="https://github.com/linuxcaffe/taskwarrior-2.x"
STAMP="$PREFIX_DIR/share/doc/task/built-from"   # "repo ref sha" of a TASK_REF build
REF=""                                           # the ref to build (set in main), or empty for the release
LOG="${XDG_CACHE_HOME:-$HOME/.cache}/taskwarrior-2.6/build.log"
WORK=""   # a temp folder, removed on exit

say()  { printf '%s\n' "$*"; }
ok()   { printf '  ok    %s\n' "$*"; }
warn() { printf '  warn  %s\n' "$*"; }
fail() { printf '  FAIL  %s\n' "$*" >&2; exit 1; }

tilde() { printf '%s' "${1/#$HOME/\~}"; }

is_termux() { [ -n "${TERMUX_VERSION:-}" ] || [[ "${PREFIX:-}" == /data/data/com.termux* ]]; }

# ask "question" default(y|n): 0 for yes. Reads the terminal, not stdin (stdin is this script under curl | bash).
ask() {
    local q=$1 def=$2 hint reply
    [ "$def" = y ] && hint="Y/n" || hint="y/N"
    if { exec 3</dev/tty; } 2>/dev/null; then
        printf '%s [%s] ' "$q" "$hint" >/dev/tty
        read -r reply <&3 || reply=""
        exec 3<&-
    else
        say "$q [$hint] (no terminal: taking the default, $def)"
        reply=""
    fi
    reply=${reply:-$def}
    [[ $reply =~ ^[Yy] ]]
}

task_version() { command -v task >/dev/null 2>&1 && task --version 2>/dev/null </dev/null | head -1 || true; }

# fetch FILE-IN-REPO SHA256: download into $WORK (made by main: not here, this runs in $(…)), check it,
# print its path
fetch() {
    local name=${1##*/} url="$RAW/$1"
    local bar=-s; [ -t 2 ] && bar=--progress-bar
    curl -fSL --retry 3 "$bar" "$url" -o "$WORK/$name" || fail "could not download $url"
    printf '%s  %s\n' "$2" "$WORK/$name" | sha256sum -c --status \
        || fail "$name doesn't match its sha256 ($2): not using it"
    printf '%s' "$WORK/$name"
}

# older A B: A is a lower version than B (2.6.4-dev is newer than 2.6.3)
older() { [ "$1" != "$2" ] && [ "$(printf '%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]; }

# Whether the task that runs here is one this script put there: the task2 deb, or its build
ours() {
    if is_termux; then dpkg -s task2 >/dev/null 2>&1; return; fi
    [ -f "$PREFIX_DIR/share/doc/task/install_manifest.txt" ] \
        && [ "$(readlink -f "$(command -v task)")" = "$(readlink -f "$PREFIX_DIR/bin/task")" ]
}

# The package manager that owns a file, as "manager package", or nothing
owner() {
    local f=$1 p
    if command -v dpkg >/dev/null 2>&1 && p=$(dpkg -S "$f" 2>/dev/null); then
        printf 'apt %s' "${p%%:*}"
    elif command -v pacman >/dev/null 2>&1 && p=$(pacman -Qqo "$f" 2>/dev/null); then
        printf 'pacman %s' "$p"
    elif command -v rpm >/dev/null 2>&1 && p=$(rpm -qf --qf '%{NAME}' "$f" 2>/dev/null); then
        printf 'dnf %s' "$p"
    fi
}

save_tasks() {  # save_tasks VERSION: task export into ~/tasks-from-VERSION.json, or stop
    local out="$HOME/tasks-from-$1.json"
    if task rc.hooks=off export >"$out" 2>/dev/null </dev/null && [ "$(head -c1 "$out")" = "[" ]; then
        ok "your tasks saved in $out ($(grep -c '"uuid"' "$out" || true) tasks)"
    else
        fail "couldn't save your tasks with task export (into $out): nothing removed"
    fi
}

# Taskwarrior $1 (not 2.6) is installed: offer to replace it. 0 when it's gone, else exits.
replace_other() {
    local v=$1 path pm pkg
    path=$(readlink -f "$(command -v task)")
    warn "Taskwarrior $v is installed ($path), not 2.6."
    read -r pm pkg <<<"$(owner "$path")" || true
    if [ -z "${pm:-}" ]; then
        say "        It doesn't belong to a package, so this leaves it alone. Save your tasks"
        say "        (task export > ~/tasks-from-$v.json), remove $path, then run this again."
        exit 1
    fi
    local remove
    case "$pm" in
        apt)    remove="apt remove -y $pkg"; is_termux || remove="sudo $remove" ;;
        pacman) remove="sudo pacman -R --noconfirm $pkg" ;;
        dnf)    remove="sudo dnf remove -y $pkg" ;;
    esac
    say "        Replacing it: your tasks are saved first (task export into ~/tasks-from-$v.json),"
    say "        then '$remove' (your ~/.task stays as it is), then $VERSION is installed."
    if ! ask "Replace Taskwarrior $v with $VERSION?" n; then
        say "        Nothing changed. To do it yourself: task export > ~/tasks-from-$v.json; $remove;"
        say "        then run this again. More in $REPO#have-3x-already-save-your-tasks-first"
        exit 1
    fi
    save_tasks "$v"
    $remove </dev/null || fail "'$remove' failed; your tasks are saved, nothing else changed"
    hash -r
    ok "removed $pkg ($v)"
    if [ "$pm" = apt ] && ! is_termux; then  # Termux: task2 replaces it by name, nothing to pin
        local pin=/etc/apt/preferences.d/taskwarrior-2.6.pref
        printf 'Package: taskwarrior\nPin: version 3.*\nPin-Priority: -1\n' | sudo tee "$pin" >/dev/null \
            && ok "apt won't install taskwarrior 3.x again ($pin)" \
            || warn "couldn't write $pin; see $REPO#keeping-3x-away"
    elif [ "$pm" != apt ]; then
        say "        To keep 3.x from coming back: $REPO#keeping-3x-away"
    fi
}

install_termux() {
    local arch deb
    arch=$(uname -m)
    case "$arch" in
        aarch64|arm64) ;;
        *) fail "the task2 deb is for aarch64 (most phones); this device is $arch. termux/build.sh in $REPO is the recipe to build it." ;;
    esac
    say "Downloading $DEB"
    deb=$(fetch "termux/$DEB" "$DEB_SHA256")
    # apt installs its dependencies too (libc++, libgnutls, libuuid, libandroid-glob); dpkg -i would just fail
    apt install -y "$deb" </dev/null || fail "apt install $DEB failed"
    hash -r
    local v; v=$(task_version)
    [ "$v" = "$VERSION" ] || fail "installed $DEB, but task --version says '${v:-nothing}'"
    ok "Taskwarrior $v ($(command -v task)), as task2: pkg upgrade never swaps it for 3.x"
}

# What to install for the build, as one line for this machine's package manager
deps_line() {
    if command -v apt-get >/dev/null 2>&1; then say "sudo apt install cmake make g++ uuid-dev libgnutls28-dev"
    elif command -v dnf >/dev/null 2>&1; then  say "sudo dnf install cmake make gcc-c++ libuuid-devel gnutls-devel"
    elif command -v pacman >/dev/null 2>&1; then say "sudo pacman -S --needed base-devel cmake util-linux-libs gnutls"
    else say "cmake, make, a C++ compiler, and the development files of libuuid and gnutls"
    fi
}

has_header() { printf '#include <%s>\n' "$1" | c++ -E -x c++ - >/dev/null 2>&1; }

# build_install DIR LABEL: cmake, make, make install from source in DIR, keep the install list, check
# the result. Prints where it went.
build_install() {
    local dir=$1 label=$2 jobs
    jobs=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)
    mkdir -p "${LOG%/*}"
    say "Building Taskwarrior $label (a couple of minutes; the log is $(tilde "$LOG"))"
    if ! ( cd "$dir" &&
           cmake -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX_DIR" . &&
           make -j"$jobs" && make install ) >"$LOG" 2>&1 </dev/null; then
        tail -25 "$LOG" >&2
        fail "the build failed (the last lines are above, all of it in $(tilde "$LOG"))"
    fi
    # What make install put where, kept with it: removing it is xargs rm -f < this file
    local list="$PREFIX_DIR/share/doc/task/install_manifest.txt"
    # (CMake's list has no newline at its end: echo, or its last file and $list share a line)
    { cat "$dir/install_manifest.txt"; echo; printf '%s\n' "$list" "$STAMP"; } >"$list" 2>/dev/null || true
    local bin="$PREFIX_DIR/bin/task" v
    v=$("$bin" --version 2>/dev/null </dev/null | head -1 || true)
    [[ $v == 2.* ]] || fail "built and installed, but $bin --version says '${v:-nothing}'"
    ok "Taskwarrior $v in $(tilde "$bin")"
}

# remote_sha REF: the commit REF names in $SRC_REPO (a tag's commit, not the tag), or nothing
remote_sha() {
    local out
    out=$(git ls-remote "$SRC_REPO" "refs/heads/$1" "refs/tags/$1" "refs/tags/$1^{}" 2>/dev/null) || return 0
    # an annotated tag lists the tag and then its commit (^{}); prefer the commit
    { grep -F "refs/tags/$1^{}" <<<"$out" || grep -F "refs/heads/$1" <<<"$out" || head -1 <<<"$out"; } \
        | head -1 | cut -f1
}

install_linux() {
    local missing=() c
    for c in cmake make c++ tar; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
    [ -z "$REF" ] || command -v git >/dev/null 2>&1 || missing+=("git")
    if command -v c++ >/dev/null 2>&1; then
        has_header uuid/uuid.h     || missing+=("uuid headers")
        has_header gnutls/gnutls.h || missing+=("gnutls headers")
    fi
    if [ ${#missing[@]} -gt 0 ]; then
        warn "building Taskwarrior needs: ${missing[*]}"
        say "        $(deps_line)"
        [[ " ${missing[*]} " != *" git "* ]] || say "        and git: sudo apt install git (or your package manager's)"
        fail "install those, then run this again"
    fi
    ok "build tools"
    mkdir -p "$PREFIX_DIR" 2>/dev/null && [ -w "$PREFIX_DIR" ] \
        || fail "$PREFIX_DIR isn't writable by you; this doesn't use sudo (pick another TASK_PREFIX)"

    local bin="$PREFIX_DIR/bin/task"
    if [ -n "$REF" ]; then
        local sha
        sha=$(remote_sha "$REF")
        [ -n "$sha" ] || fail "$SRC_REPO has no branch or tag '$REF'"
        if [ -x "$bin" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$SRC_REPO $REF $sha" ]; then
            ok "Taskwarrior $("$bin" --version 2>/dev/null </dev/null | head -1) in $(tilde "$bin") is $REF as it is now (${sha:0:9}): nothing to do"
            return 0
        fi
        say "Fetching $REF (${sha:0:9}) from $SRC_REPO"
        git clone -q --depth 1 --branch "$REF" --recurse-submodules "$SRC_REPO" "$WORK/src" </dev/null \
            || fail "could not clone $REF of $SRC_REPO"
        sha=$(git -C "$WORK/src" rev-parse HEAD)
        build_install "$WORK/src" "$REF (${sha:0:9})"
        printf '%s %s %s\n' "$SRC_REPO" "$REF" "$sha" >"$STAMP"
        say "        Built from $REF; run $(tilde "$HOME/.task/scripts/taskwarrior-2.6") again to rebuild when $REF moves"
        say "        (TASK_REF=release goes back to the $VERSION release)."
    else
        say "Downloading $SRC"
        local tgz
        tgz=$(fetch "source/$SRC" "$SRC_SHA256")
        tar xzf "$tgz" -C "$WORK"
        build_install "$WORK/task-$VERSION" "$VERSION"
        rm -f "$STAMP"
    fi

    hash -r
    local first; first=$(command -v task || true)
    if [ -z "$first" ]; then
        warn "$(tilde "$PREFIX_DIR/bin") isn't on your PATH; add this to your shell's rc file:"
        if [ "$PREFIX_DIR" = "$HOME/.local" ]; then say '        export PATH="$HOME/.local/bin:$PATH"'
        else say "        export PATH=\"$PREFIX_DIR/bin:\$PATH\""; fi
    elif [ "$(readlink -f "$first")" != "$(readlink -f "$bin")" ]; then
        warn "another task comes first on your PATH: $first ($("$first" --version 2>/dev/null </dev/null | head -1))"
        say "        Put $(tilde "$PREFIX_DIR/bin") before it, or remove that one."
    fi
    say "        Your package manager doesn't know about this task, so it never upgrades it to 3.x."
    say "        Removing it, should you ever: xargs rm -f < $(tilde "$PREFIX_DIR/share/doc/task/install_manifest.txt")"
}

main() {
    # TASK_REF: given, or remembered from the last ref build; "release" forgets it
    local stamped=""; [ -f "$STAMP" ] && stamped=$(cut -d' ' -f2 "$STAMP")
    case "${TASK_REF-}" in
        release) REF="" ;;
        "")      REF=$stamped ;;
        *)       REF=$TASK_REF ;;
    esac
    if [ -n "$REF" ]; then say "Taskwarrior 2.x from $REF ($SRC_REPO)"; else say "Taskwarrior $VERSION"; fi
    say ""
    if [ -n "$REF" ] && is_termux; then
        fail "TASK_REF builds on Linux; on Termux the task2 deb is the release (termux/build.sh makes one)"
    fi
    command -v curl >/dev/null 2>&1 || fail "curl not found: install it, then run this again"
    trap '[ -z "$WORK" ] || rm -rf "$WORK"' EXIT

    local v; v=$(task_version)
    case "$v" in
        2.*)   if [ -n "$REF" ] || [ -n "$stamped" ]; then :     # a ref build, or back from one
               elif ! older "$v" "$VERSION"; then
                   ok "Taskwarrior $v is installed ($(command -v task)): nothing to do"; return 0
               elif ours; then
                   say "Updating Taskwarrior $v to $VERSION: the same data and settings, with fixes"
               elif [ "${TASK_REF-}" != release ]; then
                   ok "Taskwarrior $v is installed ($(command -v task)), not by this script: left alone"
                   say "        $VERSION is $v with fixes. To install it as well: run this with TASK_REF=release"
                   return 0
               fi ;;
        "")    ;;
        *)     replace_other "$v" ;;
    esac

    case "$(uname -s)" in
        Linux) ;;
        *) fail "this installs on Linux and Termux; $(uname -s) isn't either yet" ;;
    esac
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/taskwarrior-2.6.XXXXXX")
    if is_termux; then install_termux; else install_linux; fi

    say ""
    if [ -f "$HOME/.taskrc" ]; then say "Done."; else say "Done. task makes ~/.taskrc the first time you run it."; fi
}

main "$@"
