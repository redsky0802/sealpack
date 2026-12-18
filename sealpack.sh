#!/usr/bin/env bash
# MIT License
#
# Copyright (c) 2026 redsky0802
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.

# Sealpack: build and recover self-contained, passphrase-encrypted backups.
set -euo pipefail
umask 077
unset TAR_OPTIONS CDPATH GLOBIGNORE

readonly script_name=sealpack.sh
readonly payload_name=sealed.tar.gpg

fail() { printf '%s: %s\n' "$script_name" "$*" >&2; exit 1; }

usage() {
    cat <<'HELP'
Usage:
  bash sealpack.sh -e [SOURCE_DIR] OUTPUT.tgz
  bash sealpack.sh -d [BACKUP.tgz|sealed.tar.gpg]
  bash sealpack.sh -h|--help

  -e, --encrypt    Pack a directory under its original name.
  -d, --decrypt    Recover one directory in a private workspace.
  -h, --help       Show this help.

Encrypt:
  Omit SOURCE_DIR to pack the directory containing this script, including
  hidden files. Specify it explicitly if it contains .git or sealed.tar.gpg.
  Use a new .tgz path in an existing directory outside the source tree.
  Use single-line paths for the script, source, output and workspace.
  Only regular files and directories are supported. The running script
  replaces the top-level sealpack.sh in the archive only.

Decrypt:
  Read a .tgz/.tar.gz archive directly, or its extracted .tar.gpg payload.
  With no argument, read sealed.tar.gpg beside this script.
  Linux: use /dev/shm (must be tmpfs).
  Git Bash: set SEALPACK_WORKROOT to an existing secure working directory
  on a RAM disk or encrypted volume (for example /r/secure).
  On success, print the absolute path of the recovered directory.
  The caller must remove its parent working directory when finished.

  Use a trusted copy of this script, not an unverified outer archive member.
  A secure work directory is not a guarantee against swapping or hibernation.
  No GPG key is required; Pinentry prompts for the independent passphrase.
HELP
}

usage_error() { usage >&2; exit 2; }

# Keep the returned recovery path usable as a single line. Check before
# command substitution can silently strip a trailing newline from a name.
resolve_dir() {
    local dir=$1
    [[ $dir != - ]] || dir=./-  # cd treats a lone dash as OLDPWD.
    cd -P -- "$dir" || return 1
    [[ $PWD != *$'\n'* && $PWD != *$'\r'* ]] || return 1
    printf '%s\n' "$PWD"
}

# The location of the invoked script, not the caller's working directory.
[[ ${BASH_SOURCE[0]} != *$'\n'* && ${BASH_SOURCE[0]} != *$'\r'* ]] || fail 'invalid script path'
script_dir=$(resolve_dir "$(dirname -- "${BASH_SOURCE[0]}")") || fail 'invalid script directory'
script_path="$script_dir/$(basename -- "${BASH_SOURCE[0]}")"

