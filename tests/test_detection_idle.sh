#!/usr/bin/env bats
#
# Tests for Idle Tunnel Detection
# Tests critical paths and error handling scenarios

load test_helper
load helpers/assertions
load fixtures/vpn_active
load fixtures/vpn_down
load fixtures/vpn_failing
load fixtures/vpn_idle

# Path to the VPN monitor script
VPN_MONITOR_SCRIPT="${BATS_TEST_DIRNAME}/../vpn-monitor.sh"

# ============================================================================
# 2.4 IDLE TUNNEL DETECTION
# ============================================================================

# bats test_tags=category:high-risk,priority:medium
@test "Idle tunnel detected - Bytes not increasing but ping succeeds" {
	# Purpose: Test verifies that idle tunnel detection works when bytes are not increasing but ping succeeds
	# Expected: Tunnel is marked as idle but healthy, idle state stored in state file
	# Importance: Prevents false failure detection for tunnels that are healthy but not passing traffic
	setup_vpn_idle_fixture "${TEST_PEER_IP}" 1000 "${TEST_PEER_IP2}" || fail "Fixture setup failed"

	run bash "$TEST_SCRIPT" --fake

	# Should detect idle tunnel (ping succeeds)
	assert_success
	assert_file_exist "$LOG_FILE"
	assert_log_contains_any "$LOG_FILE" "idle but healthy" "ping check passed"

	# Idle state should be stored (use get_peer_state_file_path to get correct path)
	local idle_file
	idle_file=$(get_peer_state_file_path "TEST" "${TEST_PEER_IP}" "idle_detected" 2>/dev/null || echo "${STATE_DIR}/idle_detected_TEST_192_168_1_1")
	assert_file_exist "$idle_file"
	local idle_state
	idle_state=$(cat "$idle_file" 2>/dev/null || echo "")
	[[ "$idle_state" == "1" ]]

	remove_mock_from_path
}

# bats test_tags=category:high-risk,priority:medium
@test "Idle tunnel detected - Idle state stored in state file" {
	# Purpose: Test verifies that idle tunnel state is stored in state file
	# Expected: idle_detected file is created with value "1" when idle tunnel is detected
	# Importance: Idle state tracking allows monitoring idle tunnels over time
	setup_vpn_idle_fixture "${TEST_PEER_IP}" 1000 "${TEST_PEER_IP2}" || fail "Fixture setup failed"

	source_function "get_peer_state_file_path"

	run bash "$TEST_SCRIPT" --fake

	# Idle state file should exist and contain "1"
	# Use location name "TEST" as created by setup_location_vpn_monitor
	local idle_file
	idle_file=$(get_peer_state_file_path "TEST" "${TEST_PEER_IP}" "idle_detected")
	assert_file_exist "$idle_file"
	local idle_state
	idle_state=$(cat "$idle_file" 2>/dev/null || echo "")
	[[ "$idle_state" == "1" ]]

	remove_mock_from_path
}

# bats test_tags=category:high-risk,priority:medium
@test "Idle tunnel - Keepalive suggestion logged when keepalive disabled" {
	# Purpose: Test verifies that keepalive suggestion is logged when idle tunnel detected and keepalive disabled
	# Expected: Log message suggests enabling ENABLE_KEEPALIVE=1 when idle tunnel detected
	# Importance: Helps users prevent idle tunnel timeouts
	setup_test_vpn_monitor "${TEST_PEER_IP}" "${TEST_DIR}" 'ENABLE_PING_CHECK=1' 'ENABLE_KEEPALIVE=0'

	source_function "get_peer_state_file_path"

	# Set initial byte counter (bytes not increasing)
	# Use location name "TEST1" as created by setup_test_vpn_monitor (LOCATION_NYC_INTERNAL doesn't create a location without EXTERNAL)
	local last_bytes_file
	last_bytes_file=$(get_peer_state_file_path "TEST1" "${TEST_PEER_IP}" "last_bytes")
	echo "1000" >"$last_bytes_file"

	# Mock ip command - SA exists, bytes static
	mock_ip_xfrm_state "${TEST_PEER_IP}" 1000 >/dev/null

	# Mock ping - succeeds
	mock_ping_success >/dev/null
	add_mock_to_path

	run bash "$TEST_SCRIPT" --fake

	# Should log keepalive suggestion
	assert_success
	assert_file_exist "$LOG_FILE"
	assert_log_contains_any "$LOG_FILE" "ENABLE_KEEPALIVE" "keepalive"

	remove_mock_from_path
}

