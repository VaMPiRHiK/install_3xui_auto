#!/bin/bash

set -euo pipefail

# Генерация случайного WebBasePath из 18 символов [A-Za-z0-9]
generate_webbasepath() {
    tr -dc 'A-Za-z0-9' </dev/urandom | head -c 18
}

# Определение путей сертификатов (из БД или стандартных мест)
resolve_cert_paths() {
    CERT_PUBLIC_PATH=""
    CERT_PRIVATE_PATH=""

    if [ -f "${DB_PATH}" ]; then
        CERT_PUBLIC_PATH="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='webCertFile';" 2>/dev/null || true)"
        CERT_PRIVATE_PATH="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='webKeyFile';" 2>/dev/null || true)"
    fi

    if [ -z "${CERT_PUBLIC_PATH}" ]; then
        for p in /etc/x-ui/server.crt /etc/x-ui/x-ui.crt /root/cert.crt /root/fullchain.crt /etc/ssl/certs/x-ui.crt; do
            if [ -f "$p" ]; then
                CERT_PUBLIC_PATH="$p"
                break
            fi
        done
    fi

    if [ -z "${CERT_PRIVATE_PATH}" ]; then
        for p in /etc/x-ui/server.key /etc/x-ui/x-ui.key /root/private.key /root/cert.key /etc/ssl/private/x-ui.key; do
            if [ -f "$p" ]; then
                CERT_PRIVATE_PATH="$p"
                break
            fi
        done
    fi
}

# Чтение содержимого сертификатов
read_cert_contents() {
    CERT_PUBLIC_CONTENT="не найден"
    CERT_PRIVATE_CONTENT="не найден"

    if [ -n "${CERT_PUBLIC_PATH}" ] && [ -f "${CERT_PUBLIC_PATH}" ]; then
        CERT_PUBLIC_CONTENT="$(cat "${CERT_PUBLIC_PATH}")"
    fi

    if [ -n "${CERT_PRIVATE_PATH}" ] && [ -f "${CERT_PRIVATE_PATH}" ]; then
        CERT_PRIVATE_CONTENT="$(cat "${CERT_PRIVATE_PATH}")"
    fi
}

# Проверка root
if [ "${EUID}" -ne 0 ]; then
    echo "Ошибка: Запустите скрипт через sudo!"
    exit 1
fi

echo "--- Обновление системы и установка зависимостей ---"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y upgrade
apt-get install -y curl expect sqlite3 ca-certificates

# Если панель уже стоит, пробуем прочитать данные и показать
DB_PATH="/etc/x-ui/x-ui.db"
if [ -f "/usr/local/x-ui/x-ui" ] || [ -f "/usr/local/x-ui/bin/x-ui" ]; then
    USER_EXT=""
    PASS_EXT=""
    PORT_EXT=""
    PATH_EXT=""

    if [ -f "${DB_PATH}" ]; then
        USER_EXT="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='username';" 2>/dev/null || true)"
        PASS_EXT="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='password';" 2>/dev/null || true)"
        PORT_EXT="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='port';" 2>/dev/null || true)"
        PATH_EXT="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='webBasePath';" 2>/dev/null || true)"
    fi

    IP_EXT="$(curl -s ifconfig.me || true)"
    PATH_CLEAN="$(echo "${PATH_EXT:-}" | tr -d '"/' )"
    URL_EXT="https://${IP_EXT}:${PORT_EXT}/${PATH_CLEAN}/"
    resolve_cert_paths
    read_cert_contents

    echo "Полная информация:"
    echo "URL: ${URL_EXT}"
    echo "Username: ${USER_EXT:-не найден}"
    echo "Password: ${PASS_EXT:-не найден}"
    echo "Port: ${PORT_EXT:-не найден}"
    echo "WebBasePath: ${PATH_CLEAN:-не найден}"
    echo "PublicCertPath: ${CERT_PUBLIC_PATH:-не найден}"
    echo "PrivateCertPath: ${CERT_PRIVATE_PATH:-не найден}"
    echo "PublicCertificate:"
    echo "${CERT_PUBLIC_CONTENT}"
    echo "PrivateCertificate:"
    echo "${CERT_PRIVATE_CONTENT}"
    echo "Установка завершена успешно!"
    exit 0
