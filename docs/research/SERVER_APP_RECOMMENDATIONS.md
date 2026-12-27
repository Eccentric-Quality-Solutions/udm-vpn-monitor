# Management Server Application - Recommendations

## Overview

This document describes **remaining work** for a long-lived management server application to deploy, monitor, and manage the UDM VPN Monitor across multiple UniFi Dream Machines (UDMs).

The original full proposal (including features since implemented as Bash fleet scripts) is preserved in [SERVER_APP_RECOMMENDATION_ORIGINAL.md](SERVER_APP_RECOMMENDATION_ORIGINAL.md).

## Already Implemented (Bash Fleet Scripts)

The repo already covers much of the operator workflow via `manage/` without a dedicated long-lived server process. Operator how-to: [MANAGEMENT_SERVER.md](../MANAGEMENT_SERVER.md). OpenSpec specs under `openspec/specs/` document several of these capabilities.

| Area | Script(s) | What it covers |
|------|-----------|----------------|
| **Deployment** | `deploy-to-udm.sh`, `deploy-to-udms.sh`, `deploy-registry.sh` | SSH/SCP deploy, batch fleet deploy, skip-if-same-version, flat-file deployment registry, deploy logging, `--dry-run` |
| **Package prep** | `scripts/prepare_install_package.sh` | Zip/tar install packages from repo |
| **Health / inventory** | `status-udms.sh` | Live version, operating mode, cron presence, registry drift, fleet summary, `--dry-run` |
| **Log collection** | `centralize-logs.sh` | On-demand SCP pull of `vpn-monitor.log`, crontab fetch, `still-running` cron check, tar.gz archive |
| **Config backup / restore** | `pull-config-from-udms.sh`, `push-config-to-udms.sh` | Pull to `configs/<host>/`, push with timestamped remote + controller backups, remote `check-config.sh` validation, `--dry-run` |
| **Remote control** | `control-remote-udm.sh` | Remote stop/pause/resume/status via `vpn-monitor-control.sh` |
| **Remote uninstall** | `uninstall-from-udm.sh`, `uninstall-from-udms.sh` | Batch uninstall over SSH |
| **SSH transport** | `lib/ssh_control.sh`, `lib/config_fleet_common.sh` | ControlMaster reuse, fleet config parsing, per-host bind IP |

**Fleet config format:** `deploy-udms.conf` / `control-udms.conf` (one `host [bind_ip]` per line). See `manage/deploy-udms.conf.example`.

**Not yet covered by fleet scripts:** a persistent server, database inventory, scheduled background jobs, web UI, REST API, unified CLI, alerting, log search, parallel deploy orchestration, rollback, or deployment groups beyond separate config files.

**Stage-1 milestone (no server required):** Treat `manage/` as the control plane. Fresh installs default to **observe-only**. Prove deploy, mode control, config pull/push, and log centralization with the checklist in [CONTROL_PLANE_ACCEPTANCE.md](../scripts/CONTROL_PLANE_ACCEPTANCE.md) before enabling recovery (`start`) on a canary. A long-lived management server (Phases A–E below) remains deferred until that loop is trusted and automation beyond one-off scripts is needed.

## Remaining Requirements Summary

The server application should still provide:

1. **Persistent orchestration** — long-lived service that wraps existing fleet scripts (or reuses their SSH patterns) instead of one-off manual runs
2. **Scheduled operations** — automated log collection, health polling, and config backups on a cadence
3. **Centralized state** — SQLite/PostgreSQL for UDM inventory, deployment history, health time series, and log-collection offsets
4. **Web UI and REST API** — dashboard, log viewer, deploy/backup interfaces
5. **Alerting and search** — notifications on failures; cross-fleet log search and filtering
6. **Advanced deploy features** — parallel deploy with concurrency limits, deployment groups, rollback

## Technology Stack Recommendations

### Primary Recommendation: Python

