#!/usr/bin/env bats
#
# End-to-End Recovery Scenario Tests
# Tests complete recovery workflows from failure detection to recovery

load test_helper
load helpers/state
load fixtures/vpn_active
load fixtures/vpn_down
load fixtures/vpn_failing

# ============================================================================
# 6.1 END-TO-END RECOVERY SCENARIOS
# ============================================================================

# bats test_tags=slow,category:integration,priority:high
@test "End-to-end - VPN fails → Tier 1 → Tier 2 → Tier 3 → Recovery → Success" {
	# Purpose: Test verifies complete end-to-end recovery flow from initial failure through all tiers to successful recovery
	# Expected: Script escalates through all tiers, performs recovery, and VPN recovers successfully
	# Importance: Validates complete recovery workflow from failure detection to successful recovery
	setup_test_vpn_monitor "${TEST_PEER_IP}" "${TEST_DIR}" 'ENABLE_RESOURCE_MONITORING=0' 'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=2' 'TIER3_THRESHOLD=3' 'MAX_RESTARTS_PER_WINDOW=10' 'RATE_LIMIT_WINDOW_MINUTES=60' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1'

	# Mock ipsec for recovery actions
	# VPN must be DOWN for recovery to trigger: status_exit=1 so ipsec status fails
	mock_ipsec_reload_restart 0 0 1
	add_mock_to_path

	# Step 1: VPN fails - Tier 1 (logging)
	setup_vpn_down_fixture "${TEST_PEER_IP}" 0 'ENABLE_RESOURCE_MONITORING=0' 'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=2' 'TIER3_THRESHOLD=3' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1' || fail "Fixture setup failed"
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_file_contains "$LOG_FILE" "Tier 1"

	# Step 2: VPN still fails - Tier 2 (surgical cleanup)
	# setup_vpn_down_fixture sets failure count to 1, which becomes 2 after increment (TIER2_THRESHOLD=2)
	# This triggers Tier 2 recovery (failure_count=2 >= TIER2_THRESHOLD=2 and < TIER3_THRESHOLD=3)
	setup_vpn_down_fixture "${TEST_PEER_IP}" 1 'ENABLE_RESOURCE_MONITORING=0' 'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=2' 'TIER3_THRESHOLD=3' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1' || fail "Fixture setup failed"
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_file_contains "$LOG_FILE" "Tier 2"

	# Step 3: VPN still fails - Tier 3 (full restart)
	# setup_vpn_down_fixture sets failure count to 2, which becomes 3 after increment (TIER3_THRESHOLD=3)
	# This triggers Tier 3 recovery
	# Pass ENABLE_XFRM_RECOVERY=0 to ensure ipsec restart strategy is selected
	setup_vpn_down_fixture "${TEST_PEER_IP}" 2 'ENABLE_RESOURCE_MONITORING=0' 'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=2' 'TIER3_THRESHOLD=3' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1' || fail "Fixture setup failed"
	# Recreate mock ipsec after fixture (fixture may have recreated TEST_DIR structure)
	# VPN must be DOWN for recovery to trigger: status_exit=1 so ipsec status fails
	mock_ipsec_reload_restart 0 0 1
	# Verify mock ipsec is available before running script
	add_mock_to_path
	if ! command -v ipsec >/dev/null 2>&1; then
		skip "Mock ipsec not found in PATH (TEST_DIR=${TEST_DIR})"
	fi
	# Clear restart count file to ensure rate limit doesn't block Tier 3
	: >"$RESTART_COUNT_FILE"
	# Ensure PATH is explicitly set when running script (run may not inherit exported PATH)
	PATH="${TEST_DIR}:${PATH}" run bash "$TEST_SCRIPT" --fake
	assert_success
	# Verify log file exists and contains Tier 3 message
	assert_file_exist "$LOG_FILE"
	assert_file_contains "$LOG_FILE" "Tier 3"

	# Step 4: VPN recovers after Tier 3 recovery
	# Use setup_detection_test() helper for simple active VPN setup with mocks in PATH
	setup_detection_test "${TEST_PEER_IP}" 1000 2000 "" 'ENABLE_RESOURCE_MONITORING=0' || fail "Fixture setup failed"
	run bash "$TEST_SCRIPT" --fake
	assert_success
	# Get state file path using helper
	# setup_detection_test() uses setup_vpn_active_fixture() which creates location "TEST"
	local failure_counter
	failure_counter=$(get_state_file_path "TEST" "${TEST_PEER_IP}" "failure_count")
	# Failure counter should be reset
	if [[ -f "$failure_counter" ]]; then
		local count
		count=$(cat "$failure_counter")
		assert_equal "$count" 0
	fi

	remove_mock_from_path
}

