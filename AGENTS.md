# UDM VPN Monitor

This file provides guidance to coding agents when working with code in this repository.

## Adopted rules

Follow the rules in `.agents/atoms.md` as well as this file.

@.agents/atoms.md

Those rules are generated. To change them, edit `.agents/atoms.yaml` and render again with the `adopt-atoms` skill of the atomic-rules library; never edit `.agents/atoms.md`, `.agents/atoms/` or a generated skill by hand.

Two more commands are this project's own, and the same holds for them as for the commands in `.agents/atoms.md`: only the user starts them.

- `/code-review` (`.agents/skills/code-review/SKILL.md`): review the changes made in this session.
- `/codebase-review` (`.agents/skills/codebase-review/SKILL.md`): review the whole codebase and write a report.

## Project Overview

UDM VPN Monitor monitors Site-to-Site VPN connections on UniFi Dream Machines (UDM/UDM-Pro/UDM-SE) and automatically attempts recovery when VPN tunnels appear active but are non-functional. It runs via cron (more resilient than long-running daemons on UDM) and uses IPsec xfrm state byte counters combined with optional ping connectivity checks.

**Target Platform:** UniFi Dream Machine with UniFi OS 4.3+ (no backwards compatibility needed - single deployment)

## Build and Test Commands

```bash
# Run fast tests (default; excludes slow/high-risk file set)
./tests/run_tests.sh

# Run all tests including slow file set
./tests/run_tests.sh --slow

# Run tests with coverage reporting
./tests/run_tests.sh --coverage

# Run relevant tests for your changes (preferred over full suite—see docs/testing/RELEVANT_TESTS.md)
TEST_TIMEOUT=120 bats tests/test_detection.sh tests/test_detection_failure_type.sh

# Run specific test file
bats tests/test_detection.sh

# Run specific test by name
bats tests/test_install.sh -f "install.sh creates installation directory"

# Run tests in parallel (default behavior)
./tests/run_tests.sh --jobs auto

# Run tests sequentially
./tests/run_tests.sh --sequential

# Filter tests by tag
./tests/run_tests.sh --filter-tags category:unit
./tests/run_tests.sh --filter-tags priority:high

# Rerun only failed tests from last run
./tests/run_tests.sh --failed

# Run each test case individually with detailed output
./tests/run_tests.sh --individual

# Resume from last checkpoint (individual mode only)
./tests/run_tests.sh --individual --resume

# Monitor for hanging processes during test execution
./tests/run_tests.sh --monitor-processes

# Linting and formatting
shellcheck --severity=error *.sh lib/*.sh lib/**/*.sh
shfmt -d *.sh lib/*.sh  # Check formatting (no changes)
shfmt -w *.sh lib/*.sh  # Format in-place
# WARNING: never add -x / --external-sources to shellcheck here (see below)

# Create installation package
./scripts/prepare_install_package.sh        # Creates zip
./scripts/prepare_install_package.sh --tar  # Creates tar.gz
```

## Architecture

### Detection Flow
Primary: `ip xfrm state` (byte counters) → Fallback: `ipsec status` → Optional: Ping checks

### Recovery Tiers
1. **Tier 1** (TIER1_THRESHOLD): Logging only
2. **Tier 2** (TIER2_THRESHOLD): xfrm-based per-connection recovery (affects only failing tunnel), falls back to `ipsec reload`
3. **Tier 3** (TIER3_THRESHOLD): xfrm-based per-connection recovery, falls back to `ipsec restart`

### Root-Level Scripts
- `vpn-monitor.sh` - Main entry point (cron-driven)
- `vpn-monitor-wrapper.sh` - Sub-minute execution wrapper
- `vpn-keepalive.sh` - Keepalive daemon (systemd service)
- `install.sh` / `uninstall.sh` - Installation management
- `check-config.sh` - Configuration validator
- `check-utilities.sh` - Required utility checker
- `analyze-logs.sh` - Log analysis tool
- `compare-config.sh` - Config comparison tool