work=''
keep=0
cleanup() {
    if [[ -n "$work" && $keep == 0 ]]; then
        # A restored directory may have read-only owner permissions.
        chmod -R u+rwX -- "$work" 2>/dev/null || :
        if ! rm -rf -- "$work"; then
            printf '%s: warning: could not remove %s\n' "$script_name" "$work" >&2
        fi
    fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

prepare_gpg() {
    if [[ -t 0 ]]; then
        GPG_TTY=$(tty)
        export GPG_TTY
    fi
}

# Compare directory identity as well as paths (case-insensitive volumes, etc.).
inside_source() {
    local dir=$1 source=$2 parent
    while :; do
        [[ "$dir" -ef "$source" ]] && return 0
        parent=$(dirname -- "$dir")
        [[ "$parent" != "$dir" ]] || return 1
        dir=$parent
    done
}

encrypt() {
    local src outdir out bad root replacement
    case $# in
        1)
            src=$script_dir; out=$1
            [[ ! -e "$src/.git" && ! -e "$src/$payload_name" ]] ||
                fail 'specify SOURCE_DIR explicitly when .git or sealed.tar.gpg is present'
            printf 'Source: %s\n' "$src" >&2
            ;;
        2) src=$1; out=$2 ;;
        *) usage_error ;;
    esac
    [[ -n "$src" && -n "$out" ]] || usage_error
    src=$(resolve_dir "$src") || fail 'invalid source directory'
    root=${src##*/}
    [[ -n "$root" ]] || fail 'cannot archive the filesystem root'
    bad=$(find "$src" ! -type d ! -type f -print -quit)
    [[ -z "$bad" ]] || fail "unsupported file type: $bad"
    if [[ -e "$src/$script_name" && ! -f "$src/$script_name" ]]; then
        fail "reserved path is not a regular file: $src/$script_name"
    fi

    [[ "$out" == *.tgz && "$out" != *$'\n'* && "$out" != *$'\r'* ]] ||
        fail 'expected a single-line output path ending in .tgz'
    outdir=$(resolve_dir "$(dirname -- "$out")") || fail 'invalid output directory'
    out="${outdir%/}/${out##*/}"
    if inside_source "$outdir" "$src"; then
        fail 'output must be outside the source directory'
    fi
    [[ ! -e "$out" && ! -L "$out" ]] || fail "output already exists: $out"

    prepare_gpg
    # The output filesystem receives only ciphertext and the public script.
    work=$(mktemp -d -- "${outdir%/}/.sealpack.XXXXXXXX")
    cp -- "$script_path" "$work/$script_name"
    chmod 700 -- "$work/$script_name"

    # Tar sees "." and "./..." from the source, then a bare "sealpack.sh"
    # from staging. Exclude only the source's top-level copy, give the staged
    # member the same ./ prefix and replace the leading dot in all names.
    # A basename cannot contain the / delimiter. Quote literal \ and & in
    # the replacement. No plaintext filenames are staged on the output disk.
    replacement=${root//\\/\\\\}
    replacement=${replacement//&/'\&'}
    tar -cf - --hard-dereference \
        --anchored --no-wildcards --exclude="./$script_name" \
        --transform='s|^sealpack\.sh$|./&|' --transform="s/^\./$replacement/" \
        -C "$src" . -C "$work" "$script_name" |
        gpg --no-options --symmetric --cipher-algo AES256 \
            --s2k-mode 3 --s2k-digest-algo SHA256 --s2k-count 65011712 \
            --no-symkey-cache --output "$work/$payload_name"

    tar -C "$work" -czf "$work/archive.tgz" "$payload_name" "$script_name"
    chmod 600 -- "$work/archive.tgz"

    # Publish only a complete archive; GNU mv -n may return success without
    # moving, so also check whether the staging file still exists.
    mv -nT -- "$work/archive.tgz" "$out"
    [[ ! -e "$work/archive.tgz" ]] || fail "output appeared during encryption: $out"
    printf 'Created: %s\n' "$out"
}

get_workroot() {
    local workroot
    case "$1" in
        Linux)
            workroot=/dev/shm
            [[ $(stat -f -c %T -- "$workroot") == tmpfs ]] || fail '/dev/shm is not tmpfs'
            ;;
        MINGW*|MSYS*)
            workroot=${SEALPACK_WORKROOT:-}
            [[ -n "$workroot" ]] || fail 'set SEALPACK_WORKROOT to a secure working directory (e.g. /r/secure)'
            ;;
        *) fail 'unsupported operating system' ;;
    esac
    [[ -d "$workroot" && -w "$workroot" && -x "$workroot" ]] || fail "invalid working directory: $workroot"
    resolve_dir "$workroot" || fail "cannot access working directory: $workroot"
}

