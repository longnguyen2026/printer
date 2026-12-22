#!/usr/bin/env bash
# Linux Print Tools v2.1.0 - cập nhật 22/12/2026
# Detect USB / DNS-SD / IPP printers, exclude receipt/POS devices,
# auto-install vendor drivers on Kubuntu/Linux Mint, and lock cups-browsed.

set -Eeuo pipefail
IFS=$'\n\t'

VERSION="2.1.0"
LOG_FILE="/var/log/linux-print-tools.log"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

info() { printf '\033[32m[INFO]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[WARN]\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[31m[ERROR]\033[0m %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }

if [[ $EUID -ne 0 ]]; then
  die "Chạy bằng quyền root: sudo bash $0"
fi

mkdir -p "$(dirname "$LOG_FILE")"
touch "$LOG_FILE"
chmod 600 "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1

printf '\n============================================================\n'
printf ' Linux Print Tools v%s\n' "$VERSION"
printf ' Phát hiện và cài đặt máy in USB / mạng (Kubuntu / Mint)\n'
printf '============================================================\n\n'

export DEBIAN_FRONTEND=noninteractive

install_apt_pkgs() {
  local to_install=() pkg
  for pkg in "$@"; do
    if dpkg -s "$pkg" >/dev/null 2>&1; then
      continue
    fi
    if apt-cache show "$pkg" >/dev/null 2>&1; then
      to_install+=("$pkg")
    else
      warn "Gói '$pkg' không có trong kho APT hiện tại, bỏ qua."
    fi
  done
  if (( ${#to_install[@]} > 0 )); then
    info "Đang tải và cài đặt gói: ${to_install[*]}"
    apt-get install -y "${to_install[@]}" >/dev/null
  fi
}

info "Cập nhật danh sách gói và cài đặt thành phần CUPS cốt lõi..."
apt-get update -qq
install_apt_pkgs \
  cups cups-client cups-filters cups-ipp-utils \
  avahi-daemon avahi-utils usbutils ipp-usb \
  python3 curl

# Khóa cups-browsed để chặn tự động thêm máy in rác, giữ Avahi để quét thủ công
systemctl stop cups-browsed >/dev/null 2>&1 || true
systemctl disable cups-browsed >/dev/null 2>&1 || true
systemctl mask cups-browsed >/dev/null 2>&1 || true
sed -i 's/^Browsing Yes/Browsing No/g; s/^Browsing On/Browsing Off/g' /etc/cups/cupsd.conf
sed -i 's/^enable-dbus=no/enable-dbus=yes/g' /etc/avahi/avahi-daemon.conf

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
  elif [[ "$s" =~ EPSON|ECOTANK|WORKFORCE|STYLUS|L[0-9]{4} ]]; then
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
      install_apt_pkgs hplip hplip-data printer-driver-hpcups printer-driver-hpijs printer-driver-postscript-hp
      ;;
    BROTHER)
      install_apt_pkgs printer-driver-brlaser printer-driver-ptouch printer-driver-gutenprint foomatic-db-compressed-ppds openprinting-ppds
      ;;
    CANON)
      install_apt_pkgs printer-driver-gutenprint foomatic-db-compressed-ppds openprinting-ppds printer-driver-foo2zjs
      ;;
    EPSON)
      install_apt_pkgs printer-driver-escpr printer-driver-gutenprint openprinting-ppds
      ;;
    SAMSUNG)
      install_apt_pkgs printer-driver-splix printer-driver-foo2zjs foomatic-db-compressed-ppds openprinting-ppds
      ;;
    RICOH)
      install_apt_pkgs printer-driver-pxljr printer-driver-gutenprint foomatic-db-compressed-ppds openprinting-ppds
      ;;
    XEROX)
      install_apt_pkgs printer-driver-splix printer-driver-foo2zjs foomatic-db-compressed-ppds openprinting-ppds
      ;;
    KYOCERA)
      install_apt_pkgs foomatic-db-compressed-ppds openprinting-ppds printer-driver-gutenprint
      ;;
    KONICA)
      install_apt_pkgs printer-driver-m2300w printer-driver-min12xxw printer-driver-foo2zjs foomatic-db-compressed-ppds openprinting-ppds
      ;;
    OFFICE_GENERIC|OTHER)
      install_apt_pkgs printer-driver-gutenprint foomatic-db-compressed-ppds openprinting-ppds printer-driver-foo2zjs
      ;;
  esac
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
  done < <(lpstat -p 2>/dev/null | awk '$1 == "printer" {print $2}')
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
done < <(lpinfo -v 2>/dev/null || true)

awk -F '\t' '!seen[$2]++' "$CANDIDATES" > "$TMP_DIR/unique.tsv"
: > "$TMP_DIR/usable.tsv"
: > "$TMP_DIR/excluded.tsv"
while IFS=$'\t' read -r display uri kind; do
  [[ -n "$uri" ]] || continue
  if [[ "$kind" == "USB" ]]; then
    usb_text="$(lpinfo -v 2>/dev/null | grep -F "$uri" | head -n1 || true)"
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

printf '%s' "Chọn máy in cần cài (nhập số, nhiều số cách nhau bởi dấu cách; Enter để thoát): " > /dev/tty
if ! IFS= read -r selection < /dev/tty; then
  die "Không đọc được lựa chọn từ terminal."
