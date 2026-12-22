#!/usr/bin/env bash
# Linux Print Tools v2.3.1 - cập nhật 22/12/2026
# Detect USB / DNS-SD / IPP printers, display clean multi-line colored cards
# (bold green share name, white details), exclude receipt/POS devices,
# auto-install vendor drivers (+ hplip-gui for HP, run hp-systray only when
# an hp:/ or hpfax:/ queue exists), prefer direct IPP URI over dnssd://,
# set default queue if none exists, lock cups-browsed, and turn off Avahi D-Bus
# with progress output & timeouts when safe to hide temporary printers in WPS/Qt/GTK.

set -Eeuo pipefail
IFS=$'\n\t'

VERSION="2.3.1"
LOG_FILE="/var/log/linux-print-tools.log"
TMP_DIR="$(mktemp -d)"
PPD_CACHE="$TMP_DIR/ppds.txt"
AVAHI_CONF="/etc/avahi/avahi-daemon.conf"
PREV_AVAHI_DBUS="unknown"
AVAHI_TOUCHED=0
AVAHI_FINALIZED=0

log_raw() {
  printf '%s\n' "$*" >> "$LOG_FILE" 2>/dev/null || true
}

msg_out() {
  local color="$1" tag="$2" text="$3"
  printf '\033[%sm[%s]\033[0m %s\n' "$color" "$tag" "$text"
  log_raw "[$(date '+%F %T')] [$tag] $text"
}

info() { msg_out "32" "INFO" "$*"; }
warn() { msg_out "33" "WARN" "$*" >&2; }
err()  { msg_out "31" "ERROR" "$*" >&2; }
die()  { err "$*"; exit 1; }

get_avahi_dbus() {
  [[ -f "$AVAHI_CONF" ]] || { printf 'missing\n'; return 0; }
  python3 - "$AVAHI_CONF" <<'PY'
import re, sys
txt = open(sys.argv[1], encoding='utf-8', errors='replace').read()
m = re.search(r'(?m)^\s*enable-dbus\s*=\s*(\S+)', txt)
if m:
    print(m.group(1).strip().lower())
else:
    print('default')
PY
}

set_avahi_dbus() {
  local desired="$1"
  [[ -f "$AVAHI_CONF" ]] || return 0
  python3 - "$AVAHI_CONF" "$desired" <<'PY'
import re, sys
p, val = sys.argv[1], sys.argv[2]
txt = open(p, encoding='utf-8', errors='replace').read()
if re.search(r'(?m)^#?\s*enable-dbus\s*=', txt):
    txt = re.sub(r'(?m)^#?\s*enable-dbus\s*=.*$', f'enable-dbus={val}', txt)
elif '[server]' in txt:
    txt = txt.replace('[server]', f'[server]\nenable-dbus={val}', 1)
else:
    txt = f'[server]\nenable-dbus={val}\n' + txt
open(p, 'w', encoding='utf-8').write(txt)
PY
}

cleanup() {
  local rc=$?
  trap - EXIT
  if [[ "$AVAHI_FINALIZED" -eq 0 && "$AVAHI_TOUCHED" -eq 1 && "$PREV_AVAHI_DBUS" == "no" ]]; then
    set_avahi_dbus "no" >/dev/null 2>&1 || true
    timeout 15 systemctl restart avahi-daemon >/dev/null 2>&1 || true
    timeout 15 systemctl restart cups >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
  exit "$rc"
}

on_err() {
  local rc=$? line="${1:-?}" cmd="${2:-}"
  trap - ERR
  err "Lỗi tại dòng $line (mã thoát $rc): $cmd"
  err "Xem log chi tiết: $LOG_FILE"
  exit "$rc"
}

trap cleanup EXIT
trap 'on_err "$LINENO" "$BASH_COMMAND"' ERR

if [[ $EUID -ne 0 ]]; then
  die "Chạy bằng quyền root: sudo bash $0"
fi

mkdir -p "$(dirname "$LOG_FILE")"
touch "$LOG_FILE"
chmod 600 "$LOG_FILE"
log_raw "===== Linux Print Tools v$VERSION - $(date '+%F %T') ====="

printf '\n============================================================\n'
printf ' Linux Print Tools v%s\n' "$VERSION"
printf ' Phát hiện và cài đặt máy in USB / mạng (Kubuntu / Mint)\n'
printf '============================================================\n\n'

export DEBIAN_FRONTEND=noninteractive

