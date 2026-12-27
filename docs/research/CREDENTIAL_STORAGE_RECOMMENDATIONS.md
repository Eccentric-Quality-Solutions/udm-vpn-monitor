# Credential Storage Recommendations

**Date:** 2026-01-27  
**Purpose:** Recommendations for securely storing UDM API credentials (username/password) and system information in the VPN Monitor application

## Overview

This document outlines multiple approaches for storing sensitive credentials and system information, each with different security characteristics, implementation complexity, and use cases. Choose the approach that best fits your security requirements and operational constraints.

## Security Requirements

- **Never store credentials in code or version control**
- **Protect against unauthorized access** (file permissions, encryption, or both)
- **Support multiple UDM credential sets** (for managing multiple devices)
- **Accessible to application** (scripts can read credentials when needed)
- **Audit trail** (log credential access, but not values)

## Option 1: File-Based Storage with Permissions (Simplest)

### Description

Store credentials in plain text files protected by restrictive file permissions (600 = owner read/write only). System information stored separately with less restrictive permissions.

### Implementation

```
/data/vpn-monitor/credentials/
├── udm-<name>.cred          # Credentials (600 permissions)
│   Format: username=<value>
│           password=<value>
│           host=<value>
│           port=<value>
│           site=<value>
└── udm-<name>.info          # System info (644 permissions)
    Format: hostname=<value>
            ip_address=<value>
            port=<value>
            site_name=<value>
```

### Security Model

- **Primary Protection**: File system permissions (600 = owner-only access)
- **Assumes**: Root/owner has exclusive access to UDM system
- **Threat Model**: Protects against other users, not root compromise

### Pros

- ✅ **Simple**: No encryption complexity, easy to debug
- ✅ **Fast**: No encryption overhead
- ✅ **UDM-Compatible**: Uses standard Linux file permissions
- ✅ **Human-readable**: Easy to inspect and troubleshoot
- ✅ **No dependencies**: Works with standard UDM OS tools

### Cons

- ❌ **Vulnerable to root access**: Anyone with root can read files
- ❌ **Visible in backups**: Credentials visible in unencrypted backups
- ❌ **Process memory**: Credentials visible in process memory
- ❌ **No protection if filesystem compromised**: If UDM is compromised, credentials are readable

### When to Use

- Single-user UDM system (only authorized admin has access)
- Low-security environments
- Development/testing environments
- When simplicity is more important than defense-in-depth

### Implementation Complexity

**Low** - Requires file permission management and basic file I/O

---

## Option 2: File-Based Storage with Encryption (Moderate Security)

### Description

Store credentials encrypted using openssl AES-256-CBC with a master key file. System information can remain unencrypted. Decryption happens at runtime when credentials are needed.

### Implementation

```
/data/vpn-monitor/credentials/
├── master.key                # Master encryption key (600 permissions)
├── udm-<name>.cred.enc       # Encrypted credential files (600 permissions)
└── udm-<name>.info           # System info (unencrypted, 644 permissions)
```

### Security Model

- **Primary Protection**: Encryption (AES-256-CBC) + file permissions
- **Master Key**: Stored separately with 600 permissions
- **Threat Model**: Protects against unauthorized users and backup exposure, but master key must be protected

### Encryption Details

- **Algorithm**: AES-256-CBC (via openssl)
- **Key Management**: Master key file (32 bytes random data)
- **Key Storage**: `/data/vpn-monitor/credentials/master.key` (600 permissions)
- **Encryption Command**: `openssl enc -aes-256-cbc -salt -pbkdf2 -in <plain> -out <encrypted> -pass file:<keyfile>`
- **Decryption Command**: `openssl enc -aes-256-cbc -d -salt -pbkdf2 -in <encrypted> -out <plain> -pass file:<keyfile>`

### Pros

- ✅ **Defense-in-depth**: Encryption + permissions
- ✅ **Backup protection**: Encrypted files safe in backups
- ✅ **UDM-Compatible**: Uses openssl (available on UDM OS)
- ✅ **Standard algorithm**: AES-256-CBC is well-tested
- ✅ **Master key rotation**: Can rotate master key and re-encrypt files

