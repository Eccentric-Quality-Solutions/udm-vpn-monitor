# TODO

This file tracks planned improvements and tasks for the UDM VPN Monitor project.

**Last Reviewed:** 2026-08-02  
**Last Updated:** 2026-12-28

## Human

- Need to regularly identify and mitigate slow tests
- Interactive mode doesn't seem to trigger auto?
- If you don't enter a locaiton it seems like the app doesn't fully install/start (makes sense, but probably want to handle differently).

## High Priority

### Prove control plane on live fleet (ops)
Moved from OpenSpec change `prove-control-plane` (tasks 5.1–5.3) before archive. Checklist: `docs/scripts/CONTROL_PLANE_ACCEPTANCE.md`.

- [ ] Fill `deploy-udms.conf` / `control-udms.conf` for target hosts
- [ ] Execute `CONTROL_PLANE_ACCEPTANCE.md` end-to-end; file gaps as follow-ups (do not expand into management server)
- [ ] Only after checklist passes: canary `start` when ready for recovery testing

### Check the complete restart limit on a real UDM
Both values are estimates (ADR-0008). Needs one UDM on which a short VPN interruption is acceptable.

- [ ] Measure how long all tunnels take to reconnect after `ipsec restart`; `FULL_RESTART_SETTLE_SECONDS` (300) must be longer
- [ ] Check whether 3 (`MAX_FULL_RESTARTS_WITH_HEALTHY_PEERS`) is enough for a site that comes back after a restart

## Medium Priority

### Add Explicit Log File Permissions
**Action:** Add `chmod 644` (or equivalent) for log files after create/rotate. State files already get `chmod 600` via `atomic_write_file()` in `lib/common.sh`.
**Effort:** LOW
**Benefit:** Explicit permissions improve consistency with state-file posture

### Do not count unreadable byte counters as a failure without a ping target
**Action:** In `check_xfrm_status()` (`lib/detection/xfrm_detection.sh`), when the SA exists but its byte counters cannot be read and no internal IP can be pinged, log a warning and return 0, as `check_byte_counters()` does for unchanged counters (ADR-0014). Today it counts as a failure and can lead to recovery.
**Effort:** LOW
**Benefit:** A healthy tunnel is not cut when there is no evidence that it is broken

### Anonymizers: report a failed write of the output
**Action:** In `anonymize-logs.sh`, `anonymize-firewall.sh` and `anonymize-ip-rules.sh`, return 1 when `cp "$temp_stage" "$output_file"` fails, as `anonymize-ipset.sh` does. Today they print "written to" and exit with 0, although there is no new output.
**Effort:** LOW
**Benefit:** An output file left by an earlier run is not mistaken for the new one

---

**Note:** For additional future considerations that are less immediate, see [FUTURE.md](FUTURE.md).
