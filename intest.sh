#!/usr/bin/env bash
# Linux Print Tools v2.2.0 - cập nhật 22/12/2026
# Detect USB / DNS-SD / IPP printers, show real printer info (model/IP/location/features),
# exclude receipt/POS devices, auto-install vendor drivers (+ hplip-gui & hp-systray for HP)
# on Kubuntu/Linux Mint, and lock cups-browsed.

set -Eeuo pipefail
IFS=$'\n\t'

VERSION="2.2.0"
LOG_FILE="/var/log/linux-print-tools.log"
TMP_DIR="$(mktemp -d)"
PPD_CACHE="$TMP_DIR/ppds.txt"
trap 'rm -rf "$TMP_DIR"' EXIT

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

on_err() {
  local rc=$? line="${1:-?}" cmd="${2:-}"
  trap - ERR
  err "Lỗi tại dòng $line (mã thoát $rc): $cmd"
  err "Xem log chi tiết: $LOG_FILE"
  exit "$rc"
}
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

# Khóa cups-browsed để chặn tự động thêm máy in rác, giữ Avahi để quét thủ công
systemctl stop cups-browsed >/dev/null 2>&1 || true
systemctl disable cups-browsed >/dev/null 2>&1 || true
systemctl mask cups-browsed >/dev/null 2>&1 || true
if [[ -f /etc/cups/cupsd.conf ]]; then
  sed -i 's/^Browsing Yes/Browsing No/g; s/^Browsing On/Browsing Off/g' /etc/cups/cupsd.conf
fi
if [[ -f /etc/avahi/avahi-daemon.conf ]]; then
  sed -i 's/^enable-dbus=no/enable-dbus=yes/g' /etc/avahi/avahi-daemon.conf
fi

systemctl enable --now cups >/dev/null 2>&1 || true
systemctl enable --now avahi-daemon >/dev/null 2>&1 || true
systemctl restart avahi-daemon cups >/dev/null 2>&1 || true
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

start_hp_systray() {
  local target_user="${SUDO_USER:-}"
  if [[ -z "$target_user" || "$target_user" == "root" ]]; then
    info "Chạy 'hp-systray &' bằng tài khoản desktop thường để hiện biểu tượng HP."
    return 0
  fi
  if ! command -v hp-systray >/dev/null 2>&1; then
    return 0
  fi
  if pgrep -u "$target_user" -f '[h]p-systray' >/dev/null 2>&1; then
    info "hp-systray đang chạy sẵn cho tài khoản $target_user."
    return 0
  fi

  local uid runtime_dir target_home bus_addr
  uid="$(id -u "$target_user")"
  runtime_dir="/run/user/$uid"
  target_home="$(getent passwd "$target_user" | cut -d: -f6)"
  bus_addr="unix:path=$runtime_dir/bus"
  if [[ ! -S "$runtime_dir/bus" ]]; then
    warn "Không thấy phiên desktop của $target_user; biểu tượng HP sẽ tự bật ở lần đăng nhập tới."
    return 0
  fi

  local disp="${DISPLAY:-}" xauth="${XAUTHORITY:-}" wdisp="${WAYLAND_DISPLAY:-}"
  local gui_pid env_dump
  gui_pid="$(pgrep -u "$target_user" -o -x 'plasmashell|cinnamon|gnome-shell|xfce4-panel|mate-panel' 2>/dev/null || true)"
  if [[ -n "$gui_pid" && -r "/proc/$gui_pid/environ" ]]; then
    env_dump="$(tr '\0' '\n' < "/proc/$gui_pid/environ" 2>/dev/null || true)"
    if [[ -z "$disp" ]]; then
      disp="$(printf '%s\n' "$env_dump" | awk -F= '$1=="DISPLAY"{print substr($0,9); exit}' || true)"
    fi
    if [[ -z "$wdisp" ]]; then
      wdisp="$(printf '%s\n' "$env_dump" | awk -F= '$1=="WAYLAND_DISPLAY"{print substr($0,17); exit}' || true)"
    fi
    if [[ -z "$xauth" ]]; then
      xauth="$(printf '%s\n' "$env_dump" | awk -F= '$1=="XAUTHORITY"{print substr($0,12); exit}' || true)"
    fi
  fi
  disp="${disp:-:0}"
  if [[ -z "$xauth" && -f "$target_home/.Xauthority" ]]; then
    xauth="$target_home/.Xauthority"
  fi

  local env_args=("HOME=$target_home" "DISPLAY=$disp" "XDG_RUNTIME_DIR=$runtime_dir" "DBUS_SESSION_BUS_ADDRESS=$bus_addr")
  if [[ -f "$xauth" ]]; then
    env_args+=("XAUTHORITY=$xauth")
  fi
  if [[ -n "$wdisp" ]]; then
    env_args+=("WAYLAND_DISPLAY=$wdisp")
  fi

  info "Đang khởi chạy biểu tượng HP (hp-systray) cho tài khoản $target_user..."
  sudo -u "$target_user" -H env "${env_args[@]}" setsid hp-systray </dev/null >/dev/null 2>&1 &
}