install_apt_pkgs() {
  local to_install=() pkg candidate pkg_list
  for pkg in "$@"; do
    if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
      continue
    fi
    candidate="$(apt-cache policy "$pkg" 2>/dev/null | awk '/Candidate:/ {print $2; exit}' || true)"
    if [[ -n "$candidate" && "$candidate" != "(none)" ]]; then
      to_install+=("$pkg")
    else
      warn "Gói '$pkg' không có nguồn cài trong kho APT hiện tại, bỏ qua."
    fi
  done

  if (( ${#to_install[@]} > 0 )); then
    local IFS=' '
    pkg_list="${to_install[*]}"
    info "Đang tải và cài đặt gói: $pkg_list"
    if ! apt-get install -y "${to_install[@]}" >>"$LOG_FILE" 2>&1; then
      warn "Cài đặt gói gặp lỗi. 15 dòng cuối của log:"
      tail -n 15 "$LOG_FILE" >&2 || true
      return 1
    fi
  else
    info "Các gói cần thiết đã được cài sẵn."
  fi
}

info "Cập nhật danh sách gói và cài đặt thành phần CUPS cốt lõi..."
if ! apt-get update -qq >>"$LOG_FILE" 2>&1; then
  warn "apt-get update có cảnh báo/lỗi, vẫn tiếp tục kiểm tra gói từ cache APT..."
fi

install_apt_pkgs \
  cups cups-client cups-filters cups-ipp-utils \
  avahi-daemon avahi-utils usbutils ipp-usb \
  python3 curl || die "Không thể cài các thành phần CUPS cốt lõi."

# Khóa cups-browsed để chặn tự động thêm máy in rác; tạm bật Avahi D-Bus chỉ để quét mạng
systemctl stop cups-browsed >/dev/null 2>&1 || true
systemctl disable cups-browsed >/dev/null 2>&1 || true
systemctl mask cups-browsed >/dev/null 2>&1 || true
if [[ -f /etc/cups/cupsd.conf ]]; then
  sed -i 's/^Browsing Yes/Browsing No/g; s/^Browsing On/Browsing Off/g' /etc/cups/cupsd.conf
fi

PREV_AVAHI_DBUS="$(get_avahi_dbus)"
if [[ "$PREV_AVAHI_DBUS" != "yes" && -f "$AVAHI_CONF" ]]; then
  set_avahi_dbus "yes"
  AVAHI_TOUCHED=1
fi

systemctl enable --now cups >/dev/null 2>&1 || true
systemctl enable --now avahi-daemon >/dev/null 2>&1 || true
timeout 15 systemctl restart avahi-daemon >/dev/null 2>&1 || warn "Khởi động lại avahi-daemon chậm hoặc gặp lỗi."
timeout 15 systemctl restart cups >/dev/null 2>&1 || warn "Khởi động lại cups chậm hoặc gặp lỗi."
sleep 2

decode_uri() {
  python3 - "$1" <<'PY'
import sys, urllib.parse
print(urllib.parse.unquote(sys.argv[1]))
PY
}

detect_vendor() {
  local s="${1^^}"
  if [[ "$s" =~ HEWLETT|PACKARD|DESKJET|LASERJET|OFFICEJET|ENVY|SMART[[:space:]_-]*TANK|(^|[^A-Z0-9])HP([^A-Z0-9]|$) ]]; then
    printf 'HP'
  elif [[ "$s" =~ BROTHER|HL[-_[:space:]]?[LB]?[0-9]{3,4}|MFC[-_[:space:]]?[LB]?[0-9]{3,4}|DCP[-_[:space:]]?[LB]?[0-9]{3,4} ]]; then
    printf 'BROTHER'
  elif [[ "$s" =~ CANON|PIXMA|IMAGECLASS|IMAGERUNNER|LBP[0-9]{3,4}|MF[0-9]{3,4} ]]; then
    printf 'CANON'
  elif [[ "$s" =~ EPSON|ECOTANK|WORKFORCE|STYLUS|(^|[^A-Z0-9])L[0-9]{4}([^0-9]|$) ]]; then
    printf 'EPSON'
  elif [[ "$s" =~ SAMSUNG|SCX[-_[:space:]]?[0-9]|ML[-_[:space:]]?[0-9]|XPRESS[[:space:]_-]*M ]]; then
    printf 'SAMSUNG'
  elif [[ "$s" =~ RICOH|AFICIO|SP[[:space:]_-]*[0-9]{3,4}|MP[[:space:]_-]*[0-9]{3,4}|SAVIN|LANIER|GESTETNER ]]; then
    printf 'RICOH'
  elif [[ "$s" =~ XEROX|PHASER|WORKCENTRE|VERSALINK|ALTALINK|FUJI ]]; then
    printf 'XEROX'
  elif [[ "$s" =~ KYOCERA|ECOSYS|TASKALFA ]]; then
    printf 'KYOCERA'
  elif [[ "$s" =~ KONICA|MINOLTA|BIZHUB|MAGICOLOR ]]; then
    printf 'KONICA'
  elif [[ "$s" =~ DATAMAX|ZEBRA|TSC|GODEX|ARGOX ]]; then
    printf 'LABEL'
  elif [[ "$s" =~ LEXMARK|TOSHIBA|SHARP|OKI ]]; then
    printf 'OFFICE_GENERIC'
  else
    printf 'OTHER'
  fi
}

has_hp_backend_queue() {
  local out
  out="$(LC_ALL=C lpstat -v 2>/dev/null || true)"
  grep -qE '^device[[:space:]]+for[[:space:]]+[^:]+:[[:space:]]+(hp|hpfax):/' <<< "$out"
}

start_hp_systray() {
  if ! has_hp_backend_queue; then
    info "Bỏ qua khởi chạy hp-systray vì chưa có hàng đợi dùng backend hp:/ hoặc hpfax:/ (gói hplip-gui đã cài sẵn cho máy thêm qua hp-setup)."
    return 0
  fi

  local target_user="${SUDO_USER:-}"
  if [[ -z "$target_user" || "$target_user" == "root" ]]; then
    info "Chạy 'hp-systray &' bằng tài khoản desktop thường để hiện biểu tượng HP."
    return 0
  fi
  if ! command -v hp-systray >/dev/null 2>&1; then
    warn "Chưa có lệnh hp-systray (kiểm tra lại gói hplip-gui)."
    return 0
  fi
  if pgrep -u "$target_user" -f '[h]p-systray' >/dev/null 2>&1; then
    info "hp-systray đang chạy sẵn cho tài khoản $target_user."
    return 0
  fi

  local uid target_group runtime_dir target_home bus_addr tray_log
  uid="$(id -u "$target_user")"
  target_group="$(id -gn "$target_user")"
  runtime_dir="/run/user/$uid"
  target_home="$(getent passwd "$target_user" | cut -d: -f6)"
  bus_addr="unix:path=$runtime_dir/bus"
  tray_log="$target_home/.hplip-systray.log"

  if [[ ! -S "$runtime_dir/bus" ]]; then
    warn "Không thấy phiên desktop của $target_user; biểu tượng HP sẽ tự bật ở lần đăng nhập tới."
    return 0
  fi

  local disp="" xauth="" wdisp="" desk="" stype="" gui_pid env_dump
  gui_pid="$(pgrep -u "$target_user" -o -x 'plasmashell|cinnamon|gnome-shell|xfce4-panel|mate-panel' 2>/dev/null || true)"
  if [[ -n "$gui_pid" && -r "/proc/$gui_pid/environ" ]]; then
    env_dump="$(tr '\0' '\n' < "/proc/$gui_pid/environ" 2>/dev/null || true)"
    disp="$(printf '%s\n' "$env_dump" | awk -F= '$1=="DISPLAY"{print substr($0,9); exit}' || true)"
    wdisp="$(printf '%s\n' "$env_dump" | awk -F= '$1=="WAYLAND_DISPLAY"{print substr($0,17); exit}' || true)"
    xauth="$(printf '%s\n' "$env_dump" | awk -F= '$1=="XAUTHORITY"{print substr($0,12); exit}' || true)"
    desk="$(printf '%s\n' "$env_dump" | awk -F= '$1=="XDG_CURRENT_DESKTOP"{print substr($0,21); exit}' || true)"
    stype="$(printf '%s\n' "$env_dump" | awk -F= '$1=="XDG_SESSION_TYPE"{print substr($0,18); exit}' || true)"
  fi
  disp="${disp:-${DISPLAY:-:0}}"
  if [[ -z "$xauth" && -f "$target_home/.Xauthority" ]]; then
    xauth="$target_home/.Xauthority"
  fi

  local env_args=(
    "HOME=$target_home"
    "PATH=/usr/local/bin:/usr/bin:/bin"
    "DISPLAY=$disp"
    "XDG_RUNTIME_DIR=$runtime_dir"
    "DBUS_SESSION_BUS_ADDRESS=$bus_addr"
  )
  if [[ -n "$xauth" && -f "$xauth" ]]; then
    env_args+=("XAUTHORITY=$xauth")
  fi
  if [[ -n "$wdisp" ]]; then
    env_args+=("WAYLAND_DISPLAY=$wdisp")
  fi
  if [[ -n "$desk" ]]; then
    env_args+=("XDG_CURRENT_DESKTOP=$desk")
  fi
  if [[ -n "$stype" ]]; then
    env_args+=("XDG_SESSION_TYPE=$stype")
  fi

  info "Đang khởi chạy biểu tượng HP (hp-systray) cho tài khoản $target_user..."
  rm -f "$tray_log" 2>/dev/null || true
  touch "$tray_log" 2>/dev/null || true
  chown "$target_user:$target_group" "$tray_log" 2>/dev/null || true
  sudo -u "$target_user" -H env "${env_args[@]}" setsid hp-systray </dev/null >>"$tray_log" 2>&1 &
  sleep 1

  if pgrep -u "$target_user" -f '[h]p-systray' >/dev/null 2>&1; then
    info "hp-systray đã khởi chạy (log: $tray_log)."
  else
    warn "hp-systray không duy trì chạy nền. Xem log: $tray_log"
    tail -n 10 "$tray_log" >&2 2>/dev/null || true
  fi
}

install_vendor_driver() {
  local vendor="$1"
  info "Nhận diện hãng máy in: $vendor — đang kiểm tra và cài driver tương ứng..."
  case "$vendor" in
    HP)
      install_apt_pkgs hplip hplip-data hplip-gui printer-driver-hpcups printer-driver-hpijs printer-driver-postscript-hp || true
      ;;
    BROTHER)
      install_apt_pkgs printer-driver-brlaser printer-driver-ptouch printer-driver-gutenprint foomatic-db-compressed-ppds openprinting-ppds || true
      ;;
    CANON)
      install_apt_pkgs printer-driver-gutenprint foomatic-db-compressed-ppds openprinting-ppds printer-driver-foo2zjs || true
      ;;
    EPSON)
      install_apt_pkgs printer-driver-escpr printer-driver-gutenprint openprinting-ppds || true
      ;;
    SAMSUNG|XEROX)
      install_apt_pkgs printer-driver-splix printer-driver-foo2zjs foomatic-db-compressed-ppds openprinting-ppds || true
      ;;
    RICOH)
      install_apt_pkgs printer-driver-pxljr printer-driver-gutenprint foomatic-db-compressed-ppds openprinting-ppds || true
      ;;
    KYOCERA)
      install_apt_pkgs foomatic-db-compressed-ppds openprinting-ppds printer-driver-gutenprint || true
      ;;
    KONICA)
      install_apt_pkgs printer-driver-m2300w printer-driver-min12xxw printer-driver-foo2zjs foomatic-db-compressed-ppds openprinting-ppds || true
      ;;
    LABEL)
      warn "Máy in tem nhãn/mã vạch thường cần PPD riêng của hãng hoặc cấu hình hàng đợi RAW."
      ;;
    OFFICE_GENERIC|OTHER)
      install_apt_pkgs printer-driver-gutenprint foomatic-db-compressed-ppds openprinting-ppds printer-driver-foo2zjs || true
      ;;
  esac
}

