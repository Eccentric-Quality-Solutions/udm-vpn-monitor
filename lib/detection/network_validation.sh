#!/bin/bash
#
# Network validation functions for UDM VPN Monitor
# Handles IP validation (IPv4/IPv6) and route checks
#
# Version: 0.9.1
#

# Load only once: modules source each other, which would load this file many times
[[ -n "${_DETECTION_NETWORK_VALIDATION_LOADED:-}" ]] && return 0
_DETECTION_NETWORK_VALIDATION_LOADED=1

# Source constants for magic numbers
# shellcheck source=lib/constants.sh
if [[ -z "${LIB_DIR:-}" ]]; then
	LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
if ! source "${LIB_DIR}/constants.sh" 2>/dev/null; then
	[[ -z "${MAX_IPV6_SEGMENTS:-}" ]] && readonly MAX_IPV6_SEGMENTS=8
	[[ -z "${MIN_IPV6_SEGMENT_HEX_DIGITS:-}" ]] && readonly MIN_IPV6_SEGMENT_HEX_DIGITS=1
	[[ -z "${MAX_IPV6_SEGMENT_HEX_DIGITS:-}" ]] && readonly MAX_IPV6_SEGMENT_HEX_DIGITS=4
	[[ -z "${MAX_IPV4_OCTET:-}" ]] && readonly MAX_IPV4_OCTET=255
	[[ -z "${IPV4_OCTET_COUNT:-}" ]] && readonly IPV4_OCTET_COUNT=4
	[[ -z "${IPV4_CIDR_SINGLE_HOST:-}" ]] && readonly IPV4_CIDR_SINGLE_HOST=32
	[[ -z "${DEFAULT_LAN_INTERFACE:-}" ]] && readonly DEFAULT_LAN_INTERFACE=br0
	[[ -z "${PING_PACKET_LOSS_THRESHOLD:-}" ]] && readonly PING_PACKET_LOSS_THRESHOLD=100
	[[ -z "${PING_SUCCESS_THRESHOLD:-}" ]] && readonly PING_SUCCESS_THRESHOLD=0.3
	[[ -z "${XFRM_OUTPUT_CONTEXT_LINES:-}" ]] && readonly XFRM_OUTPUT_CONTEXT_LINES=10
	[[ -z "${IPSEC_STATUS_TIMEOUT:-}" ]] && readonly IPSEC_STATUS_TIMEOUT=5
fi

# shellcheck source=lib/common.sh
source "${LIB_DIR}/common.sh"

# shellcheck source=lib/logging.sh
source "${LIB_DIR}/logging.sh"

