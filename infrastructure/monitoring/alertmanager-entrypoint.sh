#!/bin/sh
# Substitute environment variables in alertmanager config using sed
sed -e "s|\${TELEGRAM_BOT_TOKEN}|${TELEGRAM_BOT_TOKEN}|g" \
    -e "s|\${TELEGRAM_CHAT_ID}|${TELEGRAM_CHAT_ID}|g" \
    /etc/alertmanager/alertmanager.yml.template > /tmp/alertmanager.yml

# Start alertmanager with all passed arguments
exec /bin/alertmanager --config.file=/tmp/alertmanager.yml "$@"
