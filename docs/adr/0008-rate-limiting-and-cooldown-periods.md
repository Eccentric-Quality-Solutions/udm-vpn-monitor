# ADR-0008: Rate Limiting and Cooldown Periods

## Status
Accepted (Updated 2026-02-23)

## Context
Recovery actions, especially full restarts (Tier 3), can be disruptive:
- Restarting IPsec affects all VPN tunnels
- Multiple rapid restarts can cause service disruption
- If underlying issue persists, restart loops may occur
- VPN tunnels need time to stabilize after restart

Without rate limiting:
- Persistent VPN issues could trigger restart loops
- System could restart VPNs excessively
- No time for VPN to stabilize after recovery actions
- Risk of making problems worse through excessive restarts

**Original Implementation (v0.5.0 and earlier):**
- Fixed "per hour" rate limiting (`MAX_RESTARTS_PER_HOUR=3`)
- Cooldown period that prevented all monitoring for 15 minutes after restart
- Cooldown behavior was problematic (prevented monitoring, delayed failure detection)

**Refactored Implementation (v0.6.0+):**
- Configurable sliding window rate limiting
- Minimum restart interval to prevent rapid-fire restarts
- Cooldown deprecated and replaced by minimum interval mechanism

## Decision
We will implement rate limiting for both Tier 2 and Tier 3 recovery:

**Tier 3 (full restart):** Four-parameter system (the fourth, for healthy peers, was added 2026-12-27)
1. **Sliding Window Rate Limiting**: Limit the number of Tier 3 (full restart) actions within a configurable time window
2. **Minimum Restart Interval**: Enforce minimum spacing between consecutive restarts to prevent rapid-fire restarts
3. **Cooldown Deprecated**: Cooldown mechanism removed (replaced by minimum interval, which allows monitoring to continue)

**Tier 2 (surgical cleanup):** Added 2026-02-23
1. **Sliding Window**: Limit Tier 2 recoveries (xfrm, ipsec reload) per window via `MAX_TIER2_RECOVERIES_PER_WINDOW` (default: 30)
2. **Minimum Interval**: `MIN_TIER2_INTERVAL_SECONDS` (default: 20) between Tier 2 recoveries
3. **Shared Window**: Uses same `RATE_LIMIT_WINDOW_MINUTES` as Tier 3

## Consequences

### Positive
- **Prevents Restart Loops**: Rate limiting stops excessive restarts
- **Allows Stabilization**: Minimum interval gives VPN time to stabilize between restarts
- **Protects System**: Prevents system from being overwhelmed by recovery actions
- **Configurable**: Users can adjust limits and window size based on their needs
- **Flexible Time Windows**: Configurable window size (5 minutes to 24 hours) allows adaptation to different scenarios
- **Monitoring Continues**: Unlike cooldown, monitoring continues during rate limiting (only restart actions are blocked)
- **Per-System Limits**: Rate limiting applies globally (not per-peer) to prevent system-wide disruption
- **Sliding Window**: More accurate than fixed windows - counts restarts in last N minutes from current time
- **Backward Compatible**: `MAX_RESTARTS_PER_HOUR` automatically migrated to new parameters
- **Coordinator Bypass**: During system-wide failures, coordinator bypasses window limit (but keeps minimum interval) to allow necessary recovery attempts during infrastructure outages

### Negative
- **Complexity**: Requires tracking restart timestamps and window calculations
- **State Management**: Additional state files needed for tracking
- **Window Calculation Overhead**: Sliding window requires filtering timestamps (minimal performance impact)

## Implementation Details

### Four-Parameter Rate Limiting System

**1. Maximum Restarts Per Window** (`MAX_RESTARTS_PER_WINDOW`):
- **Type**: Integer
- **Range**: 1-20
- **Default**: 20
- **Description**: Maximum number of Tier 3 restarts allowed within the time window
- **Backward Compatibility**: `MAX_RESTARTS_PER_HOUR` automatically migrated to `MAX_RESTARTS_PER_WINDOW` with `RATE_LIMIT_WINDOW_MINUTES=60`

**2. Rate Limit Window** (`RATE_LIMIT_WINDOW_MINUTES`):
- **Type**: Integer
- **Range**: 5-1440 (5 minutes to 24 hours)
- **Default**: 60 (1 hour)
- **Description**: Time window (in minutes) for the rate limit. Uses sliding window (counts restarts in last N minutes from current time)
- **Examples**: 
  - `15` = 15-minute window (allows rapid recovery during system-wide failures)
  - `60` = 1-hour window (default, matches original behavior)
  - `120` = 2-hour window (more conservative)

