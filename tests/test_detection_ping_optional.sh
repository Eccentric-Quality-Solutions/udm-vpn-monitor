#!/usr/bin/env bats
#
# Tests for check_ping_optional() and check_ping_if_enabled() edge cases
# Specifically tests the SA existence check fix to ensure accurate logging
# when vpn_ok=0 but SA actually exists

load test_helper
load helpers/detection
load helpers/assertions

# Source the detection library functions
# shellcheck source=../lib/detection.sh
source "${BATS_TEST_DIRNAME}/../lib/detection.sh"

# Source logging for log_message functions
# shellcheck source=../lib/logging.sh
source "${BATS_TEST_DIRNAME}/../lib/logging.sh"

# Source common functions
# shellcheck source=../lib/common.sh
source "${BATS_TEST_DIRNAME}/../lib/common.sh"

# ============================================================================
# SETUP
# ============================================================================

# ============================================================================
# TESTS FOR check_ping_optional()
# ============================================================================

# bats test_tags=category:unit,category:high-risk,priority:high
@test "check_ping_optional - vpn_ok=0 but SA exists, ping succeeds - logs SA exists message" {
	# Purpose: Test that when vpn_ok=0 but SA actually exists, we log accurate message
	# Expected: Should log "VPN SA exists but ping check..." not "VPN tunnel is down (no SA found)"
	# Importance: Validates fix for contradictory detection messages bug
	setup_ping_optional_test

	local external_peer_ip="203.0.113.1"
	local internal_peer_ip="${TEST_PEER_IP}"
	local location_name="TEST"

	# Mock ip command to return SA exists (for check_ipsec_phase2)
	# Note: execute_xfrm_state_command calls "ip -s xfrm state", so we need to handle the -s flag
	cat >"${TEST_DIR}/ip" <<'EOF'
#!/bin/bash
# Handle "ip -s xfrm state" (with -s flag)
if [[ "$1" == "-s" ]] && [[ "$2" == "xfrm" ]] && [[ "$3" == "state" ]]; then
	# Return SA exists for external_peer_ip
	echo "src 203.0.113.1 dst 203.0.113.1"
	echo "	proto esp spi 0x12345678 reqid 1 mode tunnel"
	exit 0
fi
# Handle "ip xfrm state" (without -s flag, fallback case)
if [[ "$1" == "xfrm" ]] && [[ "$2" == "state" ]]; then
	# Return SA exists for external_peer_ip
	echo "src 203.0.113.1 dst 203.0.113.1"
	echo "	proto esp spi 0x12345678 reqid 1 mode tunnel"
	exit 0
fi
exec /usr/bin/ip "$@"
EOF
	chmod +x "${TEST_DIR}/ip"
	add_mock_to_path

	# Mock ping to succeed
	mock_ping_success >/dev/null
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Mock build_route_message to return empty (not needed for this test)
	# Mock function to simulate route message building
	#
	# Returns:
	#   0: Always succeeds, prints empty string
	build_route_message() {
		echo ""
	}
	export -f build_route_message

	# Call check_ping_optional with vpn_ok=0 but SA exists
	run check_ping_optional 0 "$external_peer_ip" "$internal_peer_ip" "$location_name"

	# Should succeed (always returns 0)
	assert_success

	# Should log success (not "no SA found"). When SA exists and ping succeeds we log "Ping check passed from ... to ..."
	assert_file_contains "$LOG_FILE" "Ping check passed"

	# Should NOT log contradictory "no SA found" message
	run grep -q "VPN tunnel is down (no SA found)" "$LOG_FILE" || true
	assert_failure

	remove_mock_from_path
}