# bats test_tags=category:high-risk,priority:medium
@test "Idle tunnel - Keepalive daemon check when keepalive enabled" {
	# Purpose: Test verifies that keepalive daemon status is checked when keepalive is enabled
	# Expected: Log message checks if keepalive daemon is running when idle tunnel detected
	# Importance: Helps users ensure keepalive daemon is running when enabled
	setup_test_vpn_monitor "${TEST_PEER_IP}" "${TEST_DIR}" 'ENABLE_PING_CHECK=1' 'ENABLE_KEEPALIVE=1'

	source_function "get_peer_state_file_path"

	# Set initial byte counter (bytes not increasing)
	# Use location name "TEST1" as created by setup_test_vpn_monitor (LOCATION_NYC_INTERNAL doesn't create a location without EXTERNAL)
	local last_bytes_file
	last_bytes_file=$(get_peer_state_file_path "TEST1" "${TEST_PEER_IP}" "last_bytes")
	echo "1000" >"$last_bytes_file"

	# Mock ip command - SA exists, bytes static
	mock_ip_xfrm_state "${TEST_PEER_IP}" 1000 >/dev/null

	# Mock ping - succeeds
	mock_ping_success >/dev/null
	add_mock_to_path

	# Don't create keepalive pidfile (daemon not running)
	run bash "$TEST_SCRIPT" --fake

	# Should check keepalive daemon status
	assert_success
	assert_file_exist "$LOG_FILE"
	# Should log message about keepalive daemon (may suggest starting it)
	assert_log_contains_any "$LOG_FILE" "keepalive" "daemon"

	remove_mock_from_path
}

# bats test_tags=slow,category:high-risk,priority:medium
@test "Idle tunnel - Traffic resumes, idle state cleared" {
	# Purpose: Test verifies that idle state is cleared when traffic resumes
	# Expected: idle_detected file is deleted or cleared when bytes start increasing again
	# Importance: Ensures idle state doesn't persist after traffic resumes
	setup_location_vpn_monitor "${TEST_PEER_IP}" "${TEST_DIR}" 'ENABLE_PING_CHECK=1' "LOCATION_TEST_INTERNAL=\"${TEST_PEER_IP2}\""

	source_function "get_peer_state_file_path"

	# Set initial byte counter and idle state
	# setup_location_vpn_monitor creates location "TEST" from LOCATION_TEST_EXTERNAL
	local last_bytes_file
	last_bytes_file=$(get_peer_state_file_path "TEST" "${TEST_PEER_IP}" "last_bytes")
	echo "1000" >"$last_bytes_file"
	local idle_file
	idle_file=$(get_peer_state_file_path "TEST" "${TEST_PEER_IP}" "idle_detected")
	echo "1" >"$idle_file"

	# Mock ip command - SA exists, bytes increasing (traffic resumed)
	mock_ip_xfrm_state "${TEST_PEER_IP}" 2000 >/dev/null

	# Mock ping - succeeds (required when ENABLE_PING_CHECK=1)
	mock_ping_success >/dev/null
	add_mock_to_path

	run bash "$TEST_SCRIPT" --fake

	# Should clear idle state (traffic is flowing)
	assert_success
	assert_file_exist "$LOG_FILE"
	assert_log_contains_any "$LOG_FILE" "traffic flowing" "VPN OK"

	# Idle state file should be deleted or cleared
	if [[ -f "$idle_file" ]]; then
		local idle_state
		idle_state=$(cat "$idle_file" 2>/dev/null || echo "")
		[[ "$idle_state" != "1" ]]
	fi

	remove_mock_from_path
}

