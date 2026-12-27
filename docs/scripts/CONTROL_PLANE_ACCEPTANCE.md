# Control Plane Acceptance Checklist

Prove that a controller host can deploy and manage UDM VPN Monitor agents **before** enabling recovery. For this milestone, the management server is the Bash fleet tools under `manage/` (operator how-to: [MANAGEMENT_SERVER.md](../MANAGEMENT_SERVER.md)).

Fresh installs and **fleet deploys** (uninstall → install with default `--remove-state`) leave agents in **observe-only** (detect and log; no recovery). Enable recovery only after this checklist passes, then use a canary `start`.

Related: [MANAGEMENT_SERVER.md](../MANAGEMENT_SERVER.md) (user guide), [SERVER_APP_RECOMMENDATIONS.md](../research/SERVER_APP_RECOMMENDATIONS.md) (future persistent server work), [CENTRALIZE_LOGS.md](CENTRALIZE_LOGS.md), OpenSpec change `prove-control-plane`.

## Prerequisites

- [ ] Controller can SSH to each UDM (key auth recommended; optional bind IP)
- [ ] Fleet config filled: `deploy-udms.conf` and/or `control-udms.conf` (see `manage/deploy-udms.conf.example`)
- [ ] Install package built: `./scripts/prepare_install_package.sh`

## 1. Deploy

Use `--skip-tail` only if you need to be explicit; it is already the default. Batch deploy auto-records the registry and does not hang on interactive `tail -f`. Use `--tail-follow` only when you want to babysit one host's logs before confirming the registry entry.

```bash
./manage/deploy-to-udms.sh --config deploy-udms.conf
./manage/status-udms.sh --config deploy-udms.conf
```

**Mode note:** Fleet deploy removes state by default, so operating mode is reset to `observe-only`. That is expected for stage-1. (On-box reinstall without uninstall can preserve an existing mode file; fleet deploy does not.)

- [ ] Deploy succeeds on all hosts (no interactive hang)
- [ ] Live installed version matches the package
- [ ] Cron present (unless intentionally skipped)
- [ ] Deploy registry matches live version (no drift)

## 2. Verify observe-only (log only)

```bash
./manage/control-remote-udm.sh --config control-udms.conf status
# If any host is not observe-only after a fleet deploy, investigate before continuing.
./manage/status-udms.sh --config deploy-udms.conf
```

- [ ] Every host reports `observe-only`
- [ ] After at least one cron cycle: logs show detection activity
- [ ] Logs show **no** executed recovery — see [Observe-only safety](#observe-only-safety-deeper-checks)

### Observe-only safety (deeper checks)

Observe-only sets `NO_ESCALATE=1` (same gate as `vpn-monitor.sh --fake`). Tier 2/3 actions are suppressed only in `determine_recovery_action` (the sole production caller of `surgical_cleanup` / `full_restart`). Lower helpers do **not** re-check the flag.

**Expect these log lines when thresholds are hit (recovery *not* run):**
```text
Observe-only mode: detection and logging enabled; recovery actions suppressed
Tier 2: Would attempt … (skipped in fake mode)
Tier 3: Would attempt … (skipped in fake mode)
```
Note: wording still says **“fake mode”** even under observe-only — that is the intentional shared gate, not a second code path.

**Grep for “did recovery actually run?” (should find zero matches while observe-only):**
```bash
grep -E 'Attempting surgical SA cleanup|Attempting IPsec restart|Executing ipsec restart|Attempting ipsec reload|Successfully reloaded IPsec|Successfully restarted IPsec|xfrm-based per-connection recovery for' vpn-monitor.log
# Should be empty. Contrast with "Would attempt" / "skipped in fake mode" which are OK.
```

**Still happens in observe-only (by design — not recovery):**
| Activity | Effect |
|----------|--------|
| Detection (`ip xfrm`, `ipsec status`, optional ping) | Reads + optional ping traffic |
| Failure-count / byte-counter state updates | State files change |
| Tier 1: `Logging VPN failure` | Log only |
| Tier 3 fake path may still `record_restart` | Rate-limit bookkeeping only — **no** `ipsec restart` |
| `vpn-keepalive` (if enabled) | Injects keepalive traffic independently of mode |
| Config validation / LAN IP ensure (at load) | May add `LOCAL_UDM_IP` on br0 if ping path requires it |

**Not a bypass:** wrapper/cron spawn a fresh `vpn-monitor.sh` each cycle; that process re-runs `check_operating_mode` and re-exports `NO_ESCALATE=1` after config load. Keepalive has no IPsec recovery path.

### Keepalive note

Observe-only suppresses **recovery only**. It does **not** stop or disable `vpn-keepalive`. If stage-1 observation must not inject keepalive traffic, disable keepalive in each host’s `vpn-monitor.conf` separately (pull → edit → push).

## 3. Pause / stop / resume without enabling recovery

During stage-1, do **not** use `start` to clear a pause — `start` sets mode to `running` (recovery enabled). Prefer indefinite `pause`, then resume with `observe-only`. Use `stop`/`start` only to prove cron removal/restore, and return to `observe-only` immediately.

```bash
# Indefinite pause (no auto-resume; stays paused until you change mode)
./manage/control-remote-udm.sh --config control-udms.conf pause --reason "control-plane-acceptance"
# Confirm next run logs pause and skips detection
./manage/control-remote-udm.sh --config control-udms.conf observe-only

# Optional: timed pause still works (expired timed pause auto-resumes to running — avoid long timers during prove)
# ./manage/control-remote-udm.sh --config control-udms.conf pause --until +15m

# Prove stop/start cron path, then return to observe-only before continuing
./manage/control-remote-udm.sh --config control-udms.conf stop
./manage/control-remote-udm.sh --config control-udms.conf start
./manage/control-remote-udm.sh --config control-udms.conf observe-only
```

- [ ] Indefinite pause: next run logs pause and performs no detection
- [ ] `observe-only` resumes detection/logging without recovery
- [ ] `stop` removes cron; `start` restores it
- [ ] Fleet is back in `observe-only` before config/log steps

## 4. Config pull / push

```bash
./manage/pull-config-from-udms.sh --config deploy-udms.conf
# Edit a harmless setting under configs/<host>/vpn-monitor.conf
./manage/push-config-to-udms.sh --config deploy-udms.conf
./manage/pull-config-from-udms.sh --config deploy-udms.conf
# Optional: push a deliberately invalid config on one host and confirm validation_failed
```

- [ ] Pull writes working copies under `configs/<host>/`
- [ ] Push creates remote + controller backups; remote `check-config` passes
- [ ] Re-pull confirms the change
- [ ] Invalid config is rejected (`validation_failed`) without leaving a bad live config

## 5. Log centralization

```bash
# Configure manage/centralize.conf from the example (BIND= and NAME=IP lines)
./manage/centralize-logs.sh
```

- [ ] Logs retrieved for all hosts (or documented skips with reason)
- [ ] Pulled logs show pause / observe-only / config events from earlier steps

See [CENTRALIZE_LOGS.md](CENTRALIZE_LOGS.md).

## 6. Status / registry consistency

```bash
./manage/status-udms.sh --config deploy-udms.conf
```

- [ ] Summary: installed, reachable, mode `observe-only`, no unexpected registry mismatch

## Done criteria (control plane proven)

When sections 1–6 pass on the target fleet, the Bash control plane is validated for stage-1. **Do not treat recovery success as part of this milestone.**

## After acceptance: enable recovery (canary)

Only when ready to test recovery:

```bash
./manage/control-remote-udm.sh --host <canary> start
# Watch canary logs; expand to more hosts only after confidence
```
