#!/usr/bin/env bash
# Regression tests for sealpack.sh. Dummy data only; never use real keys.
set -euo pipefail
umask 077
unset TAR_OPTIONS
[[ $(uname -s) == Linux ]] || { echo 'Run this test suite on Linux.' >&2; exit 1; }
[[ $(stat -f -c %T /dev/shm) == tmpfs ]] || { echo '/dev/shm must be tmpfs.' >&2; exit 1; }
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
script="$repo/sealpack.sh"
real_gpg=$(command -v gpg)
real_uname=$(command -v uname)
real_stat=$(command -v stat)
real_mv=$(command -v mv)
base=$(mktemp -d "${TMPDIR:-/tmp}/sealpack-test.XXXXXXXX")
# Only dummy data are stored here. Test wrappers need an executable volume.
recoveries=()
cleanup() {
    for dir in "${recoveries[@]}"; do
        chmod -R u+rwX -- "$dir" 2>/dev/null || :
        rm -rf -- "$dir"
    done
    gpgconf --kill all >/dev/null 2>&1 || :
    chmod -R u+rwX -- "$base" 2>/dev/null || :
    rm -rf -- "$base"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$base/bin" "$base/gnupg" "$base/secure work" "$base/seed/private_keys/ids/rsa" "$base/seed/private_keys/GPG1"
export GNUPGHOME="$base/gnupg" PATH="$base/bin:$PATH"
export TEST_GPG="$real_gpg" TEST_UNAME="$real_uname" TEST_STAT="$real_stat" TEST_MV="$real_mv"
export TEST_PASSPHRASE='regression-test-only'
cat > "$base/bin/gpg" <<'WRAP'
#!/usr/bin/env bash
exec "$TEST_GPG" --no-options --batch --pinentry-mode loopback --passphrase "$TEST_PASSPHRASE" "$@"
WRAP
cat > "$base/bin/uname" <<'WRAP'
#!/usr/bin/env bash
if [[ ${1-} == -s && -n ${TEST_OS:-} ]]; then printf '%s\n' "$TEST_OS"; else exec "$TEST_UNAME" "$@"; fi
WRAP
cat > "$base/bin/stat" <<'WRAP'
#!/usr/bin/env bash
if [[ ${TEST_NOT_TMPFS:-0} == 1 && ${1-} == -f ]]; then echo ext2/ext3; else exec "$TEST_STAT" "$@"; fi
WRAP
cat > "$base/bin/mv" <<'WRAP'
#!/usr/bin/env bash
if [[ ${TEST_MV_RACE:-0} == 1 && ${1-} == -nT ]]; then
    printf 'existing file\n' > "${@: -1}"
fi
exec "$TEST_MV" "$@"
WRAP
chmod 700 "$base/bin/"*
# Do not silently fall through to real, interactive GPG if TMPDIR is noexec.
[[ $(TEST_OS=MSYS_TEST "$base/bin/uname" -s) == MSYS_TEST ]] || { echo "Use an executable TMPDIR for test wrappers." >&2; exit 1; }
src="$base/seed/private_keys"
printf 'dummy private data\n' > "$src/ids/rsa/id_rsa"
printf 'dummy public data\n' > "$src/ids/rsa/id_rsa.pub"
printf 'dummy gpg export\n' > "$src/GPG1/file with spaces.asc"
printf 'hidden data\n' > "$src/.hidden"
printf 'old embedded script\n' > "$src/sealpack.sh"
ln "$src/.hidden" "$src/hardlink"
chmod 755 "$src"; chmod 644 "$src/ids/rsa/id_rsa.pub"
count=0
pass() { count=$((count+1)); printf 'PASS %02d %s\n' "$count" "$*"; }
reject() {
    if "$@" > "$base/reject.out" 2> "$base/reject.err"; then
        printf 'FAIL: expected rejection: %s\n' "$*" >&2; exit 1
    fi
}
no_stage() { [[ -z $(find "$base" -maxdepth 1 -name '.private_keys.*' -print -quit) ]]; }
work_empty() { [[ -z $(find "$base/secure work" -mindepth 1 -print -quit) ]]; }
recover() {
    recovered=$(bash "$script" decrypt "$1")
    recoveries+=("${recovered%/*}")
}

bash -n "$script"
for opt in -h --help; do bash "$script" "$opt" >/dev/null; done
bash "$script" decrypt -h >/dev/null
bash "$script" encrypt --help >/dev/null
reject bash "$script" invalid
reject bash "$script"
pass 'syntax, help and invalid command'

archive="$base/backup.tgz"
bash "$script" encrypt "$src" "$archive" >/dev/null
[[ $(tar -tzf "$archive") == $'private_keys.tar.gpg\nsealpack.sh' ]]
[[ $(cat "$src/sealpack.sh") == 'old embedded script' ]]
[[ $(stat -c %a "$archive") == 600 ]]
no_stage
pass 'external-script encryption, exact outer format, source unchanged'

recover "$archive"
first=$recovered
cmp "$script" "$first/sealpack.sh"
tar -xOzf "$archive" sealpack.sh | cmp - "$first/sealpack.sh"
cmp "$src/ids/rsa/id_rsa" "$first/ids/rsa/id_rsa"
cmp "$src/GPG1/file with spaces.asc" "$first/GPG1/file with spaces.asc"
cmp "$src/.hidden" "$first/.hidden"
cmp "$src/hardlink" "$first/hardlink"
[[ ! "$first/.hidden" -ef "$first/hardlink" ]]
[[ $(stat -c %a "$first") == 700 && $(stat -c %a "$first/ids/rsa/id_rsa.pub") == 600 ]]
[[ ! -e "${first%/*}/private_keys.tar" ]]
pass 'Linux recovery, identical embedded scripts, content, modes and hard links'

mkdir "$base/outer"
tar -xzf "$archive" -C "$base/outer"
recovered=$(cd / && bash "$base/outer/sealpack.sh" decrypt)
recoveries+=("${recovered%/*}")
cmp "$first/.hidden" "$recovered/.hidden"
pass 'default payload relative to script, independent of working directory'

recover "$base/outer/private_keys.tar.gpg"
cmp "$first/.hidden" "$recovered/.hidden"
pass 'direct encrypted-payload recovery'

bash "$first/sealpack.sh" encrypt "$base/repacked.tgz" >/dev/null
recover "$base/repacked.tgz"
cmp "$first/ids/rsa/id_rsa" "$recovered/ids/rsa/id_rsa"
cmp "$script" "$recovered/sealpack.sh"
pass 're-encryption using only the recovered directory'

before=$(sha256sum "$archive")
reject bash "$script" encrypt "$src" "$archive"
[[ $(sha256sum "$archive") == "$before" ]]
reject bash "$script" encrypt "$src" "$src/no.tgz"
reject bash "$script" encrypt "$src" "$base/wrong.tar.gz"
reject bash "$script" encrypt "$base/seed" "$base/wrong.tgz"
reject bash "$script" encrypt "$src" "$base/missing/new.tgz"
ln -s "$base/nonexistent" "$base/dangling.tgz"
reject bash "$script" encrypt "$src" "$base/dangling.tgz"
no_stage
pass 'output, source and overwrite protection'

ln -s "$src" "$base/alias"
reject bash "$script" encrypt "$src" "$base/alias/no.tgz"
no_stage
pass 'recursive output via symlink rejected'

ln -s /etc/passwd "$src/link"
reject bash "$script" encrypt "$src" "$base/link.tgz"
rm "$src/link"
mkfifo "$src/fifo"
reject bash "$script" encrypt "$src" "$base/fifo.tgz"
rm "$src/fifo"
no_stage
pass 'source symlink and FIFO rejected'

export TEST_MV_RACE=1
reject bash "$script" encrypt "$src" "$base/race.tgz"
unset TEST_MV_RACE
[[ $(cat "$base/race.tgz") == 'existing file' ]]
no_stage
pass 'output publication race does not overwrite the new file'

export TEST_NOT_TMPFS=1
reject bash "$script" decrypt "$archive"
unset TEST_NOT_TMPFS
pass 'Linux refuses non-tmpfs workspace'

export TEST_OS=MINGW64_NT-10.0
export PRIVATE_KEYS_WORKROOT="$base/secure work"
recover "$archive"
[[ "$recovered" == "$base/secure work/"* ]]
cmp "$first/.hidden" "$recovered/.hidden"
rm -rf -- "${recovered%/*}"
work_empty
pass 'simulated MINGW64, path containing spaces'

export TEST_OS=MSYS_NT-10.0
recovered=$(cd "$base" && PRIVATE_KEYS_WORKROOT='secure work' bash "$script" decrypt "$archive")
[[ "$recovered" == "$base/secure work/"* ]]
recoveries+=("${recovered%/*}")
rm -rf -- "${recovered%/*}"
work_empty
pass 'simulated MSYS, relative workspace converted to absolute path'

unset PRIVATE_KEYS_WORKROOT
reject bash "$script" decrypt "$archive"
export PRIVATE_KEYS_WORKROOT=''
reject bash "$script" decrypt "$archive"
export PRIVATE_KEYS_WORKROOT="$base/missing"
reject bash "$script" decrypt "$archive"
export PRIVATE_KEYS_WORKROOT="$archive"
reject bash "$script" decrypt "$archive"
pass 'Git Bash requires an existing directory'

export PRIVATE_KEYS_WORKROOT="$base/secure work"
export TEST_OS=OtherOS
reject bash "$script" decrypt "$archive"
export TEST_OS=MSYS_NT-10.0
work_empty
pass 'unknown OS rejected'

export TEST_PASSPHRASE='incorrect-test-passphrase'
reject bash "$script" decrypt "$archive"
unset TEST_PASSPHRASE
export TEST_PASSPHRASE='regression-test-only'
work_empty
pass 'wrong passphrase leaves no working directory'

head -c 100 "$base/outer/private_keys.tar.gpg" > "$base/broken.gpg"
reject bash "$script" decrypt "$base/broken.gpg"
work_empty
pass 'truncated ciphertext rejected and cleaned up'

printf 'not a tar archive' | gpg --symmetric --no-symkey-cache --output "$base/not-tar.gpg"
reject bash "$script" decrypt "$base/not-tar.gpg"
work_empty
pass 'invalid decrypted tar rejected and cleaned up'

mkdir -p "$base/bad/private_keys"
ln -s /etc/passwd "$base/bad/private_keys/link"
tar -C "$base/bad" -cf - private_keys | gpg --symmetric --no-symkey-cache --output "$base/link.gpg"
reject bash "$script" decrypt "$base/link.gpg"
work_empty
pass 'inner tar with symlink rejected before extraction'

printf 'unexpected member\n' > "$base/bad/extra"
rm "$base/bad/private_keys/link"
tar -C "$base/bad" -cf - private_keys extra | gpg --symmetric --no-symkey-cache --output "$base/extra.gpg"
reject bash "$script" decrypt "$base/extra.gpg"
work_empty
pass 'unexpected inner member rejected'

tar -C "$base/bad" -cf - private_keys | gpg --symmetric --no-symkey-cache --output "$base/no-script.gpg"
reject bash "$script" decrypt "$base/no-script.gpg"
work_empty
grep -q 'missing sealpack.sh' "$base/reject.err"
pass 'missing embedded Sealpack script rejected and cleaned up'

# GPG --decrypt accepts a literal-data packet even though no encryption
# took place. The utility must reject it before restoring any files.
tar -C "$base/seed" -cf - private_keys | gpg --store --output "$base/stored.gpg"
reject bash "$script" decrypt "$base/stored.gpg"
grep -q 'integrity-protected symmetric message' "$base/reject.err"
work_empty
pass 'unencrypted OpenPGP literal-data payload rejected'

printf '%d tests passed.\n' "$count"