# bats test_tags=category:high-risk,priority:medium
@test "Idle tunnel - Ping check disabled, idle not detected" {
	# Purpose: Test verifies that idle tunnel is not detected when ping check is disabled
	# Expected: Tunnel is marked as suspect, but not failed, when bytes not increasing and ping disabled
	# Importance: Ping check is required for idle tunnel detection
	setup_location_vpn_monitor "${TEST_PEER_IP}" "${TEST_DIR}" 'ENABLE_PING_CHECK=0' 'LOCATION_TEST_INTERNAL="10.0.0.1"'

	source_function "get_peer_state_file_path"

	# Set initial byte counter (bytes not increasing)
	# setup_location_vpn_monitor creates location "TEST" from LOCATION_TEST_EXTERNAL
	local last_bytes_file
	last_bytes_file=$(get_peer_state_file_path "TEST" "${TEST_PEER_IP}" "last_bytes")
	echo "1000" >"$last_bytes_file"

	# Mock ip command - SA exists, bytes static
	mock_ip_xfrm_state "${TEST_PEER_IP}" 1000 >/dev/null
	add_mock_to_path

	run bash "$TEST_SCRIPT" --fake

	# Should not detect idle tunnel (ping disabled)
	assert_success
	assert_file_exist "$LOG_FILE"
	assert_log_contains "$LOG_FILE" "bytes not increasing"
	assert_log_contains "$LOG_FILE" "not counted as a failure"
	assert_log_not_contains "$LOG_FILE" "VPN check failed"

	# Idle state should not be set
	# setup_location_vpn_monitor creates location "TEST" from LOCATION_TEST_EXTERNAL
	local idle_file
	idle_file=$(get_peer_state_file_path "TEST" "${TEST_PEER_IP}" "idle_detected")
	if [[ -f "$idle_file" ]]; then
		fail "Idle state should not be set when ping check is disabled"
	fi

	remove_mock_from_path
}

# bats test_tags=category:high-risk,priority:critical
@test "Idle tunnel - No internal IP, unchanged bytes never lead to recovery" {
	# Purpose: Test verifies that a tunnel without traffic is left alone when no internal IP can be pinged
	# Expected: Failure count stays 0 over as many runs as Tier 3 needs, and nothing is deleted or restarted
	# Importance: Otherwise a quiet minute cuts a healthy tunnel, and then all tunnels
	# The helper adds an internal IP by default, so clear it
	setup_location_vpn_monitor "${TEST_PEER_IP}" "${TEST_DIR}" 'ENABLE_PING_CHECK=1' 'LOCATION_TEST_INTERNAL=""' \
		'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=2' 'TIER3_THRESHOLD=3' 'ENABLE_NETWORK_PARTITION_CHECK=0'
	source_function "get_peer_state"
	mock_ping_failure >/dev/null
	add_mock_to_path

	# Traffic before (1000), and a new tunnel that never had any (0)
	local bytes
	for bytes in 1000 0; do
		set_peer_state "TEST" "${TEST_PEER_IP}" "last_bytes" "$bytes"
		mock_ip_xfrm_state "${TEST_PEER_IP}" "$bytes" >/dev/null
		local i
		for i in 1 2 3; do
			run bash "$TEST_SCRIPT" --fake
			assert_success
		done
		assert_equal "$(get_peer_state "TEST" "${TEST_PEER_IP}" "failure_count" "0")" "0"
	done
	assert_log_contains "$LOG_FILE" "not counted as a failure"
	assert_log_not_contains "$LOG_FILE" "Would attempt"

	remove_mock_from_path
}