decrypt() {
    local archive os workroot plain status root
    local -a roots
    [[ $# -le 1 ]] || usage_error
    archive=${1-"$script_dir/$payload_name"}
    [[ -f "$archive" ]] || fail "archive not found: $archive"
    os=$(uname -s)
    workroot=$(get_workroot "$os") || exit 1
    prepare_gpg
    work=$(mktemp -d -- "${workroot%/}/sealpack.XXXXXXXX")
    # Leave no fixed filenames reserved when restoring the original root.
    plain=$(mktemp -- "$work/.sealed.XXXXXXXX")
    status="$work/gpg.status"

    # Only the ciphertext member is read from the outer archive. Never execute
    # or extract its unauthenticated script. Verify GPG's exit status before tar.
    case "$archive" in
        *.tgz|*.tar.gz)
            tar --force-local -xOzf "$archive" -- "$payload_name" |
                gpg --no-options --no-symkey-cache --status-file "$status" --decrypt --output - > "$plain"
            ;;
        *)
            gpg --no-options --no-symkey-cache --status-file "$status" --decrypt --output - -- "$archive" > "$plain"
            ;;
    esac

    # GPG can successfully unpack an unencrypted literal-data packet as well.
    # Require a successful symmetric decryption with integrity protection.
    if ! LC_ALL=C awk '
        { sub(/\r$/, "") }
        $1 == "[GNUPG:]" && $2 == "NEED_PASSPHRASE_SYM" { sym=1 }
        $1 == "[GNUPG:]" && $2 == "DECRYPTION_OKAY" { ok=1 }
        $1 == "[GNUPG:]" && $2 == "GOODMDC" { integrity=1 }
        $1 == "[GNUPG:]" && $2 == "DECRYPTION_INFO" && $5+0 > 0 { integrity=1 }
        END { exit !(sym && ok && integrity) }
    ' "$status"; then
        fail 'payload is not a successfully decrypted integrity-protected symmetric message'
    fi
    rm -- "$status"

    # Reject special files, symlinks and hard links before extraction. GNU tar's
    # verbose listing starts with a file-type character; escaped names ensure
    # embedded newlines cannot be interpreted as extra listing entries.
    if ! LC_ALL=C tar -tvf "$plain" --quoting-style=escape |
        LC_ALL=C awk 'substr($0,1,1) !~ /^[-d]$/ { bad=1 } END { exit bad }'; then
        fail 'invalid tar or unsupported member type'
    fi
    # The first member declares the sole root, including its trailing slash.
    # Compare escaped names literally. Never feed listing text back to tar.
    # Use -P only for listing so absolute paths remain visible to the check.
    if ! LC_ALL=C tar -Ptf "$plain" --quoting-style=escape |
        LC_ALL=C awk -v os="$os" '
            NR == 1 { root=$0; if (root !~ /^[^/]+\/$/) bad=1 }
            index($0, root) != 1 || /(^|\/)\.\.?(\/|$)/ || /\/\// { bad=1 }
            os != "Linux" && (index($0, "\\\\") || index($0, ":")) { bad=1 }
            END { exit (NR == 0 || bad) }
        '; then
        fail 'unexpected archive member path'
    fi
    # Get the actual name from the filesystem, including hidden directories.
    tar -xf "$plain" -C "$work" --no-same-owner --no-same-permissions \
        --keep-old-files
    rm -- "$plain"
    shopt -s dotglob nullglob
    roots=("$work"/*)
    [[ ${#roots[@]} == 1 ]] || fail 'expected exactly one recovered directory'
    root=${roots[0]}
    [[ -d "$root" && ! -L "$root" && $root != *$'\n'* && $root != *$'\r'* ]] ||
        fail 'invalid inner directory'
    [[ -f "$root/$script_name" && ! -L "$root/$script_name" ]] || fail "missing $script_name"
    printf '%s\n' "$root"
    keep=1
}

case ${1-} in
    -h|--help) [[ $# == 1 ]] || usage_error; usage; exit 0 ;;
    -e|--encrypt) command=encrypt ;;
    -d|--decrypt) command=decrypt ;;
    *) usage_error ;;
esac
shift
if [[ $# == 1 && ( $1 == -h || $1 == --help ) ]]; then
    usage
else
    "$command" "$@"
fi