### Cons

- ❌ **Master key exposure**: If master key is compromised, all credentials are compromised
- ❌ **Runtime decryption**: Credentials decrypted in memory at runtime (still visible in process memory)
- ❌ **Key management**: Must securely backup master key separately
- ❌ **Performance**: Small overhead for encryption/decryption
- ❌ **Complexity**: More complex than plain text files

### When to Use

- Multi-user UDM systems
- Environments requiring encrypted backups
- Compliance requirements for encryption at rest
- When defense-in-depth is desired

### Implementation Complexity

**Medium** - Requires openssl integration, key management, and encryption/decryption functions

---

## Option 3: Environment Variables with Secure Wrapper (Current + Enhanced)

### Description

Store credentials in environment variables loaded from a secure file at script startup. File protected by permissions (600). Scripts source the file to load credentials.

### Implementation

```bash
# /data/vpn-monitor/credentials/udm-<name>.env (600 permissions)
export UDM_HOST="192.168.1.1"
export UDM_USERNAME="admin"
export UDM_PASSWORD="password123"
export UDM_PORT="443"
export UDM_SITE="default"
```

### Usage Pattern

```bash
# Load credentials before script execution
source /data/vpn-monitor/credentials/udm-production.env
./scripts/api/list-udm-vpns.sh
```

### Security Model

- **Primary Protection**: File permissions (600)
- **Runtime**: Credentials in environment variables (visible in `/proc/<pid>/environ`)
- **Threat Model**: Protects against file access, but credentials visible in process environment

### Pros

- ✅ **Simple**: Uses existing environment variable pattern
- ✅ **No code changes**: Scripts already support environment variables
- ✅ **Flexible**: Easy to override for testing
- ✅ **Standard pattern**: Common Unix/Linux approach

### Cons

- ❌ **Process visibility**: Credentials visible in `/proc/<pid>/environ`
- ❌ **Shell history**: Risk of credentials in shell history if typed manually
- ❌ **Environment pollution**: Credentials in all child processes
- ❌ **No encryption**: Same vulnerabilities as Option 1

### When to Use

- Quick implementation (minimal code changes)
- Scripts already support environment variables
- Temporary/testing scenarios
- When process memory exposure is acceptable

### Implementation Complexity

**Very Low** - Only requires creating credential files and documenting usage

---

## Option 4: External Secret Management (Most Secure)

### Description

Use external secret management systems (HashiCorp Vault, AWS Secrets Manager, etc.) to store credentials. Application retrieves credentials via API at runtime.

### Implementation

```
Application → API Call → Secret Manager → Credentials
```

### Security Model

- **Primary Protection**: External secret management system
- **Access Control**: Managed by secret manager (RBAC, audit logs)
- **Threat Model**: Protects against local file system compromise, provides centralized management

### Pros

- ✅ **Centralized**: Single source of truth for all credentials
- ✅ **Access control**: Fine-grained permissions and audit trails
- ✅ **Rotation**: Built-in credential rotation support
- ✅ **No local storage**: Credentials never stored on UDM filesystem
- ✅ **Enterprise-grade**: Designed for production environments

### Cons

- ❌ **Complexity**: Requires external infrastructure
- ❌ **Network dependency**: Requires network access to secret manager
- ❌ **Additional dependencies**: May require API clients or libraries
- ❌ **Cost**: May require paid services or infrastructure
- ❌ **UDM compatibility**: May not be available or practical on UDM OS

### When to Use

- Enterprise environments with existing secret management
- Multiple systems needing credential access
- Compliance requirements for centralized secret management
- When UDM has network access to secret manager

### Implementation Complexity

**High** - Requires external infrastructure, API integration, and error handling

---

## Option 5: SSH Key-Based Authentication (For SSH Access)

### Description

Use SSH keys instead of passwords for SSH access to UDMs. Store private keys securely (encrypted) and use SSH agent for key management.

### Implementation

```
/data/vpn-monitor/credentials/
├── ssh-keys/
│   ├── udm-<name>.key        # Encrypted SSH private key (600 permissions)
│   └── udm-<name>.key.pub    # Public key (644 permissions)
└── ssh-agent.sh              # SSH agent wrapper script
```

