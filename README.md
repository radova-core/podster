# wplearn
Wordpress with LMS addition 

# Production-Ready WordPress LMS on Docker

A secure, lightweight, and high-performance containerized **WordPress LMS (Tutor LMS)** stack built with **Multi-Stage Alpine Linux**, **Nginx ModSecurity WAF (OWASP CRS)**, **PHP 8.2-FPM**, **MariaDB 10.11**, and **Redis 7 Object Cache**.

---

## Features & Architecture

* **Optimized Image Footprint:** Multi-stage Alpine build reduces the image size from `1.17 GB` to `~528 MB` (`127 MB` compressed) without build-time bloat.
* **Web Application Firewall (WAF):** Protected by `owasp/modsecurity-crs:nginx-alpine` with pre-enabled WordPress rule exclusions to prevent false positives while blocking SQLi, XSS, and RCE attacks.
* **High-Performance Runtime:** Tuned PHP 8.2-FPM with OPcache (`128M`), `phpredis` extension, `512M` upload limits for LMS video content, and Redis LRU object caching.
* **Zero-Touch Provisioning:** Automatically installs WordPress core and activates the **Tutor LMS** plugin upon initial container startup.
* **Defense-in-Depth Security:**
  * Segmented networks: `frontend_net` (WAF & PHP-FPM) and isolated `backend_net` (`internal: true` for MariaDB & Redis).
  * Nginx hardening: Blocks PHP execution inside `uploads/`, denies access to hidden files and `xmlrpc.php`, and enforces strict HTTP security headers.
  * Container resource limits (`deploy.resources.limits`) and `no-new-privileges:true` across all services.

```text
[ Client / Browser ]
         │
         ▼ (Port 8080 - UFW Protected)
┌─────────────────────────┐
│    Nginx + ModSecurity  │  (frontend_net)
│      WAF (OWASP CRS)    │
└────────┬────────────────┘
         │ FastCGI (Port 9000)
         ▼
┌─────────────────────────┐
│   WordPress PHP 8.2-FPM │  (frontend_net + backend_net)
│  OPcache + Redis Ext +  │
│    WP-CLI + Tutor LMS   │
└────┬───────────────┬────┘
     │               │ (Isolated backend_net: internal=true)
     ▼               ▼
┌──────────┐   ┌──────────┐
│ MariaDB  │   │  Redis   │
│  10.11   │   │ 7-Alpine │
└──────────┘   └──────────┘
```

---

## Project Structure

```text
wordpress-lms-prod/
├── .dockerignore
├── .env
├── Dockerfile
├── docker-compose.yml
├── nginx/
│   └── default.conf.template
└── README.md
```

---

## Prerequisites

* Linux server (Ubuntu, Debian, or Arch Linux) with `sudo` access
* **Docker Engine** and **Docker Compose** (`docker compose`)
* **UFW** (Uncomplicated Firewall) for host-level port restriction

---

## Quick Start Deployment

### 1. Create Project Directory
Create the workspace in a path accessible to non-root container users (avoid `/root/`):

```bash
mkdir -p ~/wordpress-lms-prod/nginx && cd ~/wordpress-lms-prod
```

### 2. Configure `.dockerignore`
Exclude local environment and configuration files from the Docker build context:

```bash
cat << 'EOF' > .dockerignore
.git
.gitignore
.env
docker-compose.yml
nginx/
*.md
EOF
```

### 3. Create `Dockerfile`
Multi-stage build compatible with both Docker Legacy Builder and BuildKit:

```bash
cat << 'EOF' > Dockerfile
# ==========================================
# STAGE 1: Builder (Download & Extract Assets)
# ==========================================
FROM alpine:3.20 AS builder

RUN apk add --no-cache curl unzip

# Download WP-CLI
RUN SUB="raw" &&     DOM="githubusercontent.com" &&     FILE_PATH="wp-cli/builds/gh-pages/phar/wp-cli.phar" &&     curl -fL "https://${SUB}.${DOM}/${FILE_PATH}" -o /tmp/wp &&     chmod 755 /tmp/wp

# Download and extract Tutor LMS
RUN SUB="downloads" &&     DOM="wordpress.org" &&     FILE_PATH="plugin/tutor.latest-stable.zip" &&     curl -fL "https://${SUB}.${DOM}/${FILE_PATH}" -o /tmp/tutor.zip &&     mkdir -p /tmp/plugins &&     unzip -q /tmp/tutor.zip -d /tmp/plugins/

# ==========================================
# STAGE 2: Final Production Image (Alpine)
# ==========================================
FROM wordpress:php8.2-fpm-alpine

# Install WP-CLI pager and phpredis extension
RUN apk add --no-cache less $PHPIZE_DEPS     && pecl install redis     && docker-php-ext-enable redis     && apk del $PHPIZE_DEPS

# Optimize PHP, OPcache, and Runtime Security
RUN {     echo 'file_uploads = On';     echo 'memory_limit = 512M';     echo 'upload_max_filesize = 512M';     echo 'post_max_size = 512M';     echo 'max_execution_time = 300';     echo 'expose_php = Off';     echo 'opcache.enable=1';     echo 'opcache.memory_consumption=128';     echo 'opcache.interned_strings_buffer=16';     echo 'opcache.max_accelerated_files=10000';     echo 'opcache.validate_timestamps=0'; } > /usr/local/etc/php/conf.d/lms-perf-security.ini

# Copy binaries and plugins from Stage 1
COPY --from=builder /tmp/wp /usr/local/bin/wp
COPY --from=builder --chown=www-data:www-data /tmp/plugins/tutor /usr/src/wordpress/wp-content/plugins/tutor
EOF
```

### 4. Configure Nginx WAF (`nginx/default.conf.template`)
Create the Nginx server template and set readable permissions for the non-root `nginx` user (`UID 101`):

```bash
cat << 'EOF' > nginx/default.conf.template
server {
    listen 8080 default_server;
    server_name localhost;
    root /var/www/html;
    index index.php index.html;

    client_max_body_size 512M;
    server_tokens off;

    # Security Headers
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-XSS-Protection "1; mode=block" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

    # Block PHP execution in uploads, hidden files, and xmlrpc
    location ~* /(?:uploads|files)/.*\.php$ {
        deny all;
    }
    location ~ /\. {
        deny all;
    }
    location = /xmlrpc.php {
        deny all;
    }

    # Redirect /wp-admin to /wp-admin/
    location = /wp-admin {
        return 301 $scheme://$http_host/wp-admin/;
    }

    location / {
        try_files $uri $uri/ /index.php?$args;
    }

    location ~ \.php$ {
        include fastcgi_params;
        fastcgi_pass wordpress:9000;
        fastcgi_index index.php;
        fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
        fastcgi_read_timeout 300;
    }

    location ~* \.(js|css|png|jpg|jpeg|gif|ico|svg|woff2)$ {
        expires 30d;
        add_header Cache-Control "public, no-transform";
        log_not_found off;
    }
}
EOF
```

```bash
chmod 755 . nginx
chmod 644 nginx/default.conf.template
```

### 5. Set Environment Variables (`.env`)
Define database and WordPress admin credentials (change default passwords before deploying to production):

```bash
cat << 'EOF' > .env
DB_NAME=wordpress_lms
DB_USER=lms_user
DB_PASSWORD=ChangeStrongDBPassword123!
DB_ROOT_PASSWORD=ChangeStrongRootDBPassword456!
WP_ADMIN_USER=lmsadmin
WP_ADMIN_PASSWORD=ChangeStrongWPAdminPassword789!
WP_ADMIN_EMAIL=admin@example.com
EOF
```

### 6. Create `docker-compose.yml`

