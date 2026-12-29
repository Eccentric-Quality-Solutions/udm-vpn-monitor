Considerations for the future—avoid overarchitecting (YAGNI). Remove a bullet when the behavior exists in-tree. Work that was decided against is in [DO_NOT_DO.md](docs/reference/DO_NOT_DO.md).

**Context:** Deploy scripts: `manage/`. Anonymization: `scripts/anonymize/`. State: `lib/state/` (per-peer state with location as parameter; no `location_state.sh`). Tests: 90 `tests/test_*.sh`; mapping in `docs/testing/RELEVANT_TESTS.md`. For `ip` / `ip -s xfrm state` mocks, use `tests/test_helper.bash` and `tests/helpers/mocks.bash`—see `docs/testing/TEST_MAINTENANCE.md`.

- **Observe-only log wording / defense-in-depth** — Recovery suppression logs say “skipped in fake mode” even when mode is observe-only (shared `NO_ESCALATE` gate). Optional: clarify log text (“fake/observe-only”). Optional belt-and-suspenders: refuse `surgical_cleanup` / `full_restart` when `NO_ESCALATE=1` so a future mistaken caller cannot escalate. Priority: LOW (current single gate is correct for production path).

- **`DEFAULT_LAN_INTERFACE` in config (optional)** — Today `lib/constants.sh` sets `DEFAULT_LAN_INTERFACE=br0` (readonly). Nice-to-have: `vpn-monitor.conf` key or auto-detect interface for `LOCAL_UDM_IP` (`ip -o addr show`). Priority: LOW.

- **analyze-logs: richer recovery analytics** — Trends, location-level stats, app-managed vs self-healed breakdown (basic recovery-type distinction already in root `analyze-logs.sh`, 2026-01-06).

- **Module unit tests (remaining gaps)** — Dedicated coverage exists for `recovery_state`, recovery orchestration helpers, `config_loading`, `config_validation`, and location parsing. Still thin: `recovery_verification.sh`, `ipsec_recovery.sh`, `xfrm_recovery.sh`, `config_defaults.sh` (mostly exercised via broader recovery/config integration tests).

- **Testing cleanup (low churn until touched)** — Refactor `test_recovery_multi_location_partial.sh` (and similar) to use `tests/fixtures/vpn_multi_location.bash`. Improve `tests/test_lockfile.sh` case that relies on read-only dirs (timing/FS-dependent).

- **Network namespace test in CI** — One small test with two namespaces (`ip netns`) and a real IPsec tunnel between them, to check what mocks cannot: parsing of real `ip -s xfrm state` output, real `ping` timing, and that deleting an SA stops traffic. Needs root, so CI only; it uses Ubuntu's tools, not those of UniFi OS. Priority: LOW.

- **Shell API consistency (style / breaking-change candidates)** — (1) Output params: namerefs for scalars (`delete_stale_sas()` precedent) vs `eval`; MEDIUM effort. (2) `handle_error_or_exit_fake_mode`: always branch on its return (`lib/config/` has mixed patterns). (3) `handle_error`: fixed 4-arg shape so numeric messages aren’t mistaken for exit code—breaking; duplication among overloads addressed 2026-01-27; see `CODE_REVIEW_LESSONS_LEARNED.md`. (4) Widespread `source … 2>/dev/null`; stderr visibility—`lib/state.sh` and `lib/config.sh` already fail fast on missing `constants.sh`; rest in `docs/CODEBASE_REVIEW.md`. All LOW unless touched.

- **DNS resolution enhancements** — Cache TTL (today: process-lifetime cache only); partial resolve for multi-IP names (today: first IP only); retries on transient failure.

- **System-wide failure & rate limits** — Coordinator policy (ordered vs first-wins); SWF metrics/alerting/infra-tier recovery (e.g. daemon-level); loosen rate caps during SWF. Separately: per-location limits, hit counters, adaptive limits—window/min-interval refactor 2026-01-12.

- **deploy-to-udm.sh: SSH_ASKPASS vs expect** — Replace Tcl `expect` fallback with OpenSSH askpass helpers when `sshpass` absent (LOW; expect path fixed 2026-02-24).

- **centralize-logs.sh** — Alternate crontab paths on UDM variants; doc or tests (LOW).

- **Periodic summary config** — Network partition + resource hourly summaries use `SECONDS_PER_HOUR`; optional `NETWORK_PARTITION_SUMMARY_INTERVAL_MINUTES` (and resource twin) like `PING_SUMMARY_INTERVAL_MINUTES` (LOW).

- **Anonymization** — (1) `set +u`/`set -u` array-empty boilerplate (~55×) → helper (`is_array_empty` style). (2) CIDR-aware `/8` `/16` network normalization in anon pipeline (≠ last-octet-only `/24`; see `CODE_REVIEW_LESSONS_LEARNED.md`).

- **Package file list** — `install.sh` copies all of `lib/`, but `scripts/prepare_install_package.sh` lists each file (`LIB_FILES`, `MODULE_DIRS`), so a new file directly in `lib/` is missing from the package until it is added there. Copy all of `lib/` there too when the script is next edited. Keep the explicit list for `manage/`, because that folder can hold a real `deploy-udms.conf`. Priority: LOW.
