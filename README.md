# Sealpack

Sealpack is a self-contained, passphrase-encrypted archive utility for
directories. Use it to back up VPN profiles, password manager exports, SSH
identities, OpenPGP keys or other private files. Each archive carries its
own copy of the Bash script. You need GnuPG and the backup passphrase to
recover it, even on a machine with an empty keyring.

## Quick start

Download `sealpack.sh` from a trusted source and put the files you want to
protect in a dedicated directory. Choose an independent backup passphrase
when Pinentry prompts you.

```sh
bash sealpack.sh -e "VPN profiles" sealed.tgz
restored=$(bash sealpack.sh -d sealed.tgz) &&
    printf 'Recovered to %s\n' "$restored"
```

This example creates `sealed.tgz` next to `VPN profiles/`. On Linux it
recovers the directory under `/dev/shm/sealpack.XXXXXXXX/` with its original
name. On Git Bash, [set the work directory](#decrypt-on-git-bash) first.

| Command | Action |
| --- | --- |
| `-e SOURCE_DIR OUTPUT.tgz` | Encrypt an existing directory. |
| `-e OUTPUT.tgz` | Encrypt the directory containing the running script. |
| `-d BACKUP.tgz` | Recover a backup. Also accepts `.tar.gz` or the extracted ciphertext. |
| `-d` | Read `sealed.tar.gpg` beside the running script. |
| `-h` | Show usage and requirements. |

The long options are `--encrypt`, `--decrypt` and `--help`.

## Requirements

- Linux or Git Bash (Git for Windows).
- Bash, GNU tar, GNU coreutils, findutils, awk, and GnuPG with
  `--no-symkey-cache` support.
- A working Pinentry for interactive passphrase entry.
- Linux recovery requires `/dev/shm` mounted as tmpfs.
- Git Bash recovery requires an existing, access-controlled working
  directory on a RAM disk or encrypted volume.

## Encrypt

```sh
bash sealpack.sh -e /secure/exports /backup/december.tgz
```

Keep the source on a protected filesystem outside your Git working tree.
For a single export, put the file in a directory of its own. Sealpack
includes **everything in the directory**, including hidden files and empty
directories. It does not modify or remove the originals. Only regular files
and directories are supported. Hard links are stored as independent files.
Symbolic links, devices, FIFOs and sockets are rejected. Do not edit the
source tree during encryption.

The output must be a new `.tgz` file outside the source tree. Its parent
directory must exist. Use single-line paths for the script, source,
output and workspace. The root name comes from the resolved source
directory. Choose names that work on every intended recovery filesystem.

The top-level name `sealpack.sh` is reserved. The running script replaces
any existing file of that name **in the archive only**. Nested files with
the same name are preserved. The short form `-e OUTPUT.tgz` prints the
selected source and requires an explicit source if `.git` or
`sealed.tar.gpg` is present. This helps avoid packing a checkout or an
unpacked outer archive by mistake.

### Archive format

```text
sealed.tgz
├── sealed.tar.gpg
│   └── VPN profiles/
│       ├── home.conf
│       ├── travel.conf
│       └── sealpack.sh
└── sealpack.sh
```

The outer gzip-compressed tar always contains just `sealed.tar.gpg` and
`sealpack.sh`. You can rename the outer archive freely. Its filename is
public. The original directory name and its contents are inside the
encrypted tar. Both script copies are byte-identical at creation time.

Sealpack streams the inner tar into GnuPG. Only encrypted data and the
public script are staged on the output filesystem. The completed archive
is published without overwriting an existing backup.

## Decrypt on Linux

Use an independently trusted copy of the script. Either input below recovers
the same directory into a fresh workspace.

```sh
bash sealpack.sh -d /backup/december.tgz
bash sealpack.sh -d /path/to/sealed.tar.gpg
```

With no input argument, `-d` reads `sealed.tar.gpg` beside the script,
regardless of the calling directory. Independently verify an outer script
before running it.

Sealpack checks that GnuPG completed a symmetric decryption with integrity
protection. The inner tar must begin with one top-level directory, contain
only members under that root and include its `sealpack.sh`. The intermediate
plaintext tar is removed after extraction. On success stdout contains only
the absolute path to the recovered directory. Each recovery needs its own
[cleanup](#clean-up).

## Decrypt on Git Bash

Create or mount a secure volume first, such as a RAM disk at `R:` or an
encrypted container. Create an access-controlled directory on it and set
`SEALPACK_WORKROOT` before decrypting.

```sh
export SEALPACK_WORKROOT=/r/secure
restored=$(bash sealpack.sh -d /d/backup/sealed.tgz) &&
    printf 'Recovered to %s\n' "$restored"
```

There is no fallback to `%TEMP%`. The script checks that the directory is
accessible but cannot determine whether a Windows volume is encrypted or
resident in RAM. It neither mounts nor unmounts volumes. Linux always uses
`/dev/shm` and ignores this variable.

## Update a backup

After recovery, edit the directory and run a trusted copy of Sealpack.

```sh
bash /path/to/sealpack.sh -e "$restored" /backup/updated.tgz
```

To use the embedded copy after verifying it, omit the source argument.

```sh
bash "$restored/sealpack.sh" -e /backup/updated.tgz
```

Both commands use the recovered directory even when run from elsewhere.
Pick one and use a fresh output path. Decrypt the new backup and verify
its contents before retiring the old one or removing the originals.

## Clean up

A successful recovery leaves plaintext in the private working directory.
After verifying the path printed by Sealpack, leave that directory and
remove the unique parent of the recovered directory. For example, on
Linux, use the actual workspace name in place of `XXXXXXXX`.

```sh
cd "$HOME" && rm -rf -- /dev/shm/sealpack.XXXXXXXX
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
- Recovery never installs files into your live configuration.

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
