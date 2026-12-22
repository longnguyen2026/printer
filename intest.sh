#!/usr/bin/env bash
# Linux Print Tools v2.1.1 - cập nhật 22/12/2026
# Detect USB / DNS-SD / IPP printers, exclude receipt/POS devices,
# auto-install vendor drivers on Kubuntu/Linux Mint, and lock cups-browsed.

set -Eeuo pipefail
IFS=$'\n\t'

VERSION="2.1.1"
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
    IFS=' ' pkg_list="${to_install[*]}"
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

decode_dnssd() {
  python3 - "$1" <<'PY'
import sys, urllib.parse
u=sys.argv[1]
s=u[len("dnssd://"):] if u.startswith("dnssd://") else u
s=s.split("._ipp._tcp",1)[0].split("._ipps._tcp",1)[0]
print(urllib.parse.unquote(s))
PY
}

decode_uri() {
  python3 - "$1" <<'PY'
import sys, urllib.parse
print(urllib.parse.unquote(sys.argv[1]))
PY
}

is_pos_printer() {
  local s="${1^^}"
  [[ "$s" =~ BIXOLON|SRP[-_[:space:]]?[0-9]|FP[-_[:space:]]?2000|STAR[[:space:]_-]*MICRONICS|TSP[0-9]{2,}|RONGTA|XPRINTER|SEWOO|SNBC|EPSON[[:space:]_-]?TM|TM[-_[:space:]]?T[0-9]|RECEIPT[[:space:]_-]*PRINTER|THERMAL[[:space:]_-]*RECEIPT ]]
}

