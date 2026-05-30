# Project Manager

A lightweight, robust, thread-safe, and highly customizable process supervisor and manager written in pure Bash. It allows you to run, monitor, stop, and restart any native application background processes (like Node.js, Python, Go, Java, or binary executables) on Linux systems safely.

## Features

- **Process Supervision:** Daemonizes and manages background processes using standard Linux tools (`setsid`, `sudo`, `kill`).
- **Thread-Safety:** Uses advisory file locks (`flock`) to prevent race conditions during concurrent operations.
- **Security Protections:** Validates process names, limits users, and enforces path boundaries during file deletions to prevent arbitrary directory removal.
- **Configurability:** All paths (configs, PIDs, logs, workspace directories) are configurable via environment variables or fall back to standard defaults.
- **Centralized Logs:** Centralizes management logs and maps stdout/stderr of supervised processes to separate log files.

## Directory Structure

By default, the script works with the following hierarchy:
- **Config File:** `/etc/project-manager/projects.conf` (Format: `name|path|command|run_user`)
- **PIDs:** `/run/project-manager/`
- **Logs:** `/var/log/project-manager/`
- **Projects Base Dirs:** `/opt/dockerpanel/projects/` (can be configured via `PROJECT_MANAGER_PROJECTS_DIR`)

## Environment Variables

You can customize the script's behavior using the following environment variables:

| Variable | Description | Default |
|---|---|---|
| `PROJECT_MANAGER_CONFIG` | Path to the projects INI-like database | `/etc/project-manager/projects.conf` |
| `PROJECT_MANAGER_RUN_DIR` | Directory where `.pid` files are stored | `/run/project-manager` |
| `PROJECT_MANAGER_LOG_DIR` | Directory where application logs are stored | `/var/log/project-manager` |
| `PROJECT_MANAGER_LOG_FILE` | Central activity log file for the manager | `/var/log/project-manager.log` |
| `PROJECT_MANAGER_PROJECTS_DIR` | Boundary directory allowed for automated deletion | `/opt/dockerpanel/projects` |

## Usage

```bash
# Start a specific project or all projects
project-manager.sh start [project_name]

# Stop a project or all projects
project-manager.sh stop [project_name]

# Restart a project or all projects
project-manager.sh restart [project_name]

# Check running status and PIDs
project-manager.sh status [project_name]

# Stop and delete a project (safely removes its base workspace if configured)
project-manager.sh delete project_name
```