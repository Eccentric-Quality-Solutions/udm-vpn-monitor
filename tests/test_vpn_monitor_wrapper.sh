#!/usr/bin/env bats
#
# Tests for vpn-monitor-wrapper.sh — runtime behavior (cron invokes wrapper → monitor runs).

load test_helper
load helpers/state

WRAPPER_SCRIPT="${BATS_TEST_DIRNAME}/../vpn-monitor-wrapper.sh"

# bats test_tags=category:integration,priority:high
@test "vpn-monitor-wrapper.sh runs vpn-monitor.sh and records invocations" {
	# Purpose: Cron installs the wrapper; this verifies the wrapper actually executes the monitor script.
	# Expected: At least one invocation of vpn-monitor.sh within a short window (MONITOR_INTERVAL=10).
	# Importance: Install tests only assert crontab text; this covers the runtime path (lock, loop, exec).
	local inst="${TEST_DIR}/install"
	mkdir -p "${inst}/state" "${inst}/logs"

	# Minimal config: interval only (get_monitor_interval reads MONITOR_INTERVAL)
	cat >"${inst}/vpn-monitor.conf" <<'EOF'
MONITOR_INTERVAL="10"  # fast interval for test
EOF

	cp -r "${BATS_TEST_DIRNAME}/../lib" "${inst}/lib"
	cp "$WRAPPER_SCRIPT" "${inst}/vpn-monitor-wrapper.sh"
	chmod +x "${inst}/vpn-monitor-wrapper.sh"

	local inv_file="${TEST_DIR}/monitor_invocations"
	rm -f "$inv_file"
	cat >"${inst}/vpn-monitor.sh" <<EOF
#!/bin/bash
echo "\$(date +%s)" >>"${inv_file}"
exit 0
EOF
	chmod +x "${inst}/vpn-monitor.sh"

	# Run wrapper in background; it loops until killed.
	# `exec` replaces the subshell with the wrapper so $! is the wrapper PID
	# (not a subshell parent that, when killed, leaves the wrapper orphaned
	# holding bats's stdout pipe and hanging the test).
	# Output redirected to a file so the wrapper does not inherit bats's stdout/stderr.
	local wrapper_log="${TEST_DIR}/wrapper.log"
	(cd "$inst" && exec bash ./vpn-monitor-wrapper.sh) >"$wrapper_log" 2>&1 &
	local wpid=$!

	# Poll for first invocation instead of fixed sleep
	local waited=0
	while [[ $waited -lt 50 ]] && [[ ! -s "$inv_file" ]]; do
		sleep 0.1
		waited=$((waited + 1))
	done

	if ! kill -0 "$wpid" 2>/dev/null; then
		echo "wrapper process exited unexpectedly; log:" >&2
		cat "$wrapper_log" >&2 || true
		return 1
	fi

	local n
	n=$(wc -l <"$inv_file" 2>/dev/null | tr -d ' ' || echo 0)
	kill -TERM "$wpid" 2>/dev/null || true
	wait "$wpid" 2>/dev/null || true

	assert [ "${n:-0}" -ge 1 ]
}

# bats test_tags=category:integration,priority:critical
@test "vpn-monitor-wrapper.sh stops suppressing recovery when observe-only changes to running" {
	# Purpose: The wrapper outlives a mode change, so observe-only must not stick to the monitors it starts
	# Expected: NO_ESCALATE is not in the monitor's environment, neither before nor after the change
	#           (the monitor reads the mode itself)
	# Importance: Otherwise "vpn-monitor-control.sh start" reports running but recovery never happens
	local inst="${TEST_DIR}/wrapper-mode-change"
	mkdir -p "${inst}/state" "${inst}/logs" "${inst}/bin"
	echo "MONITOR_INTERVAL=10" >"${inst}/vpn-monitor.conf"
	setup_operating_mode_fixture "observe-only" "0" "" "test" "${inst}/state"
	cp "$WRAPPER_SCRIPT" "${inst}/vpn-monitor-wrapper.sh"
	cp -r "${BATS_TEST_DIRNAME}/../lib" "${inst}/lib"

	# The monitor records its environment; its first run also switches the mode to running.
	# The third run ends the wrapper.
	local env_file="${TEST_DIR}/monitor_env"
	cat >"${inst}/vpn-monitor.sh" <<EOF
#!/bin/bash
echo "NO_ESCALATE=\${NO_ESCALATE:-unset}" >>"${env_file}"
sed -i 's/observe-only/running/' "${inst}/state/operating_mode"
[[ \$(wc -l <"${env_file}") -lt 3 ]] || kill -TERM "\$PPID"
EOF
	printf '#!/bin/bash\nexec /bin/sleep 0.05\n' >"${inst}/bin/sleep"
	chmod +x "${inst}/vpn-monitor.sh" "${inst}/bin/sleep"

	PATH="${inst}/bin:${PATH}" run timeout 20 env -u NO_ESCALATE bash "${inst}/vpn-monitor-wrapper.sh"
	assert_success

	run cat "$env_file"
	assert_line --index 2 "NO_ESCALATE=unset"
	refute_output --partial "NO_ESCALATE=1"
}

