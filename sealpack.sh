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
unset TAR_OPTIONS

readonly script_name=sealpack.sh
readonly payload_name=private_keys.tar.gpg
readonly root_name=private_keys

fail() { printf '%s: %s\n' "$script_name" "$*" >&2; exit 1; }

usage() {
    cat <<'HELP'
Usage:
  bash sealpack.sh encrypt SOURCE_DIR OUTPUT.tgz
  bash sealpack.sh encrypt OUTPUT.tgz
  bash sealpack.sh decrypt [BACKUP.tgz|private_keys.tar.gpg]
  bash sealpack.sh -h|--help

Encrypt:
  SOURCE_DIR must be an existing directory named private_keys.
  With only OUTPUT.tgz, use the directory containing this script; that
  directory must be named private_keys. The output parent must exist.
  The output must be outside SOURCE_DIR and must not already exist.
  The running script is included in both archive layers, without changing
  SOURCE_DIR. Only regular files and directories are supported.

Decrypt:
  Read a .tgz/.tar.gz archive directly, or its extracted .tar.gpg payload.
  With no argument, read private_keys.tar.gpg beside this script.
  Linux: use /dev/shm (must be tmpfs).
  Git Bash: set PRIVATE_KEYS_WORKROOT to an existing secure working directory
  on a RAM disk or encrypted volume (for example /r/secure).
  On success, print the absolute path of the recovered private_keys directory.
  The caller must remove its parent working directory when finished.

  Use a trusted copy of this script, not an unverified outer archive member.
  A secure work directory is not a guarantee against swapping or hibernation.
  No GPG key is required; Pinentry prompts for the independent passphrase.
HELP
}

usage_error() { usage >&2; exit 2; }

# The location of the invoked script, not the caller's working directory.
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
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
    local src outdir name out bad file
    local -a members=()
    case $# in
        1) src=$script_dir; out=$1 ;;
        2) src=$1; out=$2 ;;
        *) usage_error ;;
    esac
    [[ -n "$src" && -n "$out" ]] || usage_error
    src=$(cd -- "$src" && pwd -P) || fail 'source directory must exist'
    [[ ${src##*/} == "$root_name" ]] || fail "source directory must be named $root_name"
    bad=$(find "$src" ! -type d ! -type f -print -quit)
    [[ -z "$bad" ]] || fail "unsupported file type: $bad"
    if [[ -e "$src/$script_name" && ! -f "$src/$script_name" ]]; then
        fail "reserved path is not a regular file: $src/$script_name"
    fi

    outdir=$(cd -- "$(dirname -- "$out")" && pwd -P) || fail 'output directory must exist'
    name=$(basename -- "$out")
    [[ "$name" == *.tgz ]] || fail 'output filename must end in .tgz'
    out="${outdir%/}/$name"
    if inside_source "$outdir" "$src"; then
        fail "output must be outside $root_name/"
    fi
    [[ ! -e "$out" && ! -L "$out" ]] || fail "output already exists: $out"

    prepare_gpg
    # The output filesystem receives only ciphertext and the public script.
    work=$(mktemp -d -- "${outdir%/}/.private_keys.XXXXXXXX")
    mkdir -- "$work/$root_name"
    cp -- "$script_path" "$work/$root_name/$script_name"
    chmod 700 -- "$work/$root_name/$script_name"

    # Archive the root directory itself and all its children (including dotfiles),
    # except an existing copy of our script. Append the exact staged script copy.
    # No plaintext tar or second copy of any secret is created on disk.
    shopt -s dotglob nullglob
    for file in "$src"/*; do
        [[ ${file##*/} != "$script_name" ]] || continue
        members+=("$root_name/${file##*/}")
    done
    shopt -u dotglob nullglob
    tar -cf - --hard-dereference \
        -C "$(dirname -- "$src")" --no-recursion "$root_name" \
        --recursion "${members[@]}" \
        -C "$work" "$root_name/$script_name" |
        gpg --no-options --symmetric --cipher-algo AES256 \
            --s2k-mode 3 --s2k-digest-algo SHA256 --s2k-count 65011712 \
            --no-symkey-cache --output "$work/$payload_name"

    tar -C "$work" -czf "$work/archive.tgz" "$payload_name" \
        -C "$work/$root_name" "$script_name"
    chmod 600 -- "$work/archive.tgz"

    # Publish only a complete archive; GNU mv -n may return success without
    # moving, so also check whether the staging file still exists.
    mv -nT -- "$work/archive.tgz" "$out"
    [[ ! -e "$work/archive.tgz" ]] || fail "output appeared during encryption: $out"
    printf 'Created: %s\n' "$out"
}

