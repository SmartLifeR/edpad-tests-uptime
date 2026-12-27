#!/usr/bin/env bash
# Внешняя проверка edpad-tests.ru. Состояние между запусками — в каталоге state/ (его хранит кеш Actions).
# Выход 1 только при начале сбоя: тогда GitHub присылает одно письмо, даже если Telegram не настроен.
set -uo pipefail
DOMAIN=${DOMAIN:-edpad-tests.ru}
STATE=${STATE:-state}
REMIND_SEC=$((6 * 3600))
RETRY_PAUSE=${RETRY_PAUSE:-20}
mkdir -p "$STATE"
now=$(date +%s)

# check <url> <что должно быть в ответе>: три попытки с паузой, чтобы не шуметь из-за разового сбоя
check() {
  local body i
  for i in 1 2 3; do
    body=$(curl -fsS --max-time 20 "$1" 2>/dev/null) && grep -qF "$2" <<< "$body" && return 0
    [ "$i" -lt 3 ] && sleep "$RETRY_PAUSE"
  done
  return 1
}

problems=()
check "https://$DOMAIN/" "EdPad Тесты" || problems+=("сайт https://$DOMAIN/ не открывается")
check "https://$DOMAIN/api/v1/healthz" '"ok":true' || problems+=("API или база данных (https://$DOMAIN/api/v1/healthz)")
end=$(echo | timeout 20 openssl s_client -connect "$DOMAIN:443" -servername "$DOMAIN" 2>/dev/null \
  | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
if [ -n "$end" ]; then
  days=$(( ($(date -d "$end" +%s) - now) / 86400 ))
  echo "сертификат действует ещё $days дн."
  [ "$days" -ge 7 ] || problems+=("сертификат HTTPS истекает через $days дн.")
fi

notify() {
  echo "$1"
  [ -n "${TELEGRAM_BOT_TOKEN:-}" ] && [ -n "${TELEGRAM_CHAT_ID:-}" ] || return 0
  # Беззвучно (disable_notification), как и уведомления с сервера, — так попросил владелец.
  curl -fsS --max-time 20 "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" --data-urlencode "text=EdPad Тесты · внешняя проверка · $1" \
    --data-urlencode "disable_notification=true" > /dev/null || echo "не удалось отправить в Telegram"
}

{ read -r status since alerted < "$STATE/status"; } 2>/dev/null || { status=ok; since=0; alerted=0; }
if [ ${#problems[@]} -eq 0 ]; then
  [ "$status" = down ] && notify "✅ Восстановлено, простой около $(( (now - since) / 60 )) мин."
  echo "ok 0 0" > "$STATE/status"
  echo "Всё работает"
  exit 0
fi

text=$(IFS=';'; echo "${problems[*]}" | sed 's/;/; /g')
if [ "$status" != down ]; then
  notify "🔴 Не работает: $text"
  echo "down $now $now" > "$STATE/status"
  exit 1
elif [ $((now - alerted)) -ge "$REMIND_SEC" ]; then
  notify "🔴 Всё ещё не работает ($(( (now - since) / 3600 )) ч): $text"
  echo "down $since $now" > "$STATE/status"
else
  echo "Сбой продолжается: $text"
fi