detect_vendor() {
  local s="${1^^}"
  if [[ "$s" =~ HEWLETT|PACKARD|DESKJET|LASERJET|OFFICEJET|ENVY|SMART[[:space:]_-]*TANK|(^|[^A-Z0-9])HP([^A-Z0-9]|$) ]]; then
    printf 'HP'
  elif [[ "$s" =~ BROTHER|HL[-_[:space:]]?L?[0-9]{4}|MFC[-_[:space:]]?L?[0-9]{4}|DCP[-_[:space:]]?L?[0-9]{4} ]]; then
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

install_vendor_driver() {
  local vendor="$1"
  info "Nhận diện hãng máy in: $vendor — đang kiểm tra và cài driver tương ứng..."
  case "$vendor" in
    HP)
      install_apt_pkgs hplip hplip-data printer-driver-hpcups printer-driver-hpijs printer-driver-postscript-hp || true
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
import re,sys
s=sys.argv[1].lower()
s=re.sub(r'[^a-z0-9]+','_',s).strip('_')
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

LPINFO_V="$TMP_DIR/lpinfo_v.txt"
lpinfo -v > "$LPINFO_V" 2>/dev/null || true

CANDIDATES="$TMP_DIR/candidates.tsv"
: > "$CANDIDATES"
while IFS= read -r line; do
  IFS=' ' read -r backend uri _ <<< "$line"
  [[ -n "${uri:-}" ]] || continue
  case "$uri" in
    dnssd://*)
      display="$(decode_dnssd "$uri")"
      printf '%s\t%s\tDNS-SD\n' "$display" "$uri" >> "$CANDIDATES"
      ;;
    usb://*)
      printf 'USB printer\t%s\tUSB\n' "$uri" >> "$CANDIDATES"
      ;;
    ipp://*|ipps://*|socket://*|lpd://*|smb://*|http://*|https://*)
      host="${uri#*://}"; host="${host%%/*}"
      printf '%s\t%s\tNETWORK\n' "Network printer ($host)" "$uri" >> "$CANDIDATES"
      ;;
  esac
done < "$LPINFO_V"

awk -F '\t' '!seen[$2]++' "$CANDIDATES" > "$TMP_DIR/unique.tsv"
: > "$TMP_DIR/usable.tsv"
: > "$TMP_DIR/excluded.tsv"
while IFS=$'\t' read -r display uri kind; do
  [[ -n "$uri" ]] || continue
  if [[ "$kind" == "USB" ]]; then
    usb_text="$(grep -m1 -F -- "$uri" "$LPINFO_V" || true)"
    display="USB printer ${usb_text#*usb://}"
  fi
  if is_pos_printer "$display $uri"; then
    printf '%s\t%s\t%s\n' "$display" "$uri" "$kind" >> "$TMP_DIR/excluded.tsv"
  else
    printf '%s\t%s\t%s\n' "$display" "$uri" "$kind" >> "$TMP_DIR/usable.tsv"
  fi
done < "$TMP_DIR/unique.tsv"

printf '\n'
if [[ -s "$TMP_DIR/excluded.tsv" ]]; then
  warn "Đã tự động loại các thiết bị có dấu hiệu là máy in hóa đơn/POS:"
  while IFS=$'\t' read -r d u k; do printf '  - %s\n' "$d"; done < "$TMP_DIR/excluded.tsv"
fi

if [[ ! -s "$TMP_DIR/usable.tsv" ]]; then
  die "Không tìm thấy máy in văn phòng phù hợp. Kiểm tra USB, Avahi/DNS-SD hoặc CUPS."
fi

mapfile -t DISPLAYS < <(cut -f1 "$TMP_DIR/usable.tsv")
mapfile -t URIS < <(cut -f2 "$TMP_DIR/usable.tsv")
mapfile -t KINDS < <(cut -f3 "$TMP_DIR/usable.tsv")

printf '\nMáy in phát hiện được:\n'
for i in "${!DISPLAYS[@]}"; do
  vendor="$(detect_vendor "${DISPLAYS[$i]} ${URIS[$i]}")"
  existing="$(find_existing_queue "${DISPLAYS[$i]}" || true)"
  if [[ -n "$existing" ]]; then
    state="$(queue_state "$existing")"
    printf '  %2d) %-42s [%s | %s] [ĐÃ CẤU HÌNH: %s; %s]\n' \
      "$((i+1))" "${DISPLAYS[$i]}" "${KINDS[$i]}" "$vendor" "$existing" "$state"
  else
    printf '  %2d) %-42s [%s | %s] [CHƯA CẤU HÌNH]\n' \
      "$((i+1))" "${DISPLAYS[$i]}" "${KINDS[$i]}" "$vendor"
  fi
done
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
  local display="$1" uri="$2" vendor="$3"
  local decoded_uri base_display search_text model_line p n s full base

  decoded_uri="$(decode_uri "$uri")"
  base_display="${display%% @ *}"
  base_display="${base_display#USB printer }"
  search_text="$(printf '%s %s' "$base_display" "$decoded_uri" | tr '[:lower:]' '[:upper:]')"

  # Brother (hỗ trợ cả đuôi DN/DW như HLL5100DN)
  if [[ "$vendor" == "BROTHER" || "$search_text" =~ HL[-_[:space:]]?L?[0-9]{4} ]]; then
    if [[ "$search_text" =~ HL[-_[:space:]]?L?2360D ]]; then
      model_line="$(grep -iEm1 'Brother.*HL[- ]?L?2360D' "$PPD_CACHE" 2>/dev/null || true)"
      if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
    fi
    if [[ "$search_text" =~ (HL|MFC|DCP)[-_[:space:]]?L?([0-9]{4})([A-Z]{0,3}) ]]; then
      p="${BASH_REMATCH[1]}"; n="${BASH_REMATCH[2]}"; s="${BASH_REMATCH[3]}"
      if [[ -n "$s" ]]; then
        model_line="$(grep -iEm1 "Brother.*${p}[- ]?L?${n}${s}([[:space:]]|,|-|$)" "$PPD_CACHE" 2>/dev/null || true)"
        if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
      fi
      model_line="$(grep -iEm1 "Brother.*${p}[- ]?L?${n}([[:space:]]|,|-|[A-Z]|$)" "$PPD_CACHE" 2>/dev/null || true)"
      if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
    fi
  fi

  # HP (khớp chính xác trước, sau đó fallback về số dòng như M402)
  if [[ "$vendor" == "HP" && "$search_text" =~ ((M[0-9]{3}|P[0-9]{4})([A-Z]{0,3})) ]]; then
    full="${BASH_REMATCH[1]}"; base="${BASH_REMATCH[2]}"
    model_line="$(grep -iEm1 "HP.*${full}([^A-Z0-9]|$)" "$PPD_CACHE" 2>/dev/null || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
    model_line="$(grep -iEm1 "HP.*${base}([^0-9]|$)" "$PPD_CACHE" 2>/dev/null || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # Canon (LBP / MF / G / MG / TS)
  if [[ "$vendor" == "CANON" && "$search_text" =~ ((LBP|MF|G|MG|TS)[-_[:space:]]?([0-9]{3,4})([A-Z]{0,3})) ]]; then
    p="${BASH_REMATCH[2]}"; n="${BASH_REMATCH[3]}"; s="${BASH_REMATCH[4]}"
    if [[ -n "$s" ]]; then
      model_line="$(grep -iEm1 "Canon.*${p}[- ]?${n}${s}([^A-Z0-9]|$)" "$PPD_CACHE" 2>/dev/null || true)"
      if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
    fi
    model_line="$(grep -iEm1 "Canon.*${p}[- ]?${n}([^0-9]|$)" "$PPD_CACHE" 2>/dev/null || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # Epson (L / WF / XP / ET)
  if [[ "$vendor" == "EPSON" && "$search_text" =~ (^|[^A-Z0-9])(L|WF|XP|ET)[-_[:space:]]?([0-9]{3,4})([^0-9]|$) ]]; then
    p="${BASH_REMATCH[2]}"; n="${BASH_REMATCH[3]}"
    model_line="$(grep -iEm1 "Epson.*${p}[- ]?${n}([^0-9]|$)" "$PPD_CACHE" 2>/dev/null || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # Samsung (ML / SCX / M)
  if [[ "$vendor" == "SAMSUNG" && "$search_text" =~ ((ML|SCX|M)[-_[:space:]]?([0-9]{3,4})([A-Z]{0,3})) ]]; then
    p="${BASH_REMATCH[2]}"; n="${BASH_REMATCH[3]}"; s="${BASH_REMATCH[4]}"
    if [[ -n "$s" ]]; then
      model_line="$(grep -iEm1 "Samsung.*${p}[- ]?${n}${s}([^A-Z0-9]|$)" "$PPD_CACHE" 2>/dev/null || true)"
      if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
    fi
    model_line="$(grep -iEm1 "Samsung.*${p}[- ]?${n}([^0-9]|$)" "$PPD_CACHE" 2>/dev/null || true)"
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
  vendor="$(detect_vendor "$display $uri")"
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

  info "Đang thiết lập: $display (Hãng: $vendor)"
  install_vendor_driver "$vendor"
  refresh_ppd_cache

  driver="$(choose_driver "$display" "$uri" "$vendor" || true)"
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