### Module Structure
```
lib/
├── common.sh          # Shared utility functions
├── constants.sh       # Exit codes, time constants, parsing limits
├── config_schema.sh   # Configuration schema and defaults
├── logging.sh         # Centralized logging
├── lockfile.sh        # Lockfile management
├── resources.sh       # Resource monitoring and throttling
├── anonymize.sh       # Data anonymization utilities
├── config.sh          # Aggregate entry → sources lib/config/
├── detection.sh       # Aggregate entry → sources lib/detection/
├── recovery.sh        # Aggregate entry → sources lib/recovery/
├── state.sh           # Aggregate entry → sources lib/state/
├── config/
│   ├── config_defaults.sh, config_loading.sh
│   ├── config_validation.sh, location_parsing.sh
├── detection/
│   ├── xfrm_detection.sh, ping_detection.sh
│   ├── failure_analysis.sh, network_validation.sh
│   └── system_wide_failure.sh
├── recovery/
│   ├── recovery_orchestration.sh, recovery_verification.sh
│   ├── xfrm_recovery.sh, ipsec_recovery.sh
│   ├── recovery_state.sh, constants.sh
└── state/
    ├── state_init.sh, state_paths.sh
    ├── peer_state.sh, global_state.sh
    ├── network_partition_stats.sh, resource_monitoring_stats.sh
```

### State Files
Per-location state in `state/` directory:
- `failure_count_<location>_<peer_ip_sanitized>` - Failure count
- `last_bytes_<location>_<peer_ip_sanitized>` - Byte counter tracking
- `failure_type_<location>_<peer_ip_sanitized>` - tunnel_down/no_traffic/idle/unknown

## Key Patterns

### Error Handling
```bash
# Fatal errors needing fake mode support (for testing)
handle_error_or_exit_fake_mode "SYSTEM" "Error message" "${EXIT_CONFIG_ERROR:-2}"

# Truly fatal errors, such as a missing command (exits even in fake mode)
die "Error message" "${EXIT_COMMAND_NOT_FOUND:-5}"

# Non-fatal errors: the caller handles them, so return and do not exit
if ! validate_ip_address "$peer_ip"; then
    log_message "ERROR" "SYSTEM" "Invalid peer IP: $peer_ip"
    return 1
fi
```

### Logging
The second argument is `"SYSTEM"`, or the location name for a location-specific message.
```bash
log_message "INFO" "SYSTEM" "System-level message"
log_message "WARNING" "NYC" "Location-specific message for NYC"
log_message "DEBUG" "SYSTEM" "Debug info (only if DEBUG=1)"
```

### Atomic File Writes
Use `atomic_write_file` (`lib/common.sh`) where it is available; otherwise:
```bash
if ! (echo "$data" > "${file}.tmp" && mv "${file}.tmp" "$file"); then
    log_message "ERROR" "SYSTEM" "Failed to write: $file"
    return 1
fi
```

### Function Documentation
Add or update this block when adding or changing a function. Leave out `Arguments:` when there are none.
```bash
# Brief description
#
# Arguments:
#   $1: parameter_name (type) - Description
#
# Returns:
#   0: Success case
#   1: Failure case
function_name() {
    local param="$1"
    # ...
}
```

## Testing

