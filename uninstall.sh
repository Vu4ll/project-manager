#!/bin/bash

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

echo_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

echo_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Root control
if [[ $EUID -ne 0 ]]; then
   echo_error "This script must be run as root"
   exit 1
fi

echo_warn "Project Manager uninstallation is starting..."
echo ""
read -p "Are you sure you want to uninstall Project Manager? (y/N): " -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo_info "Uninstallation cancelled."
    exit 0
fi

# Stop and disable service
if systemctl is-active --quiet project-manager.service; then
    echo_info "Stopping project-manager service..."
    systemctl stop project-manager.service
fi

if systemctl is-enabled --quiet project-manager.service 2>/dev/null; then
    echo_info "Disabling project-manager service..."
    systemctl disable project-manager.service
fi

# Stop all running processes managed by project-manager
echo_info "Stopping all managed project processes..."
if [ -f /usr/local/bin/project-manager.sh ]; then
    /usr/local/bin/project-manager.sh stop 2>/dev/null || true
fi

# Remove systemd service
if [ -f /etc/systemd/system/project-manager.service ]; then
    echo_info "Removing systemd service..."
    rm -f /etc/systemd/system/project-manager.service
    systemctl daemon-reload
fi

# Remove main script
if [ -f /usr/local/bin/project-manager.sh ]; then
    echo_info "Removing main script..."
    rm -f /usr/local/bin/project-manager.sh
fi

# Remove logrotate configuration
if [ -f /etc/logrotate.d/project-manager ]; then
    echo_info "Removing logrotate configuration..."
    rm -f /etc/logrotate.d/project-manager
fi

# Ask about configuration and log files
echo ""
read -p "Do you want to remove configuration files in /etc/project-manager? (y/N): " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    if [ -d /etc/project-manager ]; then
        echo_info "Removing configuration directory..."
        rm -rf /etc/project-manager
    fi
else
    echo_info "Configuration files preserved in /etc/project-manager"
fi

echo ""
read -p "Do you want to remove log file /var/log/project-manager.log? (y/N): " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    if [ -f /var/log/project-manager.log ]; then
        echo_info "Removing log file..."
        rm -f /var/log/project-manager.log
    fi
else
    echo_info "Log file preserved in /var/log/project-manager.log"
fi

echo ""
read -p "Do you want to remove application logs in /var/log/project-manager? (y/N): " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    if [ -d /var/log/project-manager ]; then
        echo_info "Removing application log directory..."
        rm -rf /var/log/project-manager
    fi
else
    echo_info "Application logs preserved in /var/log/project-manager"
fi

echo ""
read -p "Do you want to remove runtime PID files in /run/project-manager? (y/N): " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    if [ -d /run/project-manager ]; then
        echo_info "Removing runtime directory..."
        rm -rf /run/project-manager
    fi
else
    echo_info "Runtime files preserved in /run/project-manager"
fi

echo ""
echo_info "Uninstallation completed!"
echo ""
echo_info "Note: The 'util-linux' and 'sudo' packages were not removed as they may be used by other applications."
