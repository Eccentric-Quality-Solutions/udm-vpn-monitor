#!/bin/bash
#
# Global state operations
# Handles rate limiting, restart tracking, and state validation
#
# Version: 0.9.1
#

# Get file modification time as timestamp
#
# Returns the file modification time as a Unix timestamp (seconds since epoch).
# Handles Linux and BSD/macOS stat command differences with fallbacks.
# Used for checking lockfile age and stale file detection.
#
# Arguments:
#   $1: File path to get modification time for
#
# Returns:
#   0: Always succeeds (returns "0" if stat fails)
#
# Output:
#   Prints the modification timestamp (integer) to stdout, or "0" if unavailable
#
# Examples:
#   mtime=$(get_file_mtime "$lockfile")
#   age=$((now - mtime))
#
# Note:
#   Tries Linux stat format first (-c %Y), then BSD/macOS format (-f %m)
#   Returns "0" if both fail (file doesn't exist or stat unavailable)
get_file_mtime() {
	local file="$1"
	stat -c %Y "$file" 2>/dev/null || stat -f %m "$file" 2>/dev/null || echo "0"
}

# Format rate limit error message
#
# Formats a detailed error message when rate limit is exceeded, including:
# - Reset timestamp (when oldest restart will expire)
# - Countdown (time remaining until reset)
# - List of restart timestamps that count toward the limit
#
# Arguments:
#   $1: Recent restart count
#   $2: Window size in minutes
#   $3: Maximum restarts allowed per window
#   $4: Recent restart timestamps (newline-separated)
#   $5: Current timestamp
#   $6: Window size in seconds
#   $7: Oldest restart timestamp (must be valid)
#   $8: Optional recovery label for message (default: "restarts"; use "Tier 2 recoveries" for Tier 2)
#
# Returns:
#   0: Always succeeds
#
# Output:
#   Prints formatted error message to stdout
#
# Side effects:
#   None (pure function)
#
# Examples:
#   error_msg=$(_format_rate_limit_error "$recent_restarts" "$window_minutes" "$max_restarts" "$recent_timestamps" "$now" "$window_seconds" "$oldest_restart")
#
# Note:
#   This is a helper function for check_rate_limit(). It formats the error message
#   but does not log it - the caller is responsible for logging.
#   Limits restart list display to first 10 timestamps to avoid overly long messages.
_format_rate_limit_error() {
	local recent_restarts="$1"
	local window_minutes="$2"
	local max_restarts="$3"
	local recent_timestamps="$4"
	local now="$5"
	local window_seconds="$6"
	local oldest_restart="$7"

	# Calculate when rate limit will reset (oldest restart + window duration)
	local reset_timestamp
	reset_timestamp=$(safe_timestamp_add "$oldest_restart" "$window_seconds" 2>/dev/null || echo "0")

	# Calculate countdown (time remaining until reset)
	local countdown_seconds
	countdown_seconds=$(calculate_duration "$now" "$reset_timestamp" 2>/dev/null || echo "0")

	# Format reset timestamp for human readability
	local reset_formatted
	if [[ "$reset_timestamp" != "0" ]] && validate_timestamp "$reset_timestamp"; then
		reset_formatted=$(date -d "@$reset_timestamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "unknown")
	else
		reset_formatted="unknown"
	fi

	# Format countdown as minutes:seconds or just seconds
	local countdown_formatted
	if [[ "$countdown_seconds" -gt 0 ]]; then
		local minutes=$((countdown_seconds / 60))
		local seconds=$((countdown_seconds % 60))
		if [[ $minutes -gt 0 ]]; then
			countdown_formatted="${minutes}m ${seconds}s"
		else
			countdown_formatted="${seconds}s"
		fi
	else
		countdown_formatted="0s"
	fi

	# Format restart timestamps for logging (limit to first 10 to avoid overly long messages)
	local restart_list=""
	local restart_count=0
	while IFS= read -r timestamp || [[ -n "$timestamp" ]]; do
		[[ -z "$timestamp" ]] && continue
		if [[ $restart_count -lt 10 ]]; then
			local formatted_ts
			formatted_ts=$(date -d "@$timestamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$timestamp")
			if [[ -n "$restart_list" ]]; then
				restart_list="${restart_list}, ${formatted_ts}"
			else
				restart_list="${formatted_ts}"
			fi
		fi
		restart_count=$((restart_count + 1))
	done <<<"$recent_timestamps"

	# Add indicator if there are more restarts
	if [[ $restart_count -gt 10 ]]; then
		restart_list="${restart_list} (and $((restart_count - 10)) more)"
	fi

	# Build detailed error message (recovery_label: "restarts" for Tier 3, "Tier 2 recoveries" for Tier 2)
	local recovery_label="${8:-restarts}"
	local error_msg="Rate limit exceeded: $recent_restarts $recovery_label in last ${window_minutes} minute(s) (max: $max_restarts)"
	error_msg="${error_msg}. Reset at: $reset_formatted (in $countdown_formatted)"
	if [[ -n "$restart_list" ]]; then
		local list_label="restarts"
		[[ "$recovery_label" == *"Tier 2"* ]] && list_label="recoveries"
		error_msg="${error_msg}. Recent $list_label: $restart_list"
	fi

	echo "$error_msg"
}

# Find a location other than the given one whose tunnel works
#
# A location counts as healthy while its failure count is below TIER2_THRESHOLD, because
# a single failed check can be the effect of our own ipsec restart. A location whose DNS
# name cannot be resolved is unknown and does not count.
#
# Arguments:
#   $1: Location name to leave out
#
# Returns:
#   0: Found
#   1: No other location is healthy, or there is no other location
#
# Output:
#   Name of the first healthy location found
find_other_healthy_location() {
	local own_location="$1"
	local other external_ip failures
	for other in "${!LOCATIONS[@]}"; do
		[[ "$other" == "$own_location" ]] && continue
		external_ip=$(get_location_external_ip_resolved "$other" 2>/dev/null) || continue
		failures=$(get_failure_count "$other" "$external_ip")
		if [[ "$failures" -lt "${TIER2_THRESHOLD:-2}" ]]; then
			echo "$other"
			return 0
		fi
	done
	return 1
}

# Check rate limiting
#
# Verifies if the maximum number of Tier 3 restarts within the configured window has been exceeded,
# and checks if minimum restart interval has elapsed since the last restart.
# Prevents restart loops by limiting how frequently Tier 3 recovery actions (full IPsec restarts)
# can occur. Uses a sliding window to count restart timestamps in RESTART_COUNT_FILE.
#
# The maximum is MAX_FULL_RESTARTS_WITH_HEALTHY_PEERS while another location is healthy,
# and MAX_RESTARTS_PER_WINDOW otherwise. Once the lower maximum is reached, "all locations
# are down" is believed only FULL_RESTART_SETTLE_SECONDS after the last restart. Selective resets of one tunnel are not counted here;
# see check_tier2_rate_limit().
#
# During system-wide failures, the coordinator location bypasses the window limit (but still
# enforces minimum interval) to allow necessary recovery attempts during infrastructure outages,
# unless another location is healthy or may still be reconnecting.
#
# Arguments:
#   $1: Optional location name (used to look for other healthy locations, and to check if this
#       location is the coordinator during system-wide failures)
#
# Returns:
#   0: Within rate limit (restart allowed)
#   1: Rate limit exceeded or minimum interval not met (restart blocked)
#
# Side effects:
#   - Logs warning if rate limit exceeded (includes reset time, countdown, and restart list)
#   - Logs warning if minimum interval not met
#   - Logs info if coordinator bypasses window limit during system-wide failure
#   - Reads RESTART_COUNT_FILE to count recent restarts
#
# Examples:
#   if ! check_rate_limit; then
#       echo "Rate limit exceeded, skipping restart"
#       return 1
#   fi
#   if ! check_rate_limit "NYC"; then
#       echo "Rate limit exceeded for NYC"
#       return 1
#   fi
#
# Note: Counts recent timestamps in RESTART_COUNT_FILE inside the configured window; coordinator
#   bypass during system-wide failure is described above. See implementation for filtering and logs.
check_rate_limit() {
	local location_name="${1:-}"
	local now
	now=$(get_unix_timestamp)

	# Get configured window size in seconds
	local window_minutes="${RATE_LIMIT_WINDOW_MINUTES:-60}"
	# Validate window size (defensive check)
	if ! is_non_negative_integer "$window_minutes" || [[ "$window_minutes" -lt 5 ]] || [[ "$window_minutes" -gt 1440 ]]; then
		handle_error "WARNING" "SYSTEM" "Invalid RATE_LIMIT_WINDOW_MINUTES=$window_minutes (range: 5-1440), using default 60"
		window_minutes=60
	fi
	local window_seconds=$((window_minutes * SECONDS_PER_MINUTE))
	local window_start
	window_start=$(safe_timestamp_subtract "$now" "$window_seconds" 2>/dev/null || echo "0")

	# Check minimum restart interval first (simpler check, clearer error message)
	local min_interval="${MIN_RESTART_INTERVAL_SECONDS:-30}"
	if [[ $min_interval -gt 0 ]]; then
		# Get restart count file (format: timestamp per line)
		if [[ -f "$RESTART_COUNT_FILE" ]] && file_exists_and_readable "$RESTART_COUNT_FILE"; then
			# Get most recent restart timestamp (maximum timestamp, handles unsorted files)
			# Sort numerically and take the last (highest) value to handle unsorted timestamps
			# Defensive timeout wrapper: file_exists_and_readable should prevent hangs, but this adds
			# extra protection for edge cases (race conditions, test suite timing issues, etc.)
			# Use helper function to standardize timeout command availability check
			local last_restart
			last_restart=$(run_with_timeout "$STATE_FILE_READ_TIMEOUT" sh -c "grep -E '${REGEX_NON_NEGATIVE_INTEGER}' \"\$1\" 2>/dev/null | sort -n | tail -n 1" _ "$RESTART_COUNT_FILE" || echo "0")
			if [[ "$last_restart" != "0" ]] && is_non_negative_integer "$last_restart"; then
				local time_since_last
				time_since_last=$(calculate_duration "$last_restart" "$now" 2>/dev/null || echo "0")
				if [[ "$time_since_last" -lt "$min_interval" ]]; then
					local remaining=$((min_interval - time_since_last))
					handle_error "WARNING" "SYSTEM" "Minimum restart interval not met: ${remaining} seconds remaining (minimum: ${min_interval}s, last restart: $(date -d "@$last_restart" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$last_restart"))"
					return 1 # Blocked by minimum interval
				fi
			fi
		fi
	fi

	# Get restart count file (format: timestamp per line)
	if [[ ! -f "$RESTART_COUNT_FILE" ]]; then
		return 0 # No previous restarts, allow
	fi

	# Check if file is readable before attempting to read
	if ! file_exists_and_readable "$RESTART_COUNT_FILE"; then
		handle_error "WARNING" "SYSTEM" "Restart count file is not readable, treating as empty: $RESTART_COUNT_FILE" 0
		return 0 # Allow restart (file unreadable, treat as no previous restarts)
	fi

	# Get all restart timestamps within the configured window (sorted)
	# awk filters timestamps > window_start, sort -n sorts numerically
	local recent_timestamps
	recent_timestamps=$(awk -v cutoff="$window_start" '$1 > cutoff' "$RESTART_COUNT_FILE" 2>/dev/null | sort -n)

	# Count recent restarts. The `|| true` is load-bearing under set -o pipefail:
	# grep -c on empty input prints 0 but exits 1, which would otherwise propagate and
	# (if a future caller invokes us outside a conditional context) terminate the script.
	local recent_restarts
	recent_restarts=$(echo "$recent_timestamps" | grep -c . 2>/dev/null || true)

	local max_restarts="${MAX_RESTARTS_PER_WINDOW:-3}"

	# A restart cuts all tunnels, so fewer are allowed while another location still works.
	# This also holds for the coordinator: a restart makes healthy locations fail for a
	# while, which can look like a system-wide failure.
	local max_with_healthy="${MAX_FULL_RESTARTS_WITH_HEALTHY_PEERS:-3}"
	local healthy_location=""
	if [[ -n "$location_name" ]] && [[ "$max_with_healthy" -lt "$max_restarts" ]] &&
		[[ "$recent_restarts" -ge "$max_with_healthy" ]] &&
		declare -p LOCATIONS >/dev/null 2>&1 && [[ ${#LOCATIONS[@]} -gt 1 ]]; then
		local seconds_since_restart
		seconds_since_restart=$(calculate_duration "$(tail -n 1 <<<"$recent_timestamps")" "$now" 2>/dev/null || echo "0")
		if healthy_location=$(find_other_healthy_location "$location_name"); then
			max_restarts="$max_with_healthy"
			log_message "WARNING" "$location_name" "Not restarting all tunnels again: $healthy_location is healthy and would be cut too, and there were already $recent_restarts complete restarts in the last ${window_minutes} minutes. Check $location_name itself"
		elif [[ "$seconds_since_restart" -lt "$FULL_RESTART_SETTLE_SECONDS" ]]; then
			log_message "WARNING" "$location_name" "Not restarting all tunnels yet: other locations may still be reconnecting after the restart ${seconds_since_restart}s ago (waiting ${FULL_RESTART_SETTLE_SECONDS}s after $recent_restarts complete restarts)"
			return 1
		fi
	fi

	# Check if coordinator should bypass window limit during system-wide failure
	# Coordinator bypasses window limit but still enforces minimum interval to protect system stability
	local bypass_window_limit=0
	if [[ -n "$location_name" ]] && [[ -z "$healthy_location" ]]; then
		# Check if system-wide failure is detected and this location is the coordinator
		if command -v get_system_wide_failure_state >/dev/null 2>&1 &&
			command -v should_location_attempt_recovery >/dev/null 2>&1; then
			local failure_state
			failure_state=$(get_system_wide_failure_state 2>/dev/null || echo "0")
			if [[ "$failure_state" -eq 1 ]]; then
				# System-wide failure detected, check if this location is the coordinator
				if should_location_attempt_recovery "$location_name" 2>/dev/null; then
					# This location is the coordinator during system-wide failure
					# Bypass window limit but keep minimum interval enforcement
					bypass_window_limit=1
					log_message "INFO" "SYSTEM" "Coordinator $location_name bypassing rate limit window during system-wide failure (minimum interval still enforced)"
				fi
			fi
		fi
	fi

	# If coordinator bypass is active, skip window limit check
	if [[ $bypass_window_limit -eq 1 ]]; then
		return 0 # Allow restart (window limit bypassed, minimum interval already checked)
	fi

	if [[ "$recent_restarts" -ge "$max_restarts" ]]; then
		# Find oldest restart timestamp (first in sorted list)
		local oldest_restart
		oldest_restart=$(echo "$recent_timestamps" | head -n 1)
		# Defensive check: if oldest_restart is empty or invalid, allow restart
		if [[ -z "$oldest_restart" ]] || ! is_non_negative_integer "$oldest_restart"; then
			handle_error "WARNING" "SYSTEM" "Cannot determine oldest restart timestamp, allowing restart"
			return 0
		fi

		# Format and log detailed error message
		local error_msg
		error_msg=$(_format_rate_limit_error "$recent_restarts" "$window_minutes" "$max_restarts" "$recent_timestamps" "$now" "$window_seconds" "$oldest_restart")
		handle_error "WARNING" "SYSTEM" "$error_msg"
		return 1 # Rate limited
	fi

	return 0 # Within rate limit
}

# Compact timestamp list file to last 24 hours
#
# Reads a newline-delimited Unix timestamp list, keeps only timestamps from
# the last 24 hours, and atomically writes back. Prevents unbounded file growth.
# When all timestamps expire, removes the file instead of writing empty content
# (atomic_write_file "" would write a newline, which fails timestamp_list validation).
#
# Arguments:
#   $1: Timestamp list file path
#   $2: File label for error messages (e.g., "restart count file")
#
# Returns:
#   0: Always succeeds (logs warnings on errors but continues)
#
# Side effects:
#   - May overwrite or remove the timestamp list file
#
# Note:
#   Requires get_unix_timestamp, safe_timestamp_subtract, SECONDS_PER_DAY,
#   file_exists_and_readable, atomic_write_file, and handle_error
compact_timestamp_list_file() {
	local file="$1"
	local file_label="${2:-timestamp list file}"

	[[ -z "$file" ]] && return 0
	if ! file_exists_and_readable "$file"; then
		return 0
	fi
	local now
	now=$(get_unix_timestamp)
	local one_day_ago
	one_day_ago=$(safe_timestamp_subtract "$now" "$SECONDS_PER_DAY" 2>/dev/null || echo "0")
	local filtered_content
	filtered_content=$(awk -v cutoff="$one_day_ago" '$1 > cutoff' "$file" 2>/dev/null || echo "")
	if [[ -z "$filtered_content" ]]; then
		rm -f "$file" 2>/dev/null || true
	else
		if ! atomic_write_file "$file" "$filtered_content"; then
			handle_error "WARNING" "SYSTEM" "Failed to compact ${file_label}: ${file}"
			return 0
		fi
	fi
	return 0
}

# Compact restart count file to last 24 hours
#
# Safe to call once per run at startup (under main lock); avoids read-modify-write
# in record_restart().
#
# Returns:
#   0: Always succeeds (logs warnings on errors but continues)
#
# Side effects:
#   - May overwrite or remove RESTART_COUNT_FILE
#
# Note: Uses RESTART_COUNT_FILE and compact_timestamp_list_file()
compact_restart_count_file() {
	compact_timestamp_list_file "$RESTART_COUNT_FILE" "restart count file"
}

# Record restart timestamp
#
# Appends the current Unix timestamp to RESTART_COUNT_FILE for rate limiting.
# Uses append-only writes so concurrent processes do not overwrite each other
# (avoids race condition in read-modify-write). File growth is limited by
# compact_restart_count_file(), called once per run at startup.
#
# Returns:
#   0: Always succeeds (logs warnings on errors but continues)
#
# Side effects:
#   - Appends one line (timestamp) to RESTART_COUNT_FILE
#
# Note:
#   Requires RESTART_COUNT_FILE, get_unix_timestamp, handle_error.
#   File format: one Unix timestamp per line.
record_restart() {
	local timestamp
	timestamp=$(get_unix_timestamp)
	if ! (printf '%s\n' "$timestamp" >>"$RESTART_COUNT_FILE" 2>/dev/null); then
		handle_error "WARNING" "SYSTEM" "Failed to record restart timestamp in $RESTART_COUNT_FILE"
		return 0
	fi
	return 0
}

# Check Tier 2 rate limiting
#
# Verifies if the maximum number of Tier 2 recoveries within the configured window has been exceeded,
# and checks if minimum interval has elapsed since the last Tier 2 recovery.
# Prevents recovery loops by limiting how frequently Tier 2 recovery actions (surgical cleanup,
# ipsec reload, xfrm-based per-connection recovery) can occur.
#
# Arguments:
#   $1: Optional location name (reserved for future use, e.g. coordinator bypass)
#
# Returns:
#   0: Within rate limit (Tier 2 recovery allowed)
#   1: Rate limit exceeded or minimum interval not met (recovery blocked)
#
# Side effects:
#   - Logs warning if rate limit exceeded (includes reset time, countdown, and recovery list)
#   - Logs warning if minimum interval not met
#   - Reads TIER2_RECOVERY_COUNT_FILE to count recent recoveries
#
# Note:
#   Requires TIER2_RECOVERY_COUNT_FILE, MAX_TIER2_RECOVERIES_PER_WINDOW, RATE_LIMIT_WINDOW_MINUTES,
#   MIN_TIER2_INTERVAL_SECONDS. Uses same window as Tier 3 (RATE_LIMIT_WINDOW_MINUTES).
check_tier2_rate_limit() {
	local _location_name="${1:-}"
	local count_file="${TIER2_RECOVERY_COUNT_FILE:-}"
	if [[ -z "$count_file" ]]; then
		return 0
	fi

	local now
	now=$(get_unix_timestamp)

	local window_minutes="${RATE_LIMIT_WINDOW_MINUTES:-60}"
	if ! is_non_negative_integer "$window_minutes" || [[ "$window_minutes" -lt 5 ]] || [[ "$window_minutes" -gt 1440 ]]; then
		window_minutes=60
	fi
	local window_seconds=$((window_minutes * SECONDS_PER_MINUTE))
	local window_start
	window_start=$(safe_timestamp_subtract "$now" "$window_seconds" 2>/dev/null || echo "0")

	local min_interval="${MIN_TIER2_INTERVAL_SECONDS:-20}"
	if [[ $min_interval -gt 0 ]] && [[ -f "$count_file" ]] && file_exists_and_readable "$count_file"; then
		local last_recovery
		last_recovery=$(run_with_timeout "$STATE_FILE_READ_TIMEOUT" sh -c "grep -E '${REGEX_NON_NEGATIVE_INTEGER}' \"\$1\" 2>/dev/null | sort -n | tail -n 1" _ "$count_file" || echo "0")
		if [[ "$last_recovery" != "0" ]] && is_non_negative_integer "$last_recovery"; then
			local time_since_last
			time_since_last=$(calculate_duration "$last_recovery" "$now" 2>/dev/null || echo "0")
			if [[ "$time_since_last" -lt "$min_interval" ]]; then
				local remaining=$((min_interval - time_since_last))
				handle_error "WARNING" "SYSTEM" "Tier 2 minimum interval not met: ${remaining} seconds remaining (minimum: ${min_interval}s, last recovery: $(date -d "@$last_recovery" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$last_recovery"))"
				return 1
			fi
		fi
	fi

	if [[ ! -f "$count_file" ]]; then
		return 0
	fi
	if ! file_exists_and_readable "$count_file"; then
		handle_error "WARNING" "SYSTEM" "Tier 2 recovery count file is not readable, treating as empty: $count_file" 0
		return 0
	fi

	local max_recoveries="${MAX_TIER2_RECOVERIES_PER_WINDOW:-30}"
	if ! is_non_negative_integer "$max_recoveries" || [[ "$max_recoveries" -lt 1 ]]; then
		max_recoveries=30
	fi

	local recent_timestamps
	recent_timestamps=$(awk -v cutoff="$window_start" '$1 > cutoff' "$count_file" 2>/dev/null | sort -n)
	local recent_count
	recent_count=$(echo "$recent_timestamps" | grep_non_negative_integer_lines 2>/dev/null | wc -l | tr -d ' ')
	[[ -z "$recent_count" ]] && recent_count=0

	if [[ "$recent_count" -ge "$max_recoveries" ]]; then
		local oldest_recovery
		oldest_recovery=$(echo "$recent_timestamps" | grep_non_negative_integer_lines | head -n 1)
		if [[ -z "$oldest_recovery" ]] || ! is_non_negative_integer "$oldest_recovery"; then
			handle_error "WARNING" "SYSTEM" "Cannot determine oldest Tier 2 recovery timestamp, allowing recovery"
			return 0
		fi
		local error_msg
		error_msg=$(_format_rate_limit_error "$recent_count" "$window_minutes" "$max_recoveries" "$recent_timestamps" "$now" "$window_seconds" "$oldest_recovery" "Tier 2 recoveries")
		handle_error "WARNING" "SYSTEM" "$error_msg"
		return 1
	fi
	return 0
}