- **Framework**: BATS with helpers in `tests/helpers/` and fixtures in `tests/fixtures/`
- **Test files**: `tests/test_*.sh`; current counts are in [BATS_GUIDE.md](docs/testing/BATS_GUIDE.md#test-categories)
- **Test helpers** (12 modules): `mocks.bash`, `config.bash`, `detection.bash`, `recovery.bash`, `logging.bash`, `resources.bash`, `test_data.bash`, `state.bash`, `assertions.bash`, `lockfile.bash`, `fixtures.bash`, `anonymize.bash`
- **Test fixtures** (16 scenarios): `vpn_active`, `vpn_down`, `vpn_failing`, `vpn_at_tier`, `vpn_idle`, `vpn_rekey`, `vpn_flapping`, `vpn_multiple_peers`, `vpn_multi_location`, `vpn_mixed_peers`, `vpn_recovery_disabled`, `vpn_network_partition`, `vpn_rate_limited`, `vpn_xfrm_recovery`, `vpn_bytes_zero`, `vpn_recovery_test`
- **Test data**: `tests/data/` contains mock output templates and config generators
- **Tag system**: Tests use category tags (`category:unit`, `category:high-risk`, `category:integration`) and priority tags (`priority:high`, `priority:critical`, `priority:medium`, `priority:low`)
- **Slow / high-risk files**: `run_tests.sh` excludes a fixed set of integration and high-risk files unless `--slow` (see `filter_test_files()` in `tests/run_tests.sh`). Tests may also use `# bats test_tags=slow` for tags and `--filter-tags`

## Important Guidelines

These add to the adopted rules. Where the two disagree, this file wins.

1. **Platform**: Target UniFi OS 4.3+ only. Never add python3, jq, node or another runtime. The fleet tools in `manage/` also run on a controller machine: they need only `bash`, `ssh` and `scp` there, and may use `sshpass` when it is installed.
2. **No backwards compatibility needed**: Single deployment; reinstall on the UDMs if needed. Ask before making a breaking change.
3. **Ask clarifying questions** for significant implementation choices with multiple valid paths, not for every detail.
4. **DO NOT fit code to tests**: Fix bugs in the code; never change code only to satisfy a test.
5. **Which tests to run**: Run the relevant tests after altering functionality. Run the fast tests before a commit, and all tests (`--slow`) before a merge; CI runs them all on every pull request.
6. **Test case filtering**: When asked to run "some subset of tests", clarify if we want test files or test cases (usually cases, use BATS filtering).
7. **Writing tests**: Use BATS built-in features and the project's mocks and fixtures in `tests/helpers/` and `tests/fixtures/`.
8. **Slow tests**: A test case should finish within 120 seconds. Mark a slow one with `# bats test_tags=slow`; `./tests/tag_slow_tests.sh` finds candidates.
9. **Update git hooks**: If git commit hooks or associated scripts are updated, run `./scripts/setup-git-hooks.sh`.
10. **Document learnings**: When discovering UDM-specific limitations or BATS behaviors, update relevant documentation, such as `UDM-Linux-Tools.md` or `docs/testing/BATS_GUIDE.md`.
11. **Comments in code**: Keep them clear, and no longer than they need to be.
12. **Before a commit**: Check that files the product needs are in `scripts/prepare_install_package.sh` and `install.sh`, and that decisions are recorded in `docs/adr/`.
13. **Before proposing refactoring**: Check `docs/reference/DO_NOT_DO.md` for work that was decided against. Add an item there when the user rejects a proposal for a lasting reason.

### Never run shellcheck with `-x` / `--external-sources` on the whole tree

This repo's 700+ `# shellcheck source=` directives and diamond dependency graph cause exponential memory blowup under source-following (a single process reached ~30 GB and OOM-froze the machine).

- Do not pass `-x` or `--external-sources`, or set `external-sources=true` in `.shellcheckrc`. Plain `shellcheck --severity=error` is safe.
- For a source-following check, lint one file at a time under a hard memory cap: `( ulimit -v 2097152; shellcheck -x somefile.sh )`.
- Prefer `scripts/shellcheck-safe.sh`, which caps memory and warns on `-x`.

## Exit Code Constants (lib/constants.sh)
- `EXIT_SUCCESS=0`, `EXIT_GENERAL_ERROR=1`, `EXIT_CONFIG_ERROR=2`
- `EXIT_VALIDATION_ERROR=3`, `EXIT_PERMISSION_ERROR=4`
- `EXIT_COMMAND_NOT_FOUND=5`, `EXIT_STATE_ERROR=6`, `EXIT_MALFORMED_DATA=7`
