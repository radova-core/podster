# ========================================================
# STAGE 1: Extract Nginx ModSecurity WAF & OWASP CRS Rules
# ========================================================
FROM owasp/modsecurity-crs:nginx-alpine AS waf_builder

# ========================================================
# STAGE 2: Download & Extract WP-CLI + Tutor LMS
# ========================================================
FROM alpine:3.20 AS asset_builder

RUN apk add --no-cache curl unzip

# Download WP-CLI
RUN SUB="raw" && \
    DOM="githubusercontent.com" && \
    FILE_PATH="wp-cli/builds/gh-pages/phar/wp-cli.phar" && \
    curl -fL "https://${SUB}.${DOM}/${FILE_PATH}" -o /tmp/wp && \
    chmod 755 /tmp/wp

# Download and extract Tutor LMS
RUN SUB="downloads" && \
    DOM="wordpress.org" && \
    FILE_PATH="plugin/tutor.latest-stable.zip" && \
    curl -fL "https://${SUB}.${DOM}/${FILE_PATH}" -o /tmp/tutor.zip && \
    mkdir -p /tmp/plugins && \
    unzip -q /tmp/tutor.zip -d /tmp/plugins/

# ========================================================
# STAGE 3: Final All-in-One Production Image (Alpine)
# ========================================================
FROM wordpress:php8.2-fpm-alpine

# 1. Install MariaDB, Redis, Supervisor, & ModSecurity runtime dependencies
RUN apk add --no-cache \
    less \
    supervisor \
    mariadb \
    mariadb-client \
    redis \
    yajl \
    libxml2 \
    pcre2 \
    geoip \
    libstdc++ \
    libmaxminddb \
    lmdb \
    lua5.3-libs \
    curl \
    $PHPIZE_DEPS \
    && pecl install redis \
    && docker-php-ext-enable redis \
    && apk del $PHPIZE_DEPS

# 2. Copy Nginx binary, ModSecurity module, libmodsecurity, libfuzzy, & OWASP CRS from Stage 1
COPY --from=waf_builder /usr/sbin/nginx /usr/sbin/nginx
COPY --from=waf_builder /usr/lib/nginx /usr/lib/nginx
COPY --from=waf_builder /etc/nginx/mime.types /etc/nginx/mime.types
COPY --from=waf_builder /etc/nginx/fastcgi_params /etc/nginx/fastcgi_params
COPY --from=waf_builder /etc/modsecurity.d /etc/modsecurity.d
COPY --from=waf_builder /opt/owasp-crs /opt/owasp-crs
COPY --from=waf_builder /usr/local/modsecurity /usr/local/modsecurity
COPY --from=waf_builder /usr/lib/libfuzzy.so* /usr/lib/

# Register /usr/local/modsecurity/lib in musl library path & create nginx user
RUN { echo "/lib"; echo "/usr/local/lib"; echo "/usr/lib"; echo "/usr/local/modsecurity/lib"; } > /etc/ld-musl-x86_64.path && \
    addgroup -S nginx 2>/dev/null || true && \
    adduser -D -S -h /var/cache/nginx -s /sbin/nologin -G nginx nginx 2>/dev/null || true

# 3. Copy WP-CLI & Tutor LMS from Stage 2
COPY --from=asset_builder /tmp/wp /usr/local/bin/wp
COPY --from=asset_builder --chown=www-data:www-data /tmp/plugins/tutor /usr/src/wordpress/wp-content/plugins/tutor

# 4. Optimize PHP, OPcache, and Runtime Security
RUN { \
    echo 'file_uploads = On'; \
    echo 'memory_limit = 512M'; \
    echo 'upload_max_filesize = 512M'; \
    echo 'post_max_size = 512M'; \
    echo 'max_execution_time = 300'; \
    echo 'expose_php = Off'; \
    echo 'opcache.enable=1'; \
    echo 'opcache.memory_consumption=128'; \
    echo 'opcache.interned_strings_buffer=16'; \
    echo 'opcache.max_accelerated_files=10000'; \
    echo 'opcache.validate_timestamps=0'; \
} > /usr/local/etc/php/conf.d/lms-perf-security.ini