# Record Tier 2 recovery timestamp
#
# Appends the current Unix timestamp to TIER2_RECOVERY_COUNT_FILE for rate limiting.
# Uses append-only writes. File growth is limited by compact_tier2_recovery_count_file().
#
# Returns:
#   0: Always succeeds (logs warnings on errors but continues)
#
# Side effects:
#   - Appends one line (timestamp) to TIER2_RECOVERY_COUNT_FILE
#
# Note:
#   Requires TIER2_RECOVERY_COUNT_FILE, get_unix_timestamp, handle_error.
record_tier2_recovery() {
	local count_file="${TIER2_RECOVERY_COUNT_FILE:-}"
	[[ -z "$count_file" ]] && return 0

	local timestamp
	timestamp=$(get_unix_timestamp)
	if ! (printf '%s\n' "$timestamp" >>"$count_file" 2>/dev/null); then
		handle_error "WARNING" "SYSTEM" "Failed to record Tier 2 recovery timestamp in $count_file"
		return 0
	fi
	return 0
}

# Compact Tier 2 recovery count file to last 24 hours
#
# Returns:
#   0: Always succeeds (logs warnings on errors but continues)
#
# Side effects:
#   - May overwrite or remove TIER2_RECOVERY_COUNT_FILE
#
# Note: Uses TIER2_RECOVERY_COUNT_FILE and compact_timestamp_list_file()
compact_tier2_recovery_count_file() {
	compact_timestamp_list_file "${TIER2_RECOVERY_COUNT_FILE:-}" "Tier 2 recovery count file"
}

