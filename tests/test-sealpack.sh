#!/usr/bin/env bash
# Regression tests for sealpack.sh. Dummy data only; never use real keys.
set -euo pipefail
umask 077
unset TAR_OPTIONS CDPATH TEST_OS TEST_NOT_TMPFS TEST_MV_RACE
[[ $(uname -s) == Linux ]] || { echo 'Run this test suite on Linux.' >&2; exit 1; }
[[ $(stat -f -c %T /dev/shm) == tmpfs ]] || { echo '/dev/shm must be tmpfs.' >&2; exit 1; }
repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
script="$repo/sealpack.sh"
real_gpg=$(command -v gpg)
real_uname=$(command -v uname)
real_stat=$(command -v stat)
real_mv=$(command -v mv)
base=$(mktemp -d "${TMPDIR:-/tmp}/sealpack-test.XXXXXXXX")
export GNUPGHOME="$base/gnupg"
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
mkdir -p "$base/bin" "$base/gnupg" "$base/secure work" "$base/seed/vault/ids/rsa" "$base/seed/vault/GPG1"
export PATH="$base/bin:$PATH"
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
src="$base/seed/vault"
printf 'dummy private data\n' > "$src/ids/rsa/id_rsa"
printf 'dummy public data\n' > "$src/ids/rsa/id_rsa.pub"
printf 'dummy gpg export\n' > "$src/GPG1/file with spaces.asc"
printf 'nested script\n' > "$src/GPG1/sealpack.sh"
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
no_stage() { [[ -z $(find "$base" -maxdepth 1 -name '.sealpack.*' -print -quit) ]]; }
work_empty() { [[ -z $(find "$base/secure work" -mindepth 1 -print -quit) ]]; }
# Give test fixtures an explicit S2K count so gpg need not query an agent.
fixture() { gpg --symmetric --s2k-count 65011712 --no-symkey-cache --output "$1"; }
recover() {
    recovered=$(bash "$script" -d "$1")
    recoveries+=("${recovered%/*}")
}

bash -n "$script"
for opt in -h --help; do bash "$script" "$opt" >/dev/null; done
bash "$script" -d -h >/dev/null
bash "$script" -e --help >/dev/null
reject bash "$script" invalid
reject bash "$script"
reject bash "$script" -e
reject bash "$script" -e a b c
reject bash "$script" -d a b
reject bash "$script" encrypt "$src" "$base/old.tgz"
reject bash "$script" decrypt
pass 'syntax, help and invalid command'

archive="$base/backup.tgz"
bash "$script" -e "$src" "$archive" >/dev/null
[[ $(tar -tzf "$archive") == $'sealed.tar.gpg\nsealpack.sh' ]]
[[ $(cat "$src/sealpack.sh") == 'old embedded script' ]]
[[ $(stat -c %a "$archive") == 600 ]]
no_stage
pass 'external-script encryption, exact outer format, source unchanged'

recover "$archive"
first=$recovered
[[ $first == /dev/shm/sealpack.????????/vault ]]
cmp "$script" "$first/sealpack.sh"
tar -xOzf "$archive" sealpack.sh | cmp - "$first/sealpack.sh"
cmp "$src/ids/rsa/id_rsa" "$first/ids/rsa/id_rsa"
cmp "$src/GPG1/file with spaces.asc" "$first/GPG1/file with spaces.asc"
cmp "$src/GPG1/sealpack.sh" "$first/GPG1/sealpack.sh"
cmp "$src/.hidden" "$first/.hidden"
cmp "$src/hardlink" "$first/hardlink"
[[ ! "$first/.hidden" -ef "$first/hardlink" ]]
[[ $(stat -c %a "$first") == 700 && $(stat -c %a "$first/ids/rsa/id_rsa.pub") == 600 ]]
[[ $(find "${first%/*}" -mindepth 1 -maxdepth 1 -printf '%f') == vault ]]
pass 'Linux recovery, identical embedded scripts, content, modes and hard links'

mkdir "$base/outer"
tar -xzf "$archive" -C "$base/outer"
recovered=$(cd / && bash "$base/outer/sealpack.sh" -d)
recoveries+=("${recovered%/*}")
cmp "$first/.hidden" "$recovered/.hidden"
pass 'default payload relative to script, independent of working directory'

recover "$base/outer/sealed.tar.gpg"
cmp "$first/.hidden" "$recovered/.hidden"
pass 'direct encrypted-payload recovery'