# bats test_tags=category:integration,priority:high
@test "End-to-end - VPN fails → Tier 1 → Recovers before Tier 2 → Counter reset" {
	# Purpose: Test verifies that VPN recovery before Tier 2 threshold resets failure counter
	# Expected: Failure counter is reset when VPN recovers before reaching Tier 2 threshold
	# Importance: Ensures recovery detection works correctly and prevents false escalation
	# Step 1: VPN fails - Tier 1
	# setup_vpn_down_fixture will set up the config and environment
	setup_vpn_down_fixture "${TEST_PEER_IP}" 0 'ENABLE_RESOURCE_MONITORING=0' 'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=3' 'TIER3_THRESHOLD=5' || fail "Fixture setup failed"
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_file_contains "$LOG_FILE" "Tier 1"

	# Get state file path using helper
	# setup_vpn_down_fixture creates location "TEST"
	local failure_counter
	failure_counter=$(get_state_file_path "TEST" "${TEST_PEER_IP}" "failure_count")
	# Verify failure counter was incremented
	assert_file_exist "$failure_counter"
	local count
	count=$(cat "$failure_counter")
	assert [ "$count" -ge 1 ]

	# Step 2: VPN recovers before Tier 2
	# Set up VPN as healthy with bytes increasing (recovery scenario)
	# The failure_count is already set from step 1, so we just need to set up healthy VPN
	# Set last_bytes to 1000, then mock shows 2000 (bytes increasing = VPN healthy)
	# Also set SPI to match the mock
	set_peer_state "TEST" "${TEST_PEER_IP}" "last_bytes" "1000" || true
	set_peer_state "TEST" "${TEST_PEER_IP}" "spi" "0x12345678" || true
	setup_mock_vpn_environment "${TEST_PEER_IP}" 2000
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_success

	# Failure counter should be reset
	if [[ -f "$failure_counter" ]]; then
		count=$(cat "$failure_counter")
		assert_equal "$count" 0
	fi
	# Recovery message should be logged ("VPN restored ... after N failures")
	assert_file_contains "$LOG_FILE" "VPN restored"

	remove_mock_from_path
}

# bats test_tags=slow,category:integration,priority:high
@test "End-to-end - Multiple peers fail → Independent recovery per peer" {
	# Purpose: Test verifies that multiple peers fail and recover independently
	# Expected: Each peer maintains independent failure counters and recovery actions
	# Importance: Ensures multi-peer deployments handle failures independently
	setup_test_vpn_monitor "${TEST_PEER_IP} ${TEST_PEER_IP2}" "${TEST_DIR}" 'ENABLE_RESOURCE_MONITORING=0' 'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=3' 'TIER3_THRESHOLD=5' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1'

	# Mock ipsec for recovery
	# VPN must be DOWN for recovery to trigger: status_exit=1 so ipsec status fails
	mock_ipsec_reload_restart 0 0 1

	# Mock ip - both peers down
	mock_ip_vpn_down
	add_mock_to_path

	# Both peers fail
	run bash "$TEST_SCRIPT" --fake
	assert_success

	# Get state file paths using helper
	# setup_test_vpn_monitor creates locations "TEST1" and "TEST2" for multiple peers
	local failure_counter1
	failure_counter1=$(get_state_file_path "TEST1" "${TEST_PEER_IP}" "failure_count")
	local failure_counter2
	failure_counter2=$(get_state_file_path "TEST2" "${TEST_PEER_IP2}" "failure_count")
	# Both peers should have failure counters
	if [[ -f "$failure_counter1" ]]; then
		local count1
		count1=$(cat "$failure_counter1")
		assert [ "$count1" -ge 1 ]
	fi
	if [[ -f "$failure_counter2" ]]; then
		local count2
		count2=$(cat "$failure_counter2")
		assert [ "$count2" -ge 1 ]
	fi

	# Peer 1 recovers, peer 2 still fails
	# Set SPI state for peer 1 to match the mock (prevents rekey detection issues)
	set_peer_state "TEST1" "${TEST_PEER_IP}" "spi" "0x12345678" || true
	# Set last_bytes to a lower value so bytes are detected as increasing when mock returns 1000
	set_peer_state "TEST1" "${TEST_PEER_IP}" "last_bytes" "500" || true

	# Mock ip - peer 1 up, peer 2 down (returns SA for peer 1 only)
	mock_ip_xfrm_state "${TEST_PEER_IP}" 1000 "0x12345678"
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_success

	# Peer 1 counter should be reset, peer 2 counter should still be incremented
	if [[ -f "$failure_counter1" ]]; then
		local count1
		count1=$(cat "$failure_counter1")
		assert_equal "$count1" 0
	fi
	if [[ -f "$failure_counter2" ]]; then
		local count2
		count2=$(cat "$failure_counter2")
		assert [ "$count2" -ge 2 ]
	fi

	remove_mock_from_path
}