### Security Model

- **Primary Protection**: SSH key encryption + file permissions
- **Key Management**: SSH agent for runtime key access
- **Threat Model**: Protects against password exposure, uses cryptographic keys

### Pros

- ✅ **No passwords**: Eliminates password storage concerns
- ✅ **Cryptographic**: Uses public-key cryptography
- ✅ **Standard**: SSH key authentication is industry standard
- ✅ **Agent support**: SSH agent manages keys securely
- ✅ **Rotation**: Easy to rotate keys

### Cons

- ❌ **Key storage**: Private keys must still be stored securely
- ❌ **Key compromise**: If private key is compromised, access is compromised
- ❌ **Deployment**: Requires distributing public keys to all UDMs
- ❌ **UDM API**: Only works for SSH, not UDM API (which uses username/password)

### When to Use

- SSH access to UDMs (not API access)
- When password-based authentication is not desired
- Environments already using SSH keys

### Implementation Complexity

**Medium** - Requires SSH key generation, distribution, and agent management

---

## Option 6: Hybrid Approach (Recommended for Most Cases)

### Description

Combine multiple approaches based on sensitivity and use case:
- **System Information**: Store in plain text files (644 permissions) - less sensitive
- **Credentials**: Store encrypted (Option 2) - highly sensitive
- **SSH Access**: Use SSH keys (Option 5) - when applicable
- **Environment Variables**: Support as fallback for testing

### Implementation

```
/data/vpn-monitor/credentials/
├── master.key                # Master encryption key (600)
├── udm-<name>.cred.enc       # Encrypted credentials (600)
├── udm-<name>.info           # System info (unencrypted, 644)
└── ssh-keys/                 # SSH keys (if needed)
    └── udm-<name>.key        # Encrypted SSH key (600)
```

### Security Model

- **Layered Defense**: Multiple security mechanisms
- **Risk-Based**: More sensitive data gets more protection
- **Flexible**: Supports different authentication methods

### Pros

- ✅ **Balanced**: Appropriate security for each data type
- ✅ **Flexible**: Supports multiple authentication methods
- ✅ **Practical**: Balances security and usability
- ✅ **Future-proof**: Can add additional methods as needed

### Cons

- ❌ **Complexity**: Multiple storage mechanisms to manage
- ❌ **Maintenance**: More components to maintain

### When to Use

- Production environments requiring balanced security
- Multiple authentication methods needed
- When different data has different sensitivity levels

### Implementation Complexity

**Medium-High** - Requires implementing multiple storage mechanisms

---

## Comparison Matrix

| Option | Security Level | Complexity | UDM Compatible | Backup Safe | Runtime Memory |
|--------|---------------|------------|----------------|-------------|-----------------|
| Option 1: File Permissions | Low-Medium | Low | ✅ | ❌ | ❌ |
| Option 2: Encryption | Medium-High | Medium | ✅ | ✅ | ❌ |
| Option 3: Environment Variables | Low | Very Low | ✅ | ❌ | ❌ |
| Option 4: External Secret Manager | High | High | ⚠️ | ✅ | ⚠️ |
| Option 5: SSH Keys | Medium-High | Medium | ✅ | ⚠️ | ✅ |
| Option 6: Hybrid | Medium-High | Medium-High | ✅ | ✅ | ⚠️ |

**Legend:**
- ✅ = Yes/Good
- ⚠️ = Partial/Depends
- ❌ = No/Poor

---

## Recommendations by Use Case

### Single UDM, Single User
**Recommended:** Option 1 (File Permissions) or Option 3 (Environment Variables)
- Simple, sufficient security for single-user systems
- Low maintenance overhead

### Multiple UDMs, Single User
**Recommended:** Option 2 (Encryption) or Option 6 (Hybrid)
- Need to store multiple credential sets
- Encryption protects against backup exposure

### Multiple UDMs, Multi-User
**Recommended:** Option 2 (Encryption) or Option 6 (Hybrid)
- Encryption protects against unauthorized user access
- File permissions provide additional layer