install_vendor_driver() {
  local vendor="$1"
  info "Nhận diện hãng máy in: $vendor — đang kiểm tra và cài driver tương ứng..."
  case "$vendor" in
    HP)
      install_apt_pkgs hplip hplip-data hplip-gui printer-driver-hpcups printer-driver-hpijs printer-driver-postscript-hp || true
      start_hp_systray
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
  done < <(lpstat -p 2>/dev/null | awk '$1 == "printer" {print $2}' || true)
  return 1
}

queue_state() {
  local q="$1" line
  line="$(lpstat -p "$q" 2>/dev/null | head -n1 || true)"
  if [[ "$line" =~ is[[:space:]]+([^.]*) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf '%s' "đã tồn tại"
  fi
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

# Phân tích lpinfo -v + TXT record từ avahi-browse + fallback ipptool để lấy Model / IP / Vị trí / Tính năng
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

def build_ipp_url(svc_type: str, host_or_ip: str, port: str, rp: str) -> str:
    if not host_or_ip:
        return ''
    scheme = 'ipps' if svc_type == '_ipps._tcp' else 'ipp'
    host_fmt = f'[{host_or_ip}]' if ':' in host_or_ip and not host_or_ip.startswith('[') else host_or_ip
    port_fmt = port or '631'
    rp_clean = rp.lstrip('/')
    return f'{scheme}://{host_fmt}:{port_fmt}/{rp_clean}' if rp_clean else f'{scheme}://{host_fmt}:{port_fmt}'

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
        target_addr = ip_addr or hostname
        if (not model_raw or model_raw.lower() in GENERIC_MODELS) and target_addr and rp:
            probe_url = build_ipp_url(svc_type, target_addr, port, rp)
            attrs = query_ipp_attrs(probe_url)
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
            share_url = f'http://{ip_addr or hostname}:{port or "631"}/{rp}' if (ip_addr or hostname) else rp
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
mapfile -t DISPLAYS < <(cut -f1 "$TMP_DIR/usable.tsv")
mapfile -t URIS     < <(cut -f2 "$TMP_DIR/usable.tsv")
mapfile -t KINDS    < <(cut -f3 "$TMP_DIR/usable.tsv")
mapfile -t MODELS   < <(cut -f4 "$TMP_DIR/usable.tsv")
mapfile -t INFOS    < <(cut -f5 "$TMP_DIR/usable.tsv")
mapfile -t EXTRAS   < <(cut -f6 "$TMP_DIR/usable.tsv")

# Thu thập hãng, trạng thái cấu hình và in bảng căn chỉnh chuẩn UTF-8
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

def dwidth(s: str) -> int:
    s = unicodedata.normalize('NFC', s)
    return sum(2 if unicodedata.east_asian_width(c) in ('F', 'W') else 1 for c in s if not unicodedata.combining(c))

def pad(s: str, width: int) -> str:
    return s + ' ' * max(0, width - dwidth(s))

def truncate(s: str, width: int) -> tuple:
    if dwidth(s) <= width:
        return s, False
    if width <= 3:
        return s[:width], True
    out = []
    w = 0
    limit = width - 2
    for c in unicodedata.normalize('NFC', s):
        cw = 0 if unicodedata.combining(c) else (2 if unicodedata.east_asian_width(c) in ('F', 'W') else 1)
        if w + cw > limit:
            break
        out.append(c)
        w += cw
    return ''.join(out) + '..', True

rows = []
with open(sys.argv[1], 'r', encoding='utf-8', errors='replace') as fh:
    for line in fh:
        cols = line.rstrip('\r\n').split('\t')
        if len(cols) >= 8:
            rows.append(cols)

headers = ['STT', 'Tên máy / Share', 'Thông tin máy in (Model · IP · Tính năng)', 'Nguồn | Hãng', 'Trạng thái']
term_w = max(90, shutil.get_terminal_size(fallback=(132, 24)).columns)

w_stt = max(3, max(dwidth(r[0]) for r in rows))
w_src = max(dwidth(headers[3]), max(dwidth(r[3]) for r in rows))
w_sta = max(dwidth(headers[4]), max(dwidth(r[4]) for r in rows))

sep_overhead = 3 * (len(headers) - 1)
avail = max(44, term_w - (w_stt + w_src + w_sta + sep_overhead))
max_name_need = max(dwidth(headers[1]), max(dwidth(r[1]) for r in rows))
max_info_need = max(dwidth(headers[2]), max(dwidth(r[2]) for r in rows))

if max_name_need + max_info_need <= avail:
    w_name = max_name_need
    w_info = max_info_need
else:
    w_name = min(max_name_need, max(22, int(avail * 0.46)))
    w_info = min(max_info_need, max(22, avail - w_name))
    if w_name + w_info < avail:
        w_name = min(max_name_need, avail - w_info)

def sep_line():
    return '-+-'.join(['-' * w_stt, '-' * w_name, '-' * w_info, '-' * w_src, '-' * w_sta])

print(f' {pad(headers[0], w_stt)} | {pad(headers[1], w_name)} | {pad(headers[2], w_info)} | {pad(headers[3], w_src)} | {pad(headers[4], w_sta)}')
print(f'-{sep_line()}-')

for idx, name, info_col, src, status, queue_name, extra, _vendor in rows:
    t_name, name_cut = truncate(name, w_name)
    t_info, info_cut = truncate(info_col, w_info)
    print(f' {idx:>{w_stt}} | {pad(t_name, w_name)} | {pad(t_info, w_info)} | {pad(src, w_src)} | {pad(status, w_sta)}')

    notes = []
    if name_cut:
        notes.append(f'Tên đầy đủ: {name}')
    if info_cut:
        notes.append(f'Chi tiết: {info_col}')
    if queue_name:
        notes.append(f'Hàng đợi: {queue_name}')
    if extra:
        notes.append(extra)
    if notes:
        print(f' {" " * w_stt}   └─ {" | ".join(notes)}')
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

for item in "${selection_array[@]}"; do
  [[ "$item" =~ ^[0-9]+$ ]] || { warn "Bỏ qua lựa chọn không hợp lệ: $item"; continue; }
  idx=$((item-1))
  if (( idx < 0 || idx >= ${#URIS[@]} )); then
    warn "Số thứ tự không tồn tại: $item"
    continue
  fi

  display="${DISPLAYS[$idx]}"
  uri="${URIS[$idx]}"
  model_info="${MODELS[$idx]}"
  vendor="$(detect_vendor "$display $model_info $uri")"
  queue="$(make_queue_name "$display")"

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
  install_vendor_driver "$vendor"
  refresh_ppd_cache

  if [[ "$vendor" == "HP" && "$uri" == dnssd://*/cups* ]]; then
    info "Lưu ý: Hàng đợi này đang chia sẻ qua CUPS (dnssd://.../cups); HP Device Manager thường chỉ theo dõi mực/trạng thái với máy in gắn qua hp:/ (USB hoặc IP trực tiếp từ hp-setup)."
  fi

  driver="$(choose_driver "$display" "$uri" "$model_info" "$vendor" || true)"
  if [[ -n "$driver" ]]; then
    info "Driver khớp model: $driver"
    if ! lpadmin -p "$queue" -E -v "$uri" -m "$driver" >>"$LOG_FILE" 2>&1; then
      warn "Không tạo/cập nhật được hàng đợi với driver đã chọn; thử IPP Everywhere."
      driver=""
    fi
  fi

  if [[ -z "$driver" ]]; then
    if [[ "$uri" == dnssd://* || "$uri" == ipp://* || "$uri" == ipps://* ]]; then
      info "Không có PPD khớp model cục bộ; thử IPP Everywhere."
      if ! lpadmin -p "$queue" -E -v "$uri" -m everywhere >>"$LOG_FILE" 2>&1; then
        warn "IPP Everywhere không được thiết bị hỗ trợ; không tạo hàng đợi sai driver."
        continue
      fi
    else
      warn "Không tìm thấy driver phù hợp cho $display. Không tạo hàng đợi bằng driver đoán."
      continue
    fi
  fi

  lpadmin -p "$queue" -D "$display" >>"$LOG_FILE" 2>&1 || true
  cupsenable "$queue" >>"$LOG_FILE" 2>&1 || true
  cupsaccept "$queue" >>"$LOG_FILE" 2>&1 || true

  lpadmin -p "$queue" -o PageSize=A4 >>"$LOG_FILE" 2>&1 || true
  lpadmin -p "$queue" -o media=A4 >>"$LOG_FILE" 2>&1 || true
  if lpoptions -p "$queue" -l 2>/dev/null | grep -qiE 'Duplex|sides'; then
    lpadmin -p "$queue" -o sides=two-sided-long-edge >>"$LOG_FILE" 2>&1 || true
  fi
  info "Đã cập nhật hàng đợi: $queue"
done

printf '\n============================================================\n'
info "Hoàn tất. Các hàng đợi hiện có và lệnh in đang chờ được giữ nguyên."
lpstat -p -d 2>/dev/null | tee -a "$LOG_FILE" || true
lpstat -v 2>/dev/null | tee -a "$LOG_FILE" || true
printf 'Log: %s\n' "$LOG_FILE"
printf '============================================================\n'
