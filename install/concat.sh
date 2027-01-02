#!/usr/bin/env bash
# =============================================================================
#  Concat - One-Click-Installer (Proxmox VE)
#  https://github.com/HatchetMan111/Concat-Proxmox
#
#  Concat (jub0t/Concat, AGPL-3.0) ist ein nativer Desktop-Videoeditor
#  (Rust/Slint, FFmpeg) mit eingebautem MCP-Server fuer KI-Agenten.
#  Dieser Installer legt einen unprivilegierten Debian-13-LXC an und bietet:
#
#    - Browser-GUI ueber noVNC (Xvfb + openbox + x11vnc + websockify)
#        http://<CT-IP>:8093/vnc.html   (VNC-Passwort, 6-8 Zeichen)
#    - Headless-MCP-Server fuer Agenten (stdio, kein Display/GPU noetig)
#        pct exec <CTID> -- concat-mcp
#        ssh -T root@<CT-IP> concat-mcp
#    - optional /dev/dri (Render-Node) vom Host fuer GPU-Beschleunigung
#
#  Grenzen (ehrlich):
#    - Single-User-Fernsteuerung einer Desktop-App, kein Multi-User-Webserver,
#      keine mobile App, kein PWA. noVNC ist auf dem Handy nur eine skalierte
#      Desktop-Ansicht.
#    - Ohne GPU rendert Concat in Software (CI-Modus); fuer 4K-Editing ist ein
#      Arbeitsplatz mit GPU oder ein Host mit /dev/dri-Passthrough geeignet.
#    - VNC (RFB) schuetzt nur mit max. 8 Zeichen wirksam; nur LAN/VPN.
#
#  Aufruf auf dem Proxmox-Host als root:
#    bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)"
#
#  Mit Optionen (hinter dem schliessenden Anfuehrungszeichen, gern mit --):
#    ... " -- --id 240 --port 8093 --vnc-password 'MeinPass8'
#
#  Update / Status / Deinstall / Debug:
#    ... " -- --update  |  ... " -- --status  |  ... " -- --uninstall --yes  |  ... " -- --debug
# =============================================================================

set -Eeuo pipefail
# Normaler umask: pct create entpackt das Template mit dem umask des Aufrufers.
# Bei umask 077 (z. B. strenger Wrapper) wuerde sonst /etc im CT mit 700 enden
# und _apt koennte /etc/resolv.conf nicht lesen (DNS-Fehler in apt).
umask 022

# -- Defaults ----------------------------------------------------------------
INSTALLER_VERSION="1.0.0"
APP_NAME="Concat"
APP_SLUG="concat"
RAW_URL="https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh"
ONE_LINER='bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh)"'

# Upstream: offizielle GitHub-Releases von jub0t/Concat
GH_OWNER="jub0t"
GH_REPO="Concat"
FALLBACK_TAG="v0.2.15"
PINNED_TAG="v0.2.15"
PINNED_SHA256_AMD64="b91563bca038916aa75ad2d2c9abc5006936ca2a98125c0b4543e19b43f8e603"

# Container-Defaults
ID_SCAN_START=100
CT_ID="${CTID:-}"
CT_HOSTNAME="${CT_HOSTNAME:-concat}"
CT_STORAGE="${STORAGE:-}"
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-local}"
CT_ROOTFS="${DISK:-8}"
CT_CORES="${CPU:-4}"
CT_MEMORY="${RAM:-4096}"
CT_BRIDGE="${BRIDGE:-vmbr0}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
UNPRIV="${UNPRIV:-1}"
CT_PASSWORD="${CT_PASSWORD:-}"
VNC_PASSWORD="${VNC_PASSWORD:-}"
PORT="${PORT:-8093}"
SCREEN="${SCREEN:-1440x900}"
GPU_MODE="${GPU_MODE:-auto}"
VERSION="${VERSION:-latest}"
DEFAULT_OS="debian"
DEFAULT_OS_VERSION="13"
# Pfade im Container (auch in der Zusammenfassung auf dem Host verwendet)
APP_HOME="/var/lib/concat"
PROJECTS_DIR="${APP_HOME}/projects"
MEDIA_DIR="${APP_HOME}/media"
# GPU-Passthrough: eigene Gruppe im CT mit fester GID. Die Host-GID des
# Render-Nodes passt nicht zum CT (dort ist z. B. GID 104 = postdrop), deshalb
# bekommt der Node ueber `dev0 ...,gid=` eine freie, nur dafuer angelegte GID.
RENDER_GROUP="concat-render"
RENDER_CT_GID="38999"

# Laufzeit-Zustand
ACTION="install"
NON_INTERACTIVE=0
ASSUME_YES=0
PORT_SET=0
SCREEN_SET=0
CT_IP=""
TEMPLATE_VOLID=""
CONCAT_TAG=""
CONCAT_VERSION_NUM=""
CONCAT_ASSET_NAME=""
CONCAT_DEB_URL=""
EXPECTED_SHA256=""
HOST_ARCH=""
ASSET_ARCH=""
GPU_RENDER_DEV=""
GPU_RENDER_GID=""
TMP_DIR=""
LOG_FILE="${CONCAT_LOG_FILE:-/tmp/concat-installer-$(date +%Y%m%d-%H%M%S).log}"
CURRENT_STAGE="Initialisierung"

# -- Ausgabe -----------------------------------------------------------------
if [[ -t 1 ]]; then
    RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; NC=$'\033[0m'; BOLD=$'\033[1m'
else
    RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; NC=""; BOLD=""
fi

info()  { echo -e "${BLUE}i${NC}  $1"; }
ok()    { echo -e "${GREEN}+${NC}  $1"; }
warn()  { echo -e "${YELLOW}!${NC}  $1"; }
err()   { echo -e "${RED}x${NC}  $1" >&2; }
die()   { err "$1"; exit 1; }
header() { echo -e "\n${CYAN}${BOLD}=== $1 ===${NC}"; }

cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}

on_error() {
    local ec=$1 line=$2 cmd=$3
    err "Installationsfehler - Exit-Code ${ec} in Zeile ${line}"
    err "Fehlgeschlagener Befehl: ${cmd}"
    err "Phase: ${CURRENT_STAGE} - CTID: ${CT_ID:-<noch nicht gesetzt>}"
    if [[ -f "${LOG_FILE:-}" ]]; then
        info "Letzte Logzeilen (${LOG_FILE}):"
        tail -n 25 "$LOG_FILE" | sed 's/^/    /' || true
    fi
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
        info "Container ${CT_ID} wurde NICHT geloescht - Inspektion: pct enter ${CT_ID}"
        info "Aufraeumen: pct stop ${CT_ID} && pct destroy ${CT_ID} --purge"
    fi
    info "Vollstaendiges Log: ${LOG_FILE}"
    info "Neu ausfuehren mit vollem bash -x-Trace:"
    echo "    ${ONE_LINER} -- --debug"
    exit "$ec"
}

usage() {
    cat <<EOF
${APP_NAME}-Installer fuer Proxmox VE (One-Liner, Community-Scripts-Stil)

Aufruf auf dem Proxmox-Host als root:
  ${ONE_LINER}

Optionen (hinter dem schliessenden Anfuehrungszeichen, gern mit --):
  --id ID              Container-ID (Default: naechste freie / vorhandener CT)
  --hostname NAME      Container-Hostname (Default: ${APP_SLUG})
  --cores N            vCPUs (Default: ${CT_CORES})
  --memory MB          RAM in MB (Default: ${CT_MEMORY})
  --rootfs GB          Disk in GB (Default: ${CT_ROOTFS})
  --storage NAME       Storage explizit (Default: automatisch, Thin-Pool mit Reserve)
  --template-storage S Template-Storage (Default: ${TEMPLATE_STORAGE})
  --bridge NAME        Netzwerk-Bridge (Default: ${CT_BRIDGE})
  --ip CIDR            Statische IP, z. B. 192.168.1.50/24 (Default: DHCP)
  --gateway IP         Gateway bei statischer IP
  --port PORT          noVNC-Port im Browser (Default: ${PORT})
  --screen WxH         Virtueller Bildschirm (Default: ${SCREEN})
  --gpu MODE           auto | none - /dev/dri (Render-Node) durchreichen (Default: ${GPU_MODE})
  --vnc-password PW    VNC-Passwort (6-8 Zeichen; leer = interaktiv/generiert)
  --version VER        Concat-Version, z. B. 0.2.15 (Default: latest)
  --password PW        Root-Passwort des Containers (leer = interaktiv/generiert)
  --update             Vorhandene Installation aktualisieren (Daten bleiben)
  --status             Zustand der Installation anzeigen
  --uninstall          Container inkl. Daten entfernen (non-interactive: --yes)
  --yes, -y            Rueckfragen automatisch mit ja beantworten
  --non-interactive    Keine Rueckfragen, Defaults + Umgebungsvariablen nutzen
  --debug              Bash-Trace (set -x) fuer vollstaendige Fehlersuche
  -h, --help           Diese Hilfe

Umgebungsvariablen:
  CTID CT_HOSTNAME CPU RAM DISK STORAGE TEMPLATE_STORAGE BRIDGE STATIC_IP
  GATEWAY UNPRIV CT_PASSWORD VNC_PASSWORD PORT SCREEN GPU_MODE VERSION

Beispiele:
  ${ONE_LINER}
  CTID=240 CPU=2 RAM=4096 DISK=8 PORT=8093 GPU_MODE=auto \\
    ${ONE_LINER} -- --non-interactive
  ${ONE_LINER} -- --update
  ${ONE_LINER} -- --status
  ${ONE_LINER} -- --uninstall --yes
EOF
}