# bats test_tags=category:unit,category:high-risk,priority:high
@test "check_ping_optional - vpn_ok=0 and SA doesn't exist, ping succeeds - logs no SA message" {
	# Purpose: Test that when vpn_ok=0 and SA doesn't exist, we log accurate message
	# Expected: Should log "VPN tunnel is down (no SA found)" when ping succeeds via alternative route
	# Importance: Validates accurate logging when SA truly doesn't exist
	setup_ping_optional_test

	local external_peer_ip="203.0.113.1"
	local internal_peer_ip="${TEST_PEER_IP}"
	local location_name="TEST"

	# Mock ip command to return no SA (for check_ipsec_phase2)
	# Note: execute_xfrm_state_command calls "ip -s xfrm state", so we need to handle the -s flag
	cat >"${TEST_DIR}/ip" <<'EOF'
#!/bin/bash
# Handle "ip -s xfrm state" (with -s flag)
if [[ "$1" == "-s" ]] && [[ "$2" == "xfrm" ]] && [[ "$3" == "state" ]]; then
	# Return empty (no SA)
	exit 0
fi
# Handle "ip xfrm state" (without -s flag, fallback case)
if [[ "$1" == "xfrm" ]] && [[ "$2" == "state" ]]; then
	# Return empty (no SA)
	exit 0
fi
exec /usr/bin/ip "$@"
EOF
	chmod +x "${TEST_DIR}/ip"
	add_mock_to_path

	# Mock ping to succeed (connectivity via alternative route)
	mock_ping_success >/dev/null
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Mock build_route_message
	# Mock function to simulate route message building
	#
	# Returns:
	#   0: Always succeeds, prints route message
	build_route_message() {
		echo " (route: dev vti66)"
	}
	export -f build_route_message

	# Call check_ping_optional with vpn_ok=0 and SA doesn't exist
	run check_ping_optional 0 "$external_peer_ip" "$internal_peer_ip" "$location_name"

	# Should succeed (always returns 0)
	assert_success

	# Should log "no SA found" message
	assert_file_contains "$LOG_FILE" "VPN tunnel is down (no SA found)"
	assert_file_contains "$LOG_FILE" "connectivity exists via alternative route"

	remove_mock_from_path
}

# bats test_tags=category:unit,category:high-risk,priority:high
@test "check_ping_optional - vpn_ok=0 but SA exists, ping fails - logs SA exists but ping failed" {
	# Purpose: Test that when vpn_ok=0 but SA exists and ping fails, we log accurate message
	# Expected: Should log "VPN SA exists but ping check failed" not "no SA found"
	# Importance: Validates fix for routing issue detection
	setup_ping_optional_test

	local external_peer_ip="203.0.113.1"
	local internal_peer_ip="${TEST_PEER_IP}"
	local location_name="TEST"

	# Mock ip command to return SA exists
	# Note: execute_xfrm_state_command calls "ip -s xfrm state", so we need to handle the -s flag
	cat >"${TEST_DIR}/ip" <<'EOF'
#!/bin/bash
# Handle "ip -s xfrm state" (with -s flag)
if [[ "$1" == "-s" ]] && [[ "$2" == "xfrm" ]] && [[ "$3" == "state" ]]; then
	echo "src 203.0.113.1 dst 203.0.113.1"
	echo "	proto esp spi 0x12345678 reqid 1 mode tunnel"
	exit 0
fi
# Handle "ip xfrm state" (without -s flag, fallback case)
if [[ "$1" == "xfrm" ]] && [[ "$2" == "state" ]]; then
	echo "src 203.0.113.1 dst 203.0.113.1"
	echo "	proto esp spi 0x12345678 reqid 1 mode tunnel"
	exit 0
fi
exec /usr/bin/ip "$@"
EOF
	chmod +x "${TEST_DIR}/ip"
	add_mock_to_path

	# Mock ping to fail
	mock_ping "${TEST_PEER_IP}" 0 >/dev/null
	mv "${TEST_DIR}/mock_ping" "${TEST_DIR}/ping" 2>/dev/null || true
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Mock build_route_message
	# Mock function to simulate route message building
	#
	# Returns:
	#   0: Always succeeds, prints empty string
	build_route_message() {
		echo ""
	}
	export -f build_route_message

	# Call check_ping_optional with vpn_ok=0 but SA exists and ping fails
	run check_ping_optional 0 "$external_peer_ip" "$internal_peer_ip" "$location_name"

	# Should succeed (always returns 0)
	assert_success

	# Should log that SA exists but ping failed
	assert_file_contains "$LOG_FILE" "VPN SA exists"
	assert_file_contains "$LOG_FILE" "ping check failed"

	# Should NOT log contradictory "no SA found" message
	run grep -q "VPN tunnel is down (no SA found)" "$LOG_FILE" || true
	assert_failure

	remove_mock_from_path
}

