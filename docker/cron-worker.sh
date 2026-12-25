#!/bin/bash
# Tarefas agendadas do GLPI (equivalente ao crontab "* * * * * php front/cron.php").
set -euo pipefail

if [ "${GLPI_CRONTAB_ENABLED:-1}" != "1" ]; then
    echo "[cron] GLPI_CRONTAB_ENABLED=0: cron interno desligado."
    exec tail -f /dev/null
fi

cd /var/www/glpi
while true; do
    php front/cron.php || echo "[cron] front/cron.php retornou erro ($?)." >&2
    sleep 60
done
