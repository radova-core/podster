# wplearn
Wordpress with LMS addition 

# WordPress LMS — Single-Container All-in-One Production Docker Image

[![Docker](https://shields.io)](https://docker.com)
[![WordPress](https://shields.io)](https://wordpress.org)
[![LMS](https://shields.io)](https://wordpress.org)
[![WAF](https://shields.io)](https://coreruleset.org)
[![Database](https://shields.io)](https://mariadb.org)
[![Cache](https://shields.io)](https://redis.io)

A self-contained, production-hardened **WordPress Learning Management System (LMS)** packaged entirely into a **single `Dockerfile`** without requiring `docker-compose`. Built using a 3-stage Alpine Linux pipeline, it bundles **Nginx + ModSecurity WAF (OWASP CRS)**, **PHP 8.2-FPM (OPcache + `phpredis`)**, **MariaDB**, **Redis**, **WP-CLI**, and **Tutor LMS**, orchestrated internally by **Supervisor**.

---

## Architecture Overview

All internal services communicate strictly over the container's loopback interface (`127.0.0.1`), exposing only the WAF-protected HTTP port (`8080`) to the host network:

```text
                        ┌──────────────────────────────────────────────────────┐
                        │           Single Container: lms_allinone             │
                        │                   (Managed by Supervisor)            │
                        │                                                      │
  Client Browser ──────▶│  [ Nginx + ModSecurity WAF (OWASP CRS) :8080 ]       │
  (Port 8080)           │                        │                             │
                        │                        ▼ (FastCGI 127.0.0.1:9000)    │
                        │  [ WordPress + Tutor LMS + PHP 8.2-FPM + OPcache ]   │
                        │           │                          │               │
                        │           ▼ (127.0.0.1:3306)         ▼ (127.0.0.1:6379)
                        │  [ MariaDB Server ]         [ Redis Object Cache ]   │
                        │  (/var/lib/mysql)           (256MB allkeys-lru)      │
                        └──────────────────────────────────────────────────────┘
                                   │                          │
                                   ▼                          ▼
                          Volume: lms_db_data        Volume: lms_wp_data
```

---

## Key Features & Compliance

* **Zero-Compose Single-Image Deployment:** Builds and runs with standard `docker build` and `docker run` commands.
* **Multi-Stage Alpine Optimization:** Extracts ModSecurity modules, OWASP CRS rules, WP-CLI, and Tutor LMS during intermediate build stages, keeping the final runtime image lean and free of build tools.
* **Zero-Touch Auto-Provisioning:** Automatically initializes MariaDB, creates database credentials, generates `wp-config.php`, installs WordPress core, and activates **Tutor LMS** on first boot.
* **Web Application Firewall (WAF):** Nginx compiled with `libmodsecurity` and **OWASP Core Rule Set (CRS)**, pre-configured with WordPress rule exclusions (`tx.crs_exclusions_wordpress=1`) to prevent false positives in `/wp-admin/`.
* **Hardened Runtime & Strict Isolation:**
  * MariaDB and Redis bind exclusively to `127.0.0.1` inside the container.
  * Blocks PHP execution inside `/wp-content/uploads/`, dot-files (`.env`, `.git`), and `/xmlrpc.php`.
  * Enforces `no-new-privileges:true`, CPU/RAM cgroup limits, and host-level **UFW** firewall rules.
* **LMS Performance Tuning:** Configures PHP `512M` upload/memory limits for video lessons, Zend OPcache, and Redis LRU caching.

---

## Project Structure

```text
wordpress-lms-single/
├── Dockerfile    # Complete 3-stage build (WAF + Assets + All-in-One Runtime)
└── README.md     # Documentation, deployment, and verification guide
```

---

## Quick Start Deployment

### 1. Build the Docker Image
Place the `Dockerfile` in your project directory and run:

```bash
sudo docker build -t wordpress-lms-allinone:1.0 .
```

### 2. Apply Strict Host Firewall Rules (UFW)
Restrict host network exposure to SSH and the application port (`8080`):

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 8080/tcp
sudo ufw --force enable
sudo ufw status verbose
```

### 3. Run the All-in-One Container
Launch the container with CPU/RAM resource limits, privilege restrictions, and persistent volumes:

```bash
sudo docker run -d \
  --name lms_allinone \
  --restart unless-stopped \
  --cpus="2.0" \
  --memory="2g" \
  --security-opt="no-new-privileges:true" \
  -p 8080:8080 \
  -v lms_wp_data:/var/www/html \
  -v lms_db_data:/var/lib/mysql \
  -e WORDPRESS_DB_NAME="wordpress_lms" \
  -e WORDPRESS_DB_USER="lms_user" \
  -e WORDPRESS_DB_PASSWORD="StrongDBPass123!" \
  -e WP_URL="http://localhost:8080" \
  -e WP_TITLE="Online Learning Platform" \
  -e WP_ADMIN_USER="lmsadmin" \
  -e WP_ADMIN_PASSWORD="StrongAdminPass789!" \
  -e WP_ADMIN_EMAIL="admin@example.com" \
  wordpress-lms-allinone:1.0
```

### 4. Monitor Initialization & Login
Watch the container logs until provisioning completes (approx. 15–20 seconds):

```bash
sudo docker logs -f lms_allinone
```

Wait for the line:
```text
=== ALL-IN-ONE WORDPRESS & TUTOR LMS READY ===
```

Then open **`http://localhost:8080/wp-admin/`** in your browser and sign in with:
* **Username:** `lmsadmin`
* **Password:** `StrongAdminPass789!`

---

## Environment Variables

| Variable | Default Value | Description |
| :--- | :--- | :--- |
| `WORDPRESS_DB_NAME` | `wordpress_lms` | Internal MariaDB database name |
| `WORDPRESS_DB_USER` | `lms_user` | Internal MariaDB user (`@127.0.0.1`) |
| `WORDPRESS_DB_PASSWORD` | `StrongDBPass123!` | Internal MariaDB password |
| `WP_URL` | `http://localhost:8080` | WordPress site URL |
| `WP_TITLE` | `Online Learning Platform` | WordPress site title |
| `WP_ADMIN_USER` | `lmsadmin` | WordPress administrator username |
| `WP_ADMIN_PASSWORD` | `StrongAdminPass789!` | WordPress administrator password |
| `WP_ADMIN_EMAIL` | `admin@example.com` | WordPress administrator email |

---

## Technical Verification & Test Results

### 1. Internal Process Orchestration (`supervisorctl`)
All four internal services (`mariadb`, `redis`, `php-fpm`, and `nginx-waf`) verified in active `RUNNING` state:

```text
$ sudo docker exec lms_allinone supervisorctl status

mariadb                          RUNNING   pid 79, uptime 0:00:49
nginx-waf                        RUNNING   pid 82, uptime 0:00:49
php-fpm                          RUNNING   pid 81, uptime 0:00:49
redis                            RUNNING   pid 80, uptime 0:00:49
```

### 2. WAF Protection & Endpoint Hardening
Simulated XSS injection and XML-RPC probing were successfully intercepted and blocked with **`HTTP/1.1 403 Forbidden`** alongside hardened security headers:

```text
$ curl -I "http://localhost:8080/?s=<script>alert(1)</script>"
HTTP/1.1 403 Forbidden
Server: nginx
Date: Thu, 17 Dec 2026 11:01:50 GMT
Content-Type: text/html
Content-Length: 146
Connection: keep-alive
X-Frame-Options: SAMEORIGIN
X-Content-Type-Options: nosniff
X-XSS-Protection: 1; mode=block

$ curl -I "http://localhost:8080/xmlrpc.php"
HTTP/1.1 403 Forbidden
Server: nginx
Date: Thu, 17 Dec 2026 11:01:57 GMT
Content-Type: text/html
Content-Length: 146
Connection: keep-alive
X-Frame-Options: SAMEORIGIN
X-Content-Type-Options: nosniff
X-XSS-Protection: 1; mode=block
```

### 3. Internal Network & Socket Isolation
Verified via `netstat -tlpn` that MariaDB (`3306`) and Redis (`6379`) listen strictly on `127.0.0.1` loopback, preventing external exposure:

```text
$ sudo docker exec lms_allinone netstat -tlpn
Active Internet connections (only servers)
Proto Recv-Q Send-Q Local Address           Foreign Address         State       PID/Program name    
tcp        0      0 0.0.0.0:8080            0.0.0.0:*               LISTEN      82/nginx -g daemon 
tcp        0      0 127.0.0.1:6379          0.0.0.0:*               LISTEN      80/redis-server 127
tcp        0      0 0.0.0.0:9000            0.0.0.0:*               LISTEN      81/php-fpm.conf)
tcp        0      0 127.0.0.1:3306          0.0.0.0:*               LISTEN      -
```

### 4. Runtime Resource Utilization
Verified via `docker stats` that the entire 4-service stack consumes only **63.58 MiB** of RAM (`3.10%` of the `2 GiB` ceiling) and **0.20%** CPU at idle:

```text
\$ sudo docker stats --no-stream lms_allinone
CONTAINER ID   NAME           CPU %     MEM USAGE / LIMIT   MEM %     NET I/O         BLOCK I/O       PIDS
4bd1a5ee9be0   lms_allinone   0.20%     63.58MiB / 2GiB     3.10%     94kB / 2.04MB   885MB / 579MB   27
```

---

## Operations & Maintenance

* **Stop Container (Preserves Data):** `sudo docker stop lms_allinone`
* **Start Container:** `sudo docker start lms_allinone`
* **View ModSecurity WAF Audit Logs:** `sudo docker exec lms_allinone tail -f /var/log/modsecurity/audit.log`
* **Run WP-CLI Commands:** `sudo docker exec --user www-data lms_allinone wp plugin list --path=/var/www/html`
* **Complete Reset (Removes Container & Volumes):**
  ```bash
  sudo docker rm -f lms_allinone && sudo docker volume rm lms_wp_data lms_db_data
  ```