# bats test_tags=category:unit
@test "check_ping_optional - ping check disabled - early return" {
	# Purpose: Test that check_ping_optional returns early when ping check is disabled
	# Expected: No ping checks performed, no SA checks performed
	# Importance: Validates early exit optimization
	setup_ping_optional_test

	export ENABLE_PING_CHECK=0

	local external_peer_ip="203.0.113.1"
	local internal_peer_ip="${TEST_PEER_IP}"
	local location_name="TEST"

	# Call check_ping_optional
	run check_ping_optional 0 "$external_peer_ip" "$internal_peer_ip" "$location_name"

	# Should succeed
	assert_success

	# Should not have any log entries (early return)
	# Log file may not exist if no logging occurred
	if [[ -f "$LOG_FILE" ]]; then
		local line_count
		line_count=$(wc -l <"$LOG_FILE" 2>/dev/null || echo "0")
		assert_equal "$line_count" "0"
	else
		# Log file doesn't exist - that's fine for early return
		# This is expected when ENABLE_PING_CHECK=0
		assert_success
	fi

	remove_mock_from_path
}

# bats test_tags=category:unit,category:high-risk,priority:high
@test "check_ping_optional uses external IP when no internal IPs configured" {
	# Purpose: Test that when a location has no internal IPs, check_ping_optional uses the external IP as ping target.
	# Expected: Ping is invoked with the external peer IP (fallback); log shows "Ping check passed from ... to <external_ip>".
	# Importance: Ensures fallback to external IP is covered when LOCATION_*_INTERNAL is empty (PRAGMATIC_ENGINEER_TEST_REVIEW 3.3).
	setup_ping_optional_test

	local external_peer_ip="203.0.113.1"
	local internal_peer_ip="" # No internal IPs configured - fallback to external
	local location_name="TEST"

	# Mock ping to succeed and record the target IP (ping is called with target as last arg)
	local ping_log="${TEST_DIR}/ping_target.log"
	cat >"${TEST_DIR}/ping" <<EOF
#!/bin/bash
# Record target IP (last argument; ping is typically ... -c N -W N -q [ -I local ] target)
for arg in "\$@"; do
	echo "\$arg" >> "$ping_log"
done
echo "3 packets transmitted, 3 received, 0% packet loss"
exit 0
EOF
	chmod +x "${TEST_DIR}/ping"
	add_mock_to_path

	# Mock ip for check_ipsec_phase2 (SA exists)
	cat >"${TEST_DIR}/ip" <<'EOF'
#!/bin/bash
if [[ "$1" == "-s" ]] && [[ "$2" == "xfrm" ]] && [[ "$3" == "state" ]]; then
	echo "src 203.0.113.1 dst 203.0.113.1"
	echo "	proto esp spi 0x12345678 reqid 1 mode tunnel"
	exit 0
fi
if [[ "$1" == "xfrm" ]] && [[ "$2" == "state" ]]; then
	echo "src 203.0.113.1 dst 203.0.113.1"
	echo "	proto esp spi 0x12345678 reqid 1 mode tunnel"
	exit 0
fi
exec /usr/bin/ip "$@"
EOF
	chmod +x "${TEST_DIR}/ip"
	add_mock_to_path

	rm -f "$ping_log"
	run check_ping_optional 1 "$external_peer_ip" "$internal_peer_ip" "$location_name"

	assert_success
	# Ping target should be the external IP (fallback when internal is empty)
	assert_file_contains "$ping_log" "$external_peer_ip"
	# Log should show ping passed to the external IP
	assert_file_contains "$LOG_FILE" "Ping check passed"
	assert_file_contains "$LOG_FILE" "$external_peer_ip"

	remove_mock_from_path
}

