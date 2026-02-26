#!/bin/bash

USER=""
SHARED_PASSWORD="$(openssl rand -base64 16)"

DOMAIN=""
EMAIL=""
MYSQL_ROOT_PASSWORD="${SHARED_PASSWORD}"
WP_DB_NAME=""
WP_DB_USER="${USER}"
WP_DB_PASSWORD="${SHARED_PASSWORD}"
WEB_ROOT="/var/www/wordpress"
PHPMYADMIN_ALIAS=""

WP_ADMIN_USER="${USER}"
WP_ADMIN_PASSWORD="${SHARED_PASSWORD}"
WP_ADMIN_EMAIL="${EMAIL}"
WP_SITE_TITLE=""

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${GREEN}=== STARTING WORDPRESS + NGINX + PHP + MariaDB + SSL INSTALLATION ===${NC}"

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}ERROR: Dit script moet als root worden uitgevoerd (gebruik sudo)${NC}"
    exit 1
fi

echo -e "${GREEN}--> Updating system...${NC}"
apt update && apt upgrade -y

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}ERROR: Dit script moet als root worden uitgevoerd (gebruik sudo)${NC}"
    exit 1
fi

if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}ERROR: Dit script moet als root worden uitgevoerd (gebruik sudo)${NC}"
    exit 1
fi

echo -e "${GREEN}--> Installing MariaDB Server...${NC}"
apt install mariadb-server -y

mysql -e "ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "DELETE FROM mysql.user WHERE User='';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "DROP DATABASE IF EXISTS test;"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "FLUSH PRIVILEGES;"

echo -e "${GREEN}--> Creating WordPress Database...${NC}"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "CREATE DATABASE ${WP_DB_NAME} DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "CREATE USER '${WP_DB_USER}'@'localhost' IDENTIFIED BY '${WP_DB_PASSWORD}';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "GRANT ALL PRIVILEGES ON ${WP_DB_NAME}.* TO '${WP_DB_USER}'@'localhost';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "FLUSH PRIVILEGES;"

echo -e "${GREEN}--> Installing Nginx & PHP with WordPress requirements...${NC}"
apt install nginx php-fpm php-mysql php-mbstring php-zip php-gd php-json php-curl php-xml php-imagick php-intl php-soap -y


PHP_VERSION=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
PHP_SOCKET="unix:/run/php/php${PHP_VERSION}-fpm.sock"
echo "Detected PHP Version: $PHP_VERSION (Socket: $PHP_SOCKET)"

echo -e "${GREEN}--> Configuring PHP for WordPress...${NC}"
sed -i 's/upload_max_filesize = .*/upload_max_filesize = 64M/' /etc/php/${PHP_VERSION}/fpm/php.ini
sed -i 's/post_max_size = .*/post_max_size = 64M/' /etc/php/${PHP_VERSION}/fpm/php.ini
sed -i 's/memory_limit = .*/memory_limit = 256M/' /etc/php/${PHP_VERSION}/fpm/php.ini
sed -i 's/max_execution_time = .*/max_execution_time = 300/' /etc/php/${PHP_VERSION}/fpm/php.ini
systemctl restart php${PHP_VERSION}-fpm

echo -e "${GREEN}--> Installing phpMyAdmin...${NC}"
echo "phpmyadmin phpmyadmin/dbconfig-install boolean true" | debconf-set-selections
echo "phpmyadmin phpmyadmin/app-password-confirm password $MYSQL_ROOT_PASSWORD" | debconf-set-selections
echo "phpmyadmin phpmyadmin/mysql/admin-pass password $MYSQL_ROOT_PASSWORD" | debconf-set-selections
echo "phpmyadmin phpmyadmin/mysql/app-pass password $MYSQL_ROOT_PASSWORD" | debconf-set-selections
echo "phpmyadmin phpmyadmin/reconfigure-webserver multiselect" | debconf-set-selections
DEBIAN_FRONTEND=noninteractive apt install phpmyadmin -y

ln -sf /usr/share/phpmyadmin /var/www/html/phpmyadmin