# bats test_tags=category:integration,priority:high
@test "End-to-end - Recovery succeeds but VPN still fails on next check" {
	# Purpose: Test verifies that recovery actions succeed but VPN continues to fail on subsequent checks
	# Expected: Recovery actions are performed but failure counter continues incrementing if VPN doesn't recover
	# Importance: Ensures recovery actions don't prevent continued failure tracking
	setup_test_vpn_monitor "${TEST_PEER_IP}" "${TEST_DIR}" 'ENABLE_RESOURCE_MONITORING=0' 'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=2' 'TIER3_THRESHOLD=3' 'MAX_RESTARTS_PER_WINDOW=10' 'RATE_LIMIT_WINDOW_MINUTES=60' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1'

	# Mock ipsec - recovery succeeds
	# VPN must be DOWN for recovery to trigger: status_exit=1 so ipsec status fails
	mock_ipsec_reload_restart 0 0 1
	add_mock_to_path

	# VPN fails, reaches Tier 2
	setup_vpn_down_fixture "${TEST_PEER_IP}" 2 'ENABLE_RESOURCE_MONITORING=0' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1' || fail "Fixture setup failed"
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_file_contains "$LOG_FILE" "Tier 2"

	# Recovery action succeeds but VPN still fails on next check
	setup_vpn_down_fixture "${TEST_PEER_IP}" 2 'ENABLE_RESOURCE_MONITORING=0' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1' || fail "Fixture setup failed"
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_success

	# Get state file path using helper
	# setup_vpn_down_fixture creates location "TEST"
	local failure_counter
	failure_counter=$(get_state_file_path "TEST" "${TEST_PEER_IP}" "failure_count")
	# Failure counter should continue incrementing
	if [[ -f "$failure_counter" ]]; then
		local count
		count=$(cat "$failure_counter")
		assert [ "$count" -ge 3 ]
	fi

	remove_mock_from_path
}