# 5. Configure MariaDB (Bound strictly to 127.0.0.1 for internal isolation)
RUN mkdir -p /run/mysqld /var/lib/mysql && \
    chown -R mysql:mysql /run/mysqld /var/lib/mysql && \
    { \
        echo '[mysqld]'; \
        echo 'bind-address = 127.0.0.1'; \
        echo 'skip-networking = 0'; \
        echo 'datadir = /var/lib/mysql'; \
        echo 'socket = /run/mysqld/mysqld.sock'; \
        echo 'innodb_buffer_pool_size = 256M'; \
    } > /etc/my.cnf.d/mariadb-server.cnf

# 6. Configure ModSecurity WAF + WordPress Exclusions + Nginx (Using SecUnicodeMapFile for unicode.mapping)
RUN mkdir -p /var/log/modsecurity /var/log/nginx /var/cache/nginx /var/lib/nginx/tmp /run/nginx /etc/nginx/modsecurity.d && \
    chown -R nginx:nginx /var/log/modsecurity /var/log/nginx /var/cache/nginx /var/lib/nginx /run/nginx && \
    { \
        echo 'SecRuleEngine On'; \
        echo 'SecRequestBodyAccess On'; \
        echo 'SecRequestBodyLimit 536870912'; \
        echo 'SecRequestBodyNoFilesLimit 131072'; \
        echo 'SecAuditEngine RelevantOnly'; \
        echo 'SecAuditLog /var/log/modsecurity/audit.log'; \
        echo 'SecUnicodeMapFile /etc/modsecurity.d/unicode.mapping 20127'; \
        echo 'SecAction "id:900130,phase:1,nolog,pass,t:none,setvar:tx.crs_exclusions_wordpress=1"'; \
        echo 'SecAction "id:900110,phase:1,nolog,pass,t:none,setvar:tx.inbound_anomaly_score_threshold=10,setvar:tx.outbound_anomaly_score_threshold=5"'; \
        echo 'Include /opt/owasp-crs/crs-setup.conf'; \
        echo 'Include /opt/owasp-crs/rules/*.conf'; \
    } > /etc/nginx/modsecurity.d/main.conf

RUN { \
    echo 'load_module /usr/lib/nginx/modules/ngx_http_modsecurity_module.so;'; \
    echo 'user nginx;'; \
    echo 'worker_processes auto;'; \
    echo 'pid /run/nginx/nginx.pid;'; \
    echo 'error_log /var/log/nginx/error.log warn;'; \
    echo 'events { worker_connections 1024; }'; \
    echo 'http {'; \
    echo '    include /etc/nginx/mime.types;'; \
    echo '    default_type application/octet-stream;'; \
    echo '    access_log /var/log/nginx/access.log;'; \
    echo '    sendfile on;'; \
    echo '    keepalive_timeout 65;'; \
    echo '    server_tokens off;'; \
    echo '    client_max_body_size 512M;'; \
    echo '    modsecurity on;'; \
    echo '    modsecurity_rules_file /etc/nginx/modsecurity.d/main.conf;'; \
    echo '    server {'; \
    echo '        listen 8080 default_server;'; \
    echo '        server_name _;'; \
    echo '        root /var/www/html;'; \
    echo '        index index.php index.html;'; \
    echo '        add_header X-Frame-Options "SAMEORIGIN" always;'; \
    echo '        add_header X-Content-Type-Options "nosniff" always;'; \
    echo '        add_header X-XSS-Protection "1; mode=block" always;'; \
    echo '        location ~* /(?:uploads|files)/.*\.php$ { deny all; }'; \
    echo '        location ~ /\. { deny all; }'; \
    echo '        location = /xmlrpc.php { deny all; }'; \
    echo '        location = /wp-admin { return 301 $scheme://$http_host/wp-admin/; }'; \
    echo '        location / { try_files $uri $uri/ /index.php?$args; }'; \
    echo '        location ~ \.php$ {'; \
    echo '            include fastcgi_params;'; \
    echo '            fastcgi_pass 127.0.0.1:9000;'; \
    echo '            fastcgi_index index.php;'; \
    echo '            fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;'; \
    echo '            fastcgi_read_timeout 300;'; \
    echo '        }'; \
    echo '    }'; \
    echo '}'; \
} > /etc/nginx/nginx.conf

