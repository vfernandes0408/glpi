#!/bin/bash
# Entrypoint da imagem de build local, adaptado do entrypoint oficial
# (glpi-project/docker-images): prepara o volume /var/glpi, espera o banco,
# instala ou atualiza o GLPI e entrega o processo ao supervisord
# (Apache + cron).
set -euo pipefail

cd /var/www/glpi

# --- Diretorios persistentes (volume /var/glpi) ---------------------------
for dir in \
    "$GLPI_CONFIG_DIR" \
    "$GLPI_VAR_DIR" \
    "$GLPI_MARKETPLACE_DIR" \
    "$GLPI_LOG_DIR" \
    "$GLPI_VAR_DIR/_cache" \
    "$GLPI_VAR_DIR/_cron" \
    "$GLPI_VAR_DIR/_dumps" \
    "$GLPI_VAR_DIR/_graphs" \
    "$GLPI_VAR_DIR/_locales" \
    "$GLPI_VAR_DIR/_lock" \
    "$GLPI_VAR_DIR/_pictures" \
    "$GLPI_VAR_DIR/_plugins" \
    "$GLPI_VAR_DIR/_rss" \
    "$GLPI_VAR_DIR/_sessions" \
    "$GLPI_VAR_DIR/_tmp" \
    "$GLPI_VAR_DIR/_uploads" \
    "$GLPI_VAR_DIR/_inventories"
do
    mkdir -p "$dir"
done

for dir in "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_MARKETPLACE_DIR" "$GLPI_LOG_DIR"; do
    if [ ! -w "$dir" ]; then
        echo "ERRO: $dir nao e gravavel pelo usuario atual (UID $(id -u))." >&2
        echo "Garanta que o volume montado seja gravavel pelo www-data." >&2
        exit 1
    fi
done

# --- Logs do GLPI no stdout/stderr do container ----------------------------
for log in event.log cron.log mail.log; do
    touch "$GLPI_LOG_DIR/$log"
    tail -n 0 -F "$GLPI_LOG_DIR/$log" > /proc/1/fd/1 &
done
for log in php-errors.log sql-errors.log mail-errors.log access-errors.log; do
    touch "$GLPI_LOG_DIR/$log"
    tail -n 0 -F "$GLPI_LOG_DIR/$log" > /proc/1/fd/2 &
done

# --- Banco de dados ---------------------------------------------------------
db_configured() {
    [ -n "${GLPI_DB_HOST:-}" ] && [ -n "${GLPI_DB_PORT:-}" ] \
        && [ -n "${GLPI_DB_NAME:-}" ] && [ -n "${GLPI_DB_USER:-}" ] \
        && [ -n "${GLPI_DB_PASSWORD:-}" ]
}

if ! db_configured; then
    echo "GLPI_DB_* incompleto: pulando espera do banco, instalacao e atualizacao automaticas."
    exec "$@"
fi

echo "Aguardando o banco de dados em ${GLPI_DB_HOST}:${GLPI_DB_PORT}..."
attempts=120
until php -r '
    $conn = @new mysqli();
    @$conn->real_connect(
        getenv("GLPI_DB_HOST"),
        getenv("GLPI_DB_USER"),
        getenv("GLPI_DB_PASSWORD"),
        "",
        (int) getenv("GLPI_DB_PORT")
    );
    exit($conn->connect_error ? 1 : 0);
' 2>/dev/null; do
    attempts=$((attempts - 1))
    if [ "$attempts" -eq 0 ]; then
        echo "ERRO: banco de dados inacessivel apos 120 tentativas." >&2
        exit 1
    fi
    sleep 1
done
echo "Banco de dados acessivel."

glpi_installed() {
    [ -f "$GLPI_CONFIG_DIR/config_db.php" ] || return 1
    # db:check: 0 ok, 1-4 avisos de diferenca de schema, 5 erro de conexao,
    # 6 versao nao encontrada, 7 nenhuma tabela.
    local code=0
    bin/console db:check --quiet || code=$?
    [ "$code" -lt 5 ]
}

if glpi_installed; then
    if [ "${GLPI_SKIP_AUTOUPDATE:-false}" != "true" ]; then
        echo "GLPI instalado: rodando database:update..."
        # GLPI_AUTOUPDATE_ARGS permite passar opcoes extras, ex.: --allow-unstable
        # shellcheck disable=SC2086
        bin/console database:update --no-interaction ${GLPI_AUTOUPDATE_ARGS:-}
    fi
elif [ "${GLPI_SKIP_AUTOINSTALL:-false}" != "true" ]; then
    echo "GLPI nao instalado: rodando database:install..."
    bin/console database:install \
        --db-host="$GLPI_DB_HOST" \
        --db-port="$GLPI_DB_PORT" \
        --db-name="$GLPI_DB_NAME" \
        --db-user="$GLPI_DB_USER" \
        --db-password="$GLPI_DB_PASSWORD" \
        --no-interaction
    echo "Instalacao concluida. Acesso inicial: usuario glpi / senha glpi (troque no primeiro login)."
fi

exec "$@"
