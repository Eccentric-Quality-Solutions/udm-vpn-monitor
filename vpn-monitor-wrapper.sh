#!/bin/bash
#
# UDM VPN Monitor Wrapper
# Runs vpn-monitor.sh at configurable sub-minute intervals (e.g., every 30 seconds)
# Uses cron to start the wrapper; wrapper runs in a loop with PID file to prevent duplicates
#
# When ENABLE_MONITOR_WRAPPER=1, the installer configures cron to run this script
# instead of vpn-monitor.sh directly. Cron runs every minute; this wrapper handles
# sub-minute execution (e.g., checks at :00 and :30 within each minute).
#
# Designed for UniFi Dream Machine (UDM) running UniFi OS 4.3+
#
# Version: 0.9.1
#

set -euo pipefail

# Get script directory (install dir when deployed)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/logging.sh
source "${SCRIPT_DIR}/lib/logging.sh"
# shellcheck source=lib/config/config_loading.sh
source "${SCRIPT_DIR}/lib/config/config_loading.sh"
# shellcheck source=lib/control/operating_mode.sh
source "${SCRIPT_DIR}/lib/control/operating_mode.sh"
MONITOR_SCRIPT="${SCRIPT_DIR}/vpn-monitor.sh"
CONFIG_FILE="${SCRIPT_DIR}/vpn-monitor.conf"
STATE_DIR="${SCRIPT_DIR}/state"
LOGS_DIR="${SCRIPT_DIR}/logs"
CRON_LOG="${LOGS_DIR}/cron.log"
PIDFILE="${STATE_DIR}/vpn-monitor-wrapper.pid"

# Read MONITOR_INTERVAL from config (default: 20 seconds)
#
# Uses get_config_var_value_from_file for MONITOR_INTERVAL (last assignment wins;
# quoted values and trailing comments supported). Clamps to 10-60 second range.
# Range: 10-60 seconds per ADR-0032
#
# Returns:
#   0: Always succeeds
#
# Output:
#   Prints interval in seconds to stdout
get_monitor_interval() {
	local interval=20
	if [[ -f "$CONFIG_FILE" ]]; then
		local val
		if val=$(get_config_var_value_from_file "$CONFIG_FILE" "MONITOR_INTERVAL" 2>/dev/null); then
			if [[ -n "$val" ]] && is_non_negative_integer "$val"; then
				interval="$val"
				# Clamp to valid range
				[[ $interval -lt 10 ]] && interval=10
				[[ $interval -gt 60 ]] && interval=60
			fi
		fi
	fi
	echo "$interval"
}

# Acquire exclusive lock to prevent concurrent wrapper instances
#
# Uses flock (preferred) or mkdir (fallback) for atomic lock acquisition.
# Eliminates TOCTOU race in the previous is_running/echo PID approach.
#
# Returns:
#   0: Lock acquired (caller holds exclusive lock)
#   1: Another instance holds the lock; caller should exit
#
# Side effects:
#   On success: PIDFILE contains our PID; trap cleans up on exit
#   On failure: returns 1 (caller exits 0 to avoid cron failures)
acquire_wrapper_lock() {
	if command -v flock >/dev/null 2>&1; then
		# Append mode: a plain ">" would erase the running wrapper's PID before flock can refuse
		exec 9>>"$PIDFILE"
		if ! flock -n 9; then
			exec 9>&-
			return 1
		fi
		echo "$$" >"$PIDFILE"
		trap 'exec 9>&-; rm -f "$PIDFILE"; exit 0' EXIT INT TERM
		return 0
	fi

	# Fallback: mkdir is atomic on POSIX (only one process can create)
	local lock_dir="${STATE_DIR}/.wrapper.lock"
	if ! mkdir "$lock_dir" 2>/dev/null; then
		# Lock dir exists - check if holder is still running
		if [[ -f "$PIDFILE" ]]; then
			local pid
			pid=$(cat "$PIDFILE" 2>/dev/null || echo "")
			if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
				return 1
			fi
		fi
		rm -rf "$lock_dir" 2>/dev/null
		if ! mkdir "$lock_dir" 2>/dev/null; then
			return 1
		fi
	fi
	echo "$$" >"$PIDFILE"
	trap 'rm -rf "${STATE_DIR}/.wrapper.lock"; rm -f "$PIDFILE"; exit 0' EXIT INT TERM
	return 0
}

# Main loop: run vpn-monitor.sh, sleep, repeat
#
# Runs vpn-monitor.sh at configured interval. Exits immediately if another
# instance is already running. Does not return (runs until interrupted).
# Monitor stdout/stderr are appended to CRON_LOG. If the monitor exits non-zero,
# a timestamped line is appended to CRON_LOG so failures are not silent.
#
# Returns:
#   Does not return; exits 0 on SIGINT/SIGTERM
run_loop() {
	local interval
	interval=$(get_monitor_interval)

	# Ensure directories exist
	mkdir -p "$STATE_DIR" "$LOGS_DIR"

	# Acquire exclusive lock (atomic; prevents concurrent instances)
	if ! acquire_wrapper_lock; then
		exit 0
	fi

	# Stopped/paused modes skip wrapper execution
	# Subshell: observe-only exports NO_ESCALATE, which must not outlive a mode change in this process.
	# vpn-monitor.sh checks the mode itself.
	if ! (check_operating_mode); then
		exit 0
	fi

	while true; do
		if ! (check_operating_mode); then
			exit 0
		fi
		if [[ -x "$MONITOR_SCRIPT" ]]; then
			local exit_code=0
			"$MONITOR_SCRIPT" >>"$CRON_LOG" 2>&1 || exit_code=$?
			if [[ $exit_code -ne 0 ]]; then
				echo "$(date -Iseconds 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S%z'): vpn-monitor.sh exited with code $exit_code" >>"$CRON_LOG"
			fi
		fi
		sleep "$interval"
	done
}

# When invoked by cron: run in background, exit immediately
# Cron runs: * * * * * /data/vpn-monitor/vpn-monitor-wrapper.sh &
# The & backgrounds us; we run the loop in foreground (of our process)
if [[ "${1:-}" == "--help" ]] || [[ "${1:-}" == "-h" ]]; then
	cat <<EOF
Usage: $0 [&]

UDM VPN Monitor Wrapper - runs vpn-monitor.sh at sub-minute intervals.

When ENABLE_MONITOR_WRAPPER=1, cron runs this script every minute with &
to ensure the wrapper stays running. The wrapper runs vpn-monitor.sh
every MONITOR_INTERVAL seconds (default: 20, range: 10-60).

Configuration (in vpn-monitor.conf):
  ENABLE_MONITOR_WRAPPER=1   Use wrapper instead of direct cron (set by installer)
  MONITOR_INTERVAL=20        Seconds between checks (default: 20)

EOF
	exit 0
fi

run_loop