### Enterprise/Compliance Requirements
**Recommended:** Option 4 (External Secret Manager) or Option 6 (Hybrid)
- Centralized management
- Audit trails and access control
- Credential rotation support

### Development/Testing
**Recommended:** Option 3 (Environment Variables)
- Quick to set up
- Easy to override
- Minimal security requirements

---

## Implementation Considerations

### File Permissions Best Practices

- **Credential files**: `chmod 600` (owner read/write only)
- **Master keys**: `chmod 600` (owner read/write only)
- **Info files**: `chmod 644` (readable by all, writable by owner)
- **Directory**: `chmod 700` (owner access only)

### Backup Considerations

- **Encrypted files**: Safe to backup (Option 2, Option 6)
- **Plain text files**: Should be excluded from backups or backups encrypted
- **Master keys**: Must be backed up separately and securely
- **SSH keys**: Should be backed up separately from other credentials

### Audit and Logging

- **Log credential access**: Which credential set was accessed, when, by which script
- **Never log values**: Never log passwords, keys, or sensitive values
- **Log failures**: Log authentication failures and access denials
- **Audit trail**: Maintain audit log of credential operations (create, update, delete)

### Key Management

- **Master key generation**: Use `openssl rand -hex 32` for 256-bit keys
- **Key rotation**: Support rotating master key and re-encrypting all files
- **Key backup**: Master keys must be backed up securely (separate from encrypted files)
- **Key storage**: Never store master key with encrypted files in same backup

### Error Handling

- **Permission errors**: Fail gracefully with clear error messages
- **Missing files**: Provide helpful error messages for missing credential files
- **Decryption errors**: Handle decryption failures (corrupted files, wrong key)
- **Invalid formats**: Validate credential file formats before use

---

## Migration Path

### From Current State (Environment Variables)

1. **Phase 1**: Implement Option 1 (File Permissions)
   - Create credentials directory
   - Add credential management functions
   - Update scripts to support credential files
   - Keep environment variable support as fallback

2. **Phase 2**: Add Encryption (Option 2)
   - Add encryption support
   - Provide migration script to encrypt existing files
   - Make encryption optional (can enable/disable)

3. **Phase 3**: Enhance (Option 6 - Hybrid)
   - Add SSH key support if needed
   - Add external secret manager support if needed
   - Refine based on operational experience

### Migration Script Example

```bash
# Migrate from environment variables to credential files
# Usage: migrate-credentials.sh <udm-name> <host> <username> <password> <port> <site>

set_credential "$1" "$2" "$3" "$4" "$5" "$6"
enable_encryption  # Optional: enable encryption
```

---

## Security Best Practices Summary

1. **Never store credentials in code or version control**
2. **Use file permissions as minimum security** (600 for sensitive files)
3. **Consider encryption for multi-user systems** (Option 2)
4. **Separate sensitive and non-sensitive data** (credentials vs. system info)
5. **Backup encrypted files separately from keys**
6. **Log access but never log values**
7. **Support credential rotation**
8. **Validate file formats before use**
9. **Handle errors gracefully**
10. **Document security model and threat assumptions**

---

## References

- [ADR-0016: State File Location](adr/0016-state-file-location-data-vpn-monitor.md) - File storage location decisions
- [ADR-0015: File-Based State Storage](adr/0015-file-based-state-storage.md) - File-based storage patterns
- [SERVER_APP_RECOMMENDATIONS.md](SERVER_APP_RECOMMENDATIONS.md) - Security considerations for server applications
- [ARCHITECTURE.md](ARCHITECTURE.md) - Overall system architecture

---

## Questions to Consider

Before choosing an option, consider:

1. **Who has access to the UDM system?** (single user vs. multi-user)
2. **What is the threat model?** (unauthorized users, root compromise, backup exposure)
3. **How many UDMs need credentials stored?** (single vs. multiple)
4. **What are compliance requirements?** (encryption at rest, audit trails, etc.)
5. **What is the operational complexity tolerance?** (simple vs. enterprise-grade)
6. **Do you need credential rotation?** (manual vs. automated)
7. **What is the backup strategy?** (encrypted backups, separate key storage)

---

**Last Updated:** 2026-01-27