# Validate IPv4 address format
#
# Validates that an IP address is properly formatted as IPv4.
# Validates 4 octets, each 0-255.
#
# Arguments:
#   $1: IP address to validate
#
# Returns:
#   0: IP address is valid IPv4
#   1: IP address is invalid IPv4
#
# Examples:
#   validate_ipv4 "192.168.1.1"  # Returns 0 (valid)
#   validate_ipv4 "256.1.1.1"    # Returns 1 (invalid)
validate_ipv4() {
	local ip="$1"

	# Check for empty input
	if [[ -z "$ip" ]]; then
		return 1
	fi

	# Validate IPv4 format pattern: IPV4_OCTET_COUNT (4) octets separated by dots
	# Each octet is 1-3 digits (0-255 range, validated separately below)
	local octet_pattern="[0-9]{1,3}"
	local ipv4_pattern="${octet_pattern}\\.${octet_pattern}\\.${octet_pattern}\\.${octet_pattern}"
	if [[ ! "$ip" =~ ^${ipv4_pattern}$ ]]; then
		return 1
	fi

	# Validate each octet is 0-MAX_IPV4_OCTET
	local IFS='.'
	local -a octets
	read -ra octets <<<"$ip"
	for octet in "${octets[@]}"; do
		# Decimal interpretation (10#) never yields negative; validate 0..255
		local num=$((10#$octet))
		if [[ $num -gt $MAX_IPV4_OCTET ]]; then
			return 1
		fi
	done

	return 0
}

# Validate IPv6 compression format
#
# Validates that an IPv6 address has proper :: compression format.
# Ensures only one :: compression exists and no triple+ colons.
#
# Arguments:
#   $1: IPv6 address to validate
#
# Returns:
#   0: Compression format is valid
#   1: Compression format is invalid
#
# Examples:
#   validate_ipv6_compression "2001:db8::1"     # Returns 0 (valid)
#   validate_ipv6_compression "2001:db8::1::2" # Returns 1 (multiple ::)
#   validate_ipv6_compression "2001:db8:::1"  # Returns 1 (triple colon)
validate_ipv6_compression() {
	local ip="$1"

	# Allow :: (unspecified address), but reject addresses that are all single colons
	if [[ "$ip" == "::" ]]; then
		return 0
	fi
	if [[ "$ip" =~ ^:+$ ]] && [[ "$ip" != "::" ]]; then
		return 1
	fi

	# Reject triple or more consecutive colons (only :: is allowed)
	if [[ "$ip" =~ ::: ]]; then
		return 1
	fi

	# Count occurrences of :: (must be exactly 0 or 1)
	# Check if removing one :: still leaves another ::
	local temp_ip="${ip/::/}"
	if [[ "$temp_ip" == *"::"* ]]; then
		# More than one :: found
		return 1
	fi

	# Reject addresses starting or ending with single colon (unless it's part of ::)
	if [[ "$ip" =~ ^:[^:] ]] || [[ "$ip" =~ [^:]:$ ]]; then
		return 1
	fi

	return 0
}

# Validate IPv6 segments format and count
#
# Validates that IPv6 segments are properly formatted and the total count
# is within acceptable limits. Each segment must be 1-4 hex digits.
#
# Arguments:
#   $1: IPv6 address to validate
#   $2: Number of segments before compression (if any)
#   $3: Number of segments after compression (if any)
#   $4: Whether compression exists (0 or 1)
#
# Returns:
#   0: Segments are valid
#   1: Segments are invalid
#
# Examples:
#   validate_ipv6_segments "2001:db8::1" 3 1 1  # Returns 0 (valid)
#   validate_ipv6_segments "1:2:3:4:5:6:7:8:9" 9 0 0  # Returns 1 (too many)
validate_ipv6_segments() {
	local ip="$1"
	local segments_before="$2"
	local segments_after="$3"
	local has_compression="$4"

	# Split by :: to handle compression
	local before_compression=""
	local after_compression=""

	if [[ "$ip" == *"::"* ]]; then
		# Split on :: (first occurrence)
		before_compression="${ip%%::*}"
		after_compression="${ip#*::}"
	else
		# No compression, treat entire string as segments
		before_compression="$ip"
	fi

	# Validate each segment before compression
	if [[ -n "$before_compression" ]]; then
		local IFS=':'
		local -a segs_before
		read -ra segs_before <<<"$before_compression"
		for seg in "${segs_before[@]}"; do
			# Each segment must be MIN_IPV6_SEGMENT_HEX_DIGITS-MAX_IPV6_SEGMENT_HEX_DIGITS hex digits
			# Build regex pattern dynamically since bash doesn't support variable interpolation in regex
			local hex_pattern="^[0-9a-fA-F]{${MIN_IPV6_SEGMENT_HEX_DIGITS},${MAX_IPV6_SEGMENT_HEX_DIGITS}}$"
			if [[ ! "$seg" =~ $hex_pattern ]]; then
				return 1
			fi
		done
	fi

	# Validate each segment after compression
	if [[ -n "$after_compression" ]]; then
		local IFS=':'
		local -a segs_after
		read -ra segs_after <<<"$after_compression"
		for seg in "${segs_after[@]}"; do
			# Each segment must be MIN_IPV6_SEGMENT_HEX_DIGITS-MAX_IPV6_SEGMENT_HEX_DIGITS hex digits
			# Build regex pattern dynamically since bash doesn't support variable interpolation in regex
			local hex_pattern="^[0-9a-fA-F]{${MIN_IPV6_SEGMENT_HEX_DIGITS},${MAX_IPV6_SEGMENT_HEX_DIGITS}}$"
			if [[ ! "$seg" =~ $hex_pattern ]]; then
				return 1
			fi
		done
	fi

	# Total segments must be <= MAX_IPV6_SEGMENTS
	local total_segments=$((segments_before + segments_after))
	if [[ $has_compression -eq 1 ]]; then
		# With compression, total can be < MAX_IPV6_SEGMENTS (compression fills missing segments)
		if [[ $total_segments -gt $((MAX_IPV6_SEGMENTS - 1)) ]]; then
			return 1
		fi
	else
		# Without compression, must be exactly MAX_IPV6_SEGMENTS segments
		if [[ $total_segments -ne $MAX_IPV6_SEGMENTS ]]; then
			return 1
		fi
	fi

	return 0
}

# Count IPv6 segments in a colon-separated string
#
# Counts the number of non-empty segments in an IPv6 address portion
# (before or after compression). Handles empty strings and removes
# empty elements that result from leading/trailing colons.
#
# Arguments:
#   $1: Colon-separated string to count segments in
#
# Returns:
#   0: Always succeeds
#
# Outputs:
#   Number of segments (non-empty elements) to stdout
#
# Examples:
#   count_ipv6_segments "2001:db8"     # Outputs: 2
#   count_ipv6_segments "2001:"         # Outputs: 1
#   count_ipv6_segments ""              # Outputs: 0
count_ipv6_segments() {
	local segments_str="$1"
	local count=0

	if [[ -n "$segments_str" ]]; then
		# Count segments by splitting on ':' and counting non-empty elements
		local IFS=':'
		local -a temp_segs
		read -ra temp_segs <<<"$segments_str"
		count=${#temp_segs[@]}
		# Remove empty elements (from leading/trailing colons)
		for seg in "${temp_segs[@]}"; do
			[[ -z "$seg" ]] && ((count--))
		done
	fi

	echo "$count"
}

# Validate IPv6 address format
#
# Validates that an IP address is properly formatted as IPv6.
# Validates proper IPv6 format including:
#   - Proper segment count (max MAX_IPV6_SEGMENTS segments)
#   - Valid hex digits (0-9, a-f, A-F)
#   - Proper :: compression (only one allowed)
#   - Segment length (1-4 hex digits per segment)
#
# Arguments:
#   $1: IP address to validate
#
# Returns:
#   0: IP address is valid IPv6
#   1: IP address is invalid IPv6
#
# Examples:
#   validate_ipv6 "2001:db8::1"        # Returns 0 (valid)
#   validate_ipv6 "::::"               # Returns 1 (invalid)
#   validate_ipv6 "1:2:3:4:5:6:7:8:9" # Returns 1 (too many segments)
validate_ipv6() {
	local ip="$1"

	# Check for empty input
	if [[ -z "$ip" ]]; then
		return 1
	fi

	# Validate IPv6 format - must contain only hex digits and colons
	if [[ ! "$ip" =~ ^[0-9a-fA-F:]+$ ]]; then
		return 1
	fi

	# Validate compression format
	if ! validate_ipv6_compression "$ip"; then
		return 1
	fi

	# Split by :: to handle compression
	local before_compression=""
	local after_compression=""
	local has_compression=0

	if [[ "$ip" == *"::"* ]]; then
		has_compression=1
		# Split on :: (first occurrence)
		before_compression="${ip%%::*}"
		after_compression="${ip#*::}"
	else
		# No compression, treat entire string as segments
		before_compression="$ip"
	fi

	# Count segments before compression
	local segments_before
	segments_before=$(count_ipv6_segments "$before_compression")

	# Count segments after compression
	local segments_after
	segments_after=$(count_ipv6_segments "$after_compression")

	# Validate segments format and count
	if ! validate_ipv6_segments "$ip" "$segments_before" "$segments_after" "$has_compression"; then
		return 1
	fi

	return 0
}

# Validate IP address format
#
# Validates that an IP address is properly formatted as either IPv4 or IPv6.
# For IPv4: Validates 4 octets, each 0-255
# For IPv6: Validates proper IPv6 format including:
#   - Proper segment count (max MAX_IPV6_SEGMENTS segments)
#   - Valid hex digits (0-9, a-f, A-F)
#   - Proper :: compression (only one allowed)
#   - Segment length (1-4 hex digits per segment)
#   - Handles IPv4-mapped IPv6 addresses (::ffff:x.x.x.x)
#
# Arguments:
#   $1: IP address to validate
#
# Returns:
#   0: IP address is valid
#   1: IP address is invalid
#
# Examples:
#   validate_ip_address "192.168.1.1"        # Returns 0 (valid IPv4)
#   validate_ip_address "2001:db8::1"        # Returns 0 (valid IPv6)
#   validate_ip_address "::::"               # Returns 1 (invalid)
#   validate_ip_address "1:2:3:4:5:6:7:8:9" # Returns 1 (too many segments)
validate_ip_address() {
	local ip="$1"

	# Check for empty input
	if [[ -z "$ip" ]]; then
		return 1
	fi

	# Try IPv4 validation first
	if validate_ipv4 "$ip"; then
		return 0
	fi

	# Handle IPv4-mapped IPv6 addresses (::ffff:x.x.x.x or ::ffff:0:x.x.x.x)
	# Check this BEFORE hex/colons validation since these addresses contain dots
	if [[ "$ip" =~ ^::ffff: ]]; then
		# Extract the part after ::ffff:
		local after_prefix="${ip#::ffff:}"
		# Check if it's ::ffff:0:x.x.x.x format or ::ffff:x.x.x.x format
		if [[ "$after_prefix" =~ ^0:[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
			# Format: ::ffff:0:x.x.x.x - extract IPv4 part
			local ipv4_part="${after_prefix#0:}"
			if validate_ipv4 "$ipv4_part"; then
				return 0
			fi
		else
			# Format: ::ffff:x.x.x.x - validate IPv4 part directly
			if validate_ipv4 "$after_prefix"; then
				return 0
			fi
		fi
	fi

	# Try IPv6 validation
	if validate_ipv6 "$ip"; then
		return 0
	fi

	# Not valid IPv4 or IPv6
	return 1
}

# Validate DNS name format
#
# Validates that a string is a properly formatted DNS name (hostname or FQDN).
# DNS names must:
#   - Be 1-253 characters total
#   - Consist of labels separated by dots
#   - Each label: 1-63 characters, alphanumeric and hyphens, cannot start/end with hyphen
#   - Can contain underscores (though not standard, commonly used)
#   - Cannot be all numeric (to avoid confusion with IP addresses)
#
# Arguments:
#   $1: DNS name to validate
#
# Returns:
#   0: DNS name format is valid
#   1: DNS name format is invalid
#
# Examples:
#   validate_dns_name "example.com"          # Returns 0 (valid)
#   validate_dns_name "server.example.com"   # Returns 0 (valid)
#   validate_dns_name "192.168.1.1"         # Returns 1 (looks like IP)
#   validate_dns_name "-invalid.com"        # Returns 1 (starts with hyphen)
#   validate_dns_name "a"                   # Returns 0 (valid single label)
validate_dns_name() {
	local dns_name="$1"

	# Check for empty input
	if [[ -z "$dns_name" ]]; then
		return 1
	fi

	# Total length must be 1-253 characters
	if [[ ${#dns_name} -lt 1 ]] || [[ ${#dns_name} -gt 253 ]]; then
		return 1
	fi

	# Cannot be all numeric (to avoid confusion with IP addresses)
	# Check if it's a pure number (digits only)
	if is_non_negative_integer "$dns_name"; then
		return 1
	fi

	# Split by dots to validate each label
	local IFS='.'
	local -a labels
	read -ra labels <<<"$dns_name"

	# Must have at least one label
	if [[ ${#labels[@]} -eq 0 ]]; then
		return 1
	fi

	# Validate each label
	for label in "${labels[@]}"; do
		# Label must be 1-63 characters
		if [[ ${#label} -lt 1 ]] || [[ ${#label} -gt 63 ]]; then
			return 1
		fi

		# Label must contain only alphanumeric, hyphens, and underscores
		# Cannot start or end with hyphen
		if [[ ! "$label" =~ ^[a-zA-Z0-9_]([a-zA-Z0-9_-]*[a-zA-Z0-9_])?$ ]] && [[ ! "$label" =~ ^[a-zA-Z0-9_]$ ]]; then
			return 1
		fi
	done

	return 0
}

# Validate IP address or DNS name
#
# Validates that a string is either a valid IP address (IPv4 or IPv6) or a valid DNS name.
# This is used for location configuration where either format is acceptable.
#
# Arguments:
#   $1: String to validate (IP address or DNS name)
#
# Returns:
#   0: String is valid IP address or DNS name
#   1: String is invalid
#
# Examples:
#   validate_ip_or_dns "192.168.1.1"        # Returns 0 (valid IP)
#   validate_ip_or_dns "example.com"        # Returns 0 (valid DNS)
#   validate_ip_or_dns "invalid"            # Returns 1 (invalid)
validate_ip_or_dns() {
	local input="$1"

	# Check for empty input
	if [[ -z "$input" ]]; then
		return 1
	fi

	# Try IP address validation first
	if validate_ip_address "$input"; then
		return 0
	fi

	# Try DNS name validation
	if validate_dns_name "$input"; then
		return 0
	fi

	# Not valid IP or DNS
	return 1
}

# DNS resolution cache (associative array)
#
# Caches DNS name to IP address resolutions to improve performance and reduce DNS query load.
# Only successful DNS resolutions are cached; failed resolutions are not cached to allow retry.
#
# Format: DNS_RESOLVE_CACHE["hostname"]="ip_address"
#
# Cache Behavior:
#   - Lifetime: Cache persists for the entire script execution (no TTL)
#   - Scope: Global (associative array shared across all function calls)
#   - Updates: Cache is never cleared or updated during script execution
#   - Benefits: Reduces DNS queries when same hostname is resolved multiple times
#
# Cache Limitations:
#   - If DNS changes during script execution, cache won't reflect the change
#   - This is acceptable for periodic monitoring scripts (run every minute via cron)
#   - Each script run starts with an empty cache
#
# Usage:
#   - Checked before DNS resolution: if cached, return cached IP immediately
#   - Updated after successful resolution: store hostname -> IP mapping
#   - Not updated on resolution failures: allows retry on next call
#
declare -gA DNS_RESOLVE_CACHE=()

# Resolve DNS name to IP address
#
# Resolves a DNS name to an IP address using getent (preferred) or host command.
# Results are cached to avoid repeated DNS lookups during script execution.
# If input is already an IP address, returns it unchanged (no DNS lookup needed).
#
# Arguments:
#   $1: DNS name or IP address to resolve
#   $2: Timeout in seconds (optional, defaults to 5)
#
# Returns:
#   0: Resolution successful
#   1: Resolution failed or invalid input
#
# Output:
#   Prints resolved IP address to stdout, or original input if already an IP
#
# Side effects:
#   - Caches successful DNS resolutions in DNS_RESOLVE_CACHE (global associative array)
#   - Failed resolutions are NOT cached (allows retry on subsequent calls)
#   - Logs warnings on resolution failures
#
# Cache Behavior:
#   - Cache is checked first: if hostname is already cached, returns cached IP immediately
#   - Cache is updated only on successful resolution: stores hostname -> IP mapping
#   - Cache lifetime: persists for entire script execution (no TTL, not cleared)
#   - Cache scope: global (shared across all calls to resolve_dns() in same script run)
#
# Cache Limitations:
#   - If DNS changes during script execution, cache won't reflect the change
#   - This is acceptable for periodic monitoring scripts (typically run every minute via cron)
#   - Each new script execution starts with an empty cache
#
# Examples:
#   resolve_dns "example.com"        # Outputs: "93.184.216.34" (or current IP)
#   resolve_dns "192.168.1.1"        # Outputs: "192.168.1.1" (unchanged, no DNS lookup)
#   resolve_dns "invalid.host"           # Returns 1 (resolution failed, not cached)
#
# Note:
#   - Uses getent ahostsv4 (preferred) or host -t A (fallback) for DNS resolution
#   - Only IPv4 addresses are resolved (IPv6 not supported)
#   - If DNS name resolves to multiple IPs, only the first is used and cached
resolve_dns() {
	local input="$1"
	local timeout="${2:-5}"

	# Check for empty input
	if [[ -z "$input" ]]; then
		return 1
	fi

	# If input is already an IP address, return it unchanged
	if validate_ip_address "$input"; then
		echo "$input"
		return 0
	fi

	# Check cache first (avoid DNS lookup if already resolved in this script run)
	# Cache lookup is fast (associative array access) compared to DNS query
	if [[ -n "${DNS_RESOLVE_CACHE[$input]:-}" ]]; then
		echo "${DNS_RESOLVE_CACHE[$input]}"
		return 0
	fi

	# Validate DNS name format
	if ! validate_dns_name "$input"; then
		handle_error "WARNING" "SYSTEM" "Invalid DNS name format: $input"
		return 1
	fi

	# Try getent first (preferred, available on most systems)
	local resolved_ip=""
	if check_command_available "getent"; then
		# getent ahostsv4 returns IPv4 addresses, format: "IP STREAM HOSTNAME"
		# We want the first IP address
		if resolved_ip=$(timeout "$timeout" getent ahostsv4 "$input" 2>/dev/null | awk 'NR==1 {print $1}'); then
			# Validate resolved IP is actually an IP address
			if [[ -n "$resolved_ip" ]] && validate_ip_address "$resolved_ip"; then
				# Cache the result for future lookups in this script run
				# Only successful resolutions are cached; failures are not cached to allow retry
				DNS_RESOLVE_CACHE["$input"]="$resolved_ip"
				echo "$resolved_ip"
				return 0
			fi
		fi
	fi

	# Fallback to host command
	if check_command_available "host"; then
		# host returns format: "hostname has address IP"
		# Extract first IPv4 address
		if resolved_ip=$(timeout "$timeout" host -t A "$input" 2>/dev/null | awk '/has address/ {print $4; exit}'); then
			# Validate resolved IP is actually an IP address
			if [[ -n "$resolved_ip" ]] && validate_ip_address "$resolved_ip"; then
				# Cache the result for future lookups in this script run
				# Only successful resolutions are cached; failures are not cached to allow retry
				DNS_RESOLVE_CACHE["$input"]="$resolved_ip"
				echo "$resolved_ip"
				return 0
			fi
		fi
	fi

	# Resolution failed
	handle_error "WARNING" "SYSTEM" "Failed to resolve DNS name: $input"
	return 1
}

# Get local UDM IP address from configuration
#
# Retrieves and validates the LOCAL_UDM_IP configuration value.
# This is the internal IP address of the local UDM device used as source IP for ping checks.
#
# Returns:
#   0: LOCAL_UDM_IP is configured and valid
#   1: LOCAL_UDM_IP is not configured or invalid
#
# Output:
#   Prints LOCAL_UDM_IP to stdout if configured and valid, empty string otherwise
#
# Side effects:
#   - Logs warnings if LOCAL_UDM_IP is not configured
#
# Note:
#   Requires LOCAL_UDM_IP to be set in configuration
#   Validates IP address format using validate_ip_address()
get_local_udm_ip() {
	if [[ -z "${LOCAL_UDM_IP:-}" ]]; then
		return 1
	fi

	# Validate IP address format
	if ! validate_ip_address "$LOCAL_UDM_IP"; then
		handle_error "WARNING" "SYSTEM" "Invalid LOCAL_UDM_IP format: $LOCAL_UDM_IP"
		return 1
	fi

	echo "$LOCAL_UDM_IP"
	return 0
}

# Get local UDM IP for ping source
#
# Retrieves LOCAL_UDM_IP for use as ping source IP.
# Returns empty string if not configured (ping will work without -I flag).
#
# Returns:
#   0: Always succeeds
#
# Output:
#   Prints LOCAL_UDM_IP to stdout if configured and valid, empty string otherwise
#
# Note:
#   Helper function to avoid code duplication
#   Returns empty string if LOCAL_UDM_IP not configured (graceful degradation)
get_local_ip_for_ping() {
	local local_ip=""
	if local_ip=$(get_local_udm_ip 2>/dev/null); then
		echo "$local_ip"
	else
		echo ""
	fi
	return 0
}

# Check if an IPv4 address is assigned on the default LAN interface
#
# Checks if a specific IP address is already configured on DEFAULT_LAN_INTERFACE
# (typically br0 on UDM). Used before sourced pings (ping -I LOCAL_UDM_IP).
#
# Arguments:
#   $1: IP address to check (IPv4 format, e.g., "192.168.1.1")
#
# Returns:
#   0: IP is present on the default LAN interface
#   1: IP not present or check failed
#
# Note:
#   Uses 'ip addr show <DEFAULT_LAN_INTERFACE>'
#   Requires 'ip' command to be available
check_local_ip_on_default_lan() {
	local local_ip="$1"
	local lan_if="${DEFAULT_LAN_INTERFACE:-br0}"

	if [[ -z "$local_ip" ]]; then
		return 1
	fi

	# Validate IP address format for defense in depth
	# Even though callers should validate, this ensures we never use invalid IPs in commands
	if ! validate_ip_address "$local_ip"; then
		return 1
	fi

	if ! check_command_or_warn "ip" "Default LAN interface check"; then
		return 1
	fi

	# Format: "inet 192.168.1.1/${IPV4_CIDR_SINGLE_HOST}" or "inet 192.168.1.1/24" etc.
	if ip addr show "$lan_if" 2>/dev/null | grep -q "inet ${local_ip}/"; then
		return 0
	fi

	return 1
}

# Add LOCAL_UDM_IP to default LAN interface if missing (ip addr add /32)
#
# Adds the IPv4 to DEFAULT_LAN_INTERFACE using `ip addr add` (/32 host address).
# Enables sourced pings (`ping -I`) toward VPN-internal targets.
# The assignment is temporary (not persistent across reboot unless something reapplies it).
#
# Arguments:
#   $1: IP address to add (IPv4 format, e.g., "192.168.1.1")
#
# Returns:
#   0: Address present or add succeeded
#   1: Failed to add address
#
# Side effects:
#   - Adds host address on default LAN interface
#   - Logs actions and results
#
# Note:
#   Idempotent - safe to call multiple times
#   If address already exists, ip addr add may fail but function returns success when verify passes
#   Requires 'ip' command and root privileges
add_local_ip_to_default_lan_if_needed() {
	local local_ip="$1"
	local lan_if="${DEFAULT_LAN_INTERFACE:-br0}"

	if [[ -z "$local_ip" ]]; then
		handle_error "WARNING" "SYSTEM" "Cannot add ping source address: LOCAL_UDM_IP is not configured"
		return 1
	fi

	if ! check_command_or_warn "ip" "Cannot add ping source address on default LAN"; then
		return 1
	fi

	# Check if already present (e.g. added by another process since caller's check)
	if check_local_ip_on_default_lan "$local_ip"; then
		log_message "INFO" "SYSTEM" "Ping source IP already on default LAN interface ($lan_if): $local_ip/${IPV4_CIDR_SINGLE_HOST}"
		return 0
	fi

	log_message "INFO" "SYSTEM" "Adding /32 on default LAN interface ($lan_if) for ping source: $local_ip/${IPV4_CIDR_SINGLE_HOST}"
	if ip addr add "${local_ip}/${IPV4_CIDR_SINGLE_HOST}" dev "$lan_if" 2>/dev/null; then
		log_message "INFO" "SYSTEM" "Ping source address added on default LAN interface ($lan_if): $local_ip/${IPV4_CIDR_SINGLE_HOST}"
		return 0
	else
		# Race: another process added it between check and add
		if check_local_ip_on_default_lan "$local_ip"; then
			log_message "INFO" "SYSTEM" "Ping source IP now on default LAN interface ($lan_if, added elsewhere): $local_ip/${IPV4_CIDR_SINGLE_HOST}"
			return 0
		fi

		handle_error "WARNING" "SYSTEM" "Failed to add ping source address on default LAN interface ($lan_if): $local_ip/${IPV4_CIDR_SINGLE_HOST}"
		return 1
	fi
}

# Get route information for a destination IP
#
# Determines which interface and gateway (if any) is used to reach a destination IP.
# This helps identify alternative routes when VPN tunnel is down but connectivity exists.
#
# Arguments:
#   $1: Destination IP address (IPv4 format)
#   $2: Source IP address (optional, for source-specific routing)
#
# Returns:
#   0: Route information retrieved successfully
#   1: Failed to retrieve route information
#
# Output:
#   Prints route information in format: "via <gateway> dev <interface>" or "dev <interface>"
#   Prints empty string if route check fails
#
# Note:
#   Uses 'ip route get' command
#   Requires 'ip' command to be available
get_route_info() {
	local dest_ip="$1"
	local src_ip="${2:-}"

	if [[ -z "$dest_ip" ]]; then
		return 1
	fi

	# Validate IP address format
	if ! validate_ip_address "$dest_ip"; then
		return 1
	fi

	# Check if ip command is available (don't warn - this is optional diagnostic info)
	if ! check_command_available "ip"; then
		return 1
	fi

	# Get full path to ip command for reliable execution in PATH-restricted environments (cron/systemd)
	local ip_cmd
	ip_cmd=$(get_ip_command_path)

	# Get route information
	# Format: "172.31.13.239 via 192.168.1.1 dev eth0 src 192.168.1.100"
	# We want to extract: "via <gateway> dev <interface>" or "dev <interface>"
	local route_output
	if [[ -n "$src_ip" ]] && validate_ip_address "$src_ip"; then
		# Use source-specific routing
		if ! route_output=$("$ip_cmd" route get "$dest_ip" from "$src_ip" 2>/dev/null); then
			return 1
		fi
	else
		# Standard routing
		if ! route_output=$("$ip_cmd" route get "$dest_ip" 2>/dev/null); then
			return 1
		fi
	fi

	if [[ -n "$route_output" ]]; then
		# Extract gateway and interface
		local gateway
		local interface
		gateway=$(echo "$route_output" | grep -oE 'via [0-9.]+' | sed 's/via //' || echo "")
		interface=$(echo "$route_output" | grep -oE 'dev [a-zA-Z0-9_-]+' | sed 's/dev //' || echo "")

		# Build route info string
		local route_info=""
		if [[ -n "$gateway" ]] && [[ -n "$interface" ]]; then
			route_info="via $gateway dev $interface"
		elif [[ -n "$interface" ]]; then
			route_info="dev $interface"
		fi

		if [[ -n "$route_info" ]]; then
			echo "$route_info"
			return 0
		fi
	fi

	return 1
}

# Build route message for alternative route warning
#
# Helper function to get route information and format it for warning messages.
# Used when VPN tunnel is down but ping succeeds, indicating alternative route exists.
#
# Arguments:
#   $1: Destination IP address (IPv4 format)
#   $2: Source IP address (optional, for source-specific routing)
#
# Returns:
#   0: Always succeeds (gracefully handles failures)
#
# Output:
#   Prints formatted route message: " (route: via <gateway> dev <interface>)" or " (route: dev <interface>)" or empty string
#
# Note:
#   Returns empty string if route info cannot be determined (non-fatal)
build_route_message() {
	local dest_ip="$1"
	local src_ip="${2:-}"
	local route_info
	local route_msg=""

	if route_info=$(get_route_info "$dest_ip" "$src_ip" 2>/dev/null); then
		route_msg=" (route: $route_info)"
	fi

	echo "$route_msg"
	return 0
}

# Check if default route exists
#
# Verifies that a default route exists in the routing table.
# A missing default route indicates network partition (no internet connectivity).
#
# Returns:
#   0: Default route exists
#   1: Default route not found or check failed
#
# Note:
#   Uses 'ip route show default' to check for default route
#   Requires 'ip' command to be available
check_default_route() {
	if ! check_command_or_warn "ip" "Checking default route"; then
		return 1
	fi

	# Get full path to ip command for reliable execution in PATH-restricted environments (cron/systemd)
	local ip_cmd
	ip_cmd=$(get_ip_command_path)

	# Check if default route exists
	# ip route show default returns 0 if route exists, 1 if not found
	if "$ip_cmd" route show default >/dev/null 2>&1; then
		return 0
	fi

	return 1
}

# Check DNS resolution
#
# Verifies DNS resolution by querying a public DNS server.
# DNS failure indicates network partition (no internet connectivity).
#
# Arguments:
#   $1: DNS server to query (optional, defaults to 8.8.8.8)
#   $2: Hostname to resolve (optional, defaults to google.com)
#   $3: Timeout in seconds (optional, defaults to 2)
#
# Returns:
#   0: DNS resolution successful
#   1: DNS resolution failed or check unavailable
#
# Note:
#   Uses 'dig' command if available, falls back to 'nslookup'
#   Requires 'dig' or 'nslookup' command to be available
check_dns_resolution() {
	local dns_server="${1:-8.8.8.8}"
	local hostname="${2:-google.com}"
	local timeout="${3:-2}"

	# Try dig first (more reliable)
	if check_command_available "dig"; then
		# Use timeout to limit wait time
		# +timeout=N sets timeout in seconds, +tries=1 limits retries
		if timeout "$timeout" dig "@${dns_server}" "$hostname" +timeout="$timeout" +tries=1 +short >/dev/null 2>&1; then
			return 0
		fi
	fi

	# Fallback to nslookup
	if check_command_available "nslookup"; then
		if timeout "$timeout" nslookup "$hostname" "$dns_server" >/dev/null 2>&1; then
			return 0
		fi
	fi

	return 1
}

# Check critical network interfaces are up
#
# Verifies that critical network interfaces (br0, eth0) are in UP state.
# Down interfaces indicate network partition.
#
# Arguments:
#   $1: Comma-separated list of interfaces to check (optional, defaults to "br0,eth0")
#
# Returns:
#   0: All critical interfaces are UP
#   1: One or more critical interfaces are DOWN or check failed
#
# Note:
#   Uses 'ip link show' to check interface state
#   Requires 'ip' command to be available
check_interface_state() {
	local interfaces="${1:-br0,eth0}"
	local IFS=','
	local -a interface_array
	read -ra interface_array <<<"$interfaces"

	if ! check_command_or_warn "ip" "Checking interfaces"; then
		return 1
	fi

	# Check each interface
	for interface in "${interface_array[@]}"; do
		# Trim whitespace
		interface=$(trim "$interface")
		if [[ -z "$interface" ]]; then
			continue
		fi

		# Check if interface exists and is UP
		# ip link show <interface> returns 0 if interface exists
		# grep "state UP" checks if interface is UP
		if ! ip link show "$interface" 2>/dev/null | grep -q "state UP"; then
			return 1
		fi
	done

	return 0
}