bash "$first/sealpack.sh" -e "$base/repacked.tgz" >/dev/null
recover "$base/repacked.tgz"
[[ ${recovered##*/} == vault ]]
cmp "$first/ids/rsa/id_rsa" "$recovered/ids/rsa/id_rsa"
cmp "$script" "$recovered/sealpack.sh"
pass 're-encryption using only the recovered directory'

mkdir -p "$base/tool/.git"
cp "$script" "$base/tool/sealpack.sh"
reject bash "$base/tool/sealpack.sh" -e "$base/implicit.tgz"
reject bash "$base/outer/sealpack.sh" -e "$base/implicit.tgz"
[[ ! -e "$base/implicit.tgz" ]]
pass 'implicit encryption refuses a checkout or unpacked outer archive'

# Exercise literal tar replacement, leading dashes, dot directories, UTF-8,
# spaces, metacharacters, and names also used by the working files.
for name in '-VPN 配置 [*] & \1|,;' '-' '.exports' 'sealed.tar.gpg' 'gpg.status' 'sealpack.sh'; do
    dir="$base/seed/$name"
    mkdir -p "$dir/empty" "$dir/.hidden"
    printf 'dummy profile\n' > "$dir/.hidden/-profile.conf"
    printf 'dummy export\n' > "$dir/"$'vault\nexport.json'
    (cd "$base/seed" && bash "$script" --encrypt "$name" "$base/example.tgz") >/dev/null
    recovered=$(bash "$script" --decrypt "$base/example.tgz")
    recoveries+=("${recovered%/*}")
    [[ ${recovered##*/} == "$name" && -d "$recovered/empty" ]]
    cmp "$dir/.hidden/-profile.conf" "$recovered/.hidden/-profile.conf"
    cmp "$dir/"$'vault\nexport.json' "$recovered/"$'vault\nexport.json'
    cmp "$script" "$recovered/sealpack.sh"
    [[ ! -e "$dir/sealpack.sh" ]]
    rm -- "$base/example.tgz"
done
pass 'round-trip arbitrary names, hidden files, empty subdirectories and multiline filenames'

mkdir "$base/exports"
printf 'dummy ciphertext\n' > "$base/exports/sealed.tar.gpg"
printf '{"dummy": true}\n' > "$base/exports/passwords.json"
bash "$script" -e "$base/exports/" "$base/sealed.tgz" >/dev/null
mv -- "$base/sealed.tgz" "$base/renamed.tar.gz"
recover "$base/renamed.tar.gz"
[[ ${recovered##*/} == exports ]]
cmp "$base/exports/sealed.tar.gpg" "$recovered/sealed.tar.gpg"
cmp "$base/exports/passwords.json" "$recovered/passwords.json"
pass 'explicit source containing sealed.tar.gpg and renamed outer archive'

mkdir "$base/empty" "$base/empty"$'\n'
reject bash "$script" -e "$base/empty"$'\n' "$base/empty.tgz"
bash "$script" -e "$base/empty" "$base/empty.tgz" >/dev/null
recover "$base/empty.tgz"
[[ ${recovered##*/} == empty && -f "$recovered/sealpack.sh" ]]
pass 'empty source and rejection of ambiguous multiline source paths'

before=$(sha256sum "$archive")
reject bash "$script" -e "$src" "$archive"
[[ $(sha256sum "$archive") == "$before" ]]
reject bash "$script" -e "$src" "$src/no.tgz"
reject bash "$script" -e "$src" "$base/wrong.tar.gz"
reject bash "$script" -e "$base/not-found" "$base/wrong.tgz"
reject bash "$script" -e "$src" "$base/missing/new.tgz"
reject bash "$script" -e / "$base/root.tgz"
mkdir "$src/ids/tmp"
reject bash "$script" -e "$src" "$src/ids/tmp/nested.tgz"
ln -s "$base/nonexistent" "$base/dangling.tgz"
reject bash "$script" -e "$src" "$base/dangling.tgz"
no_stage
pass 'output, source and overwrite protection'

ln -s "$src" "$base/alias"
reject bash "$script" -e "$src" "$base/alias/no.tgz"
no_stage
pass 'recursive output via symlink rejected'

ln -s /etc/passwd "$src/link"
reject bash "$script" -e "$src" "$base/link.tgz"
rm "$src/link"
mkfifo "$src/fifo"
reject bash "$script" -e "$src" "$base/fifo.tgz"
rm "$src/fifo"
no_stage
pass 'source symlink and FIFO rejected'

export TEST_MV_RACE=1
reject bash "$script" -e "$src" "$base/race.tgz"
unset TEST_MV_RACE
[[ $(cat "$base/race.tgz") == 'existing file' ]]
no_stage
pass 'output publication race does not overwrite the new file'

export TEST_NOT_TMPFS=1
reject bash "$script" -d "$archive"
unset TEST_NOT_TMPFS
pass 'Linux refuses non-tmpfs workspace'

export TEST_OS=MINGW64_NT-10.0
export SEALPACK_WORKROOT="$base/secure work"
recover "$archive"
[[ "$recovered" == "$base/secure work/"* ]]
cmp "$first/.hidden" "$recovered/.hidden"
rm -rf -- "${recovered%/*}"
work_empty
pass 'simulated MINGW64, path containing spaces'

export TEST_OS=MSYS_NT-10.0
recovered=$(cd "$base" && SEALPACK_WORKROOT='secure work' bash "$script" -d "$archive")
[[ "$recovered" == "$base/secure work/"* ]]
recoveries+=("${recovered%/*}")
rm -rf -- "${recovered%/*}"
work_empty
pass 'simulated MSYS, relative workspace converted to absolute path'

unset SEALPACK_WORKROOT
reject bash "$script" -d "$archive"
export SEALPACK_WORKROOT=''
reject bash "$script" -d "$archive"
export SEALPACK_WORKROOT="$base/missing"
reject bash "$script" -d "$archive"
export SEALPACK_WORKROOT="$archive"
reject bash "$script" -d "$archive"
pass 'Git Bash requires an existing directory'

export SEALPACK_WORKROOT="$base/secure work"
export TEST_OS=OtherOS
reject bash "$script" -d "$archive"
export TEST_OS=MSYS_NT-10.0
work_empty
pass 'unknown OS rejected'

export TEST_PASSPHRASE='incorrect-test-passphrase'
reject bash "$script" -d "$archive"
unset TEST_PASSPHRASE
export TEST_PASSPHRASE='regression-test-only'
work_empty
pass 'wrong passphrase leaves no working directory'

head -c 100 "$base/outer/sealed.tar.gpg" > "$base/broken.gpg"
reject bash "$script" -d "$base/broken.gpg"
work_empty
pass 'truncated ciphertext rejected and cleaned up'

printf 'not a tar archive' | fixture "$base/not-tar.gpg"
reject bash "$script" -d "$base/not-tar.gpg"
work_empty
pass 'invalid decrypted tar rejected and cleaned up'

mkdir -p "$base/bad/vault"
ln -s /etc/passwd "$base/bad/vault/link"
tar -C "$base/bad" -cf - vault | fixture "$base/link.gpg"
reject bash "$script" -d "$base/link.gpg"
work_empty
pass 'inner tar with symlink rejected before extraction'

printf 'unexpected member\n' > "$base/bad/extra"
rm "$base/bad/vault/link"
tar -C "$base/bad" -cf - vault extra | fixture "$base/extra.gpg"
reject bash "$script" -d "$base/extra.gpg"
work_empty
pass 'unexpected inner member rejected'

tar -C "$base/bad" -cf - vault | fixture "$base/no-script.gpg"
reject bash "$script" -d "$base/no-script.gpg"
work_empty
grep -q 'missing sealpack.sh' "$base/reject.err"
pass 'missing embedded Sealpack script rejected and cleaned up'

mkdir -p "$base/bad/vault2"
cp "$script" "$base/bad/vault/sealpack.sh"
cp "$script" "$base/bad/vault2/sealpack.sh"
tar -C "$base/bad" -cf - vault vault2 | fixture "$base/two.gpg"
reject bash "$script" -d "$base/two.gpg"
grep -q 'unexpected archive member path' "$base/reject.err"
work_empty
pass 'two valid roots sharing a prefix rejected'

for member in '/absolute' 'vault/../outside' 'vault/./ambiguous' 'vault//double' 'vault/..\outside' 'vault/C:drive'; do
    tar -C "$base/bad" -cf - --transform="s|^extra$|${member//\\/\\\\}|" vault extra |
        fixture "$base/path.gpg"
    reject bash "$script" -d "$base/path.gpg"
    grep -q 'unexpected archive member path' "$base/reject.err"
    work_empty
    rm -- "$base/path.gpg"
done
pass 'absolute, parent, ambiguous and Windows paths rejected before extraction'

ln "$base/bad/vault/sealpack.sh" "$base/bad/vault/second"
tar -C "$base/bad" -cf - vault | fixture "$base/hardlink.gpg"
reject bash "$script" -d "$base/hardlink.gpg"
grep -q 'unsupported member type' "$base/reject.err"
work_empty
pass 'hard links in an incoming tar rejected'

# GPG --decrypt accepts a literal-data packet even though no encryption
# took place. The utility must reject it before restoring any files.
tar -C "$base/seed" -cf - vault | gpg --store --output "$base/stored.gpg"
reject bash "$script" -d "$base/stored.gpg"
grep -q 'integrity-protected symmetric message' "$base/reject.err"
work_empty
pass 'unencrypted OpenPGP literal-data payload rejected'

printf '%d tests passed.\n' "$count"