# Read a single-value state file with format validation and corruption recovery
#
# Arguments:
#   $1: State file path (empty path returns default)
#   $2: Default value when file is missing, unreadable, or corrupted (optional, defaults to "0")
#   $3: File label for corruption log messages (e.g., "Network partition state file")
#   $4: Expected format ("binary" for 0/1 flags, "integer" for non-negative integers)
#
# Returns:
#   0: Always succeeds
#
# Output:
#   Prints validated value or default to stdout
#
# Note:
#   Requires recover_corrupted_state_file, is_binary_flag, and is_non_negative_integer
read_validated_state_file() {
	local state_file="$1"
	local default_value="${2:-0}"
	local file_label="$3"
	local format="$4"

	if [[ -z "$state_file" ]]; then
		echo "$default_value"
		return 0
	fi

	if ! file_exists_and_readable "$state_file"; then
		echo "$default_value"
		return 0
	fi

	local value
	value=$(cat "$state_file" 2>/dev/null || echo "$default_value")

	local is_valid=0
	case "$format" in
	binary)
		is_binary_flag "$value" && is_valid=1
		;;
	integer)
		is_non_negative_integer "$value" && is_valid=1
		;;
	*)
		handle_error "ERROR" "SYSTEM" "Unknown state file format for read: ${format}" 0
		echo "$default_value"
		return 0
		;;
	esac

	if [[ $is_valid -eq 1 ]]; then
		echo "$value"
		return 0
	fi

	handle_error "WARNING" "SYSTEM" "${file_label} corrupted (recovering): ${state_file}" 0
	recover_corrupted_state_file "$state_file" "$default_value" "integer"
	echo "$default_value"
	return 0
}

