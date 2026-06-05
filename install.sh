#!/bin/bash

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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

echo_info "Project Manager installation is starting..."

echo_info "Checking required packages..."
if ! command -v flock &> /dev/null; then
    echo_info "Installing util-linux package (flock)..."
    apt-get update
    apt-get install -y util-linux
fi

if ! command -v sudo &> /dev/null; then
    echo_info "Installing sudo package..."
    apt-get update
    apt-get install -y sudo
fi

# Creating directories
echo_info "Creating directories..."
mkdir -p /etc/project-manager
mkdir -p /run/project-manager
mkdir -p /var/log/project-manager
mkdir -p /opt/project-manager/projects

# Copying main script
echo_info "Copying main script..."
cp "$SCRIPT_DIR/project-manager.sh" /usr/local/bin/
chmod +x /usr/local/bin/project-manager.sh

# Copying configuration file (if not exists)
if [ ! -f /etc/project-manager/projects.conf ]; then
    echo_info "Creating configuration file..."
    cp "$SCRIPT_DIR/projects.conf" /etc/project-manager/
    echo_warn "Edit the configuration file: /etc/project-manager/projects.conf"
else
    echo_info "Existing configuration file is preserved"
fi

# Installing systemd service
echo_info "Installing systemd service..."
cp "$SCRIPT_DIR/project-manager.service" /etc/systemd/system/
systemctl daemon-reload
systemctl enable project-manager.service

# Creating log file
touch /var/log/project-manager.log
chmod 644 /var/log/project-manager.log

# Logrotate configuration
cat > /etc/logrotate.d/project-manager << 'EOF'
/var/log/project-manager.log {
    daily
    rotate 30
    compress
    delaycompress
    missingok
    notifempty
    create 644 root root
}
EOF

echo_info "Installation completed!"
echo ""
echo_info "Next steps:"
echo "1. Edit the configuration file: /etc/project-manager/projects.conf"
echo "2. Start the service: systemctl start project-manager.service"
echo "3. Check the status: systemctl status project-manager.service"
echo "4. Run manually: project-manager.sh status"
echo ""
echo_info "Useful commands:"
echo "- project-manager.sh start    : Start all projects"
echo "- project-manager.sh stop     : Stop all projects"
echo "- project-manager.sh status   : Show statuses"
echo "- project-manager.sh restart  : Restart"
echo "- project-manager.sh delete   : Unregister project"
echo "- project-manager.sh clean-path : Safe recursive delete"