fi
if [[ -z "${selection//[[:space:]]/}" ]]; then
  info "Đã thoát, không thay đổi hàng đợi."
  exit 0
fi

IFS=$' \t\n' read -r -a selection_array <<< "$selection"

choose_driver() {
  local display="$1" vendor="$2" normalized model_line token
  normalized="$(printf '%s' "$display" | tr '[:lower:]' '[:upper:]')"

  # Brother
  if [[ "$normalized" =~ HL[-_[:space:]]?L?2360D ]]; then
    model_line="$(lpinfo -m 2>/dev/null | grep -iE 'Brother HL-L2360D series' | head -n1 || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi
  if [[ "$normalized" =~ (HL|MFC|DCP)[-_[:space:]]?L?([0-9]{4}[A-Z]?) ]]; then
    token="${BASH_REMATCH[1]}[- ]?L?${BASH_REMATCH[2]}"
    model_line="$(lpinfo -m 2>/dev/null | grep -iE "Brother.*${token}([[:space:]]|,|$)" | head -n1 || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # HP
  if [[ "$normalized" =~ (M[0-9]{3}[A-Z]?|P[0-9]{4}[A-Z]?) ]]; then
    token="${BASH_REMATCH[1]}"
    model_line="$(lpinfo -m 2>/dev/null | grep -iE "HP.*${token}" | head -n1 || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # Canon (LBP / MF / PIXMA)
  if [[ "$vendor" == "CANON" && "$normalized" =~ ((LBP|MF|G|MG|TS)[-_[:space:]]?[0-9]{3,4}[A-Z]?) ]]; then
    token="${BASH_REMATCH[1]}"
    model_line="$(lpinfo -m 2>/dev/null | grep -iE "Canon.*${token}" | head -n1 || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # Epson (L-series / WF / XP / EcoTank)
  if [[ "$vendor" == "EPSON" && "$normalized" =~ ((L|WF|XP|ET)[-_[:space:]]?[0-9]{3,4}) ]]; then
    token="${BASH_REMATCH[1]}"
    model_line="$(lpinfo -m 2>/dev/null | grep -iE "Epson.*${token}" | head -n1 || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # Samsung (ML / SCX / M-series)
  if [[ "$vendor" == "SAMSUNG" && "$normalized" =~ ((ML|SCX|M)[-_[:space:]]?[0-9]{3,4}[A-Z]?) ]]; then
    token="${BASH_REMATCH[1]}"
    model_line="$(lpinfo -m 2>/dev/null | grep -iE "Samsung.*${token}" | head -n1 || true)"
    if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi
  fi

  # Khớp trực tiếp theo tên hiển thị
  model_line="$(lpinfo -m 2>/dev/null | grep -iF "$display" | head -n1 || true)"
  if [[ -n "$model_line" ]]; then printf '%s\n' "${model_line%% *}"; return 0; fi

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
    info "Máy in này đã được cấu hình. Hàng đợi: $existing (trạng thái: $state)."
    info "Giữ nguyên cấu hình hiện tại; không tạo hàng đợi trùng và không thay đổi lệnh in."
    continue
  fi

  info "Đang thiết lập: $display (Hãng: $vendor)"
  install_vendor_driver "$vendor"

  driver="$(choose_driver "$display" "$vendor" || true)"
  if [[ -n "$driver" ]]; then
    info "Driver khớp model: $driver"
    if ! lpadmin -p "$queue" -E -v "$uri" -m "$driver"; then
      warn "Không tạo được hàng đợi với driver đã chọn; thử IPP Everywhere."
      driver=""
    fi
  fi

  if [[ -z "$driver" ]]; then
    if [[ "$uri" == dnssd://* || "$uri" == ipp://* || "$uri" == ipps://* ]]; then
      info "Không có PPD khớp model cục bộ; thử IPP Everywhere."
      lpadmin -p "$queue" -E -v "$uri" -m everywhere || {
        warn "IPP Everywhere không được thiết bị hỗ trợ; không tạo hàng đợi sai driver."
        continue
      }
    else
      warn "Không tìm thấy driver phù hợp cho $display. Không tạo hàng đợi bằng driver đoán."
      continue
    fi
  fi

  lpadmin -p "$queue" -D "$display" 2>/dev/null || true
  cupsenable "$queue" 2>/dev/null || true
  cupsaccept "$queue" 2>/dev/null || true

  lpadmin -p "$queue" -o PageSize=A4 2>/dev/null || true
  lpadmin -p "$queue" -o media=A4 2>/dev/null || true
  if lpoptions -p "$queue" -l 2>/dev/null | grep -qiE 'Duplex|sides'; then
    lpadmin -p "$queue" -o sides=two-sided-long-edge 2>/dev/null || true
  fi
  info "Đã tạo hàng đợi: $queue"
done

printf '\n============================================================\n'
info "Hoàn tất. Các hàng đợi hiện có và lệnh in đang chờ được giữ nguyên."
lpstat -p -d 2>/dev/null || true
lpstat -v 2>/dev/null || true
printf 'Log: %s\n' "$LOG_FILE"
printf '============================================================\n'