**3. Minimum Restart Interval** (`MIN_RESTART_INTERVAL_SECONDS`):
- **Type**: Integer
- **Range**: 0-300 (0 = disabled, 5 minutes max)
- **Default**: 40
- **Description**: Minimum time (in seconds) that must pass between consecutive Tier 3 restarts. Prevents rapid-fire restarts even if within rate limit window.
- **Examples**:
  - `0` = No minimum spacing (allows all restarts to occur immediately if within window)
  - `30` = 30-second minimum (allows rapid recovery but prevents thrashing)
  - `40` = 40-second minimum (default, allows rapid recovery but prevents thrashing)
  - `60` = 1-minute minimum (more conservative, gives tunnels more time to stabilize)

**4. Maximum Full Restarts With Healthy Peers** (`MAX_FULL_RESTARTS_WITH_HEALTHY_PEERS`, added 2026-12-27):
- **Type**: Integer
- **Range**: 1-20
- **Default**: 3
- **Description**: Replaces `MAX_RESTARTS_PER_WINDOW` while another location is healthy (failure count below `TIER2_THRESHOLD`), or may still be reconnecting after a restart less than 5 minutes ago. The coordinator bypass does not apply then.

### Rate Limit Check Logic

1. **Minimum Interval Check** (checked first):
   - If `MIN_RESTART_INTERVAL_SECONDS > 0`, checks time since last restart
   - Blocks restart if less than minimum interval has elapsed
   - Provides clear error message with remaining time
   - **Always enforced** (even for coordinator during system-wide failures)

2. **Coordinator Bypass Check** (during system-wide failures):
   - If location name is provided and system-wide failure is detected:
     - Checks if this location is the recovery coordinator
     - If coordinator: bypasses window limit (but still enforces minimum interval)
     - Logs info message when bypass is used
   - **Purpose**: Allows necessary recovery attempts during infrastructure outages while preventing cascades

3. **Sliding Window Check**:
   - Calculates window start time: `now - RATE_LIMIT_WINDOW_MINUTES`
   - Filters restart timestamps in `RESTART_COUNT_FILE` to only those within window
   - Counts filtered timestamps
   - Blocks restart if count >= `MAX_RESTARTS_PER_WINDOW`
   - Provides detailed error message with reset time, countdown, and restart list
   - **Skipped** for coordinator during system-wide failures (bypass active)

4. **Restart Recording**:
   - Records current timestamp to `RESTART_COUNT_FILE` after successful restart
   - Automatically cleans up entries older than 24 hours to prevent file growth
   - Uses atomic file operations to prevent corruption

### State File Management

- **Restart Tracking**: `state/restart_count` file (Unix timestamps, one per line)
  - Records Tier 3 recovery actions only:
    - Full IPsec restarts (`ipsec restart`) that affect all tunnels
    - Does NOT record xfrm-based per-connection recovery (recorded in `state/tier2_recovery_count`, also at Tier 3)
    - Does NOT record Tier 1 (logging) or Tier 2 (surgical cleanup) actions
  - Timestamps are sorted numerically when read (handles unsorted files, clock skew, etc.)
  - Automatically cleans up entries older than 24 hours

### Cooldown Status

**Removed (v0.6.0+)**: Cooldown mechanism has been replaced by the minimum restart interval system. Cooldown functions (`check_cooldown()`, `set_cooldown()`, `get_timestamp_plus_minutes()`) have been removed from the codebase.

**Why Cooldown Was Removed:**
- Cooldown prevented all monitoring for 15 minutes (problematic - delayed failure detection)
- Minimum restart interval provides same protection (prevents rapid restarts) while allowing monitoring to continue
- Redundant with `MIN_RESTART_INTERVAL_SECONDS` (cooldown was just a longer version of minimum interval)
- Simpler system with fewer mechanisms = less complexity

### Module Location
- **Implementation**: `lib/state/global_state.sh` with `check_rate_limit()` and `record_restart()` functions
- **Configuration**: Defined in `lib/config_schema.sh` with validation rules
- **Backward Compatibility**: `lib/config/config_loading.sh` handles migration from `MAX_RESTARTS_PER_HOUR` to new parameters

### Logging Behavior
- "Tier 3: Attempting..." log messages appear before the rate limit check
- If rate limiting blocks the restart, detailed warning is logged including:
  - Reset timestamp (when oldest restart will expire)
  - Countdown (time remaining until reset)
  - List of restart timestamps that count toward the limit
