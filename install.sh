#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR=/docker
NODE_RED_IMAGE=nodered/node-red:latest-debian
MODBUS_PACKAGE=node-red-contrib-modbus@5.62.1
TELEGRAM_PACKAGE=node-red-contrib-telegrambot@19.0.5
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
GREEN='\033[0;32m'; CYAN='\033[0;36m'; RED='\033[0;31m'; RESET='\033[0m'

trap 'printf "\n${RED}Ошибка в строке %s. Проверьте вывод выше.${RESET}\n" "$LINENO"' ERR

banner() {
  clear 2>/dev/null || true
  printf "${CYAN}╔══════════════════════════════════════════╗\n"
  printf "║       JetHub D1+ • установка сервисов    ║\n"
  printf "╚══════════════════════════════════════════╝${RESET}\n\n"
}
info() { printf "${GREEN}▶${RESET} %s\n" "$*"; }
die() { printf "${RED}Ошибка:${RESET} %s\n" "$*" >&2; exit 1; }
pause() {
  [[ -t 0 ]] || return 0
  read -r -p $'\nEnter — продолжить…' _ || true
}
valid_choice() { [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 >= $2 && 10#$1 <= $3 )); }
ask_choice() {
  local prompt="$1" min="$2" max="$3" value
  while true; do
    read -r -p "$prompt" value || die 'Ввод завершён.'
    if valid_choice "$value" "$min" "$max"; then REPLY=$((10#$value)); return; fi
    printf "Введите число от %s до %s.\n" "$min" "$max"
  done
}
ask_text() {
  local prompt="$1" default="${2:-}" value
  read -r -p "$prompt${default:+ [$default]}: " value || die 'Ввод завершён.'
  REPLY="${value:-$default}"
}
ask_nodered_password() {
  local password password_confirmation
  while true; do
    read -r -s -p 'Пароль Node-RED (не менее 12 символов): ' password || die 'Ввод пароля завершён.'
    printf '\n'
    if (( ${#password} < 12 )); then
      printf 'Пароль слишком короткий. Повторите ввод.\n'
      continue
    fi
    read -r -s -p 'Повторите пароль Node-RED: ' password_confirmation || die 'Ввод подтверждения пароля завершён.'
    printf '\n'
    if [[ "$password" == "$password_confirmation" ]]; then break; fi
    printf 'Пароли не совпадают. Повторите ввод.\n'
  done
  REPLY="$password"
}
valid_ipv4() {
  local ip="$1" IFS=.; local -a octets
  read -r -a octets <<< "$ip"
  [[ ${#octets[@]} -eq 4 ]] || return 1
  for octet in "${octets[@]}"; do [[ "$octet" =~ ^[0-9]{1,3}$ ]] && (( 10#$octet <= 255 )) || return 1; done
}
controller_ipv4_address() {
  local address
  address="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i=="src") {print $(i+1); exit}}' || true)"
  if [[ -z "$address" ]]; then
    address="$(ip -4 -o addr show scope global 2>/dev/null | awk '$2 !~ /^(docker0|br-|veth)/ {split($4, parts, "/"); print parts[1]; exit}' || true)"
  fi
  printf '%s' "$address"
}
valid_bus_address() {
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  local a=$((10#${BASH_REMATCH[1]})) b=$((10#${BASH_REMATCH[2]})) c=$((10#${BASH_REMATCH[3]}))
  (( a <= 15 && b <= 15 && c <= 255 ))
}
valid_knx_client_pool() {
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3}):([0-9]{1,3})$ ]] || return 1
  local area=$((10#${BASH_REMATCH[1]})) line=$((10#${BASH_REMATCH[2]})) first=$((10#${BASH_REMATCH[3]})) count=$((10#${BASH_REMATCH[4]}))
  valid_bus_address "$area.$line.$first" || return 1
  (( count >= 1 && count <= 256 - first )) || return 1
  [[ "$2" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  local server_area=$((10#${BASH_REMATCH[1]})) server_line=$((10#${BASH_REMATCH[2]})) server_device=$((10#${BASH_REMATCH[3]}))
  if (( area == server_area && line == server_line && server_device >= first && server_device < first + count )); then return 1; fi
  return 0
}

require_root() { [[ ${EUID:-$(id -u)} -eq 0 ]] || die 'Запустите скрипт от root: sudo bash install.sh'; }
require_platform() {
  [[ -r /etc/os-release ]] || die 'Не найден /etc/os-release.'
  . /etc/os-release
  [[ "${ID:-}" == debian || "${ID:-}" == armbian || "${ID:-}" == ubuntu ]] || die "Поддерживается Armbian/Debian/Ubuntu, обнаружен ${ID:-unknown}."
  [[ "$(uname -m)" == aarch64 || "$(uname -m)" == arm64 ]] || printf 'Предупреждение: проверенная архитектура — ARM64, сейчас %s.\n' "$(uname -m)"
}

update_system() {
  banner
  info 'Обновление индексов пакетов…'
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  info 'Установка доступных обновлений…'
  apt-get -y full-upgrade
  apt-get -y install ca-certificates curl gnupg jq gpiod
}

check_running_kernel_modules() {
  local running_kernel
  running_kernel="$(uname -r)"
  if [[ -d /lib/modules && ! -d "/lib/modules/$running_kernel" ]]; then
    printf 'Текущее ядро %s больше не имеет каталога модулей после обновления пакетов.\n' "$running_kernel"
    die 'Перезагрузите контроллер и запустите установщик снова из уже клонированного каталога: cd ~/JetHub-D1-setup && git pull --ff-only && bash install.sh'
  fi
}

ensure_gpio_boot() {
  install -d -m 0755 /usr/local/sbin
  cat > /usr/local/sbin/jethub-d1p-gpio-init <<'GPIOINIT'
#!/usr/bin/env bash
set -euo pipefail
# D1+ offsets documented by JetHome for kernels >= 6.2, global sysfs GPIO IDs.
declare -A gpio=([542]=out [541]=out [540]=out [558]=in [557]=in [556]=in [555]=in [522]=in [538]=out [539]=out)
for n in "${!gpio[@]}"; do
  if [[ ! -d "/sys/class/gpio/gpio$n" ]]; then echo "$n" > /sys/class/gpio/export 2>/dev/null || true; fi
  for _ in {1..10}; do [[ -d "/sys/class/gpio/gpio$n" ]] && break; sleep 0.1; done
  [[ -d "/sys/class/gpio/gpio$n" ]] || continue
  printf '%s\n' "${gpio[$n]}" > "/sys/class/gpio/gpio$n/direction" 2>/dev/null || true
  # Relay coils and both active-low STAT LED channels start de-energized/off.
  if [[ "${gpio[$n]}" == out ]]; then printf '0\n' > "/sys/class/gpio/gpio$n/value" 2>/dev/null || true; fi
done
GPIOINIT
  chmod 0755 /usr/local/sbin/jethub-d1p-gpio-init
  cat > /etc/systemd/system/jethub-d1p-gpio-init.service <<'GPIOUNIT'
[Unit]
Description=Initialize JetHub D1+ terminal GPIOs
After=systemd-modules-load.service
Before=docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/jethub-d1p-gpio-init
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
GPIOUNIT
  systemctl daemon-reload
  systemctl enable --now jethub-d1p-gpio-init.service
  info 'Включены 3 выхода реле, 4 входа, FN и оба канала STAT LED. I²C/SPI не трогались.'
}

install_mosquitto() {
  # Bind the anonymous broker only to Docker's private bridge, never to LAN/WAN.
  apt-get -y install docker.io mosquitto mosquitto-clients
  if ! systemctl enable --now docker; then
    systemctl status docker.service --no-pager -l || true
    journalctl -b -u docker.service --no-pager -n 80 || true
    die 'Docker не запустился. Причина приведена в журнале выше.'
  fi
  local bridge_ip
  for _ in {1..20}; do
    bridge_ip="$(ip -4 -o addr show dev docker0 2>/dev/null | awk '{split($4,a,"/"); print a[1]}')"
    [[ -n "$bridge_ip" ]] && break
    sleep 1
  done
  [[ "$bridge_ip" =~ ^172\. ]] || die 'Не удалось определить приватный Docker bridge для Mosquitto.'
  install -d -m 0755 /etc/mosquitto/conf.d
  cat > /etc/mosquitto/conf.d/jethub-lan.conf <<MOSQ
listener 1883 $bridge_ip
allow_anonymous true
MOSQ
  systemctl reset-failed mosquitto 2>/dev/null || true
  systemctl enable --now mosquitto
  systemctl restart mosquitto
  info "Mosquitto слушает только приватный Docker bridge $bridge_ip:1883; из LAN/Интернета порт не открыт."
}

install_xiot() {
  local raw_url='https://wiki.xiot.ru/index.php?title=Xiot-plc-installation&action=raw'
  local metadata version package_url checksum package_path free_mb installed_version answer
  [[ -d /run/systemd/system ]] || die 'XIOT-PLC требует systemd, работающий на хосте контроллера.'
  export DEBIAN_FRONTEND=noninteractive
  apt-get -y install --no-install-recommends bash sed coreutils python3 python3-cryptography wget ca-certificates
  info 'Проверяю актуальную версию и SHA-256 в официальной XIOT Wiki…'
  metadata="$(wget -qO- "$raw_url" | python3 -c '
import re, sys
text = sys.stdin.read()
stable = re.search(r"XIOT-PLC v([0-9]+(?:\.[0-9]+)*)", text)
urls = set(re.findall(r"https://xiot\.pro/system/plcversions/v([0-9]+(?:\.[0-9]+)*)/xiot\.deb", text))
hashes = re.findall(r"\x27([0-9a-fA-F]{64})  xiot-([0-9]+(?:\.[0-9]+)*)\.deb\x27\s*\|\s*sha256sum -c -", text)
if not stable or len(urls) != 1 or len(hashes) != 1:
    raise SystemExit("Страница установки XIOT изменилась: не удалось однозначно определить версию, URL и SHA-256.")
version = stable.group(1)
digest, hash_version = hashes[0]
url_version = next(iter(urls))
if version != url_version or version != hash_version:
    raise SystemExit("Версии пакета, ссылки и SHA-256 на странице XIOT не совпадают.")
print("\t".join((version, "https://xiot.pro/system/plcversions/v" + version + "/xiot.deb", digest.lower())))
')" || die 'Не удалось прочитать проверенные данные пакета из официальной XIOT Wiki.'
  IFS=$'\t' read -r version package_url checksum <<< "$metadata"
  [[ "$version" =~ ^[0-9]+([.][0-9]+)*$ && "$package_url" == "https://xiot.pro/system/plcversions/v$version/xiot.deb" && "$checksum" =~ ^[a-f0-9]{64}$ ]] || die 'Официальная XIOT Wiki вернула недопустимые метаданные пакета.'

  free_mb="$(df -Pm /opt | awk 'NR == 2 {print $4}')"
  [[ "$free_mb" =~ ^[0-9]+$ ]] && (( free_mb >= 100 )) || die "В /opt нужно не менее 100 МБ свободного места (сейчас ${free_mb:-неизвестно} МБ)."
  installed_version="$(dpkg-query -W -f='${Version}' xiot 2>/dev/null || true)"
  printf '\nОфициальный стабильный XIOT-PLC: v%s\n' "$version"
  if [[ -n "$installed_version" ]]; then printf 'Установленная версия: %s\n' "$installed_version"; fi
  printf 'Установка остановит и запустит заново службу xiot.service; связь с объектом может временно прерваться.\n'
  read -r -p 'Проверьте совместимость проекта с XIOT-EDITOR и выберите окно обслуживания. Продолжить? [y/N]: ' answer || die 'Ввод подтверждения завершён.'
  [[ "${answer,,}" == y || "${answer,,}" == yes || "${answer,,}" == д || "${answer,,}" == да ]] || { info 'Установка XIOT отменена.'; return; }

  package_path="/root/xiot-$version.deb"
  info "Скачиваю XIOT-PLC v$version…"
  wget -O "$package_path" "$package_url"
  printf '%s  %s\n' "$checksum" "$package_path" | sha256sum -c - || die 'SHA-256 пакета XIOT не совпал; пакет не установлен.'
  dpkg -i "$package_path"
  dpkg-query -W -f='${Status} ${Version}\n' xiot
  if ! systemctl is-active --quiet xiot.service; then
    systemctl status xiot.service --no-pager -l || true
    journalctl -u xiot.service -n 40 --no-pager || true
    die 'Пакет установлен, но xiot.service не перешёл в состояние active.'
  fi
  info "XIOT-PLC v$version установлен; xiot.service active. Проверьте проект и оборудование в XIOT-EDITOR."
}

install_knxd() {
  apt-get -y install knxd
  local mode addr pool serial gateway
  while true; do
    printf '\nТип подключения knxd:\n  1) KNX TP1 через TPUART serial-интерфейс\n  2) KNXnet/IP multicast routing\n  3) KNXnet/IP tunneling к IP-шлюзу\n'
    ask_choice 'Выбор [1-3]: ' 1 3; mode=$REPLY
    break
  done
  ask_text 'Физический адрес knxd (например 1.1.250)' '1.1.250'; addr=$REPLY
  valid_bus_address "$addr" || die 'Некорректный KNX физический адрес.'
  while true; do
    ask_text 'Пул клиентов: начальный адрес:число адресов (последний адрес должен быть ≤255)' '1.1.251:5'; pool=$REPLY
    if valid_knx_client_pool "$pool" "$addr"; then break; fi
    printf 'Пул некорректен: проверьте формат, диапазон до 255 и отсутствие адреса knxd в пуле.\n'
  done
  local backend server_opts='-D -T -R -S'
  case "$mode" in
    1)
      ask_text 'Путь TPUART serial (проверьте адаптер; на D1+ встроенного TP1 нет)' '/dev/ttyUSB0'; serial=$REPLY
      [[ "$serial" == /dev/* && "$serial" != *[[:space:]]* ]] || die 'Нужен путь устройства /dev/...'
      backend="tpuarts:$serial"
      ;;
    2) backend='ip:'; server_opts='' ;;
    3)
      ask_text 'IP-адрес KNXnet/IP gateway' '192.168.1.10'; gateway=$REPLY
      valid_ipv4 "$gateway" || die 'Некорректный IPv4 адрес.'
      backend="ipt:$gateway"
      server_opts=''
      ;;
  esac
  local opts="-e $addr -E $pool ${server_opts:+$server_opts }-b $backend"
  install -d -m 0755 /etc
  printf 'KNXD_OPTS="%s"\n' "$opts" > /etc/knxd.conf
  systemctl enable knxd 2>/dev/null || true
  systemctl restart knxd
  info 'Конфигурация knxd записана в /etc/knxd.conf.'
  if [[ "$mode" == 3 ]]; then
    info 'Проверяю запуск туннеля KNXnet/IP (12 секунд)…'
    sleep 12
    if ! systemctl is-active --quiet knxd; then
      printf 'Туннель не запустился. Проверьте адрес шлюза %s и доступность KNXnet/IP.\n' "$gateway"
      journalctl -u knxd -n 6 --no-pager || true
    fi
  fi
  systemctl --no-pager --full status knxd || true
}

install_docker() {
  if ! command -v docker >/dev/null 2>&1; then apt-get -y install docker.io docker-cli; fi
  if ! docker compose version >/dev/null 2>&1; then apt-get -y install docker-cli; fi
  if ! docker compose version >/dev/null 2>&1; then apt-get -y install docker-compose; fi
  systemctl enable --now docker
  install -d -m 0755 "$APP_DIR/node-red/data"
  local gpio_backing w1_backing
  gpio_backing="$(dirname -- "$(readlink -f /sys/class/gpio/gpio542 2>/dev/null || true)")"
  w1_backing="$(readlink -f /sys/bus/w1/devices/w1_bus_master1 2>/dev/null || true)"
  [[ -n "$gpio_backing" && -d "$gpio_backing" ]] || die 'Не удалось определить backing directory встроенных GPIO D1+.'
  [[ -n "$w1_backing" && -d "$w1_backing" ]] || die 'Не удалось определить 1-Wire bus master. Проверьте драйвер D1+.'
  printf 'GPIO_BACKING_DIR=%s\nW1_BACKING_DIR=%s\n' "$gpio_backing" "$w1_backing" > "$APP_DIR/.env"
  chmod 0644 "$APP_DIR/.env"
  install -m 0644 "$SCRIPT_DIR/docker/compose.yaml" "$APP_DIR/compose.yaml"
  install -m 0644 "$SCRIPT_DIR/docker/Dockerfile" "$APP_DIR/Dockerfile"
  cp -a "$SCRIPT_DIR/docker/node-red/nodes" "$APP_DIR/node-red/"
  if [[ ! -e "$APP_DIR/node-red/data/flows.json" ]]; then
    install -m 0644 "$SCRIPT_DIR/docker/node-red/data/flows.json" "$APP_DIR/node-red/data/flows.json"
  fi
  if [[ ! -e "$APP_DIR/node-red/data/package.json" ]]; then
    install -m 0644 "$SCRIPT_DIR/docker/node-red/data/package.json" "$APP_DIR/node-red/data/package.json"
  fi
  info "Файлы Node-RED подготовлены в $APP_DIR."
}

configure_nodered_auth() {
  [[ -f "$APP_DIR/node-red/data/settings.js" ]] && return
  local username password password_hash
  ask_text 'Логин администратора Node-RED' 'admin'; username=$REPLY
  [[ "$username" =~ ^[a-zA-Z0-9_.-]{1,32}$ ]] || die 'Логин: латинские буквы, цифры, точка, дефис или подчёркивание (до 32 символов).'
  ask_nodered_password; password=$REPLY; unset REPLY
  ( umask 077; printf 'username=%s\npassword=%s\n' "$username" "$password" > /root/.jethub-nodered-credentials )
  info 'Создаю хеш пароля Node-RED…'
  password_hash="$(printf '%s\n' "$password" | docker run --rm -i --entrypoint /bin/sh "$NODE_RED_IMAGE" -c 'node-red admin hash-pw' 2>/dev/null | tail -n 1 | awk '{print $NF}')"
  unset password
  [[ "$password_hash" == '$2b$'* || "$password_hash" == '$2a$'* || "$password_hash" == '$2y$'* ]] || die 'Не удалось создать хеш пароля Node-RED.'
  local credential_secret
  credential_secret="$(openssl rand -hex 32)"
  cat > "$APP_DIR/node-red/data/settings.js" <<SETTINGS
module.exports = {
    credentialSecret: "$credential_secret",
    adminAuth: {
        type: "credentials",
        users: [{ username: "$username", password: "$password_hash", permissions: "*" }]
    }
};
SETTINGS
  chmod 0600 "$APP_DIR/node-red/data/settings.js"
}

start_nodered() {
  install_docker
  info 'Подготавливаю образ Node-RED. При обновлении latest-debian сборка может занять несколько минут…'
  info 'Собираю образ Node-RED с поддержкой поиска serial-портов…'
  docker compose -f "$APP_DIR/compose.yaml" build --pull nodered </dev/null
  configure_nodered_auth
  (cd "$APP_DIR" && docker compose up -d --force-recreate nodered) </dev/null
  if ! docker compose -f "$APP_DIR/compose.yaml" exec -T nodered sh -c 'test -f /data/node_modules/jethome-d1p-gpio/package.json'; then
    docker compose -f "$APP_DIR/compose.yaml" exec -T nodered npm install --prefix /data /opt/jethome-d1p-gpio
    docker compose -f "$APP_DIR/compose.yaml" restart nodered
  fi
  wait_nodered
  local controller_ip
  controller_ip="$(controller_ipv4_address)"
  if valid_ipv4 "$controller_ip"; then
    info "Node-RED с авторизацией: http://$controller_ip:1880"
  else
    info 'Node-RED запущен на порту 1880. IPv4-адрес контроллера не найден.'
  fi
}

install_node() {
  local package
  local -a specs=()
  for package in "$@"; do
    case "$package" in
      node-red-contrib-modbus) specs+=("$MODBUS_PACKAGE") ;;
      node-red-contrib-telegrambot) specs+=("$TELEGRAM_PACKAGE") ;;
      *) specs+=("$package") ;;
    esac
  done
  start_nodered
  if [[ " $* " == *" node-red-contrib-modbus "* ]]; then
    # Remove the earlier experimental serialport override from an existing
    # /docker install, while preserving any unrelated npm overrides.
    docker compose -f "$APP_DIR/compose.yaml" exec -T nodered node -e '
      const fs=require("fs");
      const file="/data/package.json";
      if(!fs.existsSync(file)) process.exit(0);
      const p=JSON.parse(fs.readFileSync(file,"utf8"));
      const item=p.overrides&&p.overrides["@openp4nr/modbus-serial"];
      if(item&&item.serialport==="13.0.0") delete item.serialport;
      if(item&&Object.keys(item).length===0) delete p.overrides["@openp4nr/modbus-serial"];
      if(p.overrides&&Object.keys(p.overrides).length===0) delete p.overrides;
      fs.writeFileSync(file,JSON.stringify(p,null,2)+"\n");
    '
  fi
  docker compose -f "$APP_DIR/compose.yaml" exec -T nodered npm install --prefix /data "${specs[@]}"
  if [[ " $* " == *" node-red-contrib-modbus "* ]]; then
    docker compose -f "$APP_DIR/compose.yaml" exec -T nodered node -e '
      const fs=require("fs");
      const file="/data/node_modules/node-red-contrib-modbus/modbus/modbus-client.html";
      const source="node.ports.push(port.path)";
      const replacement="node.ports.push({label: port.path === \"/dev/ttyUSB0\" ? \"/dev/ttyUSB0 (RS485-1)\" : port.path === \"/dev/ttyUSB1\" ? \"/dev/ttyUSB1 (RS485-2)\" : port.path, value: port.path})";
      let html=fs.readFileSync(file,"utf8");
      if(html.includes(replacement)) process.exit(0);
      if(!html.includes(source)) throw new Error("Не найдено место для подписей serial-портов в Modbus-нoden");
      html=html.replace(source,replacement);
      fs.writeFileSync(file,html);
    '
  fi
  docker compose -f "$APP_DIR/compose.yaml" restart nodered
  wait_nodered
  info "Установлено: ${specs[*]}. Node-RED healthy."
}

install_wb_mr6cu_flow() {
  install_node node-red-contrib-modbus
  local flows_file="$APP_DIR/node-red/data/flows.json"
  python3 - "$flows_file" "$SCRIPT_DIR/docker/node-red/examples/wb-mr6cu-v2.json" <<'PY'
import json, os, shutil, sys, time
flows_path, template_path = sys.argv[1:]
with open(flows_path, encoding="utf-8") as f:
    current = json.load(f)
with open(template_path, encoding="utf-8") as f:
    additions = json.load(f)
if not isinstance(current, list) or not isinstance(additions, list):
    raise SystemExit("flows.json and WB-MR6CU template must both be arrays")
existing = {item.get("id") for item in current if isinstance(item, dict)}
incoming = {item.get("id") for item in additions if isinstance(item, dict)}
if len(incoming) != len(additions) or None in incoming:
    raise SystemExit("WB-MR6CU template contains missing or duplicate IDs")
overlap = existing & incoming
if overlap:
    if incoming <= existing:
        print("WB-MR6CU v2 flow is already installed; left it unchanged.")
        raise SystemExit(0)
    raise SystemExit("Partial WB-MR6CU flow IDs already exist; refusing to merge: " + ", ".join(sorted(overlap)))
backup = flows_path + ".backup-" + time.strftime("%Y%m%d-%H%M%S")
shutil.copy2(flows_path, backup)
current.extend(additions)
tmp = flows_path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(current, f, ensure_ascii=False, indent=2)
    f.write("\n")
os.chmod(tmp, os.stat(backup).st_mode & 0o777)
os.replace(tmp, flows_path)
print("Added WB-MR6CU v2 flow; previous flows backed up to " + backup)
PY
  docker compose -f "$APP_DIR/compose.yaml" restart nodered
  wait_nodered
  info 'WB-MR6CU v2 block installed: object commands in, six actual-state outputs.'
}

wait_nodered() {
  local health
  for _ in {1..45}; do
    health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' nodered 2>/dev/null || true)"
    [[ "$health" == healthy ]] && break
    sleep 2
  done
  [[ "$health" == healthy ]] || die "Node-RED не прошёл health check. Проверьте docker compose logs nodered."
}

gpio_flow() {
  [[ -f "$APP_DIR/compose.yaml" ]] || install_docker
  start_nodered
  info 'D1+ GPIO nodes и базовый flow уже размещены в /docker/node-red. Перезапускаю Node-RED для загрузки/обновления flow…'
  docker compose -f "$APP_DIR/compose.yaml" restart nodered
  wait_nodered
}

diagnostics() {
  banner
  printf 'Система: '; . /etc/os-release; printf '%s %s\n' "$PRETTY_NAME" "$(uname -r)"
  printf '\nRS-485:\n'; ls -l /dev/ttyUSB* 2>/dev/null || true
  printf '\nGPIO D1+:\n'
  for pair in 'реле-1:542' 'реле-2:541' 'реле-3:540' 'вход-1:558' 'вход-2:557' 'вход-3:556' 'вход-4:555' 'кнопка-FN:522' 'LED-красный:538' 'LED-зелёный:539'; do
    name=${pair%%:*}; pin=${pair#*:};
    if [[ -r "/sys/class/gpio/gpio$pin/value" ]]; then printf '  %-15s gpio%s=%s (%s)\n' "$name" "$pin" "$(cat "/sys/class/gpio/gpio$pin/value")" "$(cat "/sys/class/gpio/gpio$pin/direction")"; else printf '  %-15s gpio%s НЕ ЭКСПОРТИРОВАН\n' "$name" "$pin"; fi
  done
  printf '\n1-Wire:\n'; for f in /sys/bus/w1/devices/28-*/w1_slave; do
    [[ -r "$f" ]] && awk '
      NR == 1 { crc = ($0 ~ /YES/ ? "OK" : "ERROR") }
      index($0, "t=") {
        temperature = substr($0, index($0, "t=") + 2)
        if (temperature ~ /^-?[0-9]+$/) printf "  %s: %.3f °C (CRC %s)\n", FILENAME, temperature / 1000, crc
      }
    ' "$f"
  done
  printf '\nСлужбы:\n'; for s in docker mosquitto knxd jethub-d1p-gpio-init; do printf '  %-24s %s\n' "$s" "$(systemctl is-active "$s" 2>/dev/null || true)"; done
  pause
}

main_menu() {
  require_root; require_platform
  update_system
  check_running_kernel_modules
  ensure_gpio_boot
  while true; do
    banner
    cat <<'MENU'
╔══════════════════════════════════════════════════════════╗
║                 JetHub D1+ • меню установки              ║
╠══════════════════════════════════════════════════════════╣
║  1  Диагностика контроллера                              ║
║  2  Docker и Node-RED (latest-debian)                    ║
║  3  knxd (TP1 через TPUART или Ethernet)                 ║
║  4  Mosquitto MQTT                                       ║
║  5  Modbus-нода                                          ║
║  6  KNX Ultimate                                         ║
║  7  InfluxDB-нода                                        ║
║  8  Telegram-нода                                        ║
║  9  GPIO-ноды и базовый flow JetHub D1+                  ║
║ 10  Все Node-RED ноды                                    ║
║ 11  Установка XIOT-PLC                                   ║
║ 12  WB-MR6CU v2 • Modbus RTU                             ║
║  0  Выход                                                ║
╚══════════════════════════════════════════════════════════╝
MENU
    ask_choice 'Выберите пункт: ' 0 12
    case "$REPLY" in
      0) exit 0 ;;
      1) diagnostics ;;
      2) install_docker; start_nodered; pause ;;
      3) install_knxd; pause ;;
      4) install_mosquitto; pause ;;
      5) install_node node-red-contrib-modbus; pause ;;
      6) install_node node-red-contrib-knx-ultimate; pause ;;
      7) install_node node-red-contrib-influxdb; pause ;;
      8) install_node node-red-contrib-telegrambot; pause ;;
      9) gpio_flow; pause ;;
      10)
        install_mosquitto; install_docker
        install_node node-red-contrib-modbus node-red-contrib-knx-ultimate node-red-contrib-influxdb node-red-contrib-telegrambot
        pause ;;
      11) install_xiot; pause ;;
      12) install_wb_mr6cu_flow; pause ;;
    esac
  done
}

self_test() {
  valid_choice 0 0 10 || die 'self-test: выбор 0 должен приниматься.'
  valid_choice 12 0 12 || die 'self-test: выбор 12 должен приниматься.'
  ! valid_choice abc 0 12 || die 'self-test: текст должен отклоняться как выбор меню.'
  ! valid_choice 13 0 12 || die 'self-test: выбор за диапазоном должен отклоняться.'
  valid_ipv4 192.0.2.1 || die 'self-test: корректный IPv4 отклонён.'
  ! valid_ipv4 192.168.1.999 || die 'self-test: IPv4 с октетом >255 принят.'
  ! valid_ipv4 192.168.1 || die 'self-test: неполный IPv4 принят.'
  valid_bus_address 1.1.250 || die 'self-test: корректный KNX адрес отклонён.'
  ! valid_bus_address 16.1.1 || die 'self-test: зона KNX >15 принята.'
  ! valid_bus_address 1.1.256 || die 'self-test: KNX адрес >255 принят.'
  valid_knx_client_pool 1.1.251:5 1.1.250 || die 'self-test: допустимый пул 251–255 отклонён.'
  ! valid_knx_client_pool 1.1.251:6 1.1.250 || die 'self-test: пул за пределами 255 принят.'
  ! valid_knx_client_pool 1.1.251:16 1.1.250 || die 'self-test: переполненный пул принят.'
  ! valid_knx_client_pool 1.1.250:1 1.1.250 || die 'self-test: адрес knxd внутри пула принят.'
  ! valid_knx_client_pool nope 1.1.250 || die 'self-test: неверный формат пула принят.'
  local tested_password
  tested_password="$(ask_nodered_password <<< $'short\nlong-password-123\nwrong-password\nlong-password-123\nlong-password-123' >/dev/null; printf '%s' "$REPLY")"
  [[ "$tested_password" == 'long-password-123' ]] || die 'self-test: подтверждение пароля Node-RED не прошло.'
  printf 'OK: выбор меню, IPv4 и KNX адреса проверены.\n'
}

if [[ "${1:-}" == '--self-test' ]]; then self_test; exit 0; fi
main_menu "$@"
