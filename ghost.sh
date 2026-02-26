#!/bin/bash

DOMAIN=""
EMAIL=""
MYSQL_ROOT_PASSWORD=""
GHOST_DB_NAME=""
GHOST_DB_USER=""
GHOST_DB_PASSWORD=""
GHOST_ADMIN_USER=""
PHPMYADMIN_ALIAS=""

GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

echo -e "${GREEN}=== STARTING FRESH GHOST INSTALLATION (using MariaDB & Node v22) ===${NC}"

echo -e "${GREEN}--> Updating system...${NC}"
apt update && apt upgrade -y

echo -e "${GREEN}--> Creating system user '${GHOST_ADMIN_USER}'...${NC}"
if ! id "$GHOST_ADMIN_USER" &>/dev/null; then
    useradd -m -s /bin/bash $GHOST_ADMIN_USER
    usermod -aG sudo $GHOST_ADMIN_USER
    echo "$GHOST_ADMIN_USER ALL=(ALL) NOPASSWD:ALL" | tee /etc/sudoers.d/$GHOST_ADMIN_USER
fi

echo -e "${GREEN}--> Installing MariaDB Server...${NC}"
apt install mariadb-server -y

mysql -e "ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${MYSQL_ROOT_PASSWORD}';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "DELETE FROM mysql.user WHERE User='';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "DROP DATABASE IF EXISTS test;"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "DELETE FROM mysql.db WHERE Db='test' OR Db='test\\_%';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "FLUSH PRIVILEGES;"

echo -e "${GREEN}--> Creating Database...${NC}"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "CREATE DATABASE ${GHOST_DB_NAME};"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "CREATE USER '${GHOST_DB_USER}'@'localhost' IDENTIFIED BY '${GHOST_DB_PASSWORD}';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "GRANT ALL PRIVILEGES ON ${GHOST_DB_NAME}.* TO '${GHOST_DB_USER}'@'localhost';"
mysql -u root -p"${MYSQL_ROOT_PASSWORD}" -e "FLUSH PRIVILEGES;"

echo -e "${GREEN}--> Installing Node.js v22...${NC}"
sudo apt purge nodejs -y
sudo rm -f /etc/apt/sources.list.d/nodesource.list
sudo apt autoremove -y

curl -fsSL https://deb.nodesource.com/setup_22.x | sudo bash -
apt-get install -y nodejs

echo -e "${GREEN}--> Installing Ghost CLI...${NC}"
npm install ghost-cli@latest -g

echo -e "${GREEN}--> Preparing directory /var/www/ghost...${NC}"
mkdir -p /var/www/ghost
chown $GHOST_ADMIN_USER:$GHOST_ADMIN_USER /var/www/ghost
chmod 775 /var/www/ghost

echo -e "${GREEN}--> Installing Ghost (This takes a minute)...${NC}"
sudo -u $GHOST_ADMIN_USER bash <<EOF
cd /var/www/ghost
ghost install --url "https://${DOMAIN}" --db mysql --dbhost localhost --dbname "${GHOST_DB_NAME}" --dbuser "${GHOST_DB_USER}" --dbpass "${GHOST_DB_PASSWORD}" --no-setup-nginx --no-setup-ssl --no-prompt --process systemd
EOF

echo -e "${GREEN}--> Installing Nginx & PHP...${NC}"
apt install nginx php-fpm php-mysql php-mbstring php-zip php-gd php-json php-curl -y


PHP_VERSION=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
PHP_SOCKET="unix:/run/php/php${PHP_VERSION}-fpm.sock"
echo "Detected PHP Version: $PHP_VERSION (Socket: $PHP_SOCKET)"

echo "phpmyadmin phpmyadmin/dbconfig-install boolean true" | debconf-set-selections
echo "phpmyadmin phpmyadmin/app-password-confirm password $MYSQL_ROOT_PASSWORD" | debconf-set-selections
echo "phpmyadmin phpmyadmin/mysql/admin-pass password $MYSQL_ROOT_PASSWORD" | debconf-set-selections
echo "phpmyadmin phpmyadmin/mysql/app-pass password $MYSQL_ROOT_PASSWORD" | debconf-set-selections
echo "phpmyadmin phpmyadmin/reconfigure-webserver multiselect" | debconf-set-selections
DEBIAN_FRONTEND=noninteractive apt install phpmyadmin -y

ln -sf /usr/share/phpmyadmin /var/www/html/phpmyadmin

echo -e "${GREEN}--> Configuring Nginx (Stage 1: HTTP Only)...${NC}"
cat > /etc/nginx/sites-available/ghost <<EOF
server {
    listen 80;
    server_name ${DOMAIN};

    location / {
        proxy_pass http://127.0.0.1:2368;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF

ln -sf /etc/nginx/sites-available/ghost /etc/nginx/sites-enabled/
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
cat > /etc/nginx/sites-available/ghost <<EOF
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

    client_max_body_size 50M;

    location / {
        proxy_pass http://127.0.0.1:2368;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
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

cd /var/www/ghost
sudo -u $GHOST_ADMIN_USER ghost start

echo -e "${GREEN}=============================================${NC}"
echo -e "${GREEN}INSTALLATION COMPLETE!${NC}"
echo -e "Website:      https://${DOMAIN}"
echo -e "phpMyAdmin:   https://${DOMAIN}${PHPMYADMIN_ALIAS}"
echo -e "Ghost Admin:  https://${DOMAIN}/ghost"
echo -e "DB User:      ${GHOST_DB_USER}"
echo -e "DB Pass:      ${GHOST_DB_PASSWORD}"
echo -e "${GREEN}=============================================${NC}"