# ============================================================================
# TESTS FOR check_ping_if_enabled()
# ============================================================================

# bats test_tags=category:unit,category:high-risk,priority:high
@test "check_ping_if_enabled - sa_exists=1, ping succeeds - logs Ping check passed" {
	# Purpose: Test that check_ping_if_enabled correctly handles sa_exists=1 with successful ping
	# Expected: Should log "Ping check passed from <local_ip> to <ping_target>"
	# Importance: Validates function works correctly with explicit SA status
	setup_ping_optional_test

	local ping_target="${TEST_PEER_IP}"
	local location_name="TEST"

	# Mock ping to succeed
	mock_ping_success >/dev/null
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Call check_ping_if_enabled with sa_exists=1
	run check_ping_if_enabled 1 "$ping_target" "" "$location_name"

	# Should succeed
	assert_success

	# Should log Ping check passed (single-target success message)
	assert_file_contains "$LOG_FILE" "Ping check passed"
	assert_file_contains "$LOG_FILE" "$ping_target"

	remove_mock_from_path
}

# bats test_tags=category:unit,category:high-risk,priority:high
@test "check_ping_if_enabled - sa_exists=1, ping fails - logs SA exists but ping failed" {
	# Purpose: Test that check_ping_if_enabled correctly handles sa_exists=1 with failed ping
	# Expected: Should log "VPN SA exists but ping check failed"
	# Importance: Validates routing issue detection
	setup_ping_optional_test

	local ping_target="${TEST_PEER_IP}"
	local location_name="TEST"

	# Mock ping to fail
	mock_ping "${TEST_PEER_IP}" 0 >/dev/null
	mv "${TEST_DIR}/mock_ping" "${TEST_DIR}/ping" 2>/dev/null || true
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Call check_ping_if_enabled with sa_exists=1
	run check_ping_if_enabled 1 "$ping_target" "" "$location_name"

	# Should succeed
	assert_success

	# Should log SA exists but ping failed
	assert_file_contains "$LOG_FILE" "VPN SA exists"
	assert_file_contains "$LOG_FILE" "ping check failed"

	remove_mock_from_path
}

# bats test_tags=category:unit,category:high-risk,priority:high
@test "check_ping_if_enabled - sa_exists=0, ping succeeds - logs no SA but alternative route" {
	# Purpose: Test that check_ping_if_enabled correctly handles sa_exists=0 with successful ping
	# Expected: Should log "VPN tunnel is down (no SA found), but connectivity exists via alternative route"
	# Importance: Validates alternative route detection
	setup_ping_optional_test

	local ping_target="${TEST_PEER_IP}"
	local location_name="TEST"

	# Mock ping to succeed
	mock_ping_success >/dev/null
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Mock build_route_message
	# Mock function to simulate route message building
	#
	# Returns:
	#   0: Always succeeds, prints route message
	build_route_message() {
		echo " (route: dev vti66)"
	}
	export -f build_route_message

	# Call check_ping_if_enabled with sa_exists=0
	run check_ping_if_enabled 0 "$ping_target" "" "$location_name"

	# Should succeed
	assert_success

	# Should log no SA but alternative route
	assert_file_contains "$LOG_FILE" "VPN tunnel is down (no SA found)"
	assert_file_contains "$LOG_FILE" "connectivity exists via alternative route"

	remove_mock_from_path
}

# bats test_tags=category:unit
@test "check_ping_if_enabled - sa_exists=0, ping fails - no log (expected behavior)" {
	# Purpose: Test that check_ping_if_enabled doesn't log when SA doesn't exist and ping fails
	# Expected: No log entry (this is expected - no SA and no connectivity)
	# Importance: Validates silent failure case
	setup_ping_optional_test

	local ping_target="${TEST_PEER_IP}"
	local location_name="TEST"

	# Mock ping to fail
	mock_ping "${TEST_PEER_IP}" 0 >/dev/null
	mv "${TEST_DIR}/mock_ping" "${TEST_DIR}/ping" 2>/dev/null || true
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Call check_ping_if_enabled with sa_exists=0
	run check_ping_if_enabled 0 "$ping_target" "" "$location_name"

	# Should succeed
	assert_success

	# Should not have any log entries (no SA and ping failed - expected silent case)
	# When SA doesn't exist and ping fails, no log entry is created
	if [[ -f "$LOG_FILE" ]]; then
		run grep -q "VPN tunnel is down\|VPN SA exists\|ping check" "$LOG_FILE" || true
		assert_failure
	else
		# Log file doesn't exist - that's fine for silent case
		assert_success
	fi

	remove_mock_from_path
}