- If coordinator bypasses window limit during system-wide failure, info message is logged:
  - "Coordinator <location> bypassing rate limit window during system-wide failure (minimum interval still enforced)"
- The restart command only executes if rate limiting allows it

## Related ADRs
- ADR-0003: Tiered Recovery System
- ADR-0004: Per-Peer State Tracking
- ADR-0012: Atomic File Operations
- ADR-0031: System-Wide Failure Detection and Coordination (coordinator bypass integrates with system-wide failure detection)

## Change History
- **2026-01-12**: Refactored rate limiting system:
  - Replaced fixed "per hour" window with configurable sliding window (`RATE_LIMIT_WINDOW_MINUTES`)
  - Replaced `MAX_RESTARTS_PER_HOUR` with `MAX_RESTARTS_PER_WINDOW`
  - Added `MIN_RESTART_INTERVAL_SECONDS` to prevent rapid-fire restarts
  - Deprecated cooldown mechanism (replaced by minimum interval)
  - Maintained backward compatibility with automatic migration from old parameters
- **2026-01-12**: Added `COOLDOWN_MINUTES` backward compatibility:
  - Added `COOLDOWN_MINUTES` to schema as optional deprecated variable (max: 1440 minutes)
  - Migration converts `COOLDOWN_MINUTES` to `MIN_RESTART_INTERVAL_SECONDS` (1 minute = 60 seconds)
  - Migration caps converted value at 300 seconds (5 minutes) if `COOLDOWN_MINUTES` > 5 minutes
  - Logs warning when capping occurs to inform users of the limitation
- **2026-01-13**: Added coordinator bypass during system-wide failures:
  - Modified `check_rate_limit()` to accept optional location name parameter
  - Coordinator bypasses window limit (but keeps minimum interval) during system-wide failures
  - Prevents extended outages (38+ minutes) when coordinator is rate-limited during infrastructure issues
  - Maintains system stability by still enforcing minimum restart interval
  - Logs info message when bypass is used for visibility
- **2026-01-27**: Removed deprecated variables (breaking change):
  - `MAX_RESTARTS_PER_HOUR` removed (replaced by `MAX_RESTARTS_PER_WINDOW` and `RATE_LIMIT_WINDOW_MINUTES`)
  - `COOLDOWN_MINUTES` removed (replaced by `MIN_RESTART_INTERVAL_SECONDS`)
  - Migration logic removed - users must update config files manually
  - See CHANGELOG.md for migration instructions
- **2026-12-27**: Separate limits for selective and complete resets:
  - Problem: one site that stayed down could cut all tunnels up to 20 times an hour, and selective resets of one tunnel used up the same limit
  - A reset of a single tunnel at Tier 3 now uses the Tier 2 limit; only `ipsec restart` uses `restart_count`
  - The Tier 2 limit is checked only if the tunnel has an SA to reset, so it cannot hold back the restart for a dead site
  - While another location is healthy, at most `MAX_FULL_RESTARTS_WITH_HEALTHY_PEERS` complete restarts are allowed; after that the monitor logs a warning and goes on monitoring
  - Failures below `TIER2_THRESHOLD` still count as healthy, because `ipsec restart` itself makes healthy locations fail for a moment
  - Healthy locations can take longer to reconnect. After that number of restarts, the monitor therefore believes that all locations are down only when the last restart is 5 minutes old (`FULL_RESTART_SETTLE_SECONDS`). Without this, a simulation with 90 seconds to reconnect gave 17 restarts in 12 minutes instead of 3
  - Cost: in a real outage of all locations, the first 3 restarts come quickly, then about one every 5 minutes
  - Rejected: `MAX_RESTARTS_PER_WINDOW=1`. It is too strict, because it also slows down recovery when all sites are down
  - The default of 3 and the 5 minutes are estimates and should be checked on a real UDM
- **2026-12-27**: Observe-only runs no longer record a restart, so they do not use up the limit

## References
- ARCHITECTURE.md: "Key Design Decisions #8: Rate Limiting"
- `lib/state/global_state.sh`: Implementation details (`check_rate_limit()`, `record_restart()`)
- `lib/config_schema.sh`: Configuration parameter definitions
- `docs/working/RATE_LIMITING_REFACTOR_RECOMMENDATIONS.md`: Design rationale for refactoring
- `docs/working/RATE_LIMITING_REFACTOR_CODE_REVIEW.md`: Code review and implementation details