# -- Argumente ---------------------------------------------------------------
# `bash -c "$(wget ...)" --id 150` setzt $0 auf "--id" und $1 auf "150".
# `bash -c "$(wget ...)" -- --update` setzt $0 auf "--" und $1 auf "--update".
parse_args() {
    local -a args=()
    if [[ "$0" == -* && "$0" != "--" ]]; then
        args=("$0")
    fi
    args+=("$@")

    local i=0 n=${#args[@]} arg val has_val
    while ((i < n)); do
        arg="${args[$i]}"
        val=""
        has_val=0
        case "$arg" in
            ""|"--"|"\""|"'") i=$((i + 1)); continue ;;
        esac
        if [[ "$arg" == --*=* ]]; then
            val="${arg#*=}"
            arg="${arg%%=*}"
            has_val=1
        fi
        case "$arg" in
            --update)          ACTION="update" ;;
            --status)          ACTION="status" ;;
            --uninstall)       ACTION="uninstall" ;;
            --yes|-y)          ASSUME_YES=1 ;;
            --debug|-x)        set -x ;;
            --non-interactive) NON_INTERACTIVE=1 ;;
            -h|--help)         usage; exit 0 ;;
            --id|--ctid|--hostname|--cores|--cpu|--memory|--ram|--rootfs|--disk|\
            --storage|--template-storage|--bridge|--ip|--gateway|--port|--screen|\
            --gpu|--vnc-password|--version|--password)
                if ((!has_val)); then
                    if ((i + 1 < n)); then
                        i=$((i + 1))
                        val="${args[$i]}"
                    else
                        err "Wert fehlt fuer ${arg}"
                        exit 1
                    fi
                fi
                case "$arg" in
                    --id|--ctid)        CT_ID="$val" ;;
                    --hostname)         CT_HOSTNAME="$val" ;;
                    --cores|--cpu)      CT_CORES="$val" ;;
                    --memory|--ram)     CT_MEMORY="$val" ;;
                    --rootfs|--disk)    CT_ROOTFS="$val" ;;
                    --storage)          CT_STORAGE="$val" ;;
                    --template-storage) TEMPLATE_STORAGE="$val" ;;
                    --bridge)           CT_BRIDGE="$val" ;;
                    --ip)               STATIC_IP="$val" ;;
                    --gateway)          GATEWAY="$val" ;;
                    --port)             PORT="$val"; PORT_SET=1 ;;
                    --screen)           SCREEN="$val"; SCREEN_SET=1 ;;
                    --gpu)              GPU_MODE="$val" ;;
                    --vnc-password)     VNC_PASSWORD="$val" ;;
                    --version)          VERSION="$val" ;;
                    --password)         CT_PASSWORD="$val" ;;
                esac
                ;;
            *)
                err "Unbekannte Option: ${arg}"
                usage
                exit 1
                ;;
        esac
        i=$((i + 1))
    done
}

require_root() {
    [[ ${EUID:-$(id -u)} -eq 0 ]] || {
        err "Bitte als root ausfuehren (Proxmox-Shell oder sudo -i)."
        exit 1
    }
    command -v pct >/dev/null 2>&1 || {
        err "pct nicht gefunden - laeuft das auf einem Proxmox-VE-Host?"
        exit 1
    }
    command -v pvesh >/dev/null 2>&1 || {
        err "pvesh nicht gefunden - laeuft das auf einem Proxmox-VE-Host?"
        exit 1
    }
}

# -- Interaktion -------------------------------------------------------------
ask() { # <prompt> <default> <zielvariable>
    local prompt=$1 default=$2 __var=$3 answer=""
    if ((NON_INTERACTIVE)); then
        printf -v "$__var" '%s' "$default"
        return
    fi
    if [[ -n "$default" ]]; then
        read -erp "${prompt} [${default}]: " answer
    else
        read -erp "${prompt}: " answer
    fi
    printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default: y|n>
    local prompt=$1 default=${2:-n} answer=""
    if ((NON_INTERACTIVE)); then
        [[ "$default" == "y" ]]
        return
    fi
    read -r -p "${prompt} [j/N]: " answer
    answer=${answer:-$default}
    [[ "$answer" =~ ^[jJyY]$ ]]
}

gen_password() {
    openssl rand -hex 12 2>/dev/null || printf '%s%s' "$(date +%s%N)" "$RANDOM" | sha256sum | cut -c1-24
}

# VNC/RFB nutzt maximal 8 Zeichen wirksam (Protokoll-Limit).
gen_vnc_password() {
    openssl rand -hex 4 2>/dev/null || printf '%s' "$(date +%s%N)" | sha256sum | cut -c1-8
}