# Write a single-value state file with format validation and atomic write
#
# Arguments:
#   $1: State file path (empty path fails)
#   $2: Value to write
#   $3: Value label for error messages (e.g., "network partition state")
#   $4: Expected format ("binary" for 0/1 flags, "integer" for non-negative integers)
#
# Returns:
#   0: Success
#   1: Invalid value, empty path, or write failed
#
# Note:
#   Requires atomic_write_file, is_binary_flag, and is_non_negative_integer
write_validated_state_file() {
	local state_file="$1"
	local state_value="$2"
	local value_label="$3"
	local format="$4"

	if [[ -z "$state_file" ]]; then
		return 1
	fi

	case "$format" in
	binary)
		if ! is_binary_flag "$state_value"; then
			handle_error "ERROR" "SYSTEM" "Invalid ${value_label} value (expected 0 or 1): ${state_value}" 0
			return 1
		fi
		;;
	integer)
		if ! is_non_negative_integer "$state_value"; then
			handle_error "ERROR" "SYSTEM" "Invalid ${value_label} value (expected numeric): ${state_value}" 0
			return 1
		fi
		;;
	*)
		handle_error "ERROR" "SYSTEM" "Unknown state file format for write: ${format}" 0
		return 1
		;;
	esac

	if ! atomic_write_file "$state_file" "$state_value"; then
		handle_error "ERROR" "SYSTEM" "Failed to update ${value_label} file: ${state_file}" 0
		return 1
	fi

	return 0
}