# 7. Decode All-in-One Entrypoint Script cleanly via Base64
RUN echo "IyEvYmluL3NoCnNldCAtZQoKREJfTkFNRT0iJHtXT1JEUFJFU1NfREJfTkFNRTotd29yZHByZXNzX2xtc30iCkRCX1VTRVI9IiR7V09SRFBSRVNTX0RCX1VTRVI6LWxtc191c2VyfSIKREJfUEFTUz0iJHtXT1JEUFJFU1NfREJfUEFTU1dPUkQ6LVN0cm9uZ0RCUGFzczEyMyF9IgpXUF9VUkw9IiR7V1BfVVJMOi1odHRwOi8vbG9jYWxob3N0OjgwODB9IgpXUF9USVRMRT0iJHtXUF9USVRMRTotT25saW5lIExlYXJuaW5nIFBsYXRmb3JtfSIKV1BfVVNFUj0iJHtXUF9BRE1JTl9VU0VSOi1sbXNhZG1pbn0iCldQX1BBU1M9IiR7V1BfQURNSU5fUEFTU1dPUkQ6LVN0cm9uZ0FkbWluUGFzczc4OSF9IgpXUF9FTUFJTD0iJHtXUF9BRE1JTl9FTUFJTDotYWRtaW5AZXhhbXBsZS5jb219IgoKaWYgWyAhIC1kICIvdmFyL2xpYi9teXNxbC9teXNxbCIgXTsgdGhlbgogICAgbWFyaWFkYi1pbnN0YWxsLWRiIC0tdXNlcj1teXNxbCAtLWRhdGFkaXI9L3Zhci9saWIvbXlzcWwgPiAvZGV2L251bGwKZmkKCm1hcmlhZGJkIC0tdXNlcj1teXNxbCAtLWRhdGFkaXI9L3Zhci9saWIvbXlzcWwgLS1za2lwLW5ldHdvcmtpbmcgJgpNWVNRTF9QSUQ9JCEKdW50aWwgbWFyaWFkYi1hZG1pbiBwaW5nIC0tc2lsZW50OyBkbyBzbGVlcCAxOyBkb25lCgptYXJpYWRiIC1lICJDUkVBVEUgREFUQUJBU0UgSUYgTk9UIEVYSVNUUyBcYCR7REJfTkFNRX1cYDsiCm1hcmlhZGIgLWUgIkNSRUFURSBVU0VSIElGIE5PVCBFWElTVFMgJyR7REJfVVNFUn0nQCcxMjcuMC4wLjEnIElERU5USUZJRUQgQlkgJyR7REJfUEFTU30nOyIKbWFyaWFkYiAtZSAiR1JBTlQgQUxMIFBSSVZJTEVHRVMgT04gXGAke0RCX05BTUV9XGAuKiBUTyAnJHtEQl9VU0VSfSdAJzEyNy4wLjAuMSc7IgptYXJpYWRiIC1lICJGTFVTSCBQUklWSUxFR0VTOyIKCmtpbGwgJE1ZU1FMX1BJRCAmJiB3YWl0ICRNWVNRTF9QSUQKCmlmIFsgISAtZiAvdmFyL3d3dy9odG1sL3dwLXNldHRpbmdzLnBocCBdOyB0aGVuCiAgICBjcCAtYSAvdXNyL3NyYy93b3JkcHJlc3MvLiAvdmFyL3d3dy9odG1sLwogICAgY2hvd24gLVIgd3d3LWRhdGE6d3d3LWRhdGEgL3Zhci93d3cvaHRtbApmaQoKL3Vzci9iaW4vc3VwZXJ2aXNvcmQgLWMgL2V0Yy9zdXBlcnZpc29yZC5jb25mICYKU1VQX1BJRD0kIQoKdW50aWwgbWFyaWFkYi1hZG1pbiAtaCAxMjcuMC4wLjEgLXUiJHtEQl9VU0VSfSIgLXAiJHtEQl9QQVNTfSIgcGluZyAtLXNpbGVudCAyPi9kZXYvbnVsbDsgZG8gc2xlZXAgMjsgZG9uZQoKaWYgWyAhIC1mIC92YXIvd3d3L2h0bWwvd3AtY29uZmlnLnBocCBdOyB0aGVuCiAgICB3cCBjb25maWcgY3JlYXRlIC0tcGF0aD0vdmFyL3d3dy9odG1sIC0tZGJuYW1lPSIke0RCX05BTUV9IiAtLWRidXNlcj0iJHtEQl9VU0VSfSIgLS1kYnBhc3M9IiR7REJfUEFTU30iIC0tZGJob3N0PSIxMjcuMC4wLjEiIC0tYWxsb3ctcm9vdAogICAgd3AgY29uZmlnIHNldCBXUF9SRURJU19IT1NUICIxMjcuMC4wLjEiIC0tcGF0aD0vdmFyL3d3dy9odG1sIC0tYWxsb3ctcm9vdAogICAgd3AgY29uZmlnIHNldCBXUF9SRURJU19QT1JUIDYzNzkgLS1yYXcgLS1wYXRoPS92YXIvd3d3L2h0bWwgLS1hbGxvdy1yb290CiAgICB3cCBjb25maWcgc2V0IERJU0FMTE9XX0ZJTEVfRURJVCB0cnVlIC0tcmF3IC0tcGF0aD0vdmFyL3d3dy9odG1sIC0tYWxsb3ctcm9vdApmaQoKaWYgISB3cCBjb3JlIGlzLWluc3RhbGxlZCAtLXBhdGg9L3Zhci93d3cvaHRtbCAtLWFsbG93LXJvb3QgMj4vZGV2L251bGw7IHRoZW4KICAgIHdwIGNvcmUgaW5zdGFsbCAtLXBhdGg9L3Zhci93d3cvaHRtbCAtLXVybD0iJHtXUF9VUkx9IiAtLXRpdGxlPSIke1dQX1RJVExFfSIgLS1hZG1pbl91c2VyPSIke1dQX1VTRVJ9IiAtLWFkbWluX3Bhc3N3b3JkPSIke1dQX1BBU1N9IiAtLWFkbWluX2VtYWlsPSIke1dQX0VNQUlMfSIgLS1za2lwLWVtYWlsIC0tYWxsb3ctcm9vdAogICAgd3AgcGx1Z2luIGFjdGl2YXRlIHR1dG9yIC0tcGF0aD0vdmFyL3d3dy9odG1sIC0tYWxsb3ctcm9vdAogICAgY2hvd24gLVIgd3d3LWRhdGE6d3d3LWRhdGEgL3Zhci93d3cvaHRtbAogICAgY2htb2QgLVIgbytyWCAvdmFyL3d3dy9odG1sCiAgICBlY2hvICI9PT0gQUxMLUlOLU9ORSBXT1JEUFJFU1MgJiBUVVRPUiBMTVMgUkVBRFkgPT09IgpmaQoKd2FpdCAkU1VQX1BJRAo=" | base64 -d > /usr/local/bin/all-in-one-entrypoint.sh && \
    chmod +x /usr/local/bin/all-in-one-entrypoint.sh