**Why Python:**
- **Excellent SSH libraries**: `paramiko`, `fabric`, `asyncssh` for SSH/SCP operations
- **Web frameworks**: Flask (simple) or FastAPI (modern, async) for web UI
- **Rapid development**: Quick to prototype and iterate
- **Rich ecosystem**: Libraries for scheduling, monitoring, data visualization
- **CLI support**: Built-in `argparse` or `click` for command-line interface
- **Ubuntu compatibility**: Python 3.x is standard on Ubuntu servers

**Key Libraries:**
- `paramiko` or `asyncssh` - SSH/SCP operations
- `fastapi` + `uvicorn` - Modern async web framework (or Flask for simpler needs)
- `sqlite3` or `sqlalchemy` - Local database for UDM inventory, deployment history
- `schedule` or `apscheduler` - Task scheduling (periodic health checks, log collection)
- `jinja2` - Template rendering for web UI
- `click` or `argparse` - CLI interface

### Alternative: Go

**Why Go:**
- **Single binary deployment**: Easy to deploy, no dependencies
- **Excellent performance**: Fast execution, low memory footprint
- **Concurrent operations**: Built-in goroutines for parallel UDM operations
- **SSH support**: `golang.org/x/crypto/ssh` package
- **CLI-friendly**: Built-in flag package, or `cobra` for advanced CLI

**Trade-offs:**
- More verbose than Python for rapid development
- Web UI requires additional framework (Gin, Echo, or standard library)
- Less mature ecosystem for some tasks (though growing)

### Not Recommended as the Primary Server Stack: Bash

**Why not Bash for the full management server:**
- **No native web stack**: A dashboard or REST API needs an external HTTP server (CGI, `socat`, or a separate process written in another language)
- **State and history are awkward**: UDM inventory, deployment history, and health-check time series are much easier in SQLite/PostgreSQL with Python or Go than in shell plus flat files
- **Concurrency is manual**: Parallel SSH to many UDMs requires background jobs, ControlMaster sockets, and careful error aggregation (`manage/lib/ssh_control.sh` already shows the complexity)
- **Long-running services**: Scheduled log collection, health polling, and alerting fit poorly in cron-only shell; a daemon or application runtime is simpler
- **Operational fragility**: SSH/SCP edge cases (auth, timeouts, partial transfers) are harder to handle robustly without library support

**Where Bash still fits:**
- **Fleet CLI scripts** already in this repo (see table above)
- **Thin wrappers** invoked by a Python/Go server (package prep, one-off deploy, log pull)
- **Operator workflows** from a laptop or CI job without standing up a full server