# bats test_tags=category:unit
@test "check_ping_if_enabled - multiple IPs, sa_exists=1, ping succeeds - logs correctly" {
	# Purpose: Test that check_ping_if_enabled handles multiple IPs correctly with SA exists
	# Expected: check_ping_multiple_ips logs count and threshold (e.g. "2/2 internal IPs responded ... >= 30% threshold")
	# Importance: Validates multiple IP support
	setup_ping_optional_test

	local ping_target="${TEST_PEER_IP} 192.168.1.2"
	local location_name="TEST"

	# Mock ping to succeed
	mock_ping_success >/dev/null
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Call check_ping_if_enabled with sa_exists=1 and multiple IPs
	run check_ping_if_enabled 1 "$ping_target" "" "$location_name"

	# Should succeed
	assert_success

	# Success is logged by check_ping_multiple_ips with count and threshold
	assert_file_contains "$LOG_FILE" "internal IPs responded"
	assert_file_contains "$LOG_FILE" "30% threshold"

	remove_mock_from_path
}

# bats test_tags=category:unit
@test "check_ping_if_enabled - ping check disabled - early return" {
	# Purpose: Test that check_ping_if_enabled returns early when ping check is disabled
	# Expected: No ping checks performed
	# Importance: Validates early exit optimization
	setup_ping_optional_test

	export ENABLE_PING_CHECK=0

	local ping_target="${TEST_PEER_IP}"
	local location_name="TEST"

	# Call check_ping_if_enabled
	run check_ping_if_enabled 1 "$ping_target" "" "$location_name"

	# Should succeed
	assert_success

	# Should not have any log entries (early return)
	# Log file may not exist if no logging occurred
	if [[ -f "$LOG_FILE" ]]; then
		local line_count
		line_count=$(wc -l <"$LOG_FILE" 2>/dev/null || echo "0")
		assert_equal "$line_count" "0"
	else
		# Log file doesn't exist - that's fine for early return
		# This is expected when ENABLE_PING_CHECK=0
		assert_success
	fi

	remove_mock_from_path
}

