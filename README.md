# Sealpack

A self-contained, passphrase-encrypted archive utility powered by GnuPG.
Designed for backing up SSH identities, OpenPGP keys and their associated
files, Sealpack uses a simple Bash script that travels with each archive.
No OpenPGP key is required to encrypt or recover a backup.

## Requirements

- Linux or Git Bash (Git for Windows).
- Bash, GNU tar, GNU coreutils, findutils, awk, and GnuPG with
  `--no-symkey-cache` support.
- A working Pinentry for interactive passphrase entry.
- Linux: `/dev/shm` mounted as tmpfs.
- Git Bash: an existing, access-controlled working directory on a RAM disk
  or encrypted volume. No automatic fallback to `%TEMP%` is provided.

Check the required tools with:

```sh
command -v bash tar gpg find awk stat mktemp
```

## Quick start

Download `sealpack.sh` from a trusted copy of the repository. Keep the
script somewhere separate from your secret data, if desired. You can also
use the copy included in a backup after verifying it independently.

```sh
bash sealpack.sh --help
```

Prepare a directory **named `private_keys`**. Organize its contents however
suits your recovery workflow. For example:

```text
private_keys/
├── ids/
│   ├── rsa/
│   └── ed25519/
├── GPG1/
└── GPG2/
```

Keep this directory on an appropriate protected filesystem, not in a Git
working tree. Set restrictive permissions on Linux and appropriate NTFS
ACLs on Windows. Only regular files and directories are supported.

### Encrypt

```sh
bash sealpack.sh encrypt /path/to/private_keys /path/to/private_keys.tgz
```

If the script is already inside `private_keys/`, use the shorter form:

```sh
bash /path/to/private_keys/sealpack.sh encrypt /path/to/private_keys.tgz
```

The source directory is resolved from the script location in the shorter
form, not the current working directory. The output parent directory must
already exist. The output must have a `.tgz` extension, be outside the
source directory, and not already exist.

Pinentry asks for an independent backup passphrase. The source directory is
not modified. The script inserts a byte-identical copy of the running
script in both archive layers, replacing any existing top-level
`private_keys/sealpack.sh` **in the archive only**. All other files,
including hidden files, are included. Hard-linked source files are stored as
independent regular files; symbolic links, devices, FIFOs and sockets are
rejected. Do not edit the source tree during encryption.

### Archive format

```text
private_keys.tgz                      (gzip-compressed tar)
├── private_keys.tar.gpg              (encrypted tar)
│   └── private_keys/
│       ├── ids/
│       ├── GPG1/
│       ├── GPG2/
│       └── sealpack.sh
└── sealpack.sh
```

The inner tar is streamed into GnuPG. Only encrypted data and the public
script are staged on the output filesystem. The complete outer archive is
published without overwriting an existing backup.

### Decrypt on Linux

Use an independently trusted script to read the archive directly:

```sh
keys_dir=$(bash sealpack.sh decrypt /path/to/private_keys.tgz) &&
    printf 'Recovered to %s\n' "$keys_dir"
```

GnuPG must complete a successful, integrity-protected symmetric decryption
before the decrypted tar is extracted. Unencrypted OpenPGP packets are
rejected. The inner archive must contain `private_keys/sealpack.sh`.
The recovered directory is under `/dev/shm/private_keys.XXXXXXXX/`. Standard
output contains only the absolute path of the recovered `private_keys/`
directory on success; diagnostics and Pinentry are separate from this path.
The intermediate plaintext tar is removed after extraction.

You may also decrypt the extracted `private_keys.tar.gpg` directly:

```sh
bash sealpack.sh decrypt /path/to/private_keys.tar.gpg
```

With no archive argument, `decrypt` reads `private_keys.tar.gpg` beside the
script. An outer archive can be extracted to obtain that payload and the
script, but do not execute an unverified outer script.

### Decrypt on Git Bash

Create or mount a secure volume first (for example a RAM disk at `R:` or an
encrypted container). Create an access-controlled working directory on it.
Then run:

