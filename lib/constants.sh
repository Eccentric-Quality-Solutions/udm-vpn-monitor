#!/bin/bash
#
# Constants for UDM VPN Monitor
# Defines commonly used magic numbers as named constants for better code readability
#
# Usage Guidelines:
#   - Always use these constants instead of magic numbers in code
#   - Add new constants here when a value is used in multiple places or has semantic meaning
#   - For module-specific constants (e.g., recovery), see lib/recovery/constants.sh
#
# Sourcing:
#   This file is safe to source multiple times (idempotent).
#   Constants are only defined if not already set.
#
# Version: 0.9.1
#

# Load only once: modules source each other, which would load this file many times
[[ -n "${_CONSTANTS_LOADED:-}" ]] && return 0
_CONSTANTS_LOADED=1

# Time conversion constants (in seconds)
# Used for time-based calculations throughout the codebase
[[ -z "${SECONDS_PER_MINUTE:-}" ]] && readonly SECONDS_PER_MINUTE=60
[[ -z "${SECONDS_PER_HOUR:-}" ]] && readonly SECONDS_PER_HOUR=3600
[[ -z "${SECONDS_PER_DAY:-}" ]] && readonly SECONDS_PER_DAY=86400

# IPv6 validation constants
# Maximum number of segments allowed in an IPv6 address
[[ -z "${MAX_IPV6_SEGMENTS:-}" ]] && readonly MAX_IPV6_SEGMENTS=8
# Minimum hex digits per IPv6 segment (RFC 4291)
[[ -z "${MIN_IPV6_SEGMENT_HEX_DIGITS:-}" ]] && readonly MIN_IPV6_SEGMENT_HEX_DIGITS=1
# Maximum hex digits per IPv6 segment (RFC 4291)
[[ -z "${MAX_IPV6_SEGMENT_HEX_DIGITS:-}" ]] && readonly MAX_IPV6_SEGMENT_HEX_DIGITS=4

# IPv4 validation constants
# Maximum value for an IPv4 octet (0-255)
[[ -z "${MAX_IPV4_OCTET:-}" ]] && readonly MAX_IPV4_OCTET=255
# Number of octets in an IPv4 address
[[ -z "${IPV4_OCTET_COUNT:-}" ]] && readonly IPV4_OCTET_COUNT=4
# CIDR notation for single host (used when adding IP addresses to interfaces)
[[ -z "${IPV4_CIDR_SINGLE_HOST:-}" ]] && readonly IPV4_CIDR_SINGLE_HOST=32

# Linux interface for the UDM default LAN bridge (ping source / LOCAL_UDM_IP binding).
# Typical UniFi Dream Machine deployments use br0; override only if your layout differs.
[[ -z "${DEFAULT_LAN_INTERFACE:-}" ]] && readonly DEFAULT_LAN_INTERFACE=br0

# Ping check constants
# Packet loss threshold for ping failure (100% = complete failure)
[[ -z "${PING_PACKET_LOSS_THRESHOLD:-}" ]] && readonly PING_PACKET_LOSS_THRESHOLD=100
# Success threshold for multiple internal IPs (0.3 = 30% must respond)
# For locations with multiple internal IPs, VPN is considered healthy if ≥30% respond to pings
# Threshold is computed as ceil(count * PING_SUCCESS_THRESHOLD) in awk (e.g., 2 IPs → 1, 10 IPs → 3)
[[ -z "${PING_SUCCESS_THRESHOLD:-}" ]] && readonly PING_SUCCESS_THRESHOLD=0.3

# xfrm output parsing constants
# Number of context lines to show after grep match when parsing xfrm state output
# Used to capture byte counter information that appears after SA entries
[[ -z "${XFRM_OUTPUT_CONTEXT_LINES:-}" ]] && readonly XFRM_OUTPUT_CONTEXT_LINES=10

# XFRM parsing limits (prevent DoS and excessive processing time)
# Maximum size of xfrm output to parse (50KB is reasonable for typical UDM deployments)
[[ -z "${XFRM_PARSE_MAX_SIZE_BYTES:-}" ]] && readonly XFRM_PARSE_MAX_SIZE_BYTES=51200
# Maximum number of lines to parse (5000 lines allows for ~250 SA blocks with context)
[[ -z "${XFRM_PARSE_MAX_LINES:-}" ]] && readonly XFRM_PARSE_MAX_LINES=5000

# Command timeout constants
# Timeout (in seconds) for ipsec status command to prevent hanging
# Prevents ipsec status from blocking script execution indefinitely
# Used across detection and recovery modules
[[ -z "${IPSEC_STATUS_TIMEOUT:-}" ]] && readonly IPSEC_STATUS_TIMEOUT=5
# Timeout (in seconds) for state file read operations to prevent hanging
# Defensive timeout wrapper for file reading operations (cat, grep, wc, etc.)
# Prevents hangs from race conditions, test suite timing issues, or edge cases
# Used when reading state files even after file_exists_and_readable checks
[[ -z "${STATE_FILE_READ_TIMEOUT:-}" ]] && readonly STATE_FILE_READ_TIMEOUT=1

