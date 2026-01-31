#!/bin/bash

# Configuration
PROJECTS_CONFIG="/etc/project-manager/projects.conf"
LOG_FILE="/var/log/project-manager.log"
LOCK_FILE="/var/run/project-manager.lock"

# Log function
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# Lock control function
check_lock() {
    if [ -f "$LOCK_FILE" ]; then
        local pid=$(cat "$LOCK_FILE")
        if ps -p "$pid" > /dev/null 2>&1; then
            log "Script already running (PID: $pid)"
            exit 1
        else
            log "Old lock file is being cleaned"
            rm -f "$LOCK_FILE"
        fi
    fi
    echo $$ > "$LOCK_FILE"
}

# Lock cleanup function
cleanup() {
    rm -f "$LOCK_FILE"
    log "Script terminated"
}

# Trap cleanup on exit
trap cleanup EXIT

# Check if screen session exists
check_screen_session() {
    screen -list | grep -q "^[[:space:]]*[0-9]*\.$1[[:space:]]"
}

# Start project function
start_project() {
    local project_name="$1"
    local project_path="$2"
    local start_command="$3"
    local user_name="$4"
    
    if check_screen_session "$project_name"; then
        log "Project '$project_name' is already running"
        return 0
    fi
    
    log "Starting project: $project_name"
    
    # Start screen session as user
    if [ -n "$user_name" ] && [ "$user_name" != "root" ]; then
        sudo -u "$user_name" screen -dmS "$project_name" bash -c "cd '$project_path' && $start_command"
    else
        screen -dmS "$project_name" bash -c "cd '$project_path' && $start_command"
    fi
    
    sleep 2
    
    if check_screen_session "$project_name"; then
        log "Project '$project_name' started successfully"
    else
        log "ERROR: Project '$project_name' could not be started"
        return 1
    fi
}

# Stop project function
stop_project() {
    local project_name="$1"
    
    if check_screen_session "$project_name"; then
        screen -S "$project_name" -X quit
        log "Project '$project_name' stopped"
    else
        log "Project '$project_name' is not running"
    fi
}

# Check project status function
status_project() {
    local project_name="$1"
    
    if check_screen_session "$project_name"; then
        echo "✓ $project_name - Running"
    else
        echo "✗ $project_name - Stopped"
    fi
}

# Start all projects
start_all_projects() {
    log "Starting all projects..."
    
    if [ ! -f "$PROJECTS_CONFIG" ]; then
        log "ERROR: Configuration file not found: $PROJECTS_CONFIG"
        exit 1
    fi
    
    while IFS='|' read -r project_name project_path start_command user_name || [ -n "$project_name" ]; do
        # Skip empty lines and comments
        if [[ -z "$project_name" || "$project_name" =~ ^[[:space:]]*# ]]; then
            continue
        fi
        
        start_project "$project_name" "$project_path" "$start_command" "$user_name"
    done < "$PROJECTS_CONFIG"
    
    log "All projects have been started"
}

# Stop all projects
stop_all_projects() {
    log "Stopping all projects..."
    
    if [ ! -f "$PROJECTS_CONFIG" ]; then
        log "ERROR: Configuration file not found: $PROJECTS_CONFIG"
        exit 1
    fi
    
    while IFS='|' read -r project_name project_path start_command user_name || [ -n "$project_name" ]; do
        if [[ -z "$project_name" || "$project_name" =~ ^[[:space:]]*# ]]; then
            continue
        fi
        
        stop_project "$project_name"
    done < "$PROJECTS_CONFIG"
    
    log "All projects have been stopped"
}

# Show project statuses
show_status() {
    echo "Project Statuses:"
    echo "==============="
    
    if [ ! -f "$PROJECTS_CONFIG" ]; then
        echo "ERROR: Configuration file not found: $PROJECTS_CONFIG"
        exit 1
    fi
    
    while IFS='|' read -r project_name project_path start_command user_name || [ -n "$project_name" ]; do
        if [[ -z "$project_name" || "$project_name" =~ ^[[:space:]]*# ]]; then
            continue
        fi
        
        status_project "$project_name"
    done < "$PROJECTS_CONFIG"
    
    echo ""
    echo "Active screen sessions:"
    screen -list
}

# Help function
show_help() {
    echo "Usage: $0 [command]"
    echo ""
    echo "Commands:"
    echo "  start     - Start all projects"
    echo "  stop      - Stop all projects"
    echo "  restart   - Restart all projects"
    echo "  status    - Show project statuses"
    echo "  help      - Show this help message"
    echo ""
    echo "Configuration file: $PROJECTS_CONFIG"
    echo "Log file: $LOG_FILE"
}

# Main function
main() {
    check_lock
    
    case "${1:-start}" in
        start)
            start_all_projects
            ;;
        stop)
            stop_all_projects
            ;;
        restart)
            stop_all_projects
            sleep 3
            start_all_projects
            ;;
        status)
            show_status
            ;;
        help|--help|-h)
            show_help
            ;;
        *)
            echo "Unknown command: $1"
            show_help
            exit 1
            ;;
    esac
}

# Run script
main "$@"