get_workroot() {
    local workroot
    case "$(uname -s)" in
        Linux)
            workroot=/dev/shm
            [[ $(stat -f -c %T -- "$workroot") == tmpfs ]] || fail '/dev/shm is not tmpfs'
            ;;
        MINGW*|MSYS*)
            workroot=${PRIVATE_KEYS_WORKROOT:-}
            [[ -n "$workroot" ]] || fail 'set PRIVATE_KEYS_WORKROOT to a secure working directory (e.g. /r/secure)'
            ;;
        *) fail 'unsupported operating system' ;;
    esac
    [[ -d "$workroot" && -w "$workroot" && -x "$workroot" ]] || fail "invalid working directory: $workroot"
    (cd -- "$workroot" && pwd -P) || fail "cannot access working directory: $workroot"
}

decrypt() {
    local archive workroot plain status
    [[ $# -le 1 ]] || usage_error
    archive=${1-"$script_dir/$payload_name"}
    [[ -f "$archive" ]] || fail "archive not found: $archive"
    workroot=$(get_workroot) || exit 1
    prepare_gpg
    work=$(mktemp -d -- "${workroot%/}/private_keys.XXXXXXXX")
    plain="$work/private_keys.tar"
    status="$work/gpg.status"

    # Only the ciphertext member is read from the outer archive. Never execute
    # or extract its unauthenticated script. Verify GPG's exit status before tar.
    case "$archive" in
        *.tgz|*.tar.gz)
            tar -xOzf "$archive" -- "$payload_name" |
                gpg --no-options --no-symkey-cache --status-file "$status" --decrypt --output "$plain"
            ;;
        *)
            gpg --no-options --no-symkey-cache --status-file "$status" --decrypt --output "$plain" -- "$archive"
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

    # Reject special files, symlinks and hard links before extraction. GNU tar's
    # verbose listing starts with a file-type character; escaped names ensure
    # embedded newlines cannot be interpreted as extra listing entries.
    if ! LC_ALL=C tar -tvf "$plain" --quoting-style=escape |
        LC_ALL=C awk 'substr($0,1,1) !~ /^[-d]$/ { bad=1 } END { exit bad }'; then
        fail 'invalid tar or unsupported member type'
    fi
    # Accept only paths rooted in private_keys, never absolute or parent paths.
    if ! tar -tf "$plain" --quoting-style=escape |
        LC_ALL=C awk '$0 !~ /^private_keys(\/|$)/ || $0 ~ /(^|\/)\.\.(\/|$)/ { bad=1 } END { exit bad }'; then
        fail 'unexpected archive member path'
    fi
    # Fresh private destination; do not restore directly to ~/.ssh or ~/.gnupg.
    tar -xf "$plain" -C "$work" --no-same-owner --no-same-permissions \
        --keep-old-files -- "$root_name"
    [[ -d "$work/$root_name" && ! -L "$work/$root_name" ]] || fail 'invalid inner directory'

    # A Sealpack archive must contain its self-contained recovery script.
    [[ -f "$work/$root_name/$script_name" ]] || fail "missing $script_name"
    rm -- "$plain" "$status"
    keep=1
    printf '%s\n' "$work/$root_name"
}

case ${1-} in
    -h|--help) [[ $# == 1 ]] || usage_error; usage ;;
    encrypt|decrypt)
        command=$1
        shift
        if [[ $# == 1 && ( $1 == -h || $1 == --help ) ]]; then
            usage
        else
            "$command" "$@"
        fi
        ;;
    *) usage_error ;;
esac
