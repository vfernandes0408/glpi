# GLPI - build local a partir do codigo deste repositorio.
#
# Diferente da imagem oficial (glpi/glpi), que baixa o tarball de uma release,
# esta imagem compila o codigo-fonte presente no contexto do build, entao as
# alteracoes locais (branches/PRs deste fork) entram na imagem.
#
#   docker compose up -d --build
#
# Build args:
#   PHP_VERSION - versao do PHP do builder e do runtime (padrao: 8.4)
#   NODE_IMAGE  - imagem de onde vem o Node.js do builder (padrao: node:24-alpine)
#                 O package.json exige node >= 24.11 com engine-strict=true.

ARG PHP_VERSION=8.4
ARG NODE_IMAGE=node:24-alpine

#####
# Builder: instala dependencias (Composer + npm), compila assets e locales
# usando o script oficial de release do GLPI (tools/build_glpi.sh).
#####
FROM ${NODE_IMAGE} AS node

FROM php:${PHP_VERSION}-cli-alpine AS builder

COPY --from=composer:latest /usr/bin/composer /usr/bin/composer
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

# bash/patch/gettext/perl: usados pelo build_glpi.sh e pela compilacao de locales
# git/unzip/curl: usados pelo Composer
# intl: extensao exigida para executar o console do GLPI durante o build
RUN apk add --no-cache bash patch gettext perl git unzip curl icu-dev libstdc++ \
    && docker-php-ext-configure intl \
    && docker-php-ext-install intl \
    && echo "memory_limit = 512M" > /usr/local/etc/php/conf.d/docker-php-memory.ini

WORKDIR /usr/src/glpi

# Codigo-fonte local (o .dockerignore exclui .git, vendor, node_modules etc.).
# O build_glpi.sh se recusa a rodar num repositorio Git, por isso o .git
# nao pode entrar no contexto.
COPY --chown=www-data:www-data . /usr/src/glpi

# Arquivos de deploy nao fazem parte da aplicacao.
RUN rm -rf docker Dockerfile docker-compose.yml docker-compose.yaml docker-compose.dev.yaml .env.example \
    && chown -R www-data:www-data /usr/src/glpi

USER www-data
RUN /usr/src/glpi/tools/build_glpi.sh

#####
# Runtime: Apache + PHP servindo /var/www/glpi/public
#####
FROM php:${PHP_VERSION}-apache AS app

LABEL org.opencontainers.image.title="GLPI (build local)" \
      org.opencontainers.image.description="Apache/PHP com o GLPI compilado a partir do codigo deste repositorio."

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        acl \
        default-mysql-client \
        iputils-ping \
        libbz2-dev \
        libcap2-bin \
        libfreetype6-dev \
        libicu-dev \
        libjpeg-dev \
        libldap2-dev \
        libpng-dev \
        libxml2-dev \
        libzip-dev \
        supervisor \
    \
    # Extensoes exigidas/recomendadas pelo GLPI e por plugins comuns
    && pecl install apcu redis \
    && docker-php-ext-enable apcu redis \
    && echo "apc.enable=1" >> /usr/local/etc/php/conf.d/docker-php-ext-apcu.ini \
    && docker-php-ext-install bcmath bz2 exif mysqli pdo_mysql soap zip \
    && docker-php-ext-configure gd --with-freetype --with-jpeg \
    && docker-php-ext-install gd \
    && docker-php-ext-configure intl \
    && docker-php-ext-install intl \
    && docker-php-ext-configure ldap --with-libdir="lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)/" \
    && docker-php-ext-install ldap \
    # O opcache ja vem habilitado nas imagens PHP 8.5+
    && case "$PHP_VERSION" in 8.5*) ;; *) docker-php-ext-install opcache ;; esac \
    \
    && a2enmod rewrite \
    && rm -rf /var/lib/apt/lists/* /tmp/pear

# Configuracao de producao do PHP
RUN ln -sf "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"

# Permite o Apache (rodando como www-data) escutar na porta 80
RUN setcap cap_net_bind_service=+ep /usr/sbin/apache2

COPY docker/apache/000-default.conf /etc/apache2/sites-available/000-default.conf
COPY docker/apache/zzz-glpi.conf /etc/apache2/conf-available/zzz-glpi.conf
COPY docker/php/glpi.ini $PHP_INI_DIR/conf.d/000-glpi.ini
COPY docker/supervisord.conf /etc/supervisor/supervisord.conf
COPY docker/entrypoint.sh docker/cron-worker.sh /opt/glpi/
RUN a2enconf zzz-glpi.conf \
    && chmod +x /opt/glpi/entrypoint.sh /opt/glpi/cron-worker.sh

# Aplicacao compilada no builder
COPY --from=builder --chown=www-data:www-data /usr/src/glpi /var/www/glpi

# Dados persistentes (config, files, marketplace e logs) ficam num volume,
# fora do codigo, para sobreviver a rebuilds da imagem.
RUN mkdir -p /var/glpi && chown www-data:www-data /var/glpi
VOLUME /var/glpi

ENV GLPI_INSTALL_MODE=DOCKER \
    GLPI_CONFIG_DIR=/var/glpi/config \
    GLPI_VAR_DIR=/var/glpi/files \
    GLPI_MARKETPLACE_DIR=/var/glpi/marketplace \
    GLPI_LOG_DIR=/var/glpi/logs \
    GLPI_SKIP_AUTOINSTALL=false \
    GLPI_SKIP_AUTOUPDATE=false \
    GLPI_CRONTAB_ENABLED=1

USER www-data
WORKDIR /var/www/glpi
EXPOSE 80

HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD php -r 'exit(@file_get_contents("http://127.0.0.1/") === false ? 1 : 0);'

ENTRYPOINT ["/opt/glpi/entrypoint.sh"]
CMD ["/usr/bin/supervisord", "-c", "/etc/supervisor/supervisord.conf"]