# Get network partition state
#
# Retrieves the current network partition state (0 = healthy, 1 = partitioned).
# Network partition state is global (not per-peer) since network issues affect all peers.
# Validates file format, recovering corrupted files automatically.
#
# Returns:
#   0: Always succeeds
#
# Output:
#   Prints "0" if network is healthy, "1" if partitioned
#
# Examples:
#   partition_state=$(get_network_partition_state)
#   if [[ "$partition_state" -eq 1 ]]; then
#       echo "Network is partitioned"
#   fi
#
# Note:
#   Requires get_network_partition_state_file to be set
#   Returns "0" (healthy) if file doesn't exist or is corrupted
#   Uses automatic recovery for corrupted files
get_network_partition_state() {
	local state_file
	state_file=$(get_network_partition_state_file)
	read_validated_state_file "$state_file" "0" "Network partition state file" "binary"
}

# Set network partition state
#
# Sets the network partition state (0 = healthy, 1 = partitioned).
# Uses atomic writes for safe file operations.
#
# Arguments:
#   $1: State value (0 = healthy, 1 = partitioned)
#
# Returns:
#   0: Success
#   1: Invalid value or write failed
#
# Side effects:
#   - Updates network partition state file (atomic write)
#   - State file: ${STATE_DIR}/network_partition_state
#
# Examples:
#   set_network_partition_state 1  # Mark network as partitioned
#   set_network_partition_state 0  # Mark network as healthy
#
# Note:
#   Requires get_network_partition_state_file to be set
#   Validates value is 0 or 1 before writing
set_network_partition_state() {
	local state_value="$1"
	local state_file
	state_file=$(get_network_partition_state_file)
	write_validated_state_file "$state_file" "$state_value" "network partition state" "binary"
}