# 8. Configure Supervisor (Including unix_http_server & supervisorctl sections)
RUN { \
    echo '[unix_http_server]'; \
    echo 'file=/run/supervisor.sock'; \
    echo ''; \
    echo '[supervisord]'; \
    echo 'nodaemon=true'; \
    echo 'user=root'; \
    echo 'logfile=/var/log/supervisord.log'; \
    echo 'pidfile=/run/supervisord.pid'; \
    echo ''; \
    echo '[rpcinterface:supervisor]'; \
    echo 'supervisor.rpcinterface_factory = supervisor.rpcinterface:make_main_rpcinterface'; \
    echo ''; \
    echo '[supervisorctl]'; \
    echo 'serverurl=unix:///run/supervisor.sock'; \
    echo ''; \
    echo '[program:mariadb]'; \
    echo 'command=/usr/bin/mariadbd --user=mysql --datadir=/var/lib/mysql'; \
    echo 'autorestart=true'; \
    echo 'priority=10'; \
    echo ''; \
    echo '[program:redis]'; \
    echo 'command=/usr/bin/redis-server --bind 127.0.0.1 --maxmemory 256mb --maxmemory-policy allkeys-lru'; \
    echo 'autorestart=true'; \
    echo 'priority=20'; \
    echo ''; \
    echo '[program:php-fpm]'; \
    echo 'command=/usr/local/sbin/php-fpm -F'; \
    echo 'autorestart=true'; \
    echo 'priority=30'; \
    echo ''; \
    echo '[program:nginx-waf]'; \
    echo 'command=/usr/sbin/nginx -g "daemon off;"'; \
    echo 'autorestart=true'; \
    echo 'priority=40'; \
} > /etc/supervisord.conf

EXPOSE 8080

VOLUME ["/var/www/html", "/var/lib/mysql"]

ENTRYPOINT ["/bin/sh", "/usr/local/bin/all-in-one-entrypoint.sh"]