```bash
cat << 'EOF' > docker-compose.yml
services:
  db:
    image: mariadb:10.11
    container_name: lms_db
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    environment:
      MYSQL_DATABASE: ${DB_NAME}
      MYSQL_USER: ${DB_USER}
      MYSQL_PASSWORD: ${DB_PASSWORD}
      MYSQL_ROOT_PASSWORD: ${DB_ROOT_PASSWORD}
    volumes:
      - db_data:/var/lib/mysql
    networks:
      - backend_net
    deploy:
      resources:
        limits:
          cpus: "1.0"
          memory: 1G

  redis:
    image: redis:7-alpine
    container_name: lms_redis
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    command: redis-server --maxmemory 256mb --maxmemory-policy allkeys-lru
    networks:
      - backend_net
    deploy:
      resources:
        limits:
          cpus: "0.5"
          memory: 300M

  wordpress:
    build:
      context: .
      dockerfile: Dockerfile
    image: custom-wordpress-lms:2.0-alpine
    container_name: lms_app
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    depends_on:
      - db
      - redis
    environment:
      WORDPRESS_DB_HOST: db:3306
      WORDPRESS_DB_NAME: ${DB_NAME}
      WORDPRESS_DB_USER: ${DB_USER}
      WORDPRESS_DB_PASSWORD: ${DB_PASSWORD}
      WP_ADMIN_USER: ${WP_ADMIN_USER}
      WP_ADMIN_PASSWORD: ${WP_ADMIN_PASSWORD}
      WP_ADMIN_EMAIL: ${WP_ADMIN_EMAIL}
      WORDPRESS_CONFIG_EXTRA: |
        define('WP_REDIS_HOST', 'redis');
        define('WP_REDIS_PORT', 6379);
        define('DISALLOW_FILE_EDIT', true);
    volumes:
      - wp_data:/var/www/html
    networks:
      - frontend_net
      - backend_net
    deploy:
      resources:
        limits:
          cpus: "1.5"
          memory: 1G
    command:
      - sh
      - -c
      - |
        docker-entrypoint.sh php-fpm &
        PID=$$!
        until [ -f /var/www/html/wp-config.php ]; do sleep 2; done
        until php -r 'exit(@mysqli_connect("db", getenv("WORDPRESS_DB_USER"), getenv("WORDPRESS_DB_PASSWORD"), getenv("WORDPRESS_DB_NAME")) ? 0 : 1);'; do sleep 3; done
        if ! wp core is-installed --path=/var/www/html --allow-root 2>/dev/null; then
          wp core install --path=/var/www/html --url="http://localhost:8080" --title="Online Learning Platform" --admin_user="$${WP_ADMIN_USER}" --admin_password="$${WP_ADMIN_PASSWORD}" --admin_email="$${WP_ADMIN_EMAIL}" --skip-email --allow-root
          wp plugin activate tutor --path=/var/www/html --allow-root
          chown -R www-data:www-data /var/www/html/wp-content
          chmod -R o+rX /var/www/html
          echo "=== WORDPRESS & TUTOR LMS INSTALLATION COMPLETE ==="
        fi
        wait $$PID

  nginx_waf:
    image: owasp/modsecurity-crs:nginx-alpine
    container_name: lms_nginx_waf
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    depends_on:
      - wordpress
    environment:
      BACKEND: http://wordpress:9000
      MODSEC_RULE_ENGINE: "On"
      PARANOIA: 1
      ANOMALY_INBOUND: 10
      ANOMALY_OUTBOUND: 5
      ALLOWED_METHODS: "GET HEAD POST OPTIONS PUT DELETE"
      MAX_FILE_SIZE: 536870912
      MODSEC_CRS_ENABLE_WORDPRESS_EXCLUSIONS: "1"
    ports:
      - "8080:8080"
    volumes:
      - wp_data:/var/www/html:ro
      - ./nginx/default.conf.template:/etc/nginx/templates/conf.d/default.conf.template:ro
    networks:
      - frontend_net
    deploy:
      resources:
        limits:
          cpus: "1.0"
          memory: 512M

networks:
  frontend_net:
    driver: bridge
  backend_net:
    driver: bridge
    internal: true

volumes:
  db_data:
  wp_data:
EOF
```

### 7. Apply Host Firewall Rules (UFW)
Restrict incoming host traffic exclusively to SSH and Web service ports:

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 8080/tcp
sudo ufw --force enable
```

### 8. Build & Launch

```bash
sudo docker compose up -d --build
sudo docker compose logs -f wordpress
```

Wait ~15–20 seconds until `=== WORDPRESS & TUTOR LMS INSTALLATION COMPLETE ===` appears, then press `Ctrl + C`.

---

## Accessing the Application

* **WordPress Admin Dashboard:** `http://localhost:8080/wp-admin/`
* **Default Username:** `lmsadmin`
* **Default Password:** `ChangeStrongWPAdminPassword789!`

---

## Verification & Testing

| Test Case                | Command                                                        | Expected Output                                                                  |
| :----------------------- | :------------------------------------------------------------- | :------------------------------------------------------------------------------- |
| **Container Health**     | `sudo docker compose ps`                                       | All 4 containers (`lms_db`, `lms_redis`, `lms_app`, `lms_nginx_waf`) report `Up` |
| **Image Optimization**   | `sudo docker images custom-wordpress-lms:2.0-alpine`           | Virtual size `~528 MB` (`~127 MB` compressed)                                    |
| **WAF XSS Protection**   | `curl -I "http://localhost:8080/?s=<script>alert(1)</script>"` | `HTTP/1.1 403 Forbidden`                                                         |
| **XML-RPC Hardening**    | `curl -I "http://localhost:8080/xmlrpc.php"`                   | `HTTP/1.1 403 Forbidden`                                                         |
| **Resource Utilization** | `sudo docker stats --no-stream`                                | Total RAM usage `~380–480 MB` (within `2.8 GB` ceiling)                          |
