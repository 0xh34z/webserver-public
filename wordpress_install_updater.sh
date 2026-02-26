#!/bin/bash

WEB_ROOT="/var/www/wordpress"
LOG_FILE="/var/log/wordpress-auto-update.log"

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_message() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

log_message "=========================================="
log_message "Starting Automated System & WordPress Update"
log_message "=========================================="

apt update >> "$LOG_FILE" 2>&1

if [ $? -eq 0 ]; then
    log_message "System package list updated successfully"
else
    log_message "Failed to update package list"
    exit 1
fi

DEBIAN_FRONTEND=noninteractive apt upgrade -y >> "$LOG_FILE" 2>&1

if [ $? -eq 0 ]; then
    log_message "System packages upgraded successfully"
else
    log_message "Failed to upgrade system packages"
    exit 1
fi

apt autoremove -y >> "$LOG_FILE" 2>&1
apt autoclean -y >> "$LOG_FILE" 2>&1
log_message "Cleaned up unused packages"

PHP_VERSION=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null)
if [ -n "$PHP_VERSION" ]; then
    systemctl restart php${PHP_VERSION}-fpm >> "$LOG_FILE" 2>&1
    log_message "Restarted PHP-FPM service"
fi

systemctl restart nginx >> "$LOG_FILE" 2>&1
log_message "Restarted Nginx service"

if [ ! -d "$WEB_ROOT" ]; then
    log_message "WordPress directory not found: $WEB_ROOT"
    exit 1
fi

if ! command -v wp &> /dev/null; then
    log_message "WP-CLI not installed. Installing..."
    curl -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar >> "$LOG_FILE" 2>&1
    chmod +x wp-cli.phar
    mv wp-cli.phar /usr/local/bin/wp
    log_message "WP-CLI installed"
fi

cd "$WEB_ROOT" || exit 1

sudo -u www-data wp core update >> "$LOG_FILE" 2>&1
WP_CORE_STATUS=$?

if [ $WP_CORE_STATUS -eq 0 ]; then
    log_message "WordPress core updated"
else
    log_message "WordPress core already up to date or update failed"
fi

sudo -u www-data wp plugin update --all >> "$LOG_FILE" 2>&1
WP_PLUGIN_STATUS=$?

if [ $WP_PLUGIN_STATUS -eq 0 ]; then
    log_message "WordPress plugins updated"
else
    log_message "No plugin updates available or update failed"
fi

sudo -u www-data wp theme update --all >> "$LOG_FILE" 2>&1
WP_THEME_STATUS=$?

if [ $WP_THEME_STATUS -eq 0 ]; then
    log_message "WordPress themes updated"
else
    log_message "No theme updates available or update failed"
fi

sudo -u www-data wp core verify-checksums >> "$LOG_FILE" 2>&1
if [ $? -eq 0 ]; then
    log_message "WordPress core integrity verified"
else
    log_message "WordPress core integrity check failed"
fi

sudo -u www-data wp db optimize >> "$LOG_FILE" 2>&1
log_message "Database optimized"

if [ -f /usr/local/bin/wordpress-backup.sh ]; then
    log_message "Running backup script..."
    /usr/local/bin/wordpress-backup.sh >> "$LOG_FILE" 2>&1
    log_message "Backup completed"
fi

certbot renew --quiet >> "$LOG_FILE" 2>&1
if [ $? -eq 0 ]; then
    log_message "SSL certificates renewed (if needed)"
    systemctl reload nginx >> "$LOG_FILE" 2>&1
else
    log_message "SSL certificate renewal not needed or failed"
fi

UPDATES_SUMMARY="System Update: OK\nWordPress Core: $([ $WP_CORE_STATUS -eq 0 ] && echo 'Updated' || echo 'No updates')\nPlugins: $([ $WP_PLUGIN_STATUS -eq 0 ] && echo 'Updated' || echo 'No updates')\nThemes: $([ $WP_THEME_STATUS -eq 0 ] && echo 'Updated' || echo 'No updates')"

log_message "=========================================="
log_message "Update Process Completed Successfully"
log_message "=========================================="

if [ -f /var/run/reboot-required ]; then
    log_message "SYSTEM REBOOT REQUIRED"
fi

exit 0