refresh_ppd_cache() {
  lpinfo -m > "$PPD_CACHE" 2>/dev/null || true
}

make_queue_name() {
  python3 - "$1" <<'PY'
import re, sys
s = sys.argv[1].lower()
s = re.sub(r'[^a-z0-9]+', '_', s).strip('_')
print((s[:100] or 'printer'))
PY
}

find_existing_queue() {
  local wanted="$1" q normalized
  wanted="$(make_queue_name "$wanted")"
  while IFS= read -r q; do
    [[ -n "$q" ]] || continue
    normalized="$(make_queue_name "$q")"
    if [[ "$normalized" == "$wanted" ]]; then
      printf '%s\n' "$q"
      return 0
    fi
  done < <(LC_ALL=C lpstat -p 2>/dev/null | awk '$1 == "printer" {print $2}' || true)
  return 1
}

queue_state() {
  local q="$1" line
  line="$(LC_ALL=C lpstat -p "$q" 2>/dev/null | head -n1 || true)"
  if [[ "$line" =~ is[[:space:]]+([^.]*) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf '%s' "đã tồn tại"
  fi
}

finalize_avahi() {
  AVAHI_FINALIZED=1
  [[ -f "$AVAHI_CONF" ]] || return 0

  local dnssd_queues=()
  while IFS= read -r line; do
    if [[ "$line" =~ ^device[[:space:]]+for[[:space:]]+([^:]+):[[:space:]]+dnssd:// ]]; then
      dnssd_queues+=("${BASH_REMATCH[1]}")
    fi
  done < <(LC_ALL=C lpstat -v 2>/dev/null || true)

  if (( ${#dnssd_queues[@]} > 0 )); then
    local IFS=', '
    warn "Giữ nguyên enable-dbus=yes vì còn hàng đợi đang dùng dnssd://: ${dnssd_queues[*]}"
    warn "Nếu muốn ẩn máy in tự động trong WPS Office, hãy cập nhật các hàng đợi trên sang IPP trực tiếp (ipp://IP:631/printers/...)."
    return 0
  fi

  info "Đang tắt Avahi D-Bus (enable-dbus=no) và khởi động lại dịch vụ in..."
  set_avahi_dbus "no"
  timeout 15 systemctl restart avahi-daemon >/dev/null 2>&1 || warn "Khởi động lại avahi-daemon chậm hoặc gặp lỗi."
  timeout 15 systemctl restart cups >/dev/null 2>&1 || warn "Khởi động lại cups chậm hoặc gặp lỗi."
  info "Đã tắt Avahi D-Bus để ẩn danh sách máy in tự động trên WPS Office / ứng dụng khác."
}

REPLY_TTY=""
prompt_tty() {
  local prompt="$1"
  REPLY_TTY=""
  printf '%s' "$prompt" > /dev/tty
  IFS= read -r REPLY_TTY < /dev/tty || return 1
  REPLY_TTY="${REPLY_TTY//$'\r'/}"
}

info "Đang quét máy in USB / mạng và truy vấn thông tin chi tiết (Avahi / IPP)..."
LPINFO_V="$TMP_DIR/lpinfo_v.txt"
AVAHI_IPP="$TMP_DIR/avahi_ipp.txt"
AVAHI_IPPS="$TMP_DIR/avahi_ipps.txt"
IPP_TEST="$TMP_DIR/attrs.test"

lpinfo -v > "$LPINFO_V" 2>/dev/null || true
if command -v avahi-browse >/dev/null 2>&1; then
  timeout 6 avahi-browse -rpt _ipp._tcp > "$AVAHI_IPP" 2>/dev/null || true
  timeout 6 avahi-browse -rpt _ipps._tcp > "$AVAHI_IPPS" 2>/dev/null || true
else
  : > "$AVAHI_IPP"
  : > "$AVAHI_IPPS"
fi

cat > "$IPP_TEST" <<'EOF'
{
    NAME "Get printer attributes"
    OPERATION Get-Printer-Attributes
    GROUP operation-attributes-tag
    ATTR charset attributes-charset utf-8
    ATTR language attributes-natural-language en
    ATTR uri printer-uri $uri
    ATTR keyword requested-attributes printer-make-and-model,printer-info,printer-location,color-supported,sides-supported
    STATUS successful-ok
    STATUS successful-ok-ignored-or-substituted-attributes
}
EOF

# Phân tích lpinfo -v + TXT record từ avahi-browse + fallback ipptool để lấy Model / IP / Vị trí / Tính năng / Direct IPP URI
python3 - "$LPINFO_V" "$AVAHI_IPP" "$AVAHI_IPPS" "$IPP_TEST" "$TMP_DIR/usable.tsv" "$TMP_DIR/excluded.tsv" <<'PY'
import re
import shutil
import subprocess
import sys
import urllib.parse

lpinfo_path, avahi_ipp_path, avahi_ipps_path, ipp_test_path, usable_path, excluded_path = sys.argv[1:7]

POS_RE = re.compile(
    r'BIXOLON|SRP[-_\s]?[0-9]|FP[-_\s]?2000|STAR[\s_-]*MICRONICS|TSP[0-9]{2,}|'
    r'RONGTA|XPRINTER|SEWOO|SNBC|EPSON[\s_-]?TM|TM[-_\s]?T[0-9]|'
    r'RECEIPT[\s_-]*PRINTER|THERMAL[\s_-]*RECEIPT',
    re.IGNORECASE,
)

GENERIC_MODELS = {
    'local raw printer', 'raw queue', 'unknown', 'generic text-only printer',
}

def clean_cell(s: str) -> str:
    return re.sub(r'[\t\r\n]+', ' ', s or '').strip()

def unescape_avahi(s: str) -> str:
    raw = bytearray()
    i = 0
    n = len(s)
    while i < n:
        if s[i] == '\\' and i + 3 < n and s[i + 1:i + 4].isdigit():
            val = int(s[i + 1:i + 4])
            if 0 <= val <= 255:
                raw.append(val)
                i += 4
                continue
        raw.extend(s[i].encode('utf-8'))
        i += 1
    return raw.decode('utf-8', errors='replace')

def parse_txt(txt_raw: str) -> dict:
    txt = {}
    for entry in re.findall(r'"([^"]*)"', txt_raw or ''):
        decoded = unescape_avahi(entry)
        if '=' in decoded:
            k, v = decoded.split('=', 1)
            k = k.strip().lower()
            v = v.strip()
            if k and v and k not in txt:
                txt[k] = v
    return txt

def is_routable_ip(ip: str) -> bool:
    if not ip:
        return False
    low = ip.lower()
    return not (low.startswith('127.') or low == '::1' or low.startswith('fe80:') or low.startswith('169.254.'))

def addr_score(proto: str, ip: str) -> tuple:
    is_v4 = 1 if proto == 'IPv4' else 0
    is_non_lo = 0 if (not ip or ip.startswith('127.') or ip == '::1') else 1
    is_non_ll = 0 if (ip and (ip.lower().startswith('fe80:') or ip.startswith('169.254.'))) else 1
    return (is_v4, is_non_lo, is_non_ll)

def merge_record(existing: dict, new: dict) -> dict:
    if existing is None:
        return new
    if addr_score(new['proto'], new['ip']) > addr_score(existing['proto'], existing['ip']):
        best, other = dict(new), existing
    else:
        best, other = dict(existing), new
    merged_txt = dict(other['txt'])
    merged_txt.update({k: v for k, v in best['txt'].items() if v})
    best['txt'] = merged_txt
    if not best['hostname'] and other['hostname']:
        best['hostname'] = other['hostname']
    if not best['port'] and other['port']:
        best['port'] = other['port']
    return best

by_uuid = {}
by_name_type = {}
by_name_any = {}

for path in (avahi_ipp_path, avahi_ipps_path):
    try:
        with open(path, 'r', encoding='utf-8', errors='replace') as fh:
            for line in fh:
                line = line.rstrip('\r\n')
                if not line.startswith('=;'):
                    continue
                parts = line.split(';', 9)
                if len(parts) < 10:
                    continue
                proto = parts[2].strip()
                svc_name = unescape_avahi(parts[3].strip())
                svc_type = parts[4].strip().lower()
                hostname = parts[6].strip()
                ip_addr = parts[7].strip()
                port = parts[8].strip()
                txt = parse_txt(parts[9])
                rec = {
                    'proto': proto,
                    'name': svc_name,
                    'type': svc_type,
                    'hostname': hostname,
                    'ip': ip_addr,
                    'port': port,
                    'txt': txt,
                }
                uuid = txt.get('uuid', '').lower()
                if uuid:
                    by_uuid[uuid] = merge_record(by_uuid.get(uuid), rec)
                key_nt = (svc_name.lower(), svc_type)
                by_name_type[key_nt] = merge_record(by_name_type.get(key_nt), rec)
                key_n = svc_name.lower()
                by_name_any[key_n] = merge_record(by_name_any.get(key_n), rec)
    except OSError:
        pass

def has_ipptool() -> bool:
    return shutil.which('ipptool') is not None

def query_ipp_attrs(ipp_uri: str) -> dict:
    if not has_ipptool() or not ipp_uri:
        return {}
    try:
        res = subprocess.run(
            ['ipptool', '-T', '2', '-tv', ipp_uri, ipp_test_path],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding='utf-8',
            errors='replace',
            timeout=3,
        )
    except Exception:
        return {}
    attrs = {}
    for line in res.stdout.splitlines():
        m = re.match(r'^\s*([a-z0-9-]+)\s*\([^)]+\)\s*=\s*(.+?)\s*$', line)
        if m:
            attrs[m.group(1).lower()] = m.group(2).strip()
    return attrs

def decode_dnssd_name(uri: str) -> tuple:
    s = uri[len('dnssd://'):] if uri.startswith('dnssd://') else uri
    svc_type = '_ipps._tcp' if '._ipps._tcp' in s else '_ipp._tcp'
    name_part = s.split('._ipp._tcp', 1)[0].split('._ipps._tcp', 1)[0]
    display = urllib.parse.unquote(name_part)
    parsed = urllib.parse.urlsplit(uri)
    qs = urllib.parse.parse_qs(parsed.query)
    uuid = ''
    for k, vals in qs.items():
        if k.lower() == 'uuid' and vals:
            uuid = vals[0].lower()
            break
    return display, svc_type, uuid

def fmt_host(host_or_ip: str) -> str:
    return f'[{host_or_ip}]' if ':' in host_or_ip and not host_or_ip.startswith('[') else host_or_ip

def build_ipp_url(svc_type: str, host_or_ip: str, port: str, rp: str) -> str:
    if not host_or_ip:
        return ''
    scheme = 'ipps' if svc_type == '_ipps._tcp' else 'ipp'
    port_fmt = port or '631'
    rp_clean = rp.lstrip('/')
    if not rp_clean:
        return ''
    rp_enc = urllib.parse.quote(rp_clean, safe='/')
    return f'{scheme}://{fmt_host(host_or_ip)}:{port_fmt}/{rp_enc}'

def build_feature_list(color_val: str, duplex_val: str) -> list:
    feats = []
    if duplex_val == 'true':
        feats.append('2 mặt')
    if color_val == 'true':
        feats.append('Màu')
    elif color_val == 'false':
        feats.append('Đen trắng')
    return feats

def shorten_model(model: str) -> str:
    m = model.strip()
    if ',' in m:
        head, tail = m.split(',', 1)
        if any(tok in tail.lower() for tok in ('hpcups', 'hpijs', 'foomatic', 'gutenprint', 'brlaser', 'cups')):
            return head.strip()
    return m

seen_uris = set()
usable_rows = []
excluded_rows = []

with open(lpinfo_path, 'r', encoding='utf-8', errors='replace') as fh:
    raw_lines = [ln.rstrip('\r\n') for ln in fh]

for line in raw_lines:
    parts = line.split(None, 2)
    if len(parts) < 2:
        continue
    uri = parts[1].strip()
    if not uri or uri in seen_uris:
        continue

    kind = ''
    display = ''
    model_raw = ''
    info_col = ''
    extra_parts = []
    share_host = ''
    direct_uri = ''

    if uri.startswith('dnssd://'):
        kind = 'DNS-SD'
        display, svc_type, uuid = decode_dnssd_name(uri)
        if ' @ ' in display:
            share_host = display.split(' @ ', 1)[1].strip()

        rec = None
        if uuid and uuid in by_uuid:
            rec = by_uuid[uuid]
        if rec is None:
            rec = by_name_type.get((display.lower(), svc_type))
        if rec is None:
            rec = by_name_any.get(display.lower())

        txt = rec['txt'] if rec else {}
        ip_addr = rec['ip'] if rec else ''
        hostname = rec['hostname'] if rec else ''
        port = rec['port'] if rec else ''
        rp = txt.get('rp', '')
        location = txt.get('note', '')

        # Ưu tiên IPv4/IP định tuyến được để tránh lệ thuộc Avahi D-Bus sau khi cài
        target_for_ipp = ip_addr if is_routable_ip(ip_addr) else hostname
        if target_for_ipp and rp:
            direct_uri = build_ipp_url(rec['type'] if rec else svc_type, target_for_ipp, port, rp)

        model_raw = txt.get('ty', '')
        if not model_raw:
            model_raw = txt.get('product', '').strip('()')
        if not model_raw:
            mfg = txt.get('usb_mfg', '')
            mdl = txt.get('usb_mdl', '')
            model_raw = f'{mfg} {mdl}'.strip()

        color_flag = ''
        if txt.get('color', '').upper() == 'T':
            color_flag = 'true'
        elif txt.get('color', '').upper() == 'F':
            color_flag = 'false'

        duplex_flag = 'true' if txt.get('duplex', '').upper() == 'T' else ''

        # Fallback ipptool chỉ khi Avahi TXT thiếu model (hoặc ghi Local Raw Printer)
        if (not model_raw or model_raw.lower() in GENERIC_MODELS) and direct_uri:
            attrs = query_ipp_attrs(direct_uri)
            if attrs:
                cand_model = attrs.get('printer-make-and-model', '')
                if cand_model and cand_model.lower() not in GENERIC_MODELS:
                    model_raw = cand_model
                elif not model_raw and cand_model:
                    model_raw = cand_model
                if not location:
                    location = attrs.get('printer-location', '')
                if not color_flag and attrs.get('color-supported', '').lower() in ('true', 'false'):
                    color_flag = attrs['color-supported'].lower()
                if not duplex_flag and 'two-sided' in attrs.get('sides-supported', '').lower():
                    duplex_flag = 'true'

        model_disp = shorten_model(model_raw) if model_raw else ''
        info_bits = []
        if model_disp:
            info_bits.append(model_disp)
        if ip_addr:
            info_bits.append(ip_addr)
        elif hostname:
            info_bits.append(hostname)
        info_bits.extend(build_feature_list(color_flag, duplex_flag))

        if info_bits:
            info_col = ' · '.join(info_bits)
        else:
            info_col = f'Host: {share_host}' if share_host else 'Chưa rõ model'

        if location:
            extra_parts.append(f'Vị trí: {location}')
        if rp.startswith('printers/'):
            share_url = f'http://{fmt_host(target_for_ipp)}:{port or "631"}/{rp}' if target_for_ipp else rp
            extra_parts.append(f'Share: {share_url}')
        elif txt.get('adminurl'):
            extra_parts.append(f'Web: {txt["adminurl"]}')

    elif uri.startswith('usb://'):
        kind = 'USB'
        display = f'USB printer {line.split("usb://", 1)[1]}'
        parsed = urllib.parse.urlsplit(uri)
        make = urllib.parse.unquote(parsed.netloc)
        mdl = urllib.parse.unquote(parsed.path.strip('/'))
        qs = urllib.parse.parse_qs(parsed.query)
        serial = qs.get('serial', [''])[0]
        model_raw = f'{make} {mdl}'.strip()
        info_bits = [model_raw or 'Thiết bị USB']
        if serial:
            info_bits.append(f'SN: {serial}')
        info_bits.append('Kết nối trực tiếp')
        info_col = ' · '.join(info_bits)

    elif uri.startswith(('ipp://', 'ipps://', 'socket://', 'lpd://', 'smb://', 'http://', 'https://')):
        kind = 'NETWORK'
        parsed = urllib.parse.urlsplit(uri)
        host = parsed.netloc
        host_only = parsed.hostname or host
        display = f'Network printer ({host})'
        location = ''
        color_flag = ''
        duplex_flag = ''

        if uri.startswith(('ipp://', 'ipps://')):
            attrs = query_ipp_attrs(uri)
            if attrs:
                model_raw = attrs.get('printer-make-and-model', '') or attrs.get('printer-info', '')
                location = attrs.get('printer-location', '')
                if attrs.get('color-supported', '').lower() in ('true', 'false'):
                    color_flag = attrs['color-supported'].lower()
                if 'two-sided' in attrs.get('sides-supported', '').lower():
                    duplex_flag = 'true'

        model_disp = shorten_model(model_raw) if model_raw else ''
        info_bits = []
        if model_disp:
            info_bits.append(model_disp)
        info_bits.append(host_only)
        if not model_disp:
            if uri.startswith('socket://'):
                info_bits.append('RAW/9100')
            elif uri.startswith('lpd://'):
                info_bits.append('LPD')
            elif uri.startswith('smb://'):
                info_bits.append('SMB Share')
        info_bits.extend(build_feature_list(color_flag, duplex_flag))
        info_col = ' · '.join(info_bits)
        if location:
            extra_parts.append(f'Vị trí: {location}')
    else:
        continue

    seen_uris.add(uri)
    model_for_match = '' if model_raw.lower() in GENERIC_MODELS else shorten_model(model_raw)
    row = (
        clean_cell(display),
        clean_cell(uri),
        clean_cell(kind),
        clean_cell(model_for_match),
        clean_cell(info_col),
        clean_cell(' | '.join(extra_parts)),
        clean_cell(share_host),
        clean_cell(direct_uri),
    )

    check_blob = f'{display} {uri} {model_raw} {" ".join(extra_parts)}'
    if POS_RE.search(check_blob):
        excluded_rows.append(row)
    else:
        usable_rows.append(row)

with open(usable_path, 'w', encoding='utf-8') as fh:
    for r in usable_rows:
        fh.write('\t'.join(r) + '\n')

with open(excluded_path, 'w', encoding='utf-8') as fh:
    for r in excluded_rows:
        fh.write('\t'.join(r) + '\n')
PY

printf '\n'
if [[ -s "$TMP_DIR/excluded.tsv" ]]; then
  warn "Đã tự động loại các thiết bị có dấu hiệu là máy in hóa đơn/POS:"
  awk -F '\t' '{ if ($4 != "") printf "  - %s (%s)\n", $1, $4; else printf "  - %s\n", $1 }' "$TMP_DIR/excluded.tsv"
fi

if [[ ! -s "$TMP_DIR/usable.tsv" ]]; then
  die "Không tìm thấy máy in văn phòng phù hợp. Kiểm tra USB, Avahi/DNS-SD hoặc CUPS."
fi

# Dùng cut để không bị bash gộp các cột tab rỗng
mapfile -t DISPLAYS    < <(cut -f1 "$TMP_DIR/usable.tsv")
mapfile -t URIS        < <(cut -f2 "$TMP_DIR/usable.tsv")
mapfile -t KINDS       < <(cut -f3 "$TMP_DIR/usable.tsv")
mapfile -t MODELS      < <(cut -f4 "$TMP_DIR/usable.tsv")
mapfile -t INFOS       < <(cut -f5 "$TMP_DIR/usable.tsv")
mapfile -t EXTRAS      < <(cut -f6 "$TMP_DIR/usable.tsv")
mapfile -t DIRECT_URIS < <(cut -f8 "$TMP_DIR/usable.tsv")

# Thu thập hãng, trạng thái cấu hình và in danh sách từng dòng dễ nhìn
ROWS_TSV="$TMP_DIR/table_rows.tsv"
: > "$ROWS_TSV"
for i in "${!DISPLAYS[@]}"; do
  vendor="$(detect_vendor "${DISPLAYS[$i]} ${MODELS[$i]} ${URIS[$i]}")"
  existing="$(find_existing_queue "${DISPLAYS[$i]}" || true)"
  if [[ -n "$existing" ]]; then
    state="$(queue_state "$existing")"
    status_short="ĐÃ CẤU HÌNH (${state})"
  else
    status_short="CHƯA CẤU HÌNH"
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$((i+1))" "${DISPLAYS[$i]}" "${INFOS[$i]}" "${KINDS[$i]} | ${vendor}" "$status_short" "$existing" "${EXTRAS[$i]}" "$vendor" \
    >> "$ROWS_TSV"
done

printf '\nMáy in phát hiện được:\n'
python3 - "$ROWS_TSV" <<'PY'
import shutil, sys, unicodedata

RESET = '\033[0m'
GREEN = '\033[0;32m'
GREEN_BOLD = '\033[1;32m'
WHITE = '\033[0;97m'

def dwidth(s: str) -> int:
    s = unicodedata.normalize('NFC', s)
    return sum(2 if unicodedata.east_asian_width(c) in ('F', 'W') else 1 for c in s if not unicodedata.combining(c))

def pad(s: str, width: int) -> str:
    return s + ' ' * max(0, width - dwidth(s))

rows = []
with open(sys.argv[1], 'r', encoding='utf-8', errors='replace') as fh:
    for line in fh:
        cols = line.rstrip('\r\n').split('\t')
        if len(cols) >= 8:
            rows.append(cols)

term_w = max(72, shutil.get_terminal_size(fallback=(120, 24)).columns)
sep_w = min(90, term_w)
sep = f'{WHITE}{"-" * sep_w}{RESET}'

max_idx_w = max(dwidth(r[0]) for r in rows)
indent = ' ' * (max_idx_w + 2)

print(sep)
for pos, (idx, name, info_col, src, status, queue_name, extra, _vendor) in enumerate(rows):
    if pos > 0:
        print(sep)

    # Tên máy đang share: màu xanh lá cây, in đậm phần STT, tên máy in và tên máy share
    if ' @ ' in name:
        p_name, host_name = name.split(' @ ', 1)
        colored_name = f'{GREEN_BOLD}{p_name}{GREEN} @ {GREEN_BOLD}{host_name}{RESET}'
    else:
        colored_name = f'{GREEN_BOLD}{name}{RESET}'

    tags_plain = f'[{src}]  [{status}]'
    tags_colored = f'{WHITE}{tags_plain}{RESET}'
    head_plain = f'{idx:>{max_idx_w}}) {name}'
    head_colored = f'{GREEN_BOLD}{idx:>{max_idx_w}}){RESET} {colored_name}'

    extra_items = []
    if extra:
        for part in extra.split(' | '):
            part = part.strip()
            if not part:
                continue
            if ':' in part:
                k, v = part.split(':', 1)
                extra_items.append((k.strip(), v.strip()))
            else:
                extra_items.append(('Ghi chú', part))

    detail_lines = [('Thông tin', info_col)]
    detail_lines.extend(extra_items)
    if queue_name:
        detail_lines.append(('Hàng đợi', queue_name))

    if dwidth(head_plain) + 2 + dwidth(tags_plain) <= term_w:
        print(f'{head_colored}  {tags_colored}')
    else:
        print(head_colored)
        detail_lines.append(('Trạng thái', f'{src} · {status}'))

    label_w = max(dwidth(k) for k, _ in detail_lines)
    for label, val in detail_lines:
        print(f'{indent}{WHITE}{pad(label, label_w)} : {val}{RESET}')

print(sep)
PY
printf '\n'

if [[ ! -r /dev/tty || ! -w /dev/tty ]]; then
  die "Không tìm thấy terminal tương tác. Hãy chạy lệnh từ cửa sổ Terminal."
fi

if ! prompt_tty "Chọn máy in cần cài (nhập số, nhiều số cách nhau bởi dấu cách; Enter để thoát): "; then
  die "Không đọc được lựa chọn từ terminal."
fi
selection="${REPLY_TTY//,/ }"
if [[ -z "${selection//[[:space:]]/}" ]]; then
  info "Đã thoát, không thay đổi hàng đợi."
  exit 0
fi

IFS=$' \t\n' read -r -a selection_array <<< "$selection"

choose_driver() {
  local display="$1" uri="$2" model_info="$3" vendor="$4"
  local decoded_uri base_display search_text model_line p series n s full base

  decoded_uri="$(decode_uri "$uri")"
  base_display="${display%% @ *}"
  base_display="${base_display#USB printer }"
  # Ưu tiên model thật (từ Avahi/IPP) để chọn đúng PPD kể cả khi tên share bị đổi tùy ý
  search_text="$(printf '%s %s %s' "$model_info" "$base_display" "$decoded_uri" | tr '[:lower:]' '[:upper:]')"

  match_ppd() {
    local pat="$1" line
    # Ưu tiên driver mới (loại bỏ fax và hpijs cũ trước khi fallback)
    line="$(grep -iE "$pat" "$PPD_CACHE" 2>/dev/null | grep -viEm1 'fax|pc-?fax|hpijs' || true)"
    if [[ -z "$line" ]]; then
      line="$(grep -iE "$pat" "$PPD_CACHE" 2>/dev/null | grep -viEm1 'fax|pc-?fax' || true)"
    fi
    if [[ -n "$line" ]]; then
      printf '%s\n' "${line%% *}"
      return 0
    fi
    return 1
  }

  # Brother (hỗ trợ L/B series và đuôi DN/DW như HLL5100DN, HL-B2180DW)
  if [[ "$vendor" == "BROTHER" || "$search_text" =~ HL[-_[:space:]]?[LB]?[0-9]{3,4} ]]; then
    if [[ "$search_text" =~ HL[-_[:space:]]?L?2360D ]]; then
      if match_ppd 'Brother.*HL[- ]?L?2360D'; then return 0; fi
    fi
    if [[ "$search_text" =~ (HL|MFC|DCP)[-_[:space:]]?([LB]?)([0-9]{3,4})([A-Z]{0,3}) ]]; then
      p="${BASH_REMATCH[1]}"; series="${BASH_REMATCH[2]}"; n="${BASH_REMATCH[3]}"; s="${BASH_REMATCH[4]}"
      if [[ -n "$s" ]]; then
        if match_ppd "Brother.*${p}[- ]?${series}?${n}${s}([^A-Z0-9]|$)"; then return 0; fi
      fi
      if match_ppd "Brother.*${p}[- ]?${series}?${n}([^0-9]|$)"; then return 0; fi
    fi
  fi

  # HP (khớp chính xác trước, sau đó fallback về số dòng như M402 cho dải M402-M403)
  if [[ "$vendor" == "HP" && "$search_text" =~ ((M[0-9]{3,4}|P[0-9]{3,4})([A-Z]{0,3})) ]]; then
    full="${BASH_REMATCH[1]}"; base="${BASH_REMATCH[2]}"
    if match_ppd "HP.*${full}([^A-Z0-9]|$)"; then return 0; fi
    if match_ppd "HP.*${base}([^0-9]|$)"; then return 0; fi
  fi

  # Canon (LBP / MF / G / MG / TS)
  if [[ "$vendor" == "CANON" && "$search_text" =~ ((LBP|MF|G|MG|TS)[-_[:space:]]?([0-9]{3,4})([A-Z]{0,3})) ]]; then
    p="${BASH_REMATCH[2]}"; n="${BASH_REMATCH[3]}"; s="${BASH_REMATCH[4]}"
    if [[ -n "$s" ]]; then
      if match_ppd "Canon.*${p}[- ]?${n}${s}([^A-Z0-9]|$)"; then return 0; fi
    fi
    if match_ppd "Canon.*${p}[- ]?${n}([^0-9]|$)"; then return 0; fi
  fi

  # Epson (L / WF / XP / ET)
  if [[ "$vendor" == "EPSON" && "$search_text" =~ (^|[^A-Z0-9])(L|WF|XP|ET)[-_[:space:]]?([0-9]{3,4})([^0-9]|$) ]]; then
    p="${BASH_REMATCH[2]}"; n="${BASH_REMATCH[3]}"
    if match_ppd "Epson.*${p}[- ]?${n}([^0-9]|$)"; then return 0; fi
  fi

  # Samsung (ML / SCX / M)
  if [[ "$vendor" == "SAMSUNG" && "$search_text" =~ ((ML|SCX|M)[-_[:space:]]?([0-9]{3,4})([A-Z]{0,3})) ]]; then
    p="${BASH_REMATCH[2]}"; n="${BASH_REMATCH[3]}"; s="${BASH_REMATCH[4]}"
    if [[ -n "$s" ]]; then
      if match_ppd "Samsung.*${p}[- ]?${n}${s}([^A-Z0-9]|$)"; then return 0; fi
    fi
    if match_ppd "Samsung.*${p}[- ]?${n}([^0-9]|$)"; then return 0; fi
  fi

  # Khớp trực tiếp theo model thật từ Avahi/IPP (nếu có)
  if [[ -n "$model_info" ]]; then
    model_line="$(grep -im1 -F -- "$model_info" "$PPD_CACHE" 2>/dev/null || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # Khớp trực tiếp theo tên máy đã bỏ hậu tố @ HOST
  if [[ -n "$base_display" ]]; then
    model_line="$(grep -im1 -F -- "$base_display" "$PPD_CACHE" 2>/dev/null || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  return 1
}

INSTALLED_QUEUES=()
HP_TOUCHED=0

for item in "${selection_array[@]}"; do
  [[ "$item" =~ ^[0-9]+$ ]] || { warn "Bỏ qua lựa chọn không hợp lệ: $item"; continue; }
  idx=$((item-1))
  if (( idx < 0 || idx >= ${#URIS[@]} )); then
    warn "Số thứ tự không tồn tại: $item"
    continue
  fi

  display="${DISPLAYS[$idx]}"
  uri="${URIS[$idx]}"
  direct_uri="${DIRECT_URIS[$idx]:-}"
  model_info="${MODELS[$idx]}"
  vendor="$(detect_vendor "$display $model_info $uri")"
  queue="$(make_queue_name "$display")"

  # Ưu tiên IPP trực tiếp thay vì dnssd:// để không phụ thuộc Avahi D-Bus khi in
  target_uri="$uri"
  if [[ "$uri" == dnssd://* && -n "$direct_uri" ]]; then
    target_uri="$direct_uri"
  fi

  existing="$(find_existing_queue "$display" || true)"
  if [[ -n "$existing" ]]; then
    state="$(queue_state "$existing")"
    warn "Máy in này đã được cấu hình với hàng đợi: $existing (trạng thái: $state)."
    if prompt_tty "Bạn có muốn cài đè / cập nhật driver cho máy in này không? [y/N]: "; then
      case "${REPLY_TTY,,}" in
        y|yes)
          queue="$existing"
          info "Sẽ cài đè / cập nhật driver cho hàng đợi: $queue"
          ;;
        *)
          info "Giữ nguyên cấu hình hiện tại cho $existing; không thay đổi hàng đợi hay lệnh in."
          continue
          ;;
      esac
    else
      info "Không đọc được xác nhận; giữ nguyên cấu hình hiện tại cho $existing."
      continue
    fi
  fi

  info "Đang thiết lập: $display${model_info:+ [Model: $model_info]} (Hãng: $vendor)"
  if [[ "$target_uri" != "$uri" ]]; then
    info "Dùng URI IPP trực tiếp: $target_uri (gợi ý gán IP tĩnh/DHCP reservation cho máy share nếu dùng DHCP)"
  fi

  install_vendor_driver "$vendor"
  if [[ "$vendor" == "HP" ]]; then
    HP_TOUCHED=1
  fi
  refresh_ppd_cache

  driver="$(choose_driver "$display" "$uri" "$model_info" "$vendor" || true)"
  queue_ok=0
  if [[ -n "$driver" ]]; then
    info "Driver khớp model: $driver"
    if lpadmin -p "$queue" -E -v "$target_uri" -m "$driver" >>"$LOG_FILE" 2>&1; then
      queue_ok=1
    else
      warn "Không tạo/cập nhật được hàng đợi với driver đã chọn; thử IPP Everywhere."
    fi
  fi

  if [[ "$queue_ok" -eq 0 ]]; then
    if [[ "$target_uri" == dnssd://* || "$target_uri" == ipp://* || "$target_uri" == ipps://* ]]; then
      info "Không có PPD khớp model cục bộ; thử IPP Everywhere."
      if lpadmin -p "$queue" -E -v "$target_uri" -m everywhere >>"$LOG_FILE" 2>&1; then
        queue_ok=1
      elif [[ "$target_uri" != "$uri" ]]; then
        warn "IPP Everywhere lỗi với $target_uri; thử lại với $uri."
        if lpadmin -p "$queue" -E -v "$uri" -m everywhere >>"$LOG_FILE" 2>&1; then
          queue_ok=1
          target_uri="$uri"
        fi
      fi
    fi
  fi

  if [[ "$queue_ok" -eq 0 ]]; then
    warn "Không tìm thấy driver phù hợp hoặc IPP Everywhere không hỗ trợ cho $display. Không tạo hàng đợi sai driver."
    continue
  fi

  lpadmin -p "$queue" -D "$display" >>"$LOG_FILE" 2>&1 || true
  cupsenable "$queue" >>"$LOG_FILE" 2>&1 || true
  cupsaccept "$queue" >>"$LOG_FILE" 2>&1 || true

  lpadmin -p "$queue" -o PageSize=A4 >>"$LOG_FILE" 2>&1 || true
  lpadmin -p "$queue" -o media=A4 >>"$LOG_FILE" 2>&1 || true
  if lpoptions -p "$queue" -l 2>/dev/null | grep -qiE 'Duplex|sides'; then
    lpadmin -p "$queue" -o sides=two-sided-long-edge >>"$LOG_FILE" 2>&1 || true
  fi
  INSTALLED_QUEUES+=("$queue")
  info "Đã cập nhật hàng đợi: $queue"
done

# Nếu chưa có máy in mặc định và vừa cài đúng 1 máy -> đặt mặc định để WPS không chọn nhầm
if (( ${#INSTALLED_QUEUES[@]} == 1 )); then
  default_out="$(LC_ALL=C lpstat -d 2>/dev/null || true)"
  if ! grep -q '^system default destination:' <<< "$default_out"; then
    lpadmin -d "${INSTALLED_QUEUES[0]}" >>"$LOG_FILE" 2>&1 || true
    info "Đã đặt máy in mặc định: ${INSTALLED_QUEUES[0]}"
  fi
fi

# Tắt Avahi D-Bus nếu không còn hàng đợi dnssd:// nào (ẩn máy in rác trong WPS Office / Qt)
finalize_avahi

# Chỉ khởi chạy hp-systray sau khi CUPS đã ổn định và có hàng đợi hp:/ hoặc hpfax:/
if [[ "$HP_TOUCHED" -eq 1 ]]; then
  start_hp_systray
fi

printf '\n============================================================\n'
info "Hoàn tất. Các hàng đợi hiện có và lệnh in đang chờ được giữ nguyên."
lpstat -p -d 2>/dev/null | tee -a "$LOG_FILE" || true
lpstat -v 2>/dev/null | tee -a "$LOG_FILE" || true
printf '\nDanh sách đích in ứng dụng nhìn thấy (lpstat -e):\n'
lpstat -e 2>/dev/null | tee -a "$LOG_FILE" || true
printf 'Log: %s\n' "$LOG_FILE"
printf '============================================================\n'
