# Argon bootstrap supervisor

The SD-card bootstrap entrypoint is `bootstrap/updater`. It starts one
`$ARGON_ROOT/.bin/argon` process, records supervisor and Argon output in
`$ARGON_SUPERVISOR_LOG`, and restarts only bounded rapid failures.

## Status contract

- A missing or non-executable `.bin/argon` is logged as fatal and is not retried.
- Exit `0` means intentional shutdown; the supervisor exits successfully.
- Exit `75` means another launcher is already running; the supervisor exits with `75`.
- Other nonzero exits are retried after `1, 2, 4, 8, 16, 30` seconds.
- A run lasting at least 60 seconds resets the rapid-failure counter.
- Five consecutive rapid failures create `.config/argon-disable-autostart` and stop boot.

The supervisor forwards `TERM`, `INT`, and `HUP` to the child, waits five seconds
by default for cleanup, then escalates to `KILL` before reaping the child.
Its append-only default log is `.logs/argon-supervisor.log` under the SD-card root.
Native helper phase, result, and error diagnostics are appended to this log.

## Update card layout

An initial card contains the archive at the root and both standalone boot files:

```text
/argon.zip
/.tmp_update/updater
/.tmp_update/argon-update
```

The archive contains the release-owned payload and its manifest. The standalone
files bootstrap the first installation; later archives include replacement copies.

To upgrade an installed card, copy the new `argon.zip` to the SD-card root and
reboot. The bootstrap starts the native helper when the archive is present. The
helper validates, stages, and activates the release before returning status `2`
(`activated_pending`). After Argon acknowledges a successful boot, the next helper
run commits the transaction and returns status `0` (`committed`).

If a newer `argon.zip` replaces the pending archive before that recovery run, the
helper keeps the newer archive, commits the pending release, then processes the
new archive before launching Argon.

When the framebuffer is available, the native helper may show a pre-launch
install or update screen with friendly phase summaries. If display setup fails,
it falls back to the existing headless transaction.

When `argon.zip` is absent, the bootstrap takes the normal fast path: it does not
start the helper or inspect `.updates`, and launches the existing Argon binary.
When the helper returns `2`, Argon receives `ARGON_UPDATE_PENDING=1`; helper
errors or unknown statuses are logged, then the supervisor tries the existing
Argon binary without the pending-update environment. If Argon is unavailable or
returns a terminal status or exhausts its rapid-failure retries, the supervisor
holds the boot process so the stock wrapper cannot remove the bootstrap files
from `.tmp_update`.

## Ownership and persistent state

Updates may replace only these release-owned paths:

```text
/.bin/argon
/.system/
/.systems/
/.tmp_update/updater
/.tmp_update/argon-update
```

User data remains outside that boundary and is preserved byte-for-byte:
`/Roms/`, `/Saves/`, `/.data/`, and `/.logs/`.

The helper stores transaction state under `/.updates/`:

- `status` records validation failures and rejected archives.
- `transaction` is the durable activation and commit journal.
- `boot-ok` is the pending-release boot acknowledgement marker.
- `installed-version` records the committed release version.
- `staging/` holds verified candidate files before activation.
- `rollback/` holds the previous release until commit succeeds.
- `rejected/` contains archives quarantined after validation failure.

Successful and rollback phases are represented by `transaction` and
`installed-version`; they are not currently duplicated in `status`.

The archive is retained while a release is pending. The transaction journal records
the pending release version, so recovery removes or quarantines the root archive only
when its manifest has that same version. If the boot marker is absent on the next
helper run, rollback restores replaced release paths, removes paths that did not exist
before activation, and quarantines the matching archive under `.updates/rejected/`.
Quarantine completes before staging, rollback, the boot marker, or the transaction
journal is removed. If quarantine fails, the root archive and journal remain available
for the next recovery attempt. A different-version archive remains available for the
next update and is processed after recovery. If the marker exists, the helper commits
and removes the matching `argon.zip` last.

## Recovery

For a validation failure, inspect `/.updates/status` and `/.updates/rejected/`.
For a failed boot or interrupted transaction, inspect `/.updates/transaction` when
present, `/.updates/rejected/`, and `/.logs/argon-supervisor.log`. Correct the
release files or replace the archive, then remove
`/.config/argon-disable-autostart` and reboot. Removing the disable marker is the
recovery action only after the underlying release or update problem is corrected;
the bootstrap never removes it automatically.

The manifest is unsigned and contains SHA-256 hashes, sizes, modes, target, and
version metadata. These checks detect corruption and incomplete copies, but they
do not authenticate a release: anyone who can replace the writable bootstrap or
helper can also replace the verifier and bypass the manifest checks.

The environment overrides `ARGON_ROOT`, `ARGON_SUPERVISOR_LOG`,
`ARGON_BACKOFFS`, `ARGON_STABLE_SECONDS`, `ARGON_SAFE_FAILURES`, and
`ARGON_STOP_GRACE_SECONDS` are intended for host tests and diagnostics;
production defaults should remain unchanged.
