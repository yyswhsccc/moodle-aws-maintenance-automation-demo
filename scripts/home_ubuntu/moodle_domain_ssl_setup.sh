#!/bin/bash

NEW_DOMAIN="courses.yoursite.ca" # 替换为你要设置的新域名
# 确保脚本以root权限运行
if [ "$(id -u)" -ne 0 ]; then
  echo "[ERROR] This script must be run as root. Please use sudo."
  exit 1
fi
# 检查域名是否已设置
if [ -z "$NEW_DOMAIN" ]; then
  echo "[ERROR] NEW_DOMAIN is not set. Please set it to your desired domain."
  exit 1
fi
# 检查域名格式
if ! [[ "$NEW_DOMAIN" =~ ^[a-zA-Z0-9.-]+$ ]]; then
  echo "[ERROR] NEW_DOMAIN is not a valid domain name. Please use a valid format."
  exit 1
fi
# 检查域名是否已存在
if [ -d "/var/www/html/$NEW_DOMAIN" ]; then
  echo "[ERROR] Directory /var/www/html/$NEW_DOMAIN already exists. Please choose a different domain."
  exit 1
fi
# 检查 Apache 是否安装
if ! command -v apache2 &> /dev/null; then
  echo "[ERROR] Apache is not installed. Please install Apache before running this script."
  exit 1
fi
# 检查 Moodle 目录是否存在
if [ ! -d "/var/www/html/moodle" ]; then
  echo "[ERROR] Moodle directory does not exist. Please ensure Moodle is installed at /var/www/html/moodle."
  exit 1
fi
# 检查 config.php 是否存在
if [ ! -f "/var/www/html/moodle/config.php" ]; then
  echo "[ERROR] Moodle config.php does not exist. Please ensure Moodle is installed correctly."
  exit 1
fi
# 检查 Apache 配置目录是否存在
if [ ! -d "/etc/apache2/sites-available" ]; then
  echo "[ERROR] Apache sites-available directory does not exist. Please ensure Apache is installed correctly."
  exit 1
fi
MOODLE_DIR="/var/www/html/moodle"
APACHE_CONF="/etc/apache2/sites-available/$NEW_DOMAIN.conf"
CFG_PHP="$MOODLE_DIR/config.php"

echo "[INFO] Starting Moodle domain switch to: $NEW_DOMAIN"
echo "[INFO] Moodle directory: $MOODLE_DIR"
echo "[INFO] config.php: $CFG_PHP"
echo "[INFO] Apache conf: $APACHE_CONF"

# 1. 修改 config.php
echo "[INFO] Updating \$CFG->wwwroot in config.php..."
sudo sed -i "s#http[s]*://[0-9\.]\+/moodle#https://$NEW_DOMAIN/moodle#g" "$CFG_PHP"
if [ $? -eq 0 ]; then
  echo "[OK] config.php updated."
else
  echo "[ERROR] Failed to update config.php!"
  exit 1
fi

# 2. 写入新的虚拟主机配置
echo "[INFO] Writing new Apache virtual host configuration..."
sudo bash -c "cat > $APACHE_CONF" <<EOF
<VirtualHost *:80>
    ServerName $NEW_DOMAIN
    DocumentRoot $MOODLE_DIR
    <Directory $MOODLE_DIR>
        Options Indexes FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>
    ErrorLog \${APACHE_LOG_DIR}/$NEW_DOMAIN-error.log
    CustomLog \${APACHE_LOG_DIR}/$NEW_DOMAIN-access.log combined
</VirtualHost>
EOF
if [ $? -eq 0 ]; then
  echo "[OK] Apache conf created: $APACHE_CONF"
else
  echo "[ERROR] Failed to write Apache conf!"
  exit 2
fi

# 3. 启用站点/重启服务
echo "[INFO] Enabling new site and reloading Apache..."
sudo a2ensite "$NEW_DOMAIN.conf"
sudo systemctl reload apache2
if [ $? -eq 0 ]; then
  echo "[OK] Apache reloaded."
else
  echo "[ERROR] Failed to reload Apache!"
  exit 3
fi

# 4. 自动安装 certbot 并获取SSL证书
echo "[INFO] Checking certbot installation..."
if ! command -v certbot &> /dev/null; then
  echo "[INFO] Certbot not found. Installing certbot and dependencies..."
  sudo apt update
  sudo apt install -y certbot python3-certbot-apache
else
  echo "[OK] Certbot already installed."
fi

echo "[INFO] Obtaining SSL certificate for $NEW_DOMAIN..."
sudo certbot --apache -d $NEW_DOMAIN

echo "[SUCCESS] Moodle is now configured for: https://$NEW_DOMAIN/moodle (with SSL)"