# bats test_tags=category:unit
@test "vpn-monitor-wrapper.sh exits without running monitor when paused" {
	local inst="${TEST_DIR}/wrapper-pause"
	mkdir -p "${inst}/state" "${inst}/logs"
	echo "MONITOR_INTERVAL=10" >"${inst}/vpn-monitor.conf"

	local future
	future=$(($(date +%s) + 3600))
	setup_operating_mode_fixture "paused" "$future" "" "test" "${inst}/state"

	cp "$WRAPPER_SCRIPT" "${inst}/vpn-monitor-wrapper.sh"
	chmod +x "${inst}/vpn-monitor-wrapper.sh"
	cp -r "${BATS_TEST_DIRNAME}/../lib" "${inst}/lib"

	local inv_file="${TEST_DIR}/monitor_invocations_paused"
	rm -f "$inv_file"
	cat >"${inst}/vpn-monitor.sh" <<EOF
#!/bin/bash
echo "ran" >>"${inv_file}"
exit 0
EOF
	chmod +x "${inst}/vpn-monitor.sh"

	run bash -c "cd '${inst}' && timeout 3 bash ./vpn-monitor-wrapper.sh"
	assert_success
	[[ ! -f "$inv_file" ]]
}

# bats test_tags=category:unit
@test "vpn-monitor-wrapper.sh get_monitor_interval uses last quoted MONITOR_INTERVAL with comment" {
	local inst="${TEST_DIR}/wrapper-interval-parse"
	mkdir -p "$inst"
	cp -r "${BATS_TEST_DIRNAME}/../lib" "${inst}/lib"
	cp "$WRAPPER_SCRIPT" "${inst}/vpn-monitor-wrapper.sh"
	cat >"${inst}/vpn-monitor.conf" <<'EOF'
MONITOR_INTERVAL=99
MONITOR_INTERVAL="25"  # sub-minute
EOF

	run bash -c '
		cd "'"$inst"'"
		SCRIPT_DIR="$PWD"
		CONFIG_FILE="${SCRIPT_DIR}/vpn-monitor.conf"
		# shellcheck disable=SC1091
		source "${SCRIPT_DIR}/lib/common.sh"
		source "${SCRIPT_DIR}/lib/logging.sh"
		source "${SCRIPT_DIR}/lib/config/config_loading.sh"
		# shellcheck disable=SC1091
		source <(sed -n "/^get_monitor_interval/,/^}/p" "${SCRIPT_DIR}/vpn-monitor-wrapper.sh")
		get_monitor_interval
	'
	assert_success
	assert_output "25"
}

# bats test_tags=category:unit
@test "vpn-monitor-wrapper.sh --help exits 0" {
	run bash "$WRAPPER_SCRIPT" --help
	assert_success
	assert_output --partial "MONITOR_INTERVAL"
}

# bats test_tags=category:integration,priority:high
@test "vpn-monitor-wrapper.sh second start keeps the PID of the running wrapper" {
	# Purpose: Cron starts the wrapper every minute, so most starts find one already running
	# Expected: The second start exits, the PID file still names the first wrapper, and stop ends it
	# Importance: With an empty PID file, stop and uninstall leave the wrapper running
	local inst="${TEST_DIR}/wrapper-second-start"
	mkdir -p "${inst}/state" "${inst}/logs" "${inst}/bin"
	echo "MONITOR_INTERVAL=10" >"${inst}/vpn-monitor.conf"
	cp "$WRAPPER_SCRIPT" "${inst}/vpn-monitor-wrapper.sh"
	cp -r "${BATS_TEST_DIRNAME}/../lib" "${inst}/lib"
	printf '#!/bin/bash\nexit 0\n' >"${inst}/vpn-monitor.sh"
	# Short sleeps let the wrapper react to TERM at once
	printf '#!/bin/bash\nexec /bin/sleep 0.05\n' >"${inst}/bin/sleep"
	chmod +x "${inst}/vpn-monitor.sh" "${inst}/bin/sleep"

	local pidfile="${inst}/state/vpn-monitor-wrapper.pid"
	PATH="${inst}/bin:${PATH}" bash "${inst}/vpn-monitor-wrapper.sh" >"${TEST_DIR}/wrapper.log" 2>&1 3>&- &
	local wpid=$!
	local waited=0
	while [[ $waited -lt 50 ]] && [[ ! -s "$pidfile" ]]; do
		sleep 0.1
		waited=$((waited + 1))
	done

	local second_status=0 pid_after_second stopped=1
	timeout 5 bash "${inst}/vpn-monitor-wrapper.sh" >/dev/null 2>&1 3>&- || second_status=$?
	pid_after_second=$(cat "$pidfile")

	STATE_DIR="${inst}/state" bash -c 'source "$1/lib/common.sh"; source "$1/lib/control/wrapper_control.sh"; stop_monitor_wrapper' _ "$inst"
	if kill -0 "$wpid" 2>/dev/null; then
		stopped=0
		kill -KILL "$wpid"
	fi
	wait "$wpid" 2>/dev/null || true

	assert_equal "$second_status" 0
	assert_equal "$pid_after_second" "$wpid"
	assert_equal "$stopped" 1
}