# Time (in seconds) that tunnels get to reconnect after a complete restart (ipsec restart)
# Once MAX_FULL_RESTARTS_WITH_HEALTHY_PEERS is reached, failures of all locations within this
# time are taken for an effect of the restart, not for a reason to restart again
[[ -z "${FULL_RESTART_SETTLE_SECONDS:-}" ]] && readonly FULL_RESTART_SETTLE_SECONDS=300

# Error code constants
# Standard exit codes for consistent error handling throughout the codebase
# These constants should be used instead of magic numbers for better readability
# and maintainability. Always use these constants instead of hardcoded exit codes.
#
# Exit Code Meanings:
#   EXIT_SUCCESS (0)           - Successful operation, normal completion
#   EXIT_GENERAL_ERROR (1)     - General/unclassified error, catch-all for unexpected failures
#   EXIT_CONFIG_ERROR (2)      - Configuration file error (file not found, unreadable, parse error)
#   EXIT_VALIDATION_ERROR (3)  - Validation error (invalid values, missing required fields, type mismatches)
#   EXIT_PERMISSION_ERROR (4) - Permission denied (file/directory not writable, insufficient privileges)
#   EXIT_COMMAND_NOT_FOUND (5) - Required command or utility not found in PATH
#   EXIT_STATE_ERROR (6)      - State file error (corruption, unreadable, checksum failure)
#   EXIT_MALFORMED_DATA (7)   - Malformed or corrupted data (e.g. location data format violation)
#
# Usage Guidelines:
#   - Use EXIT_SUCCESS for successful completion
#   - Use EXIT_GENERAL_ERROR for unexpected errors that don't fit other categories
#   - Use EXIT_CONFIG_ERROR when config file cannot be loaded or parsed
#   - Use EXIT_VALIDATION_ERROR when config values fail validation rules
#   - Use EXIT_PERMISSION_ERROR when file/directory operations fail due to permissions
#   - Use EXIT_COMMAND_NOT_FOUND when required commands are missing
#   - Use EXIT_STATE_ERROR when state file operations fail
#   - Use EXIT_MALFORMED_DATA when data format is invalid (distinct from "not found")
[[ -z "${EXIT_SUCCESS:-}" ]] && readonly EXIT_SUCCESS=0
[[ -z "${EXIT_GENERAL_ERROR:-}" ]] && readonly EXIT_GENERAL_ERROR=1
[[ -z "${EXIT_CONFIG_ERROR:-}" ]] && readonly EXIT_CONFIG_ERROR=2
[[ -z "${EXIT_VALIDATION_ERROR:-}" ]] && readonly EXIT_VALIDATION_ERROR=3
[[ -z "${EXIT_PERMISSION_ERROR:-}" ]] && readonly EXIT_PERMISSION_ERROR=4
[[ -z "${EXIT_COMMAND_NOT_FOUND:-}" ]] && readonly EXIT_COMMAND_NOT_FOUND=5
[[ -z "${EXIT_STATE_ERROR:-}" ]] && readonly EXIT_STATE_ERROR=6
[[ -z "${EXIT_MALFORMED_DATA:-}" ]] && readonly EXIT_MALFORMED_DATA=7

# Shared extended-regex patterns (single source for bash =~ and grep -E)
# Used by predicate helpers in lib/common.sh
[[ -z "${REGEX_NON_NEGATIVE_INTEGER:-}" ]] && readonly REGEX_NON_NEGATIVE_INTEGER='^[0-9]+$'
# Require the full word "yes" (case-insensitive); a bare "y" is intentionally NOT accepted,
# so destructive prompts (uninstall, config overwrite) need a deliberate confirmation.
[[ -z "${REGEX_AFFIRMATIVE_REPLY:-}" ]] && readonly REGEX_AFFIRMATIVE_REPLY='^[Yy][Ee][Ss]$'
# Location config variable names: LOCATION_<name>_EXTERNAL / _INTERNAL (<name> is A-Za-z0-9_ only)
[[ -z "${REGEX_LOCATION_EXTERNAL_VAR:-}" ]] && readonly REGEX_LOCATION_EXTERNAL_VAR='^LOCATION_[A-Za-z0-9_]+_EXTERNAL$'
[[ -z "${REGEX_LOCATION_INTERNAL_VAR:-}" ]] && readonly REGEX_LOCATION_INTERNAL_VAR='^LOCATION_[A-Za-z0-9_]+_INTERNAL$'

# Ensure sourcing returns 0; the [[ -z ]] && readonly idiom exits 1 when
# the variable is already set, which is fatal under set -e / errexit.
true