# Backup corrupted state file
#
# Creates a backup of a corrupted state file before resetting it.
# Backup file is named with pattern: ${state_file}.corrupted.<timestamp>
#
# Arguments:
#   $1: State file path to backup
#   $2: Maximum retry attempts (optional, defaults to 3)
#
# Returns:
#   0: Success (backup created or file doesn't exist)
#   1: Failed to create backup
#
# Side effects:
#   - Creates backup file: ${state_file}.corrupted.<timestamp>
#   - Logs backup creation
#   - Logs warning if max_attempts is invalid (uses default 3)
#
# Examples:
#   backup_corrupted_state_file "$state_file"
#   # Creates: state_file.corrupted.1703616000
#   backup_corrupted_state_file "$state_file" 5
#   # Retries up to 5 times
#
# Note:
#   Uses get_unix_timestamp() for backup filename timestamp
#   Backup files can be used for forensic analysis or manual recovery
#   Validates max_attempts is a positive integer (defaults to 3 if invalid)
backup_corrupted_state_file() {
	local state_file="$1"
	local max_attempts="${2:-3}"

	# Validate max_attempts is a positive integer
	if ! is_non_negative_integer "$max_attempts" || [[ "$max_attempts" -lt 1 ]]; then
		handle_error "WARNING" "SYSTEM" "Invalid max_attempts value: $max_attempts (using default 3)" 0
		max_attempts=3
	fi

	local attempt=1
	local timestamp
	timestamp=$(get_unix_timestamp)
	local backup_file="${state_file}.corrupted.${timestamp}"

	# If file doesn't exist, nothing to backup
	if [[ ! -f "$state_file" ]]; then
		return 0
	fi

	# If file is not readable, skip backup but allow recovery to proceed
	# Recovery can still remove or overwrite unreadable files
	if ! file_exists_and_readable "$state_file"; then
		handle_error "WARNING" "SYSTEM" "Cannot backup unreadable state file (skipping backup): $state_file" 0
		return 1
	fi

	# Check if destination directory is writable before attempting backup
	# This prevents cp from hanging when directory is read-only
	local backup_dir
	backup_dir=$(dirname "$backup_file")
	if [[ ! -w "$backup_dir" ]] 2>/dev/null; then
		handle_error "WARNING" "SYSTEM" "Cannot backup state file - destination directory is not writable (skipping backup): $backup_dir" 0
		return 1
	fi

	# Attempt backup with retries
	while [[ $attempt -le $max_attempts ]]; do
		# Create backup of state file
		if cp "$state_file" "$backup_file" 2>/dev/null; then
			handle_error "INFO" "SYSTEM" "Backed up corrupted state file: $state_file -> $backup_file" 0
			return 0
		fi

		# If this isn't the last attempt, try again with a new timestamp
		if [[ $attempt -lt $max_attempts ]]; then
			timestamp=$(get_unix_timestamp)
			backup_file="${state_file}.corrupted.${timestamp}"
			handle_error "WARNING" "SYSTEM" "Backup attempt $attempt failed, retrying: $state_file" 0
			attempt=$((attempt + 1))
		else
			handle_error "ERROR" "SYSTEM" "Failed to backup corrupted state file after $max_attempts attempts: $state_file" 0
			return 1
		fi
	done

	return 1
}

