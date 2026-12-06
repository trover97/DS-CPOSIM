#!/usr/bin/env bash
# Публикация игры CPOSIM в Object Storage cloud.ru.
#
# Ключи не хранятся в репозитории. Скрипт берёт их из файла
#   ~/.config/cposim/cloudru.env
# либо из переменных окружения. Формат файла (права 600):
#   CRU_BUCKET=имя-бакета
#   CRU_KEY_ID=<tenant_id>:<key_id>
#   CRU_SECRET=<секретный_ключ>
#   CRU_SITE=https://<доменное_имя_бакета>.s3-website.cloud.ru   # необязательно, для проверки
#
# Запуск:  bash scripts/publish-cloudru.sh
# Проверка без загрузки:  bash scripts/publish-cloudru.sh --check
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$ROOT/prototypes/CPOSIM/index.html"
CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/cposim/cloudru.env"

if [ -f "$CONFIG" ]; then
  # Значения из окружения главнее файла: так можно разово указать другое имя бакета.
  _bucket="${CRU_BUCKET:-}" _key="${CRU_KEY_ID:-}" _secret="${CRU_SECRET:-}" _site="${CRU_SITE:-}"
  # shellcheck disable=SC1090
  . "$CONFIG"
  [ -n "$_bucket" ] && CRU_BUCKET="$_bucket"
  [ -n "$_key" ] && CRU_KEY_ID="$_key"
  [ -n "$_secret" ] && CRU_SECRET="$_secret"
  [ -n "$_site" ] && CRU_SITE="$_site"
  unset _bucket _key _secret _site
fi

mode="publish"
case "${1:-}" in
  --check) mode="check" ;;
  --diag) mode="diag" ;;
esac

if [ "$mode" = "check" ]; then
  if [ -z "${CRU_SITE:-}" ]; then
    echo "Для проверки задайте CRU_SITE, например https://my-bucket.s3-website.cloud.ru" >&2
    exit 1
  fi
  url="${CRU_SITE%/}/index.html"
  echo "Проверяю $url"
  headers="$(curl -sS -D- -o /tmp/cposim-published.html --max-time 20 "$url")"
  status_line="$(printf '%s' "$headers" | head -1)"
  code="$(printf '%s' "$status_line" | awk '{print $2}')"
  ctype="$(printf '%s' "$headers" | grep -i '^content-type:' | head -1)"
  size="$(wc -c < /tmp/cposim-published.html | tr -d ' ')"
  echo "Ответ: $status_line"
  echo "${ctype:-Content-Type: не указан}"
  echo "Размер: $size байт"
  if [ "$code" != "200" ]; then
    echo "Итог: сервер ответил $code. Файл не найден или доступ закрыт." >&2
    echo "Проверьте, что index.html загружен, а чтение объектов разрешено всем." >&2
    exit 3
  fi
  if printf '%s' "$ctype" | grep -qi 'text/html'; then
    echo "Итог: страница отдаётся как HTML, браузер её покажет."
  else
    echo "Итог: тип содержимого не HTML. Браузер скачает файл вместо показа игры." >&2
    echo "Загрузите index.html через панель cloud.ru с типом text/html." >&2
    exit 2
  fi
  exit 0
fi

if [ "$mode" = "diag" ]; then
  for name in CRU_BUCKET CRU_KEY_ID CRU_SECRET; do
    if [ -n "${!name:-}" ]; then echo "$name: задана"; else echo "$name: ПУСТО"; fi
  done
  case "${CRU_KEY_ID:-}" in
    *:*) echo "формат ключа: две части через двоеточие, ок" ;;
    *) echo "формат ключа: НЕТ двоеточия, облако может ответить missing tenant id" ;;
  esac
  export RCLONE_CONFIG_CRU_TYPE=s3
  export RCLONE_CONFIG_CRU_PROVIDER=Other
  export RCLONE_CONFIG_CRU_ENDPOINT=https://s3.cloud.ru
  export RCLONE_CONFIG_CRU_ACCESS_KEY_ID="$CRU_KEY_ID"
  export RCLONE_CONFIG_CRU_SECRET_ACCESS_KEY="$CRU_SECRET"
  echo "=== path-style, регион ru-central-1:"
  rclone lsd cru: --s3-region=ru-central-1 --contimeout 15s 2>&1 | tail -4
  echo "=== virtual-host, регион ru-central-1:"
  rclone lsd cru: --s3-region=ru-central-1 --s3-force-path-style=false --contimeout 15s 2>&1 | tail -4
  exit 0