```sh
export PRIVATE_KEYS_WORKROOT=/r/secure
keys_dir=$(bash sealpack.sh decrypt /d/backup/private_keys.tgz) &&
    printf 'Recovered to %s\n' "$keys_dir"
```

On Linux the environment variable is ignored: `/dev/shm` must be tmpfs.
On Git Bash the variable is required and the directory must already exist.
The script checks that the directory is accessible, but cannot determine
whether a Windows volume is encrypted or resident in RAM. It neither mounts
nor unmounts volumes. Windows ACLs, paging and hibernation require separate
attention. Use filenames supported by the destination filesystem.

### Update a backup

After a successful `decrypt`, edit the contents of the recovered directory
as needed, then use the embedded script if you trust it:

```sh
bash "$keys_dir/sealpack.sh" encrypt /path/to/private_keys-new.tgz
```

Or use a newer, independently trusted script without replacing the old
embedded script on disk:

```sh
bash /path/to/sealpack.sh encrypt "$keys_dir" /path/to/private_keys-new.tgz
```

Verify that the new archive decrypts correctly and that it contains all
needed files before retiring any old backup. The old backup is never
automatically overwritten. Updating the tool in the repository is enough to
include the new version in the next generated archive.

### Clean up

After a successful decryption, the caller owns the recovered directory.
Do not leave plaintext keys in the temporary workspace. After checking that
`keys_dir` is the exact path returned by the script, leave the directory and
remove its parent (the uniquely named working directory):

```sh
cd "$HOME"
rm -rf -- "${keys_dir%/*}"
```

If restored directories have restrictive owner permissions, first make
those directories writable. On Windows, unmount the RAM disk or encrypted
volume after cleaning up and verifying the backup. Deleting files is not a
guarantee of secure erasure on physical storage.

## Security model and limitations

- GnuPG symmetric encryption: AES-256, iterated-and-salted S2K (mode 3),
  SHA-256, S2K count 65011712, `--no-symkey-cache` and `--no-options`.
- Use a high-entropy, independent passphrase and maintain an offline recovery
  copy of it. Traditional OpenPGP S2K is not a memory-hard KDF. No encryption
  key from inside the backup is needed to recover the backup itself.
- The script avoids writing a plaintext tar on the output filesystem during
  encryption. During decryption both plaintext tar and extracted data exist
  temporarily in the designated working volume.
- The outer script is **not authenticated by GPG**. Use a trusted script
  obtained independently, especially for archives stored in cloud services.
  Symmetric encryption does not identify a particular author of the archive.
- Fresh temporary directories, path checks, tar member-type checks,
  `--no-same-owner`, `--no-same-permissions` and `umask 077` reduce risks. This
  is a personal backup utility, not a sandbox for arbitrary adversarial tar
  or OpenPGP input. Use trusted backups and keep GnuPG and tar up to date.
- Linux tmpfs can use swap. Windows pagefiles, hibernation, application
  memory, filesystem caches and NTFS ACLs are outside the script's control.
  Do not assume a RAM disk or an encrypted container by itself prevents all
  plaintext from reaching persistent storage.
- Ordinary failures and catchable interruption signals clean up temporary
  data where possible. SIGKILL, sudden power loss, unexpected filesystem
  errors, and concurrent modifications cannot be made fully safe. The
  script is not a replacement for an offline, independently verified backup.
- No files are automatically installed in `~/.ssh` or `~/.gnupg`.

## Tests

Run the regression tests on Linux as an ordinary user (use a `TMPDIR` on an
executable filesystem for the test wrappers):

```sh
bash tests/test-sealpack.sh
```

The suite uses dummy files, an isolated `GNUPGHOME`, and a test-only
passphrase with loopback Pinentry. It never uses the user's real keys.
Windows branches are exercised with simulated `uname` results; this is not
an actual Git Bash, NTFS ACL or Windows Pinentry integration test.

## License

MIT. The full license is included at the beginning of `sealpack.sh`.