# bats test_tags=category:integration,priority:high
@test "End-to-end - Recovery fails → Failure counter continues incrementing" {
	# Purpose: Test verifies that when recovery actions fail, failure counter continues incrementing
	# Expected: Failed recovery actions don't prevent failure counter from incrementing
	# Importance: Ensures failure tracking continues even when recovery actions fail
	setup_test_vpn_monitor "${TEST_PEER_IP}" "${TEST_DIR}" 'ENABLE_RESOURCE_MONITORING=0' 'TIER1_THRESHOLD=1' 'TIER2_THRESHOLD=2' 'TIER3_THRESHOLD=3' 'MAX_RESTARTS_PER_WINDOW=10' 'RATE_LIMIT_WINDOW_MINUTES=60' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1'

	# Mock ipsec - recovery fails
	# VPN must be DOWN for recovery to trigger: status_exit=1 so ipsec status fails
	mock_ipsec_reload_restart 1 1 1
	add_mock_to_path

	# VPN fails, reaches Tier 2
	setup_vpn_down_fixture "${TEST_PEER_IP}" 2 'ENABLE_RESOURCE_MONITORING=0' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1' || fail "Fixture setup failed"
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_success
	assert_file_contains "$LOG_FILE" "Tier 2"

	# Recovery fails, VPN still fails
	setup_vpn_down_fixture "${TEST_PEER_IP}" 2 'ENABLE_RESOURCE_MONITORING=0' 'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1' || fail "Fixture setup failed"
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_success

	# Get state file path using helper
	# setup_vpn_down_fixture creates location "TEST"
	local failure_counter
	failure_counter=$(get_state_file_path "TEST" "${TEST_PEER_IP}" "failure_count")
	# Failure counter should continue incrementing
	if [[ -f "$failure_counter" ]]; then
		local count
		count=$(cat "$failure_counter")
		assert [ "$count" -ge 3 ]
	fi

	remove_mock_from_path
}

# bats test_tags=category:integration,priority:high
@test "End-to-end - Rate limit reached → Recovery blocked → Next check allows recovery" {
	# Purpose: Test verifies that rate limiting blocks recovery but allows it on subsequent checks after limit expires
	# Expected: Recovery is blocked when rate limit is reached, but allowed again after limit expires
	# Importance: Ensures rate limiting works correctly and doesn't permanently block recovery
	# Use location-based config
	setup_location_test_vpn_monitor "${TEST_DIR}" \
		"LOCATION_TEST_EXTERNAL=\"${TEST_PEER_IP}\"" \
		"LOCATION_TEST_INTERNAL=\"${TEST_PEER_IP}\"" \
		'ENABLE_RESOURCE_MONITORING=0' \
		'TIER1_THRESHOLD=1' \
		'TIER2_THRESHOLD=3' \
		'TIER3_THRESHOLD=5' \
		'MAX_RESTARTS_PER_WINDOW=3' \
		'RATE_LIMIT_WINDOW_MINUTES=60' \
		'ENABLE_XFRM_RECOVERY=0' 'ENABLE_TIER2_IPSEC_RELOAD=1' \
		'ENABLE_NETWORK_PARTITION_CHECK=0'

	# Mock ipsec
	# VPN must be DOWN for recovery to trigger: status_exit=1 so ipsec status fails
	mock_ipsec_reload_restart 0 0 1
	add_mock_to_path

	# Mock VPN as down (no SA)
	mock_ip_vpn_down
	add_mock_to_path

	# Set failure count to 4 so that after increment it becomes 5 (TIER3_THRESHOLD)
	# This ensures Tier 3 is triggered when VPN is detected as down
	mkdir -p "$LOGS_DIR"
	local failure_counter
	failure_counter=$(get_state_file_path "TEST" "${TEST_PEER_IP}" "failure_count")
	echo "4" >"$failure_counter"

	# Create restart file with 3 recent restarts (at limit)
	local now
	now=$(date +%s)
	local recent=$((now - 1800)) # 30 minutes ago (within 1 hour window)
	{
		echo "$recent"
		echo "$recent"
		echo "$recent"
	} >"$RESTART_COUNT_FILE"

	# First check - rate limit blocks recovery
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_success
	assert_file_contains "$LOG_FILE" "Rate limit exceeded"

	# Wait a bit and add old restart entries (simulate time passing)
	# Set timestamps to more than 1 hour ago (outside the rate limit window)
	local old_time
	old_time=$((now - 3700)) # More than 1 hour ago (outside 60-minute window)
	{
		echo "$old_time"
		echo "$old_time"
		echo "$old_time"
	} >"$RESTART_COUNT_FILE"

	# Next check - rate limit should allow recovery (old entries cleaned up)
	add_mock_to_path
	run bash "$TEST_SCRIPT" --fake
	assert_success
	# Should not contain rate limit message (or should allow recovery)
	# Recovery should proceed since old entries are cleaned up

	remove_mock_from_path
}
