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
  # shellcheck disable=SC1090
  . "$CONFIG"
fi

mode="publish"
[ "${1:-}" = "--check" ] && mode="check"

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
# Регион не задаём: если облако потребует его для подписи, добавьте в файл ключей
# строку CRU_REGION=<значение из панели> и раскомментируйте следующую строку.
# export RCLONE_CONFIG_CRU_REGION="${CRU_REGION:-}"

# Тип содержимого выставляется явно. Без этого облако отдаёт HTML как поток байтов,
# и браузер скачивает файл вместо того, чтобы показать игру.
rclone copyto "$SOURCE" "cru:$CRU_BUCKET/index.html" \
  --s3-no-check-bucket \
  --header-upload "Content-Type: text/html; charset=utf-8" \
  --header-upload "Cache-Control: public, max-age=300" \
  --stats-one-line

echo
echo "Файл загружен в бакет $CRU_BUCKET."
echo "Адрес сайта: https://<доменное_имя_бакета>.s3-website.cloud.ru"
echo "Доменное имя бакета смотрите в панели, оно не всегда совпадает с именем бакета."
echo "Проверить, что страница отдаётся как HTML: bash scripts/publish-cloudru.sh --check"
