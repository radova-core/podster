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