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

## Recovery

Inspect `.logs/argon-supervisor.log`, correct the Argon binary or its data, and
remove `.config/argon-disable-autostart` from the SD card. The bootstrap never
removes this marker automatically. Reboot to restore normal autostart.

The environment overrides `ARGON_ROOT`, `ARGON_SUPERVISOR_LOG`,
`ARGON_BACKOFFS`, `ARGON_STABLE_SECONDS`, `ARGON_SAFE_FAILURES`, and
`ARGON_STOP_GRACE_SECONDS` are intended for host tests and diagnostics;
production defaults should remain unchanged.