fi

missing=()
for name in CRU_BUCKET CRU_KEY_ID CRU_SECRET; do
  [ -n "${!name:-}" ] || missing+=("$name")
done
if [ ${#missing[@]} -gt 0 ]; then
  echo "Не заданы переменные: ${missing[*]}" >&2
  echo "Положите их в $CONFIG или задайте в окружении." >&2
  exit 1
fi

if [ ! -f "$SOURCE" ]; then
  echo "Не найден файл игры: $SOURCE" >&2
  exit 1
fi

# Описание удалённого хранилища задаётся переменными окружения, без файла настроек.
export RCLONE_CONFIG_CRU_TYPE=s3
export RCLONE_CONFIG_CRU_PROVIDER=Other
export RCLONE_CONFIG_CRU_ENDPOINT=https://s3.cloud.ru
export RCLONE_CONFIG_CRU_ACCESS_KEY_ID="$CRU_KEY_ID"
export RCLONE_CONFIG_CRU_SECRET_ACCESS_KEY="$CRU_SECRET"

# Идентификатор ключа cloud.ru требует вид <tenant_id>:<key_id>.
# Без первой половины облако отвечает InvalidAccessKeyId.
case "$CRU_KEY_ID" in
  *:*) ;;
  *) echo "Ключ без идентификатора арендатора. Нужен вид <tenant_id>:<key_id>." >&2; exit 1 ;;
esac

# Тип содержимого выставляется явно. Без этого облако отдаёт HTML как поток байтов,
# и браузер скачивает файл вместо того, чтобы показать игру.
# В облаке у бакета два имени: служебное (имя в хранилище) и публичное доменное.
# Публичное вида cposim.s3.cloud.ru, служебное может быть другим. Для загрузки нужно
# служебное, поэтому сверяем его со списком и при единственном бакете подставляем сами.
REGION="${CRU_REGION:-ru-central-1}"
available="$(rclone lsf --dirs-only "cru:" --s3-region="$REGION" --contimeout 20s 2>/dev/null | sed 's:/$::')"
if [ -n "$available" ] && ! printf '%s\n' "$available" | grep -qx "$CRU_BUCKET"; then
  count="$(printf '%s\n' "$available" | grep -c .)"
  if [ "$count" = "1" ]; then
    echo "Бакета ${CRU_BUCKET} нет в хранилище, там один бакет: $available. Использую его как служебное имя." >&2
    CRU_BUCKET="$available"
  else
    echo "Бакета ${CRU_BUCKET} нет. Доступны: $(printf '%s' "$available" | tr '\n' ' ')" >&2
    echo "Укажите служебное имя в CRU_BUCKET. Публичное доменное имя для загрузки не подходит." >&2
    exit 1
  fi
fi

# Тип содержимого выставляется явно. Без этого облако отдаёт HTML как поток байтов,
# и браузер скачивает файл вместо того, чтобы показать игру.
rclone copyto "$SOURCE" "cru:$CRU_BUCKET/index.html" \
  --s3-no-check-bucket \
  --ignore-times \
  --s3-region="$REGION" \
  --header-upload "Content-Type: text/html; charset=utf-8" \
  --header-upload "Cache-Control: no-cache" \
  --stats-one-line

echo
echo "Файл загружен в бакет $CRU_BUCKET."
if [ -n "${CRU_SITE:-}" ]; then
  echo "Адрес сайта: ${CRU_SITE%/}"
  echo "Проверить: bash scripts/publish-cloudru.sh --check"
else
  echo "Публичный адрес сайта смотрите в панели: свойства бакета, доменное имя."
fi