fi

echo "--- Подготовка параметров установки 3x-ui ---"
RANDOM_WEBBASEPATH="$(generate_webbasepath)"
LOG_FILE="/tmp/3x_ui_install.log"
> "${LOG_FILE}"

echo "--- Установка панели 3x-ui ---"
expect <<EOF | tee "${LOG_FILE}"
set timeout -1
spawn bash -c "curl -Ls https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh | bash"

expect "Confirm the installation"
sleep 1
send "y\r"

expect "customize the Panel Port settings"
sleep 1
send "n\r"

expect "customize the Web Base Path"
sleep 1
send "y\r"

expect "Please set up your web base path"
sleep 1
send "${RANDOM_WEBBASEPATH}\r"

expect "Choose an option"
sleep 1
send "2\r"

expect "Port to use for ACME"
sleep 1
send "\r"

expect eof
EOF

echo -e "\n--- Обработка данных (пауза 2 сек) ---"
sleep 2

USER_EXT=""
PASS_EXT=""
PORT_EXT=""
PATH_EXT=""

# Сначала берем данные из базы
if [ -f "${DB_PATH}" ]; then
    USER_EXT="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='username';" 2>/dev/null || true)"
    PASS_EXT="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='password';" 2>/dev/null || true)"
    PORT_EXT="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='port';" 2>/dev/null || true)"
    PATH_EXT="$(sqlite3 "${DB_PATH}" "SELECT value FROM settings WHERE key='webBasePath';" 2>/dev/null || true)"
fi

# Если в базе чего-то нет — дочитываем из лога
if [ -z "${USER_EXT}" ]; then
    USER_EXT="$(awk '/Username:/{u=$NF} END{print u}' "${LOG_FILE}" | tr -d '\r' || true)"
fi
if [ -z "${PASS_EXT}" ]; then
    PASS_EXT="$(awk '/Password:/{p=$NF} END{print p}' "${LOG_FILE}" | tr -d '\r' || true)"
fi
if [ -z "${PORT_EXT}" ] || ! [[ "${PORT_EXT}" =~ ^[0-9]+$ ]]; then
    PORT_EXT="$(awk '/Port:[[:space:]]+[0-9]+/{port=$NF} END{print port}' "${LOG_FILE}" | tr -d '\r' || true)"
fi
if [ -z "${PATH_EXT}" ]; then
    PATH_EXT="$(awk '/WebBasePath:/{w=$NF} END{print w}' "${LOG_FILE}" | tr -d '\r' || true)"
fi

# Фолбэк на заранее сгенерированный путь, если не извлеклось
if [ -z "${PATH_EXT}" ]; then
    PATH_EXT="${RANDOM_WEBBASEPATH}"
fi

IP_EXT="$(curl -s ifconfig.me || true)"
PATH_CLEAN="$(echo "${PATH_EXT}" | tr -d '"/' )"
URL_EXT="https://${IP_EXT}:${PORT_EXT}/${PATH_CLEAN}/"
resolve_cert_paths
read_cert_contents

rm -f "${LOG_FILE}"

echo "Полная информация:"
echo "URL: ${URL_EXT}"
echo "Username: ${USER_EXT:-не найден}"
echo "Password: ${PASS_EXT:-не найден}"
echo "Port: ${PORT_EXT:-не найден}"
echo "WebBasePath: ${PATH_CLEAN:-не найден}"
echo "PublicCertPath: ${CERT_PUBLIC_PATH:-не найден}"
echo "PrivateCertPath: ${CERT_PRIVATE_PATH:-не найден}"
echo "PublicCertificate:"
echo "${CERT_PUBLIC_CONTENT}"
echo "PrivateCertificate:"
echo "${CERT_PRIVATE_CONTENT}"
echo "Установка завершена успешно!"