**Practical split:** Use Bash for what this repo already does well (SSH fleet operations from the repo root). Use Python or Go when you need persistent state, a web UI, scheduled background work, and a single long-lived service.

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────┐
│                    Management Server                         │
│  ┌──────────────┐  ┌──────────────┐  ┌──────────────┐      │
│  │   Web UI     │  │   CLI Tool   │  │   REST API   │      │
│  └──────┬───────┘  └──────┬───────┘  └──────┬───────┘      │
│         │                 │                  │               │
│         └─────────────────┼──────────────────┘               │
│                           │                                   │
│                  ┌────────▼────────┐                         │
│                  │  Core Services  │                         │
│                  │  - Scheduler   │                         │
│                  │  - Alerting    │                         │
│                  │  - Search      │                         │
│                  └────────┬───────┘                         │
│                           │                                   │
│                  ┌────────▼────────┐                         │
│                  │  UDM Manager   │                         │
│                  │ (orchestrates  │                         │
│                  │  manage/*.sh)  │                         │
│                  └────────┬───────┘                         │
└───────────────────────────┼───────────────────────────────────┘
                            │
        ┌───────────────────┼───────────────────┐
        │                   │                   │
   ┌────▼────┐         ┌────▼────┐        ┌────▼────┐
   │  UDM 1  │         │  UDM 2  │        │  UDM N  │
   │  SSH    │         │  SSH    │        │  SSH    │
   └─────────┘         └─────────┘        └─────────┘
```

## Remaining Feature Gaps

### 1. Deployment — Server-Side Additions

**Already covered by Bash:** single/batch deploy, registry skip, SCP install flow, deploy logging.

**Still needed:**
- Parallel deployment with configurable concurrency limits
- Named deployment groups (e.g. "production", "staging") in server inventory, not just separate conf files
- Rollback to previous package version
- Deployment history in a queryable database (registry is a flat TSV today)
- Pre-deployment validation beyond version skip (package integrity, host readiness)

### 2. Log Collection — Server-Side Additions

**Already covered by Bash:** on-demand pull of `vpn-monitor.log`, crontab sidecar, tar.gz archive via `centralize-logs.sh`.

**Still needed:**
- Scheduled collection (hourly/daily) without manual script runs
- Incremental collection (track last byte offset per host/file)
- Collect `vpn-keepalive.log` and optional `journalctl -u vpn-keepalive`
- Persistent dated storage layout on the server (not `/tmp`-only)
- Log rotation handling (`.old` files)
- Retention policies and compression of aged logs
- Cross-fleet log search and filtering (CLI and web)
- Real-time tail in web UI

### 3. Health Monitoring — Server-Side Additions

**Already covered by Bash:** `status-udms.sh` reports version, mode, cron, registry drift, reachability.

**Still needed:**
- Keepalive daemon check (`systemctl status vpn-keepalive`)
- Recent log activity (mtime) and ERROR/WARNING pattern parsing
- Optional UDM system checks: disk space, uptime, CPU/memory
- Periodic automated polling on a schedule
- Health status levels (healthy / warning / critical / unknown) stored over time
- Alerting (email, webhook, in-app)
- Health dashboard and trends (web UI)

### 4. Configuration Backup — Server-Side Additions

**Already covered by Bash:** pull/push workflow, timestamped backups, remote validation, controller-side backup tree under `configs/backups/`.

**Still needed:**
- Scheduled automatic backups
- Optional state-directory backup for full restore
- Fleet-wide config comparison (today `compare-config.sh` compares template vs one file, not UDM-to-UDM)
- Backup scheduling UI and restore workflow in web app

## Implementation Phases (Remaining)

### Phase A: Server Foundation

**Priority: Essential**

**Features:**
- Choose stack (Python + FastAPI recommended)
- UDM inventory in SQLite (hostname, IP, SSH creds, group)
- Wrap existing `manage/*.sh` for deploy, status, pull/push, centralize-logs
- Unified CLI (`udm-manager`) delegating to server or scripts

**Estimated Complexity:** Medium

### Phase B: Scheduling and Database History

**Priority: High**

**Features:**
- Scheduled log collection, health checks, config backups
- Migrate deployment registry and health results into database
- Incremental log offsets

**Estimated Complexity:** Medium

### Phase C: Alerting and Search

**Priority: High**

**Features:**
- Log search across fleet
- Alert rules on health failures and deploy errors
- Email/webhook notifications

**Estimated Complexity:** Medium

### Phase D: Advanced Deployment

**Priority: Medium**

**Features:**
- Parallel deploy with limits
- Deployment groups
- Rollback

**Estimated Complexity:** Medium

### Phase E: Web UI

**Priority: Medium (after Phases A–C)**

**Features:**
- Dashboard (health, recent deploys, alerts)
- Deployment interface with progress
- Log viewer with search/tail
- Backup/restore and config comparison pages
- REST API for all operations

**Estimated Complexity:** High

## Project Structure (Python Example)

```
udm-management-server/
├── README.md
├── requirements.txt
├── setup.py
├── config/
│   ├── config.yaml          # Server configuration
│   └── udms.yaml            # UDM inventory (optional; may migrate to DB)
├── src/
│   ├── __init__.py
│   ├── main.py              # CLI entry point
│   ├── api/
│   │   ├── __init__.py
│   │   └── routes.py        # REST API routes
│   ├── core/
│   │   ├── __init__.py
│   │   ├── scheduler.py     # Cron-like jobs
│   │   ├── alert.py         # Alerting
│   │   └── search.py        # Log search
│   ├── models/
│   │   ├── __init__.py
│   │   ├── udm.py           # UDM model
│   │   └── deployment.py    # Deployment model
│   ├── utils/
│   │   ├── __init__.py
│   │   ├── ssh.py           # SSH/SCP utilities (or subprocess to manage/*.sh)
│   │   └── database.py      # Database utilities
│   └── web/
│       ├── __init__.py
│       ├── app.py           # Web application
│       └── templates/       # HTML templates
├── data/
│   ├── logs/                # Collected logs
│   ├── backups/             # Configuration backups
│   └── database.db          # SQLite database
└── tests/
    └── test_*.py
```

## Security Considerations

### SSH Authentication

**Recommended: SSH Keys**
- Generate SSH key pair on server
- Distribute public key to all UDMs
- Store private key securely (encrypted at rest)
- Use SSH agent for key management

**Alternative: Password Authentication**
- Store passwords encrypted (use `cryptography` library)
- Support per-UDM passwords
- Rotate passwords regularly

### Credential Storage

- **Never store credentials in code**
- Use environment variables or encrypted config files
- Consider using `python-keyring` or similar for secure storage
- Support for external secret management (HashiCorp Vault, AWS Secrets Manager)
- See also [CREDENTIAL_STORAGE_RECOMMENDATIONS.md](CREDENTIAL_STORAGE_RECOMMENDATIONS.md)

### Network Security

- Server should be on secure network
- Consider VPN or firewall rules for server access
- Use SSH key-based authentication (disable password auth if possible)
- Rate limiting for API endpoints

### Data Protection

- Encrypt backups at rest
- Secure log storage (access controls)
- Audit logging for all operations

## Database Schema (SQLite Example)

```sql
-- UDM inventory
CREATE TABLE udms (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT UNIQUE NOT NULL,
    hostname TEXT NOT NULL,
    ip_address TEXT NOT NULL,
    ssh_port INTEGER DEFAULT 22,
    ssh_username TEXT DEFAULT 'root',
    ssh_key_path TEXT,
    ssh_password_encrypted TEXT,
    group_name TEXT,
    notes TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- Deployment history
CREATE TABLE deployments (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    udm_id INTEGER NOT NULL,
    package_version TEXT,
    package_path TEXT,
    status TEXT NOT NULL,  -- 'success', 'failed', 'in_progress'
    error_message TEXT,
    deployed_by TEXT,
    deployed_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (udm_id) REFERENCES udms(id)
);

-- Health checks
CREATE TABLE health_checks (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    udm_id INTEGER NOT NULL,
    check_type TEXT NOT NULL,  -- 'app_installed', 'cron_active', 'daemon_running', etc.
    status TEXT NOT NULL,  -- 'healthy', 'warning', 'critical', 'unknown'
    message TEXT,
    checked_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (udm_id) REFERENCES udms(id)
);

-- Log collection tracking
CREATE TABLE log_collections (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    udm_id INTEGER NOT NULL,
    log_file TEXT NOT NULL,
    last_position INTEGER DEFAULT 0,
    last_collected_at TIMESTAMP,
    FOREIGN KEY (udm_id) REFERENCES udms(id)
);
```

## CLI Interface Examples (Server — Beyond Existing Scripts)

Existing fleet scripts cover deploy, status, pull/push, and log centralization today. The unified server CLI would add inventory management, scheduling, search, and alerting:

```bash
# UDM inventory (new — not in manage/*.sh)
udm-manager udm add --name udm-1 --ip 192.168.1.1 --ssh-key ~/.ssh/id_rsa
udm-manager udm list
udm-manager udm remove udm-1

# Deployment (wraps deploy-to-udms.sh + DB history)
udm-manager deploy --all --package udm-vpn-monitor.zip
udm-manager deploy --group production --package udm-vpn-monitor.zip
udm-manager deploy --dry-run udm-1
udm-manager deploy rollback udm-1

# Logs (wraps centralize-logs.sh + search index)
udm-manager logs udm-1 --tail
udm-manager logs --all --search "ERROR"
udm-manager logs collect --all --schedule hourly

# Health (wraps status-udms.sh + extended checks + history)
udm-manager health-check --all
udm-manager alerts list

# Backup (wraps pull/push + scheduling)
udm-manager backup --all --schedule daily
udm-manager backup list udm-1
udm-manager config compare --all
```

## Web UI Features

### Dashboard
- Overview of all UDMs with health status
- Recent deployments
- Recent alerts/warnings
- Quick actions (deploy, backup, view logs)

### Deployment Page
- Select UDM(s) or group
- Upload package or select from list
- Deploy button with progress indicator
- Deployment history table

### Logs Page
- Select UDM
- Log viewer with search/filter
- Real-time log tailing
- Export logs

### Health Page
- Health status for all UDMs
- Detailed health check results
- Alert history
- Health trends over time

### Backup Page
- List backups for each UDM
- Restore interface
- Compare configs between UDMs
- Backup scheduling

## Deployment Strategy

### Server Deployment

**Option 1: Standalone Python Application**
- Install Python 3.8+ on Ubuntu server
- Install dependencies: `pip install -r requirements.txt`
- Run as systemd service
- Store data in `/opt/udm-manager/` or `/var/lib/udm-manager/`

**Option 2: Docker Container**
- Package as Docker image
- Use volumes for data persistence
- Easier deployment and updates

**Option 3: Python Package**
- Install via pip: `pip install udm-manager`
- Configuration in `/etc/udm-manager/`
- Data in `/var/lib/udm-manager/`

### Service Management

**Systemd Service Example:**
```ini
[Unit]
Description=UDM Management Server
After=network.target

[Service]
Type=simple
User=udm-manager
WorkingDirectory=/opt/udm-manager
ExecStart=/usr/bin/python3 /opt/udm-manager/src/main.py --daemon
Restart=always

[Install]
WantedBy=multi-user.target
```

## Next Steps

1. **Choose technology stack** (recommend Python with FastAPI)
2. **Set up project structure**
3. **Implement Phase A** — inventory DB + wrapper around existing `manage/` tools
4. **Test with single UDM**, then fleet
5. **Add scheduling (Phase B), alerting/search (Phase C), web UI (Phase E)**

## Additional Considerations

### Integration with Existing Codebase

- **Reuse fleet scripts**: `manage/` already provides Bash-based deploy, status, log centralization, and config push/pull — a server app should orchestrate these rather than reimplement SSH logic
- **Reuse package prep**: The server can call `prepare_install_package.sh` to create packages
- **Share config schema**: Use same config validation as VPN Monitor
- **Log format**: Parse VPN Monitor logs using existing log format
- **OpenSpec**: Fleet status, remote config pull/push, remote control, and remote uninstall are specified under `openspec/specs/`

### Scalability

- **Concurrent operations**: Use async/threading for parallel UDM operations
- **Rate limiting**: Limit concurrent SSH connections to avoid overwhelming UDMs
- **Queue system**: Use task queue (Celery, RQ) for large deployments

### Monitoring the Management Server

- **Server health**: Monitor the management server itself
- **Deployment metrics**: Track deployment success rates, durations
- **Log collection metrics**: Track collection success, log sizes
- **Alerting**: Alert on server failures or deployment issues

## References

- **Original full proposal**: [SERVER_APP_RECOMMENDATION_ORIGINAL.md](SERVER_APP_RECOMMENDATION_ORIGINAL.md)
- **Fleet script docs**: [CENTRALIZE_LOGS.md](../scripts/CENTRALIZE_LOGS.md)
- **SSH Libraries**:
  - Python: `paramiko`, `asyncssh`, `fabric`
  - Go: `golang.org/x/crypto/ssh`
- **Web Frameworks**:
  - Python: Flask, FastAPI
  - Go: Gin, Echo
- **CLI Frameworks**:
  - Python: `click`, `argparse`
  - Go: `cobra`, `urfave/cli`