# Root-Passwort verdeckt abfragen (leer = automatisch generieren).
ask_password() { # <prompt> <zielvariable>
    local prompt=$1 __var=$2 p1="" p2=""
    if ((NON_INTERACTIVE)); then
        return 0
    fi
    while true; do
        read -rsp "${prompt} (leer = automatisch generieren): " p1; echo
        if [[ -z "$p1" ]]; then
            printf -v "$__var" ''
            return 0
        fi
        if ((${#p1} < 12)); then
            warn "Mindestens 12 Zeichen."
            continue
        fi
        read -rsp "Passwort wiederholen: " p2; echo
        if [[ "$p1" == "$p2" ]]; then
            printf -v "$__var" '%s' "$p1"
            return 0
        fi
        warn "Passwoerter stimmen nicht ueberein."
    done
}

# VNC-Passwort verdeckt abfragen (6-8 Zeichen; leer = generieren).
ask_vnc_password() {
    local p1="" p2=""
    if ((NON_INTERACTIVE)); then
        return 0
    fi
    info "VNC-Passwort schuetzt noVNC (Fernsteuerung der Desktop-App). RFB-Limit: 8 Zeichen."
    while true; do
        read -rsp "VNC-Passwort (6-8 Zeichen, leer = automatisch generieren): " p1; echo
        if [[ -z "$p1" ]]; then
            VNC_PASSWORD=""
            return 0
        fi
        if ((${#p1} < 6)); then
            warn "Mindestens 6 Zeichen."
            continue
        fi
        if ((${#p1} > 8)); then
            warn "Maximal 8 Zeichen (VNC-Limit)."
            continue
        fi
        read -rsp "VNC-Passwort wiederholen: " p2; echo
        if [[ "$p1" == "$p2" ]]; then
            VNC_PASSWORD="$p1"
            return 0
        fi
        warn "Passwoerter stimmen nicht ueberein."
    done
}

# -- Validierung -------------------------------------------------------------
validate_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] || { err "Port muss numerisch sein: ${p}"; return 1; }
    ((p >= 1024 && p <= 65535)) || { err "Port muss zwischen 1024 und 65535 liegen: ${p}"; return 1; }
    ((p != 5900)) || { err "Port 5900 ist intern fuer x11vnc reserviert - anderen Port waehlen."; return 1; }
    return 0
}

validate_vnc_password() {
    local p="${VNC_PASSWORD:-}"
    [[ -z "$p" ]] && return 0
    if ((${#p} < 6 || ${#p} > 8)); then
        err "VNC-Passwort muss 6-8 Zeichen lang sein (RFB-Limit: 8 Zeichen)."
        return 1
    fi
    case "$p" in
        *[[:space:]]*|*\"*|*\'*|*\\*)
            err "VNC-Passwort: keine Leerzeichen, Anfuehrungszeichen oder Backslashes."
            return 1
            ;;
    esac
    return 0
}

validate_options() {
    local name
    name="$CT_HOSTNAME"
    [[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || {
        err "Hostname '${name}' ist ungueltig (klein, [a-z0-9-], max. 63 Zeichen)."
        return 1
    }
    [[ "$CT_CORES" =~ ^[0-9]+$ ]] && ((CT_CORES >= 1 && CT_CORES <= 64)) || {
        err "CPU-Kerne muessen zwischen 1 und 64 liegen: ${CT_CORES}"
        return 1
    }
    [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] && ((CT_MEMORY >= 512 && CT_MEMORY <= 65536)) || {
        err "RAM muss zwischen 512 und 65536 MB liegen: ${CT_MEMORY}"
        return 1
    }
    [[ "$CT_ROOTFS" =~ ^[0-9]+$ ]] && ((CT_ROOTFS >= 2 && CT_ROOTFS <= 512)) || {
        err "Disk muss zwischen 2 und 512 GB liegen: ${CT_ROOTFS}"
        return 1
    }
    [[ "$UNPRIV" == "0" || "$UNPRIV" == "1" ]] || {
        err "UNPRIV muss 0 oder 1 sein."
        return 1
    }
    [[ -n "$CT_BRIDGE" ]] || { err "Bridge darf nicht leer sein."; return 1; }
    validate_port "$PORT" || return 1
    validate_vnc_password || return 1
    [[ "$SCREEN" =~ ^[0-9]{3,5}x[0-9]{3,5}$ ]] || {
        err "Screen muss das Format BREITExHOEHE haben, z. B. 1440x900: ${SCREEN}"
        return 1
    }
    [[ "$GPU_MODE" == "auto" || "$GPU_MODE" == "none" ]] || {
        err "GPU-Modus muss 'auto' oder 'none' sein: ${GPU_MODE}"
        return 1
    }
    if [[ "$VERSION" != "latest" && ! "$VERSION" =~ ^v?[0-9][0-9A-Za-z._-]*$ ]]; then
        err "Ungueltige Version: ${VERSION} (z. B. 0.2.15 oder latest)"
        return 1
    fi
    if [[ -n "$STATIC_IP" ]]; then
        [[ "$STATIC_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] || {
            err "Statische IP muss CIDR sein, z. B. 192.168.1.50/24: ${STATIC_IP}"
            return 1
        }
        if [[ -n "$GATEWAY" ]]; then
            [[ "$GATEWAY" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || {
                err "Gateway muss eine IPv4-Adresse sein: ${GATEWAY}"
                return 1
            }
        fi
    fi
    return 0
}

validate_ctid() {
    local id=$1
    [[ "$id" =~ ^[0-9]+$ ]] || { err "CTID muss numerisch sein."; return 1; }
    ((id >= 100 && id <= 999999999)) || {
        err "CTID muss zwischen 100 und 999999999 liegen."
        return 1
    }
    if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
        err "ID ${id} ist bereits belegt (CT oder VM)."
        return 1
    fi
    return 0
}

next_free_id() {
    local id
    id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
    [[ "$id" =~ ^[0-9]+$ ]] || id="$ID_SCAN_START"
    while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
        id=$((id + 1))
    done
    printf '%s\n' "$id"
}

# SIGPIPE-sicher (kein `pct status | grep -q` unter pipefail).
container_running() {
    local st
    st=$(pct status "$CT_ID" 2>/dev/null) || return 1
    [[ "$st" == *running* ]]
}

find_ct_by_hostname() {
    local name="$1" id=""
    id=$(pct list 2>/dev/null | LC_ALL=C awk -v n="$name" '
        NR > 1 { for (i = 2; i <= NF; i++) if ($i == n) { print $1; exit } }') || true
    [[ -n "$id" ]] && printf '%s\n' "$id"
    return 0
}

resolve_existing_ctid() {
    if [[ -n "$CT_ID" ]]; then
        return 0
    fi
    local id=""
    id=$(find_ct_by_hostname "$CT_HOSTNAME")
    if [[ -n "$id" ]]; then
        CT_ID="$id"
        info "Container ${CT_ID} (${CT_HOSTNAME}) automatisch gefunden"
        return 0
    fi
    if ((NON_INTERACTIVE)); then
        err "Kein Container '${CT_HOSTNAME}' gefunden - CTID=<id> oder --id setzen."
        exit 1
    fi
    ask "Container-ID der bestehenden Installation" "" CT_ID
    [[ -n "$CT_ID" ]] || { err "Keine Container-ID angegeben."; exit 1; }
}

# -- Host-Architektur & Version vom offiziellen Upstream-Release ------------
detect_arch() {
    CURRENT_STAGE="Architektur pruefen"
    HOST_ARCH=$(dpkg --print-architecture 2>/dev/null || echo amd64)
    case "$HOST_ARCH" in
        amd64) ASSET_ARCH="x86_64" ;;
        arm64) ASSET_ARCH="aarch64" ;;
        *) die "Nicht unterstuetzte Host-Architektur: ${HOST_ARCH} (Concat-Linux-Releases: amd64, arm64)." ;;
    esac
}

resolve_version() {
    CURRENT_STAGE="Version ermitteln"
    local api="" tag="" digest=""
    if [[ "$VERSION" == "latest" ]]; then
        api=$(curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${GH_OWNER}/${GH_REPO}/releases/latest" 2>/dev/null || true)
        if [[ -n "$api" ]]; then
            if command -v jq >/dev/null 2>&1; then
                tag=$(printf '%s' "$api" | jq -r '.tag_name // empty' 2>/dev/null || true)
            else
                tag=$(printf '%s' "$api" | tr -d '\n' \
                    | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' \
                    | head -n1 | sed -E 's/.*"([^"]+)"$/\1/' || true)
            fi
        fi
        if [[ -z "$tag" || "$tag" == "null" ]]; then
            tag="$FALLBACK_TAG"
            warn "GitHub-API nicht erreichbar oder ohne tag_name - nutze Fallback ${tag}."
        fi
        CONCAT_TAG="$tag"
    else
        CONCAT_TAG="v${VERSION#v}"
        api=$(curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${GH_OWNER}/${GH_REPO}/releases/tags/${CONCAT_TAG}" 2>/dev/null || true)
    fi

    CONCAT_VERSION_NUM="${CONCAT_TAG#v}"
    CONCAT_ASSET_NAME="Concat-${CONCAT_VERSION_NUM}-linux-${ASSET_ARCH}.deb"
    CONCAT_DEB_URL="https://github.com/${GH_OWNER}/${GH_REPO}/releases/download/${CONCAT_TAG}/${CONCAT_ASSET_NAME}"

    if [[ -n "$api" ]]; then
        if command -v jq >/dev/null 2>&1; then
            digest=$(printf '%s' "$api" | jq -r --arg n "$CONCAT_ASSET_NAME" \
                '.assets[]? | select(.name == $n) | .digest // empty' 2>/dev/null || true)
        else
            digest=$(printf '%s' "$api" | tr -d '\n' \
                | grep -oE '"digest"[[:space:]]*:[[:space:]]*"sha256:[0-9a-fA-F]+"' \
                | head -n1 | sed -E 's/.*"(sha256:[0-9a-fA-F]+)"$/\1/' || true)
        fi
    fi
    EXPECTED_SHA256="${digest#sha256:}"
    if [[ -z "$EXPECTED_SHA256" && "$CONCAT_TAG" == "$PINNED_TAG" && "$HOST_ARCH" == "amd64" ]]; then
        EXPECTED_SHA256="$PINNED_SHA256_AMD64"
    fi
    if [[ -z "$EXPECTED_SHA256" || ! "$EXPECTED_SHA256" =~ ^[0-9a-fA-F]{64}$ ]]; then
        err "Keine gueltige SHA256-Pruefsumme fuer ${CONCAT_ASSET_NAME} ermittelbar."
        err "Ohne Pruefsumme wird nichts heruntergeladen - spaeter erneut versuchen oder --version ${PINNED_TAG#v} nutzen."
        exit 1
    fi
    ok "Version: ${CONCAT_TAG} (${CONCAT_ASSET_NAME}, SHA256 ${EXPECTED_SHA256:0:12}...)"
}

# -- GPU-Geraet auf dem Host finden -----------------------------------------
first_existing() {
    local p
    for p in "$@"; do
        if [[ -e "$p" ]]; then
            printf '%s\n' "$p"
            return 0
        fi
    done
    return 1
}

detect_gpu_device() {
    GPU_RENDER_DEV=""
    GPU_RENDER_GID=""
    if [[ "$GPU_MODE" != "auto" ]]; then
        info "GPU-Passthrough deaktiviert (GPU_MODE=none)."
        return 0
    fi
    # CONCAT_DRI_DIR ist nur ein Test-Hook (Mock-Harness); auf echten Hosts /dev/dri.
    local dri_dir="${CONCAT_DRI_DIR:-/dev/dri}"
    GPU_RENDER_DEV=$(first_existing "${dri_dir}/renderD128" "${dri_dir}/renderD129" \
        "${dri_dir}/renderD130" "${dri_dir}/card0" || true)
    if [[ -n "$GPU_RENDER_DEV" ]]; then
        GPU_RENDER_GID=$(stat -c '%g' "$GPU_RENDER_DEV" 2>/dev/null || true)
        info "GPU-Geraet auf dem Host gefunden: ${GPU_RENDER_DEV}${GPU_RENDER_GID:+ (Host-GID ${GPU_RENDER_GID})} - wird in den CT durchgereicht (CT-Gruppe ${RENDER_GROUP}, GID ${RENDER_CT_GID})"
    else
        warn "Kein /dev/dri auf dem Host - Concat rendert im CT in Software (langsamer, aber startfaehig)."
    fi
}

# -- Storage: Thin-Pools zuerst, aber nur mit Reserve -----------------------
pvesm_rows() {
    pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
        NR == 1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
        $3 != "active" { next }
        {
            total = $4
            avail = $(NF - 1)
            div = kib ? 1048576 : 1073741824
            printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
        }'
}

select_storage() {
    CURRENT_STAGE="Storage-Wahl"
    local rows row name type total_gb avail_gb
    rows=$(pvesm_rows)
    if [[ -n "$CT_STORAGE" ]]; then
        row=$(printf '%s\n' "$rows" | LC_ALL=C awk -v n="$CT_STORAGE" '$1 == n { print; exit }')
        [[ -n "$row" ]] || {
            err "Storage '${CT_STORAGE}' existiert nicht, ist inaktiv oder unterstuetzt kein rootdir."
            exit 1
        }
        warn "Storage '${CT_STORAGE}' explizit vorgegeben - Platz/Reserve selbst geprueft?"
        return
    fi

    local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
    local reserve_gb fits
    while read -r name type total_gb avail_gb; do
        [[ -n "${name:-}" ]] || continue
        case "$type" in
            lvmthin|zfspool|btrfs)
                # Thin-Pool nur waehlen, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben.
                reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
                fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_ROOTFS" -v r="$reserve_gb" \
                    'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
                if ((fits)) && [[ -z "$thin_pick" ]]; then
                    thin_pick="$name"; thin_pick_avail="$avail_gb"
                fi
                ;;
            dir|lvm)
                fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_ROOTFS" \
                    'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
                if ((fits)) && [[ -z "$other_pick" ]]; then
                    other_pick="$name"; other_pick_avail="$avail_gb"
                fi
                ;;
        esac
    done <<< "$rows"

    if [[ -n "$thin_pick" ]]; then
        CT_STORAGE="$thin_pick"
        info "Storage automatisch gewaehlt: ${CT_STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
    elif [[ -n "$other_pick" ]]; then
        CT_STORAGE="$other_pick"
        info "Storage automatisch gewaehlt: ${CT_STORAGE} (${other_pick_avail} GB frei)"
        info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve - daher ${CT_STORAGE}."
    else
        err "Kein Storage hat genug freien Platz fuer ${CT_ROOTFS} GB (Thin-Pool zusaetzlich mit 25 %/min. 5 GB Reserve)."
        info "pvesm status pruefen, aufraeumen, kleineres --rootfs waehlen oder STORAGE explizit setzen."
        exit 1
    fi
}

# -- Template ----------------------------------------------------------------
select_template() {
    CURRENT_STAGE="Template"
    info "Aktualisiere Template-Liste (pveam update)"
    pveam update >/dev/null || warn "pveam update fehlgeschlagen - nutze vorhandene Liste"

    local arch tpl tpl_storage
    arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
    tpl=$(pveam available --section system 2>/dev/null \
        | LC_ALL=C awk -v p="^${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard_" -v a="_${arch}.tar" \
            '$2 ~ p && index($2, a) { print $2 }' \
        | sort -V | tail -n1)
    [[ -n "$tpl" ]] || {
        err "Kein Template ${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard (${arch}) verfuegbar."
        exit 1
    }

    tpl_storage="${TEMPLATE_STORAGE:-local}"
    info "Lade Template ${tpl} nach ${tpl_storage}"
    pveam download "$tpl_storage" "$tpl" >/dev/null 2>&1 || true

    TEMPLATE_VOLID=$(pveam list "$tpl_storage" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
        {
            line = $0
            sub(/^.*\//, "", line)
            sub(/[[:space:]].*$/, "", line)
            if (line == b) { print $1; exit }
        }') || true
    if [[ -z "$TEMPLATE_VOLID" ]]; then
        err "Template ${tpl} wurde nicht in '${tpl_storage}' gefunden (pveam list ${tpl_storage})."
        exit 1
    fi
    ok "Template: ${TEMPLATE_VOLID}"
}

# -- Container ---------------------------------------------------------------
create_container() {
    CURRENT_STAGE="Container-Erstellung"
    local net="name=eth0,bridge=${CT_BRIDGE}"
    if [[ -n "$STATIC_IP" ]]; then
        net+=",ip=${STATIC_IP}"
        [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
    else
        net+=",ip=dhcp"
    fi

    local -a args=(
        "$CT_ID" "$TEMPLATE_VOLID"
        --hostname "$CT_HOSTNAME"
        --cores "$CT_CORES"
        --memory "$CT_MEMORY"
        --swap "$CT_MEMORY"
        --rootfs "${CT_STORAGE}:${CT_ROOTFS}"
        --net0 "$net"
        --unprivileged "$UNPRIV"
        --features "nesting=1,keyctl=1"
        --onboot 1
        --start 1
        --description "Concat - https://github.com/jub0t/Concat"
    )
    if [[ -n "$GPU_RENDER_DEV" ]]; then
        # GID im CT: feste, freie GID fuer die Gruppe concat-render (das
        # Inner-Setup legt sie an und nimmt concat dort auf).
        args+=(--dev0 "path=${GPU_RENDER_DEV},gid=${RENDER_CT_GID}")
    fi
    [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

    info "Erstelle Container ${CT_ID}: ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${CT_ROOTFS} GB Disk, ${CT_STORAGE}"
    pct create "${args[@]}"
    # PVE 9 setzt onboot nicht zuverlaessig aus --onboot -> explizit setzen und pruefen.
    pct set "$CT_ID" --onboot 1 >/dev/null
    local onboot
    onboot=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^onboot/ { print $2; exit }') || true
    [[ "$onboot" == "1" ]] || die "onboot konnte nicht auf 1 gesetzt werden (ist: ${onboot:-leer})."
    ok "Container ${CT_ID} erstellt und gestartet (onboot=1)"
}

wait_for_container() {
    CURRENT_STAGE="Container-Start"
    local i st
    for ((i = 1; i <= 60; i++)); do
        st=$(pct status "$CT_ID" 2>/dev/null || true)
        [[ "$st" == *running* ]] && break
        sleep 1
    done
    container_running || {
        err "Container ${CT_ID} laeuft nach 60 s nicht."
        exit 1
    }

    for ((i = 1; i <= 90; i++)); do
        CT_IP=$(pct exec "$CT_ID" -- ip -4 -o addr show dev eth0 2>/dev/null \
            | awk '{ print $4 }' | cut -d/ -f1 | head -n1 || true)
        [[ -n "$CT_IP" ]] && break
        sleep 1
    done
    if [[ -z "$CT_IP" ]]; then
        err "Container ${CT_ID} hat keine IPv4-Adresse erhalten."
        pct exec "$CT_ID" -- ip addr || true
        exit 1
    fi
    ok "Container-IP: ${CT_IP}"
}

# -- In-Container-Setup (idempotent) ----------------------------------------
# ACHTUNG: QUOTIERTER Heredoc ('INNEREOF') - nichts wird vom HOST-Script expandiert.
write_inner_script() {
    cat > "$TMP_DIR/setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# =============================================================================
# Concat In-Container-Setup (idempotent - safe fuer Update & Re-Run)
# Variablen via env: PORT, SCREEN, CONCAT_VERSION, CONCAT_DEB_URL,
#                    CONCAT_ASSET_NAME, EXPECTED_SHA256, VNC_PASSWORD
#                    (leer = vorhandenes Passwort behalten)
# =============================================================================
set -Eeuo pipefail
trap 'echo "Setup-Fehler: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR
umask 022
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
export PATH="${PATH:-/usr/bin:/bin}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

err()  { echo "x $1" >&2; }
warn() { echo "! $1" >&2; }
die()  { err "$1"; exit 1; }

: "${PORT:?PORT fehlt (env)}"
: "${CONCAT_VERSION:?CONCAT_VERSION fehlt (env)}"
: "${CONCAT_DEB_URL:?CONCAT_DEB_URL fehlt (env)}"
: "${CONCAT_ASSET_NAME:?CONCAT_ASSET_NAME fehlt (env)}"
: "${EXPECTED_SHA256:?EXPECTED_SHA256 fehlt (env)}"

APP_USER="concat"
APP_HOME="/var/lib/concat"
PROJECTS_DIR="${APP_HOME}/projects"
MEDIA_DIR="${APP_HOME}/media"
SERVICE="concat-gui"
NOVNC_DIR="${NOVNC_DIR:-/usr/share/novnc}"
SCREEN="${SCREEN:-1440x900}"
VNC_PASSFILE="${APP_HOME}/.vncpass"

apt_retry() {
    local n
    for n in 1 2 3 4 5; do
        if "$@"; then
            return 0
        fi
        echo "apt-Versuch ${n} fehlgeschlagen (evtl. Lock) - warte 10 s" >&2
        sleep 10
    done
    return 1
}

echo ">>> Pakete installieren (Xvfb, noVNC, GTK3, Mesa/Vulkan) ..."
apt_retry apt-get update -qq -o Acquire::Retries=3 >/dev/null
apt_retry apt-get install -y -qq -o Acquire::Retries=3 \
    ca-certificates curl xvfb x11vnc novnc websockify openbox x11-utils \
    dbus-x11 fonts-dejavu-core procps python3 xauth \
    libgl1-mesa-dri mesa-vulkan-drivers libgl1 libgtk-3-0t64 libfontconfig1 \
    libfreetype6 libxkbcommon0 libxkbcommon-x11-0 libasound2t64 >/dev/null
apt-get check >/dev/null
for bin in Xvfb x11vnc websockify openbox xdpyinfo dbus-launch pgrep; do
    command -v "$bin" >/dev/null 2>&1 || die "$bin fehlt nach apt-Installation."
done
echo "    Pakete OK."

if [ -z "${NOVNC_DIR:-}" ] || [ ! -f "${NOVNC_DIR}/vnc.html" ]; then
    NOVNC_DIR=$(dpkg -L novnc 2>/dev/null | grep -m1 '/vnc.html$' | xargs -r dirname)
fi
if [ -z "${NOVNC_DIR:-}" ] || [ ! -f "${NOVNC_DIR}/vnc.html" ]; then
    die "noVNC-Webroot nicht gefunden (Paket novnc installiert?)."
fi
echo "    noVNC-Webroot: ${NOVNC_DIR}"

echo ">>> Systemuser ${APP_USER} und Datenverzeichnisse ..."
if ! id -u "$APP_USER" >/dev/null 2>&1; then
    useradd --system --create-home --home-dir "$APP_HOME" --shell /usr/sbin/nologin "$APP_USER"
fi
mkdir -p "$APP_HOME" "$PROJECTS_DIR" "$MEDIA_DIR" "${APP_HOME}/.run" \
    "${APP_HOME}/.config" "${APP_HOME}/.local/share"
# Fuer /dev/dri-Passthrough: Dienstuser in die Geraetegruppen aufnehmen, falls vorhanden.
for grp in video render; do
    if getent group "$grp" >/dev/null 2>&1; then
        usermod -aG "$grp" "$APP_USER" 2>/dev/null || true
    fi
done
# Der Render-Node wird mit einer eigenen CT-GID durchgereicht (dev0 ...,gid=).
# Dazu legen wir die Gruppe concat-render mit genau dieser GID an und nehmen
# concat auf. Eine bereits vorhandene, fremde Gruppe mit derselben GID wird
# NICHT verwendet (sonst landete concat z. B. in postdrop).
if [ -n "${GPU_GID:-}" ]; then
    gpu_group="concat-render"
    if getent group "$gpu_group" >/dev/null 2>&1; then
        :
    elif getent group "$GPU_GID" >/dev/null 2>&1; then
        warn "GID ${GPU_GID} ist im CT bereits an eine andere Gruppe vergeben - ${gpu_group} kann nicht angelegt werden."
        gpu_group=""
    else
        groupadd -g "$GPU_GID" "$gpu_group" 2>/dev/null || true
        getent group "$gpu_group" >/dev/null 2>&1 || gpu_group=""
    fi
    if [ -n "$gpu_group" ]; then
        usermod -aG "$gpu_group" "$APP_USER" 2>/dev/null || true
        echo "    GPU-Gruppe ${gpu_group} (GID ${GPU_GID}) fuer ${APP_USER}."
    else
        warn "GPU-GID ${GPU_GID}: keine passende Gruppe im CT - /dev/dri bleibt fuer ${APP_USER} ggf. unzugaenglich."
    fi
fi
chown -R "${APP_USER}:${APP_USER}" "$APP_HOME"
chmod 700 "$APP_HOME" "$PROJECTS_DIR" "$MEDIA_DIR" "${APP_HOME}/.run"
chmod 755 "${APP_HOME}/.config" "${APP_HOME}/.local" "${APP_HOME}/.local/share"

# Installations-Parameter fuer spaetere --update/--status-Laeufe merken
# (Port/Screen werden sonst wieder auf die Defaults zurueckfallen).
( umask 077; printf 'PORT=%s\nSCREEN=%s\n' "$PORT" "$SCREEN" > "${APP_HOME}/.installer.conf" )
chown "${APP_USER}:${APP_USER}" "${APP_HOME}/.installer.conf"
chmod 600 "${APP_HOME}/.installer.conf"

echo ">>> Concat ${CONCAT_VERSION} herunterladen (${CONCAT_ASSET_NAME}) ..."
rm -f /tmp/concat.deb
curl -fsSL --retry 3 --retry-delay 2 --max-time 300 "$CONCAT_DEB_URL" -o /tmp/concat.deb
GOT_SHA256=$(sha256sum /tmp/concat.deb | awk '{print $1}')
if [ "${GOT_SHA256,,}" != "${EXPECTED_SHA256,,}" ]; then
    rm -f /tmp/concat.deb
    die "SHA256-Pruefsumme stimmt nicht (erwartet ${EXPECTED_SHA256}, erhalten ${GOT_SHA256}). Download verworfen."
fi
echo "    SHA256 OK (${GOT_SHA256})."

echo ">>> Concat installieren ..."
systemctl stop "$SERVICE" >/dev/null 2>&1 || true
apt_retry apt-get install -y -qq -o Acquire::Retries=3 /tmp/concat.deb >/dev/null
dpkg -s concat >/dev/null 2>&1 || die "Paket concat fehlt nach apt-Installation."
[ -x /opt/concat/concat ] || die "/opt/concat/concat fehlt nach Paketinstallation."
command -v concat >/dev/null 2>&1 || die "concat-Befehl fehlt nach Paketinstallation."
rm -f /tmp/concat.deb
INSTALLED_VERSION=$(concat --version 2>/dev/null | tr -d '\r\n' || true)
printf '%s\n' "${INSTALLED_VERSION:-Concat ${CONCAT_VERSION}}" > /opt/concat/VERSION
chmod 0644 /opt/concat/VERSION
echo "    ${INSTALLED_VERSION:-Concat ${CONCAT_VERSION}} installiert."

echo ">>> VNC-Passwort ..."
if [ -n "${VNC_PASSWORD:-}" ]; then
    ( umask 077; x11vnc -storepasswd "$VNC_PASSWORD" "$VNC_PASSFILE" >/dev/null 2>&1 ) \
        || die "x11vnc-Passwortdatei konnte nicht erzeugt werden."
    chown "${APP_USER}:${APP_USER}" "$VNC_PASSFILE"
    chmod 600 "$VNC_PASSFILE"
    echo "    VNC-Passwort gesetzt."
elif [ -f "$VNC_PASSFILE" ]; then
    echo "    Vorhandenes VNC-Passwort bleibt erhalten."
else
    die "Kein VNC-Passwort vorhanden und VNC_PASSWORD leer - Neuinstallation abbrechen."
fi

echo ">>> MCP-Wrapper /usr/local/bin/concat-mcp ..."
cat > /usr/local/bin/concat-mcp <<'MCPEOF'
#!/bin/sh
# Concat Headless-MCP-Server (stdio) fuer KI-Agenten.
# Laeuft als Dienstuser "concat" mit dessen Home/Konfiguration, damit
# Projekte, Modelle und Locks dieselben sind wie in der GUI.
REAL=/usr/bin/concat
APP_USER=concat
APP_HOME=/var/lib/concat
export HOME="$APP_HOME"
export XDG_CONFIG_HOME="$APP_HOME/.config"
export XDG_DATA_HOME="$APP_HOME/.local/share"
export CONCAT_MCP_ROOTS="${CONCAT_MCP_ROOTS:-$APP_HOME}"
if [ "$(id -u)" = "0" ] && [ -x /usr/sbin/runuser ] && id -u "$APP_USER" >/dev/null 2>&1; then
    exec /usr/sbin/runuser -u "$APP_USER" -- env \
        HOME="$HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" XDG_DATA_HOME="$XDG_DATA_HOME" \
        CONCAT_MCP_ROOTS="$CONCAT_MCP_ROOTS" \
        "$REAL" --mcp headless
fi
exec "$REAL" --mcp headless
MCPEOF
chmod 0755 /usr/local/bin/concat-mcp
# `pct exec` (lxc-attach) nutzt einen minimalen PATH ohne /usr/local/bin.
ln -sf /usr/local/bin/concat-mcp /usr/bin/concat-mcp

echo ">>> Openbox-Config (Concat-Fenster maximiert) ..."
mkdir -p "${APP_HOME}/.config/openbox"
if [ -f /etc/xdg/openbox/rc.xml ]; then
    awk '
        /<\/applications>/ && !done {
            print "    <application class=\"*\">"
            print "      <maximized>yes</maximized>"
            print "    </application>"
            done = 1
        }
        { print }
    ' /etc/xdg/openbox/rc.xml > "${APP_HOME}/.config/openbox/rc.xml"
    chown -R "${APP_USER}:${APP_USER}" "${APP_HOME}/.config/openbox"
    chmod 700 "${APP_HOME}/.config/openbox"
    chmod 600 "${APP_HOME}/.config/openbox/rc.xml"
fi

echo ">>> GUI-Startskript (Xvfb + openbox + Concat + x11vnc + noVNC) ..."
mkdir -p /opt/concat/bin
cat > /opt/concat/bin/concat-gui.sh <<'GUIEOF'
#!/usr/bin/env bash
# Startet Concat unter Xvfb und liefert den Bildschirm per noVNC
# (x11vnc + websockify) im Browser aus. Laeuft als systemd-Service
# concat-gui; beendet beim Stop alle Kinder. Concat laeuft im
# Software-Renderer (--software) und wird bei Absturz neu gestartet.
set -uo pipefail
export HOME=/var/lib/concat
export XDG_CONFIG_HOME=/var/lib/concat/.config
export XDG_DATA_HOME=/var/lib/concat/.local/share
export XDG_RUNTIME_DIR=/var/lib/concat/.run
export DISPLAY=:99
export LANG=C.UTF-8
LOG="${HOME}/concat-gui.log"
PIDS=()
CONCAT_PID=""
cleanup() {
    trap - EXIT INT TERM
    local p
    for p in "${PIDS[@]:-}" ${CONCAT_PID:+"$CONCAT_PID"}; do
        kill "$p" 2>/dev/null || true
    done
    if [ -n "${DBUS_SESSION_BUS_PID:-}" ]; then
        kill "$DBUS_SESSION_BUS_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'cleanup; exit 0' INT TERM

: "${NOVNC_DIR:?NOVNC_DIR fehlt}"
: "${GUI_PORT:?GUI_PORT fehlt}"
GUI_SCREEN="${GUI_SCREEN:-1440x900}"

mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

if command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax 2>/dev/null || true)"
fi

Xvfb :99 -screen 0 "${GUI_SCREEN}x24" -ac +extension GLX +render -noreset >>"$LOG" 2>&1 &
PIDS+=($!)
for _ in $(seq 1 30); do
    xdpyinfo -display :99 >/dev/null 2>&1 && break
    sleep 0.5
done
xdpyinfo -display :99 >/dev/null 2>&1 || { echo "Xvfb startet nicht:"; tail -n 20 "$LOG"; exit 1; }

command -v openbox >/dev/null 2>&1 && { openbox >>"$LOG" 2>&1 & PIDS+=($!); }
sleep 0.5

x11vnc -display :99 -forever -shared -localhost -rfbauth /var/lib/concat/.vncpass \
    -rfbport 5900 -quiet >>"$LOG" 2>&1 &
PIDS+=($!)
sleep 1

# websockify im Hintergrund - die Schleife unten ueberwacht Concat.
websockify --web="$NOVNC_DIR" "$GUI_PORT" 127.0.0.1:5900 &
PIDS+=($!)

# Unter Xvfb fehlt DRI3; der Vulkan-/wgpu-Weg beendet sich dann mit
# "No DRI3 support detected" (im Live-Test gesehen). Deshalb laeuft Concat
# standardmaessig im Software-Renderer (--software) und wird bei einem
# Absturz nach 5 s neu gestartet. CONCAT_GUI_FLAGS kann das ueberschreiben.
if [ -n "${CONCAT_GUI_FLAGS:-}" ]; then
    read -r -a GUI_FLAGS <<<"$CONCAT_GUI_FLAGS"
else
    GUI_FLAGS=(--software)
fi
while true; do
    /usr/bin/concat "${GUI_FLAGS[@]}" >>"$LOG" 2>&1 &
    CONCAT_PID=$!
    wait "$CONCAT_PID"
    rc=$?
    CONCAT_PID=""
    echo "[concat-gui] concat beendet (rc=${rc}) - Neustart in 5 s" >>"$LOG"
    sleep 5
done
GUIEOF
chmod 0755 /opt/concat/bin/concat-gui.sh

echo ">>> systemd-Service ${SERVICE} installieren ..."
cat > "/etc/systemd/system/${SERVICE}.service" <<UNITEOF
[Unit]
Description=Concat - video editor GUI in the browser (Xvfb + noVNC)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${APP_USER}
Group=${APP_USER}
Environment=NOVNC_DIR=${NOVNC_DIR}
Environment=GUI_PORT=${PORT}
Environment=GUI_SCREEN=${SCREEN}
ExecStart=/opt/concat/bin/concat-gui.sh
Restart=always
RestartSec=5
TimeoutStopSec=20

[Install]
WantedBy=multi-user.target
UNITEOF

systemctl daemon-reload
systemctl enable "$SERVICE" >/dev/null 2>&1 || true
systemctl restart "$SERVICE"

echo ">>> Pruefe noVNC auf Port ${PORT} ..."
NOVNC_OK=""
for _ in $(seq 1 30); do
    if curl -fsS -o /dev/null --max-time 2 "http://127.0.0.1:${PORT}/vnc.html" 2>/dev/null; then
        NOVNC_OK=1
        break
    fi
    sleep 1
done
if [ -n "$NOVNC_OK" ]; then
    echo "    noVNC antwortet auf Port ${PORT}."
else
    warn "noVNC antwortet (noch) nicht auf Port ${PORT}.
  Logs: journalctl -u ${SERVICE} -e && tail -n 30 ${APP_HOME}/concat-gui.log"
fi

echo ">>> Setup abgeschlossen."
INNEREOF
}

run_inner_setup() {
    CURRENT_STAGE="App-Installation"
    header "Installiere Concat im Container ${CT_ID}"
    write_inner_script
    pct push "$CT_ID" "$TMP_DIR/setup-inner.sh" /root/concat-setup.sh
    # VNC_PASSWORD nur weitergeben, wenn gesetzt - beim Update bleibt das
    # vorhandene Passwort sonst unveraendert.
    pct exec "$CT_ID" -- env \
        PORT="$PORT" \
        SCREEN="$SCREEN" \
        CONCAT_VERSION="$CONCAT_TAG" \
        CONCAT_DEB_URL="$CONCAT_DEB_URL" \
        CONCAT_ASSET_NAME="$CONCAT_ASSET_NAME" \
        EXPECTED_SHA256="$EXPECTED_SHA256" \
        GPU_GID="${RENDER_CT_GID}" \
        VNC_PASSWORD="${VNC_PASSWORD:-}" \
        bash -c 'set -o pipefail; bash /root/concat-setup.sh 2>&1 | tee /var/log/concat-setup.log'
}

# -- Verifikation ------------------------------------------------------------
verify_installation() {
    CURRENT_STAGE="Verifikation"
    header "Verifikation"
    local i svc_ok=0 http_ok=0 asset_ok=0 gui_ok=0 mcp_ok=0 version_ok=0 smoke_ok=0
    local code="" version_out="" mcp_out=""

    for ((i = 1; i <= 30; i++)); do
        if pct exec "$CT_ID" -- systemctl is-active --quiet concat-gui 2>/dev/null; then
            svc_ok=1
            break
        fi
        sleep 1
    done
    if ((svc_ok)); then ok "Service concat-gui laeuft"; else err "Service concat-gui ist NICHT aktiv"; fi

    for ((i = 1; i <= 45; i++)); do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
            "http://${CT_IP}:${PORT}/vnc.html" 2>/dev/null || true)
        if [[ "$code" == "200" ]]; then
            http_ok=1
            break
        fi
        sleep 2
    done
    if ((http_ok)); then
        ok "noVNC antwortet: http://${CT_IP}:${PORT}/vnc.html (HTTP 200)"
    else
        err "noVNC antwortet nicht auf Port ${PORT} (letzter HTTP-Code: ${code:-000})"
    fi

    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
        "http://${CT_IP}:${PORT}/app/ui.js" 2>/dev/null || true)
    if [[ "$code" == "200" ]]; then
        asset_ok=1
        ok "noVNC-App-Assets erreichbar (/app/ui.js HTTP 200)"
    else
        err "noVNC-Asset /app/ui.js nicht erreichbar (HTTP ${code:-000})"
    fi

    # GUI: Prozess als Benutzer concat + Fenster auf Xvfb :99 + nach kurzer
    # Wartezeit noch am Leben (ein Sofort-Absturz z. B. wegen fehlendem DRI3
    # soll die Verifikation nicht bestehen).
    for ((i = 1; i <= 45; i++)); do
        if pct exec "$CT_ID" -- pgrep -u concat -x concat >/dev/null 2>&1 \
            && pct exec "$CT_ID" -- bash -c 'DISPLAY=:99 xwininfo -root -tree 2>/dev/null | grep -qF "\"Concat\": (\"\" \"concat\")"' >/dev/null 2>&1; then
            gui_ok=1
            break
        fi
        sleep 1
    done
    if ((gui_ok)); then
        sleep 6
        if ! pct exec "$CT_ID" -- pgrep -u concat -x concat >/dev/null 2>&1; then
            gui_ok=0
            err "Concat-GUI-Prozess nach dem Fensterstart wieder beendet (Absturz)"
        else
            ok "Concat-GUI laeuft als Benutzer concat, Fenster auf Xvfb :99 sichtbar und stabil"
        fi
    else
        err "Concat-GUI-Prozess oder Fenster auf Xvfb :99 fehlt"
    fi

    if pct exec "$CT_ID" -- test -x /usr/local/bin/concat-mcp 2>/dev/null; then
        mcp_out=$(printf '%s\n' \
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"concat-installer","version":"1.0"}}}' \
            '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
            | pct exec "$CT_ID" -- concat-mcp 2>/dev/null || true)
        if [[ "$mcp_out" == *'"result"'* && "$mcp_out" == *'"serverInfo"'* ]]; then
            mcp_ok=1
        fi
    fi
    if ((mcp_ok)); then
        ok "Headless-MCP-Server antwortet (concat-mcp -> JSON-RPC initialize)"
    else
        err "Headless-MCP-Server (concat-mcp) antwortet nicht"
    fi

    version_out=$(pct exec "$CT_ID" -- concat --version 2>/dev/null | tr -d '\r\n' || true)
    if [[ "$version_out" == concat\ * ]]; then
        version_ok=1
        ok "Version: ${version_out}"
    else
        err "concat --version liefert keine Versionszeile"
    fi

    # Echter Start-up-Test der GUI: startet concat auf einem eigenen Xvfb bis
    # zum ersten gezeichneten Frame und beendet sich (Upstream: concat --smoke).
    # CONCAT_GPU=software erzwingt den Software-Vulkan-Treiber (lavapipe), weil
    # der Hardware-Weg unter Xvfb ohne DRI3 scheitert.
    if smoke_out=$(pct exec "$CT_ID" -- timeout 240 runuser -u concat -- env \
        HOME=/var/lib/concat \
        XDG_CONFIG_HOME=/var/lib/concat/.config \
        XDG_DATA_HOME=/var/lib/concat/.local/share \
        XDG_RUNTIME_DIR=/var/lib/concat/.run \
        CONCAT_GPU=software \
        xvfb-run -a -s "-screen 0 1280x800x24" /usr/bin/concat --smoke 2>&1); then
        smoke_ok=1
        ok "GUI-Smoke-Test: concat --smoke zeichnet unter Xvfb einen Frame (Exit 0)"
    else
        err "GUI-Smoke-Test (concat --smoke unter Xvfb) fehlgeschlagen"
        printf '%s\n' "$smoke_out" | tail -n 12 | sed 's/^/    /' >&2 || true
    fi

    if ((!svc_ok || !http_ok || !asset_ok || !gui_ok || !mcp_ok || !version_ok || !smoke_ok)); then
        info "---- Diagnose ----"
        pct exec "$CT_ID" -- systemctl status concat-gui --no-pager -l 2>&1 | tail -n 40 || true
        pct exec "$CT_ID" -- journalctl -u concat-gui -n 60 --no-pager 2>&1 | tail -n 60 || true
        pct exec "$CT_ID" -- bash -c 'tail -n 40 /var/lib/concat/concat-gui.log 2>/dev/null || true' 2>&1 || true
        pct exec "$CT_ID" -- ss -ltnp 2>/dev/null || true
        pct exec "$CT_ID" -- bash -c 'DISPLAY=:99 xwininfo -root -tree 2>/dev/null | grep -i concat | head -n 5 || true' 2>&1 || true
        pct exec "$CT_ID" -- bash -c 'pgrep -a -u concat 2>/dev/null || true; ls -la /var/lib/concat /dev/dri 2>/dev/null || true' 2>&1 || true
        if [[ -f "${LOG_FILE:-}" ]]; then
            info "Letzte Installer-Logzeilen (${LOG_FILE}):"
            tail -n 20 "$LOG_FILE" | sed 's/^/    /' || true
        fi
        die "Installation unvollstaendig - siehe Diagnose oben."
    fi
}

# -- Zusammenfassung ---------------------------------------------------------
summary() {
    local rootfs="" storage_info="" disk_info="" ver="" url="" mcp_ssh=""
    rootfs=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^rootfs/ { print $2; exit }' || true)
    storage_info="${CT_STORAGE:-}"
    if [[ -z "$storage_info" && -n "$rootfs" ]]; then
        storage_info="${rootfs%%:*}"
    fi
    disk_info=$(printf '%s\n' "$rootfs" | sed -n 's/.*size=\([^,]*\).*/\1/p')
    [[ -n "$disk_info" ]] || disk_info="${CT_ROOTFS}G"
    ver=$(pct exec "$CT_ID" -- cat /opt/concat/VERSION 2>/dev/null | tr -d '\r\n' || true)
    url="http://${CT_IP:-<CT-IP>}:${PORT}/vnc.html"
    mcp_ssh="ssh -T root@${CT_IP:-<CT-IP>} concat-mcp"

    # Zusammenfassung inkl. Passwoerter NUR auf das urspruengliche Terminal (fd 3),
    # nicht durch das tee-Log: Passwoerter landen so nicht in der Logdatei.
    {
        printf '\n'
        header "Concat ist bereit!"

        echo -e "  ${GREEN}Concat laeuft als Desktop-App im Container und wird per noVNC im
  Browser ausgeliefert (Single-User-Fernsteuerung).${NC}"
        echo
        echo -e "  ${BOLD}Browser (noVNC - Concat-GUI)${NC}"
        echo -e "     URL           : ${GREEN}${url}${NC}"
        if [[ -n "${VNC_PASSWORD:-}" ]]; then
            echo -e "     VNC-Passwort  : ${GREEN}${VNC_PASSWORD}${NC} (RFB-Limit 8 Zeichen - sicher aufbewahren)"
        else
            echo -e "     VNC-Passwort  : (unveraendert - nur bei der Installation gesetzt/angezeigt)"
        fi
        echo
        echo -e "  ${BOLD}MCP / KI-Agenten (headless, ohne Display)${NC}"
        echo -e "     im CT         : pct exec ${CT_ID} -- concat-mcp"
        echo -e "     von aussen    : ${mcp_ssh}"
        echo -e "     Medien/Projekte: ${MEDIA_DIR} / ${PROJECTS_DIR}  (Agenten schreiben unter ${APP_HOME})"
        echo
        echo -e "  ${BOLD}Installation${NC}"
        echo -e "     Version       : ${ver:-${CONCAT_TAG:-unbekannt}}    Hostname: ${CT_HOSTNAME}    CTID: ${CT_ID}"
        echo -e "     Ressourcen    : ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${disk_info} Disk${storage_info:+ (${storage_info})}"
        echo -e "     GPU           : ${GPU_RENDER_DEV:-keine (/dev/dri nicht durchgereicht - Software-Rendering)}"
        echo -e "     Daten         : ${APP_HOME} (Projekte, Medien, Modelle, Einstellungen)"
        if [[ -n "${CT_PASSWORD:-}" ]]; then
            echo -e "     Root-PW       : ${CT_PASSWORD} (einmalig angezeigt - danach aendern!)"
        fi
        echo
        printf '  Update    : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --update\n' "$CT_ID" "$RAW_URL"
        printf '  Status    : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --status\n' "$CT_ID" "$RAW_URL"
        printf '  Entfernen : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --uninstall --yes\n' "$CT_ID" "$RAW_URL"
        printf '  Konsole   : pct enter %s\n' "$CT_ID"
    } >&3
}

# -- Gespeicherte Installations-Parameter (Port/Screen) ----------------------
# Beim Update/Status duerfen nicht explizit gesetzte Werte aus dem CT kommen,
# sonst wuerde z. B. ein Install mit --port 9090 beim Update auf 8093 zurueckfallen.
load_install_config() {
    local cfg="" key="" val="" line=""
    cfg=$(pct exec "$CT_ID" -- cat /var/lib/concat/.installer.conf 2>/dev/null || true)
    [[ -n "$cfg" ]] || return 0
    while IFS= read -r line; do
        key="${line%%=*}"
        val="${line#*=}"
        case "$key" in
            PORT)
                if ((!PORT_SET)) && [[ "$val" =~ ^[0-9]+$ ]] \
                    && ((val >= 1024 && val <= 65535 && val != 5900)); then
                    PORT="$val"
                fi
                ;;
            SCREEN)
                if ((!SCREEN_SET)) && [[ "$val" =~ ^[0-9]{3,5}x[0-9]{3,5}$ ]]; then
                    SCREEN="$val"
                fi
                ;;
        esac
    done <<< "$cfg"
    return 0
}

# -- Update ------------------------------------------------------------------
update_script() {
    CURRENT_STAGE="Update"
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    if ! container_running; then
        info "Container ${CT_ID} war gestoppt - starte ..."
        pct start "$CT_ID"
    fi
    wait_for_container
    load_install_config
    resolve_version
    run_inner_setup
    verify_installation
    ok "Update auf ${CONCAT_TAG} abgeschlossen - Daten und VNC-Passwort bleiben erhalten."
}

status_script() {
    CURRENT_STAGE="Status"
    resolve_existing_ctid
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    local state="stopped" ip="" svc="inactive" http_code="000"
    local gui="aus" mcp="fehlt" ver=""
    if container_running; then
        state="running"
        load_install_config
        pct exec "$CT_ID" -- systemctl is-active --quiet concat-gui 2>/dev/null && svc="active" || true
        ip=$(pct exec "$CT_ID" -- hostname -I 2>/dev/null | tr ' ' '\n' | sed -n '1p') || true
        if [[ -n "$ip" ]]; then
            http_code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
                "http://${ip}:${PORT}/vnc.html" 2>/dev/null || true)
            [[ -n "$http_code" ]] || http_code="000"
        fi
        pct exec "$CT_ID" -- pgrep -u concat -x concat >/dev/null 2>&1 && gui="laeuft" || true
        pct exec "$CT_ID" -- test -x /usr/local/bin/concat-mcp 2>/dev/null && mcp="vorhanden" || true
        ver=$(pct exec "$CT_ID" -- cat /opt/concat/VERSION 2>/dev/null | tr -d '\r\n' || true)
    fi
    printf '  Container : %s (%s)\n' "$CT_ID" "$CT_HOSTNAME"
    printf '  Zustand   : %s\n' "$state"
    printf '  Service   : %s (concat-gui)\n' "$svc"
    printf '  IP        : %s\n' "${ip:-<keine>}"
    printf '  noVNC     : HTTP %s -> http://%s:%s/vnc.html\n' "$http_code" "${ip:-<ip>}" "$PORT"
    printf '  GUI       : %s - MCP-Wrapper: %s\n' "$gui" "$mcp"
    printf '  Version   : %s\n' "${ver:-unbekannt}"
    [[ "$state" == "running" && "$svc" == "active" ]] || exit 1
}

uninstall_script() {
    CURRENT_STAGE="Uninstall"
    resolve_existing_ctid
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    if ((!ASSUME_YES)); then
        if ((NON_INTERACTIVE)); then
            err "Uninstall im non-interactive Modus benoetigt --yes."
            exit 1
        fi
        if ! ask_yes_no "Container ${CT_ID} (Concat) inkl. Daten wirklich loeschen?" n; then
            info "Abgebrochen."
            exit 0
        fi
    fi
    local i
    if container_running; then
        pct shutdown "$CT_ID" --timeout 60 >/dev/null 2>&1 || true
        for ((i = 1; i <= 65; i++)); do
            container_running || break
            sleep 1
        done
        if container_running; then
            pct stop "$CT_ID" >/dev/null 2>&1 || true
            for ((i = 1; i <= 20; i++)); do
                container_running || break
                sleep 1
            done
        fi
    fi
    if container_running; then
        die "Container ${CT_ID} liess sich nicht stoppen - bitte manuell pruefen: pct stop ${CT_ID}"
    fi
    pct destroy "$CT_ID" --purge
    ok "Container ${CT_ID} (Concat) entfernt."
}

# -- Hauptablauf -------------------------------------------------------------
main() {
    parse_args "$@"
    require_root

    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
    : > "$LOG_FILE" 2>/dev/null || true
    chmod 600 "$LOG_FILE" 2>/dev/null || true
    # fd 3 = Original-Terminal (fuer die Zusammenfassung mit Passwoertern);
    # stdout/stderr gehen zusaetzlich ins Log (ohne Passwoerter).
    exec 3>&1
    exec > >(tee "$LOG_FILE") 2>&1

    TMP_DIR=$(mktemp -d)
    trap cleanup EXIT
    trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

    info "Concat-Installer ${INSTALLER_VERSION} (Log: ${LOG_FILE})"

    case "$ACTION" in
        update)
            resolve_existing_ctid
            detect_arch
            validate_options || exit 1
            update_script
            summary
            exit 0
            ;;
        status)
            status_script
            exit 0
            ;;
        uninstall)
            uninstall_script
            exit 0
            ;;
    esac

    detect_arch

    # Idempotenz: bestehenden eigenen CT ueber Hostname finden; sonst naechste freie ID.
    local found="" ex_host=""
    if [[ -z "$CT_ID" ]]; then
        found=$(find_ct_by_hostname "$CT_HOSTNAME")
        if [[ -n "$found" ]]; then
            CT_ID="$found"
        else
            CT_ID=$(next_free_id)
        fi
    fi

    if pct status "$CT_ID" &>/dev/null || qm status "$CT_ID" &>/dev/null; then
        ex_host=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^hostname/ { print $2; exit }' || true)
        if [[ "$ex_host" == "$CT_HOSTNAME" ]]; then
            warn "Container ${CT_ID} (${CT_HOSTNAME}) existiert bereits."
            if ask_yes_no "Update von Concat in ${CT_ID} durchfuehren?" y; then
                validate_options || exit 1
                update_script
                summary
                exit 0
            fi
            info "Kein Update gewuenscht - beende. (Neu anlegen: zuerst --uninstall --yes)"
            exit 0
        fi
        die "ID ${CT_ID} ist bereits belegt (CT/VM mit anderem Hostname). Andere --id waehlen oder ID leer lassen."
    fi

    # Interaktive Abfragen (Defaults in Klammern).
    if ((!NON_INTERACTIVE)); then
        local input=""
        ask "Container-ID" "$CT_ID" input
        while ! validate_ctid "$input"; do
            ask "Container-ID" "$CT_ID" input
        done
        CT_ID="$input"

        ask "CPU-Kerne" "$CT_CORES" CT_CORES
        ask "RAM in MB" "$CT_MEMORY" CT_MEMORY
        ask "Disk in GB" "$CT_ROOTFS" CT_ROOTFS

        if ask_yes_no "Unprivileged Container (empfohlen)?" y; then
            UNPRIV=1
        else
            UNPRIV=0
            warn "Privileged Container: mehr Rechte im Host-Kernel. Nur wenn die App es zwingend braucht."
        fi

        ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
        if [[ -n "$STATIC_IP" ]]; then
            ask "Gateway" "$GATEWAY" GATEWAY
        fi
        ask "noVNC-Port" "$PORT" PORT
        if [[ "$GPU_MODE" == "auto" ]] && ask_yes_no "Host-GPU (/dev/dri) durchreichen, falls vorhanden?" y; then
            GPU_MODE="auto"
        elif [[ "$GPU_MODE" == "auto" ]]; then
            GPU_MODE="none"
        fi
        ask_password "Root-Passwort fuer Container ${CT_ID}" CT_PASSWORD
        [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password)
        ask_vnc_password
    fi

    [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password)
    if [[ -z "$VNC_PASSWORD" ]]; then
        VNC_PASSWORD=$(gen_vnc_password)
        warn "Kein VNC-Passwort angegeben - Zufallspasswort (8 Zeichen) generiert; wird in der Zusammenfassung angezeigt."
    fi

    validate_options || exit 1
    resolve_version
    detect_gpu_device
    select_storage
    select_template
    validate_ctid "$CT_ID" || exit 1
    create_container
    wait_for_container
    run_inner_setup
    verify_installation
    summary
}

main "$@"