echo -e "${GREEN}--> Downloading WordPress...${NC}"
mkdir -p ${WEB_ROOT}
cd /tmp
wget https://wordpress.org/latest.tar.gz
tar -xzf latest.tar.gz
cp -r wordpress/* ${WEB_ROOT}/
rm -rf wordpress latest.tar.gz

chown -R www-data:www-data ${WEB_ROOT}
find ${WEB_ROOT} -type d -exec chmod 755 {} \;
find ${WEB_ROOT} -type f -exec chmod 644 {} \;

echo -e "${GREEN}--> Configuring WordPress...${NC}"
cd ${WEB_ROOT}

cp wp-config-sample.php wp-config.php

SALTS=$(curl -s https://api.wordpress.org/secret-key/1.1/salt/)

sed -i "s/database_name_here/${WP_DB_NAME}/" wp-config.php
sed -i "s/username_here/${WP_DB_USER}/" wp-config.php
sed -i "s/password_here/${WP_DB_PASSWORD}/" wp-config.php

sed -i "/AUTH_KEY/d" wp-config.php
sed -i "/SECURE_AUTH_KEY/d" wp-config.php
sed -i "/LOGGED_IN_KEY/d" wp-config.php
sed -i "/NONCE_KEY/d" wp-config.php
sed -i "/AUTH_SALT/d" wp-config.php
sed -i "/SECURE_AUTH_SALT/d" wp-config.php
sed -i "/LOGGED_IN_SALT/d" wp-config.php
sed -i "/NONCE_SALT/d" wp-config.php

sed -i "/define( 'DB_COLLATE'/a\\
$SALTS" wp-config.php

cat >> wp-config.php <<WPCONF

define('FS_METHOD', 'direct');
define('WP_MEMORY_LIMIT', '256M');
define('WP_MAX_MEMORY_LIMIT', '512M');
WPCONF

chown www-data:www-data wp-config.php
chmod 640 wp-config.php

echo -e "${GREEN}--> Configuring Nginx (Stage 1: HTTP Only)...${NC}"
cat > /etc/nginx/sites-available/wordpress <<EOF
server {
    listen 80;
    server_name ${DOMAIN};
    root ${WEB_ROOT};
    index index.php index.html index.htm;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass ${PHP_SOCKET};
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        include fastcgi_params;
    }

    location ~ /\.ht {
        deny all;
    }

    location = /favicon.ico {
        log_not_found off;
        access_log off;
    }

    location = /robots.txt {
        allow all;
        log_not_found off;
        access_log off;
    }

    location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg)$ {
        expires max;
        log_not_found off;
    }
}
EOF

ln -sf /etc/nginx/sites-available/wordpress /etc/nginx/sites-enabled/
rm -f /etc/nginx/sites-enabled/default
nginx -t && systemctl restart nginx

echo -e "${RED}========================================================${NC}"
echo -e "${RED}LET OP: We gaan nu Certbot (SSL) draaien.${NC}"
echo -e "Jouw server interne IP is: $(hostname -I)"
echo -e "Zorg dat in je router poort 80 en 443 naar DIT IP wijzen (Port Forwarding)."
echo -e "${RED}========================================================${NC}"
read -p "Is je Port Forwarding ingesteld? Druk op Enter om door te gaan (of Ctrl+C om te stoppen)..."

echo -e "${GREEN}--> Requesting SSL Certificate...${NC}"
apt install certbot python3-certbot-nginx -y
certbot certonly --nginx -d "${DOMAIN}" --email "${EMAIL}" --agree-tos --no-eff-email --non-interactive

if [ ! -f "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]; then
    echo -e "${RED}ERROR: SSL Certificaat aanvraag mislukt! Check je port forwarding en DNS.${NC}"
    exit 1
fi

echo -e "${GREEN}--> Configuring Nginx (Stage 2: Full HTTPS)...${NC}"
cat > /etc/nginx/sites-available/wordpress <<EOF
server {
    listen 80;
    server_name ${DOMAIN};
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl;
    http2 on;
    server_name ${DOMAIN};

    ssl_certificate /etc/letsencrypt/live/${DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${DOMAIN}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers on;
    ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384;

    client_max_body_size 64M;

    root ${WEB_ROOT};
    index index.php index.html index.htm;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }


    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass ${PHP_SOCKET};
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        include fastcgi_params;
        fastcgi_intercept_errors on;
        fastcgi_buffer_size 128k;
        fastcgi_buffers 4 256k;
        fastcgi_busy_buffers_size 256k;
    }

    location ~ /\.ht {
        deny all;
    }

    location ~* wp-config.php {
        deny all;
    }

    location = /favicon.ico {
        log_not_found off;
        access_log off;
    }

    location = /robots.txt {
        allow all;
        log_not_found off;
        access_log off;
    }

    location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|woff|woff2|ttf|eot)$ {
        expires max;
        log_not_found off;
        add_header Cache-Control "public, immutable";
    }

    location ~* ^/(?:wp-content|wp-includes)/.*\.php$ {
        deny all;
    }

    location ~ ^/wp-content/uploads/.*\.php$ {
        deny all;
    }

    location ${PHPMYADMIN_ALIAS} {
        alias /usr/share/phpmyadmin;
        index index.php index.html index.htm;

        location ~ ^${PHPMYADMIN_ALIAS}/(.+\.php)\$ {
            alias /usr/share/phpmyadmin/\$1;
            fastcgi_pass ${PHP_SOCKET};
            fastcgi_index index.php;
            fastcgi_param SCRIPT_FILENAME \$request_filename;
            include fastcgi_params;
        }

        location ~* ^${PHPMYADMIN_ALIAS}/(.+\.(jpg|jpeg|gif|css|png|js|ico|html|xml|txt))\$ {
            alias /usr/share/phpmyadmin/\$1;
        }
    }
}
EOF

nginx -t && systemctl reload nginx

echo -e "${GREEN}--> Installing WP-CLI...${NC}"
curl -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
chmod +x wp-cli.phar
mv wp-cli.phar /usr/local/bin/wp

echo -e "${GREEN}--> Completing WordPress installation...${NC}"
cd ${WEB_ROOT}
sudo -u www-data wp core install \
  --url="https://${DOMAIN}" \
  --title="${WP_SITE_TITLE}" \
  --admin_user="${WP_ADMIN_USER}" \
  --admin_password="${WP_ADMIN_PASSWORD}" \
  --admin_email="${WP_ADMIN_EMAIL}" \
  --skip-email

sudo -u www-data wp core update

echo -e "${GREEN}--> Setting up SSL auto-renewal...${NC}"
systemctl enable certbot.timer
systemctl start certbot.timer

echo -e "${GREEN}--> Configuring UFW Firewall...${NC}"
if command -v ufw &> /dev/null; then
    ufw allow 22/tcp
    ufw allow 80/tcp
    ufw allow 443/tcp
    ufw --force enable
fi

echo -e "${GREEN}--> Creating backup script...${NC}"
cat > /usr/local/bin/wordpress-backup.sh <<'BACKUPSCRIPT'
#!/bin/bash
BACKUP_DIR="/var/backups/wordpress"
DATE=$(date +%Y%m%d_%H%M%S)
mkdir -p $BACKUP_DIR

mysqldump -u ${WP_DB_USER} -p${WP_DB_PASSWORD} ${WP_DB_NAME} | gzip > $BACKUP_DIR/db_$DATE.sql.gz

tar -czf $BACKUP_DIR/files_$DATE.tar.gz ${WEB_ROOT}

find $BACKUP_DIR -name "*.gz" -mtime +7 -delete

echo "Backup completed: $DATE"
BACKUPSCRIPT

chmod +x /usr/local/bin/wordpress-backup.sh

CREDS_FILE="/root/wordpress_credentials.txt"
cat > ${CREDS_FILE} <<CREDS
=============================================
WORDPRESS INSTALLATION CREDENTIALS
Installatie datum: $(date '+%Y-%m-d %H:%M:%S')
=============================================
Website URL:       https://${DOMAIN}
WordPress Admin:   https://${DOMAIN}/wp-admin

WordPress Login:
  Username:        ${WP_ADMIN_USER}
  Password:        ${WP_ADMIN_PASSWORD}

Database:
  DB Name:         ${WP_DB_NAME}
  DB User:         ${WP_DB_USER}
  DB Password:     ${WP_DB_PASSWORD}
  Root Password:   ${MYSQL_ROOT_PASSWORD}

phpMyAdmin:        https://${DOMAIN}${PHPMYADMIN_ALIAS}

Web Root:          ${WEB_ROOT}

Backup Script:     /usr/local/bin/wordpress-backup.sh
Backup Location:   /var/backups/wordpress

=============================================
Run manual backup: /usr/local/bin/wordpress-backup.sh
=============================================
CREDS

chmod 600 ${CREDS_FILE}

echo -e "${GREEN}--> Testing WordPress installation...${NC}"
if curl -s -o /dev/null -w "%{http_code}" http://localhost | grep -q "200\|301\|302"; then
    echo -e "${GREEN}✓ WordPress is reachable${NC}"
else
    echo -e "${RED}⚠ Warning: WordPress might not be responding correctly${NC}"
fi

echo -e "${GREEN}=============================================${NC}"
echo -e "${GREEN}WORDPRESS INSTALLATION COMPLETE!${NC}"
echo -e "${YELLOW}=============================================${NC}"
echo -e "Website:         https://${DOMAIN}"
echo -e "WordPress Admin: https://${DOMAIN}/wp-admin"
echo -e "phpMyAdmin:      https://${DOMAIN}${PHPMYADMIN_ALIAS}"
echo -e "${YELLOW}=============================================${NC}"
echo -e "WordPress Login:"
echo -e "  Username:      ${WP_ADMIN_USER}"
echo -e "  Password:      ${WP_ADMIN_PASSWORD}"
echo -e "${YELLOW}=============================================${NC}"
echo -e "Database Info:"
echo -e "  DB Name:       ${WP_DB_NAME}"
echo -e "  DB User:       ${WP_DB_USER}"
echo -e "  DB Pass:       ${WP_DB_PASSWORD}"
echo -e "${YELLOW}=============================================${NC}"
echo -e "${RED}IMPORTANT: Credentials saved to ${CREDS_FILE}${NC}"
echo -e "${GREEN}=============================================${NC}"