# Recover corrupted state file
#
# Backs up a corrupted state file and resets it to a default value.
# This function should be called when corruption is detected to preserve
# the corrupted file for analysis while resetting to a safe default.
#
# Arguments:
#   $1: State file path to recover
#   $2: Default value to set (optional, defaults to empty string which removes file)
#   $3: Expected format type for validation ("integer", "timestamp", "timestamp_list") (optional)
#
# Returns:
#   0: Success (file backed up and reset)
#   1: Failed to backup (preserves corrupted file) or reset
#
# Side effects:
#   - Creates backup of corrupted file (see backup_corrupted_state_file)
#   - Resets file to default value (or removes if default is empty)
#   - Logs recovery action
#
# Examples:
#   recover_corrupted_state_file "$counter_file" "0" "integer"
#   # Backs up corrupted file, then sets to "0"
#
#   recover_corrupted_state_file "$cooldown_file" ""
#   # Backs up corrupted file, then removes it
#
# Note:
#   If default value is empty string, file is removed instead of reset
#   If backup fails for a readable file, recovery is aborted to preserve corrupted file
#   If file is unreadable, recovery proceeds (cannot backup unreadable files)
recover_corrupted_state_file() {
	local state_file="$1"
	local default_value="${2:-}"
	local expected_format="${3:-integer}"

	# Check if file exists and is readable before attempting backup
	local file_is_readable=0
	if [[ -f "$state_file" ]] && file_exists_and_readable "$state_file"; then
		file_is_readable=1
	fi

	# Backup corrupted file first (with retry logic)
	# If file is readable and backup fails, abort recovery to preserve corrupted file
	if [[ $file_is_readable -eq 1 ]]; then
		if ! backup_corrupted_state_file "$state_file"; then
			handle_error "ERROR" "SYSTEM" "Failed to backup corrupted file before recovery (preserving corrupted file): $state_file" 0
			return 1
		fi
	fi

	# Reset file to default value
	if [[ -z "$default_value" ]]; then
		# Remove file if default is empty
		rm -f "$state_file" 2>/dev/null || true
		if [[ $file_is_readable -eq 1 ]]; then
			handle_error "INFO" "SYSTEM" "Recovered corrupted state file by removal: $state_file" 0
		else
			handle_error "INFO" "SYSTEM" "Recovered unreadable corrupted state file by removal: $state_file" 0
		fi
	else
		# If file is unreadable, remove it first before writing (atomic_write_file can overwrite, but this is safer)
		if [[ -f "$state_file" ]] && ! file_exists_and_readable "$state_file"; then
			rm -f "$state_file" 2>/dev/null || true
		fi
		# Set file to default value using atomic write
		if ! atomic_write_file "$state_file" "$default_value"; then
			handle_error "ERROR" "SYSTEM" "Failed to reset corrupted state file: $state_file" 0
			return 1
		fi

		if [[ $file_is_readable -eq 1 ]]; then
			handle_error "INFO" "SYSTEM" "Recovered corrupted state file by reset to default: $state_file (value: $default_value)" 0
		else
			handle_error "INFO" "SYSTEM" "Recovered unreadable corrupted state file by reset to default: $state_file (value: $default_value)" 0
		fi
	fi

	return 0
}

# Validate state file format
#
# Validates that a state file exists, is readable, and contains valid format.
# Checks for corruption and ensures file format matches expected type.
#
# Arguments:
#   $1: State file path to validate
#   $2: Expected format type ("integer", "timestamp", or "timestamp_list")
#
# Returns:
#   0: State file is valid
#   1: State file is invalid or corrupted
#
# Side effects:
#   Logs warnings if state file is corrupted
#
# Examples:
#   validate_state_file "$RESTART_COUNT_FILE" "timestamp_list"
#   validate_state_file "$counter_file" "integer"
#
# Note:
#   Requires log_message to be available (from logging.sh)
validate_state_file() {
	local file="$1"
	local expected_format="${2:-integer}"

	# Check file exists and is readable
	# Use file_exists_and_readable for consistency and to prevent hangs on unreadable files
	if ! file_exists_and_readable "$file"; then
		handle_error "WARNING" "SYSTEM" "State file is not readable (cannot validate): $file" 0
		return 1
	fi

	# Validate format based on expected type
	# Use run_with_timeout helper for consistency: file_exists_and_readable should prevent hangs,
	# but this adds extra protection for edge cases (race conditions, test suite timing issues, etc.)
	# Standardized timeout pattern: use run_with_timeout() helper instead of explicit timeout checks
	case "$expected_format" in
	integer)
		# Should contain only digits (0-9), possibly with newlines
		local grep_result=1
		# Use grep binary (not grep_non_negative_integer_lines): run_with_timeout execs via timeout(1)
		run_with_timeout "$STATE_FILE_READ_TIMEOUT" grep -qE "${REGEX_NON_NEGATIVE_INTEGER}" "$file" && grep_result=0 || grep_result=1
		if [[ $grep_result -ne 0 ]]; then
			handle_error "WARNING" "SYSTEM" "State file corrupted (expected integer): $file"
			return 1
		fi
		;;
	timestamp)
		# Should contain a single Unix timestamp (digits only)
		local grep_result=1
		local line_count=0
		run_with_timeout "$STATE_FILE_READ_TIMEOUT" grep -qE "${REGEX_NON_NEGATIVE_INTEGER}" "$file" && grep_result=0 || grep_result=1
		line_count=$(run_with_timeout "$STATE_FILE_READ_TIMEOUT" wc -l <"$file" || echo "0")
		if [[ $grep_result -ne 0 ]] || [[ "$line_count" -ne 1 ]]; then
			handle_error "WARNING" "SYSTEM" "State file corrupted (expected single timestamp): $file"
			return 1
		fi
		;;
	timestamp_list)
		# Should contain one or more Unix timestamps (one per line)
		# Empty file is valid (no restarts recorded)
		if [[ -s "$file" ]]; then
			local grep_result=1
			run_with_timeout "$STATE_FILE_READ_TIMEOUT" grep -qE "${REGEX_NON_NEGATIVE_INTEGER}" "$file" && grep_result=0 || grep_result=1
			if [[ $grep_result -ne 0 ]]; then
				handle_error "WARNING" "SYSTEM" "State file corrupted (expected timestamp list): $file"
				return 1
			fi
		fi
		;;
	*)
		handle_error "WARNING" "SYSTEM" "Unknown state file format: $expected_format"
		return 1
		;;
	esac

	return 0
}

