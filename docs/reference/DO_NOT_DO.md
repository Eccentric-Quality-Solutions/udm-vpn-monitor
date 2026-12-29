# Do Not Do

Work that was considered and decided against, so that reviews do not propose it again. Reopen an item only if its reason no longer holds.

Known bugs that are accepted are in [ACCEPTABLE_RISKS.md](ACCEPTABLE_RISKS.md). Ideas that may still be done are in [FUTURE.md](../../FUTURE.md).

## Merging duplicated code

Decided 2026-12-28, unless the row says otherwise.

| Do not | Why | Reopen if |
|--------|-----|-----------|
| Merge the hourly summary modules (`network_partition_stats.sh`, `resource_monitoring_stats.sh`, the ping summary) | They have not drifted and only write log lines. A generic version would be harder to read. | A fourth summary is needed |
| Build a shared file manifest for `install.sh` and `prepare_install_package.sh` | `install.sh` already copies all of `lib/`. The smaller step is in `FUTURE.md`. | - |
| Align all `${VAR:-default}` fallbacks with `lib/config_schema.sh` | Some differ (3 and 20 restarts, for example), but loading the configuration always sets the values. Correct a fallback when its line is edited anyway. | Code uses one without loading the configuration |
| Move `resolve_fleet_config` and `resolve_bind_ip_from_config` to one place in `manage/lib/` | The copies behave the same. Merge them when one has to change. | One copy changes |
| Share one stop function between `vpn-keepalive.sh` and `wrapper_control.sh` | They differ in logging, waiting time and cleanup. | - |
| Merge `process_host`, `print_summary` and `update_summary_counts` of the fleet scripts | Only the names are the same; the tasks and statuses differ. | - |
| Replace the colored CLI logging in `manage/` with `log_message` | Command line tools and the cron-driven monitor log differently on purpose (decided before 2026-12-28). | - |
| Merge `format_peer_display` and `format_peer_ip_display` | They return different formats (decided before 2026-12-28). | - |
| Merge the rate limits of Tiers 1, 2 and 3 | They differ in configuration and in what may bypass them. A shared version would hide that (decided before 2026-12-28). | - |
| Merge the logrotate code of `install.sh` and `uninstall.sh` | One adds, the other removes; little is really shared (decided before 2026-12-28). | - |
| Move the SSH code of `centralize-logs.sh` to `manage/lib/ssh_control.sh` | It uses `ssh -M -N -f`, a different way of sharing a connection (decided before 2026-12-28). | - |
