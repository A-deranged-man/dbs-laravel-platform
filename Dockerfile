FROM php:8.5-fpm

# Install packages
# openssh-client: Statamic's git integration pushes content commits over SSH.
RUN apt-get update && apt-get install -y git openssh-client libfreetype6-dev libjpeg62-turbo-dev libpng-dev libzip-dev zip unzip

# Install PHP extensions
RUN docker-php-ext-configure gd --with-freetype --with-jpeg
RUN docker-php-ext-install bcmath exif gd zip
RUN docker-php-ext-enable bcmath exif gd zip

# Install Composer
COPY --from=composer:latest /usr/bin/composer /usr/local/bin/composer

# Xdebug (conditional)
ARG INSTALL_XDEBUG=false
RUN if [ "$INSTALL_XDEBUG" = "true" ]; then \
    pecl install xdebug && \
    docker-php-ext-enable xdebug && \
    echo "xdebug.mode=develop,debug" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
    echo "xdebug.idekey=PHPDEBUG" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
    echo "xdebug.client_host=host.docker.internal" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
    echo "xdebug.client_port=9003" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini && \
    echo "xdebug.start_with_request=yes" >> /usr/local/etc/php/conf.d/docker-php-ext-xdebug.ini; \
fi

# The site checkout is bind-mounted and owned by the host deploy user, which is
# also the user this container runs as (see HOST_UID below).
RUN git config --system --add safe.directory /var/www/html

# GitHub's SSH host keys, pinned and verified (see config/ssh/github_known_hosts).
# No private key is ever copied into the image: the site deploy key is provided
# at runtime as a read-only Compose secret (compose.yml).
COPY config/ssh/github_known_hosts /etc/ssh/github_known_hosts
RUN chmod 644 /etc/ssh/github_known_hosts

COPY docker-php-entrypoint.sh /usr/local/bin/dbs-php-entrypoint
RUN chmod 755 /usr/local/bin/dbs-php-entrypoint

# Run everything in this container (PHP-FPM, Composer, Artisan, Statamic's git
# commits) as one user with the same UID as the host user that owns and deploys
# the site checkout, so no file in the bind mount ends up owned by anyone else.
# The group is www-data (GID 33) to match the host-side permission scripts.
ARG HOST_UID=1000
RUN if [ "$HOST_UID" = "0" ]; then \
        echo "HOST_UID must be the UID of a non-root host user (got 0)." >&2; exit 1; \
    fi \
    && if getent passwd "$HOST_UID" >/dev/null; then \
        echo "HOST_UID=$HOST_UID is already used in the image by '$(getent passwd "$HOST_UID" | cut -d: -f1)'." >&2; exit 1; \
    fi \
    && useradd --uid "$HOST_UID" --gid www-data --create-home --shell /bin/bash app \
    # FPM no longer starts as root, so the pool's user/group directives would only log notices.
    && sed -i -E 's/^(user|group) = /;\1 = /' /usr/local/etc/php-fpm.d/www.conf

USER app

ENV COMPOSER_HOME=/home/app/.composer
ENV PATH="${COMPOSER_HOME}/vendor/bin:${PATH}"
# Git must fail instead of waiting for input that never comes.
ENV GIT_TERMINAL_PROMPT=0

# Install Statamic CLI globally
RUN composer global require statamic/cli

ENTRYPOINT ["dbs-php-entrypoint"]
CMD ["php-fpm"]