# bats test_tags=category:unit
@test "ping timeout wrapper calculation - verifies correct timeout values for different inputs" {
	# Purpose: Test that the ping timeout wrapper calculation works correctly
	# Expected: Timeout wrapper should be ping_count + ping_timeout
	# Importance: Pings are sent one second apart, so a shorter limit makes a healthy ping fail
	setup_ping_optional_test

	local location_name="TEST"
	local timeout_log="${TEST_DIR}/timeout_values.log"

	# Create mock timeout command that logs the timeout value used
	cat >"${TEST_DIR}/timeout" <<EOF
#!/bin/bash
# Log the timeout value (first argument) to verify calculation
echo "\$1" >> "${timeout_log}"
# Then execute the real timeout command if available, or just execute the command
if command -v /usr/bin/timeout >/dev/null 2>&1; then
	exec /usr/bin/timeout "\$@"
else
	# If timeout not available, just execute the command (skip timeout wrapper)
	shift
	exec "\$@"
fi
EOF
	chmod +x "${TEST_DIR}/timeout"
	add_mock_to_path

	# Mock ping to succeed quickly
	mock_ping_success >/dev/null
	add_mock_to_path

	# Mock route check
	# Mock function to simulate route existence check
	#
	# Returns:
	#   0: Always succeeds (route exists)
	check_local_ip_on_default_lan() {
		return 0
	}
	export -f check_local_ip_on_default_lan

	# Mock function to build route message
	#
	# Returns:
	#   0: Always succeeds
	#
	# Outputs:
	#   Empty string to stdout
	build_route_message() {
		echo ""
	}
	export -f build_route_message

	# Test case 1: ping_timeout=1, ping_count=1
	rm -f "${timeout_log}"
	export PING_TIMEOUT=1
	export PING_COUNT=1
	run check_ping_connectivity "${TEST_PEER_IP}" "" "$location_name"
	assert_success
	if [[ -f "${timeout_log}" ]]; then
		local logged_timeout
		logged_timeout=$(head -n1 "${timeout_log}" 2>/dev/null || echo "")
		assert_equal "$logged_timeout" "2"
	fi

	# Test case 2: ping_timeout=2, ping_count=10
	rm -f "${timeout_log}"
	export PING_TIMEOUT=2
	export PING_COUNT=10
	run check_ping_connectivity "${TEST_PEER_IP}" "" "$location_name"
	assert_success
	if [[ -f "${timeout_log}" ]]; then
		local logged_timeout
		logged_timeout=$(head -n1 "${timeout_log}" 2>/dev/null || echo "")
		assert_equal "$logged_timeout" "12"
	fi

	# Test case 3: ping_timeout=1, ping_count=5
	rm -f "${timeout_log}"
	export PING_TIMEOUT=1
	export PING_COUNT=5
	run check_ping_connectivity "${TEST_PEER_IP}" "" "$location_name"
	assert_success
	if [[ -f "${timeout_log}" ]]; then
		local logged_timeout
		logged_timeout=$(head -n1 "${timeout_log}" 2>/dev/null || echo "")
		assert_equal "$logged_timeout" "6"
	fi

	# Test case 4: ping_timeout=3, ping_count=1
	rm -f "${timeout_log}"
	export PING_TIMEOUT=3
	export PING_COUNT=1
	run check_ping_connectivity "${TEST_PEER_IP}" "" "$location_name"
	assert_success
	if [[ -f "${timeout_log}" ]]; then
		local logged_timeout
		logged_timeout=$(head -n1 "${timeout_log}" 2>/dev/null || echo "")
		assert_equal "$logged_timeout" "4"
	fi

	remove_mock_from_path
}

# bats test_tags=category:unit,priority:high
@test "check_ping_connectivity - PING_COUNT of 4 passes when each ping takes a second" {
	# Purpose: Test verifies that the time limit leaves room for all pings
	# Expected: Ping check passes with the default PING_TIMEOUT
	# Importance: A healthy tunnel was deleted when PING_COUNT was 4 or more
	setup_ping_optional_test
	cat >"${TEST_DIR}/ping" <<'EOF'
#!/bin/bash
# 4 packets, one second apart, like the real ping
sleep 3
echo "4 packets transmitted, 4 received, 0% packet loss, time 3004ms"
EOF
	chmod +x "${TEST_DIR}/ping"
	add_mock_to_path

	export PING_COUNT=4 PING_TIMEOUT=2
	run check_ping_connectivity "${TEST_PEER_IP}" "" "TEST"
	assert_success

	remove_mock_from_path
}

# bats test_tags=category:unit,priority:medium
@test "check_ping_connectivity - ping without reply is not repeated without -W" {
	# Purpose: Test verifies that the fallback without -W runs only when ping rejects its options (exit code 2)
	# Expected: One ping call after exit code 1, two calls after exit code 2
	# Importance: A repeated ping doubles the time that a dead location takes to check
	setup_ping_optional_test
	local code
	for code in 1 2; do
		cat >"${TEST_DIR}/ping" <<EOF
#!/bin/bash
echo call >>"${TEST_DIR}/ping_calls_${code}"
exit ${code}
EOF
		chmod +x "${TEST_DIR}/ping"
		add_mock_to_path
		run check_ping_connectivity "${TEST_PEER_IP}" "" "TEST"
		assert_failure
		assert_equal "$(wc -l <"${TEST_DIR}/ping_calls_${code}")" "$code"
	done

	remove_mock_from_path
}