# Validate state files matching a pattern
#
# Validates all state files matching a glob pattern in STATE_DIR.
# Automatically recovers corrupted files.
#
# Arguments:
#   $1: Glob pattern to match (e.g., "failure_count_*")
#   $2: Expected format type ("integer", "timestamp", "timestamp_list")
#   $3: Default value for recovery (optional, defaults to "0")
#   $4: Description for error messages (e.g., "Failure counter file")
#
# Returns:
#   0: All matching files are valid (or successfully recovered)
#   1: One or more files are invalid and recovery failed
#
# Side effects:
#   - Logs warnings for corrupted state files
#   - Backs up corrupted files before recovery
#   - Resets corrupted files to safe defaults
#
# Examples:
#   validate_state_files_by_pattern "failure_count_*" "integer" "0" "Failure counter file"
#   validate_state_files_by_pattern "last_bytes_*" "integer" "0" "Byte counter file"
#
# Note:
#   Requires STATE_DIR, validate_state_file, recover_corrupted_state_file, and handle_error
#   Uses a temporary file with timeout wrapper to prevent hangs when find encounters unreadable files
#   Sets an EXIT trap for temp file cleanup and clears it before returning (intentional behavior)
#   The trap ensures cleanup even on error, but is removed before function return to avoid interfering
#   with caller's traps
validate_state_files_by_pattern() {
	local pattern="$1"
	local expected_format="$2"
	local default_value="${3:-0}"
	local description="${4:-State file}"
	local validation_failed=0

	if ! directory_exists "$STATE_DIR"; then
		return 0
	fi

	# Use find to safely enumerate files matching the pattern
	# This avoids glob expansion issues with unreadable files
	# Use -readable to skip unreadable files entirely, preventing hangs when find tries to stat files with 000 permissions
	# This is more efficient and prevents hangs on some filesystems where find can block on unreadable files
	# Add timeout wrapper as additional protection (defensive programming)
	local state_file
	# Use timeout wrapper around find to prevent hangs (5 seconds should be more than enough)
	# Use a temporary file to store find output to avoid process substitution issues with timeout
	# This ensures timeout is properly applied and prevents hangs
	local find_temp_file
	find_temp_file=$(mktemp 2>/dev/null || echo "/tmp/find_output_$$")
	# Set up cleanup trap for temp file and file descriptor
	# This trap ensures cleanup even if function exits early due to error
	# Closes file descriptor 3 if opened, then removes temp file
	# IMPORTANT: Save the old EXIT trap so we can restore it later
	# Using `trap - EXIT` would clear all EXIT traps including the lockfile cleanup trap
	# shellcheck disable=SC2064 # We want variable expansion at trap definition time
	local old_exit_trap
	old_exit_trap=$(trap -p EXIT)
	trap "exec 3<&- 2>/dev/null || true; rm -f \"$find_temp_file\" 2>/dev/null || true" EXIT
	# Use timeout with --kill-after to ensure find is killed if it hangs
	# Use -readable to skip unreadable files entirely (prevents hangs on files with 000 permissions)
	# Redirect output to temp file to avoid process substitution issues
	# Use helper function to standardize timeout command availability check
	run_with_timeout_kill_after 5 1 find "$STATE_DIR" -maxdepth 1 -type f -readable -name "$pattern" -print0 >"$find_temp_file" 2>/dev/null || true
	# Read from temp file using null delimiter
	# Open file descriptor 3 for reading to avoid issues with stdin
	exec 3<"$find_temp_file"
	while IFS= read -r -d '' state_file <&3 || [[ -n "$state_file" ]]; do
		[[ -z "$state_file" ]] && continue
		# File is already known to be readable (from find -readable), but double-check for safety
		if ! file_exists_and_readable "$state_file"; then
			handle_error "WARNING" "SYSTEM" "$description is unreadable (skipping validation): $state_file" 0
			continue
		fi

		if ! validate_state_file "$state_file" "$expected_format"; then
			handle_error "WARNING" "SYSTEM" "$description corrupted, recovering: $state_file" 0
			recover_corrupted_state_file "$state_file" "$default_value" "$expected_format"
			validation_failed=1
		fi
	done
	exec 3<&-
	# Clean up temp file and restore the old EXIT trap
	# Explicit cleanup ensures temp file is removed even if trap wasn't set
	# Restoring the old trap preserves the caller's EXIT trap handlers (e.g., lockfile cleanup)
	rm -f "$find_temp_file" 2>/dev/null || true
	# Restore old EXIT trap (or clear if there wasn't one)
	if [[ -n "$old_exit_trap" ]]; then
		eval "$old_exit_trap"
	else
		trap - EXIT
	fi

	return $validation_failed
}

# Validate all state files
#
# Validates all state files used by the VPN monitor for readability and format.
# Checks restart count file, network partition state file, and per-peer failure counters.
# Automatically recovers corrupted files by backing them up and resetting to defaults.
#
# Returns:
#   0: All state files were already valid (no repair performed)
#   1: One or more state files were invalid and underwent recovery (backup + reset); see logs
#
# Side effects:
#   - Logs warnings for corrupted state files
#   - Backs up corrupted files before recovery
#   - Resets corrupted files to safe defaults
#
# Note:
#   Requires RESTART_COUNT_FILE, LOGS_DIR, STATE_DIR, and log_message
validate_state() {
	local validation_failed=0

	# Validate restart count file (timestamp list)
	if file_exists_and_readable "$RESTART_COUNT_FILE"; then
		if ! validate_state_file "$RESTART_COUNT_FILE" "timestamp_list"; then
			handle_error "WARNING" "SYSTEM" "Restart count file corrupted, recovering: $RESTART_COUNT_FILE" 0
			recover_corrupted_state_file "$RESTART_COUNT_FILE" "" "timestamp_list"
			validation_failed=1
		fi
	fi

	# Cooldown file validation removed - cooldown functionality replaced by MIN_RESTART_INTERVAL_SECONDS

	# Validate network partition state file
	local network_partition_file
	network_partition_file=$(get_network_partition_state_file)
	if [[ -n "$network_partition_file" ]] && file_exists_and_readable "$network_partition_file"; then
		if ! validate_state_file "$network_partition_file" "integer"; then
			handle_error "WARNING" "SYSTEM" "Network partition state file corrupted, recovering: $network_partition_file" 0
			recover_corrupted_state_file "$network_partition_file" "0" "integer"
			validation_failed=1
		fi
	fi

	# Validate per-peer failure counter files (if any exist)
	validate_state_files_by_pattern "failure_count_*" "integer" "0" "Failure counter file" || validation_failed=1

	# Validate per-peer byte counter files (if any exist)
	validate_state_files_by_pattern "last_bytes_*" "integer" "0" "Byte counter file" || validation_failed=1

	return $validation_failed
}
