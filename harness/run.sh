#!/usr/bin/env bash
# =============================================================================
#  Concat-Proxmox - Mock-Harness
#  Testet install/concat.sh gegen eine gemockte Proxmox- und
#  Container-Umgebung (Fake-Binaries fuer Host + CT, echter innerer Setup-Lauf
#  in einem Mock-Root unter $MK).
#  Usage: bash harness/run.sh   (Exit 0 = alle Cases gruen)
#  Env:   HARNESS_VERBOSE=1 (mehr Details), HARNESS_KEEP=1 (Temp behalten)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/concat.sh"
[[ -f "$SCRIPT" ]] || { echo "Installer nicht gefunden: $SCRIPT"; exit 1; }

MK=$(mktemp -d /tmp/concat-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
    if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi
}
trap cleanup EXIT

HS="$MK/state"
HOSTBIN="$MK/bin-host"
MOCKS="$MK/mocks-inner"
CASES="$MK/cases"
VERBOSE="${HARNESS_VERBOSE:-0}"
mkdir -p "$HS/templates" "$HOSTBIN" "$MOCKS" "$CASES" "$MK/etc/systemd/system" \
         "$MK/opt" "$MK/var/lib" "$MK/var/log" "$MK/root" "$MK/tmp" "$MK/usr/bin" \
         "$MK/usr/local/bin" "$MK/usr/sbin" "$MK/usr/share/novnc" "$MK/fixtures" \
         "$MK/logs" "$MK/hostdri"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""; CASE_N=0
pass() { PASSED=$((PASSED + 1)); echo "  OK $CUR_NAME - $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  XX $CUR_NAME - $1"; [[ -n "${2:-}" ]] && echo "      -> $2"; }
t()    { CASE_N=$((CASE_N + 1)); CUR_NAME="$1"; CUR_DIR="$CASES/case.$(printf %02d "$CASE_N")"; mkdir -p "$CUR_DIR"; printf '%s\n' "$1" > "$CUR_DIR/name"; }

assert_exit() {
    local want="$1" got="$2"
    if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
    else fail "exit=$got, erwartet $want"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_nonzero() {
    local got="$1"
    if [[ "$got" != "0" ]]; then pass "exit=$got (ungleich 0, erwartet)"
    else fail "exit=0, Fehler erwartet"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthaelt: $1"
    else fail "Ausgabe enthaelt NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_no_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthaelt (sollte nicht): $1"
    else pass "Ausgabe enthaelt nicht: $1"; fi
}
assert_out_re() {
    if /bin/grep -qE -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe matcht: $1"
    else fail "Ausgabe matcht NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_file() {
    if [[ -f "$1" ]]; then pass "Datei: ${1#"$MK"}"
    else fail "Datei fehlt: ${1#"$MK"}"; fi
}
assert_no_file() {
    if [[ ! -e "$1" ]]; then pass "Datei fehlt (korrekt): ${1#"$MK"}"
    else fail "Datei existiert (sollte nicht): ${1#"$MK"}"; fi
}
assert_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthaelt: $2"
    else fail "$(basename "$1") enthaelt NICHT: $2"; fi
}
assert_no_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthaelt (sollte nicht): $2"
    else pass "$(basename "$1") enthaelt nicht (korrekt): $2"; fi
}
assert_calls() {
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Calls >= $want: $needle (ist $got)"
    else fail "Calls < $want: $needle (ist $got)"; fi
}
assert_no_calls() {
    local needle="$1" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -eq 0 ]]; then pass "Calls 0: $needle"
    else fail "Calls > 0 (unerwartet): $needle (ist $got)"; fi
}
assert_perm() {
    local file="$1" want="$2" got
    got=$(stat -c '%a' "$file" 2>/dev/null || true)
    if [[ "$got" == "$want" ]]; then pass "Rechte $(basename "$file") = $got"
    else fail "Rechte $(basename "$file") = ${got:-fehlt}, erwartet $want"; fi
}
assert_nonempty_var() {
    local name="$1" val="$2"
    if [[ -n "$val" ]]; then pass "$name gesetzt (${#val} Zeichen)"
    else fail "$name ist leer"; fi
}
dump_case() {
    echo "---- out.log ($CUR_NAME) ----"; tail -n 120 "$CUR_DIR/out.log" 2>/dev/null
    echo "---- calls.log ----"; tail -n 80 "$HS/calls.log" 2>/dev/null
}

# ── Fixture: Mock-Concat (wird vom apt-get-Mock als installiertes Paket angelegt)
cat > "$MK/fixtures/mock-concat" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:-}"
ver="0.2.15"
if [[ -n "$HS" && -f "$HS/concat_version" ]]; then ver=$(cat "$HS/concat_version"); fi
case "${1:-}" in
    --version) echo "concat ${ver}"; exit 0 ;;
    --mcp)
        if [[ -n "$HS" && -f "$HS/mcp_fail" ]]; then exit 1; fi
        while IFS= read -r line; do
            if [[ "$line" == *'"initialize"'* ]]; then
                printf '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-11-25","capabilities":{"tools":{}},"serverInfo":{"name":"concat","version":"%s"}}}\n' "$ver"
            fi
        done
        exit 0 ;;
    --smoke)
        if [[ -n "$HS" && -f "$HS/smoke_fail" ]]; then exit 1; fi
        echo "concat mock: smoke ok"
        exit 0 ;;
    *) echo "concat mock: $*"; exit 0 ;;
esac
EOF
chmod 755 "$MK/fixtures/mock-concat"

# Fixture-.deb (Bytes sind egal; SHA256 des Fixtures wird als Release-Digest gemockt)
printf 'CONCAT-DEB-FIXTURE-v1\n' > "$MK/fixtures/Concat-linux-fixture.deb"
FIXTURE_SHA=$(sha256sum "$MK/fixtures/Concat-linux-fixture.deb" | awk '{print $1}')

# noVNC-Webroot-Fixture
printf '<!doctype html><title>noVNC</title>\n' > "$MK/usr/share/novnc/vnc.html"
mkdir -p "$MK/usr/share/novnc/app"
printf '// noVNC ui.js fixture\n' > "$MK/usr/share/novnc/app/ui.js"

# ── Installer unter Test (require_root gestubbt) ────────────────────────────
sed 's/^require_root() {$/require_root() { return 0  # MOCK/' "$SCRIPT" > "$MK/install-under-test.sh"
UNDER_TEST="$MK/install-under-test.sh"

# ── Host-Mocks ──────────────────────────────────────────────────────────────
cat > "$HOSTBIN/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$HOSTBIN/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ "${1:-}" == "get" && "${2:-}" == "/cluster/nextid" ]]; then
    printf '"%s"\n' "$(cat "$HS/nextid" 2>/dev/null || echo 150)"
    exit 0
fi
exit 0
EOF

cat > "$HOSTBIN/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
case "${1:-}" in
    list)
        printf '      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n'
        cat "$HS/qm_list" 2>/dev/null
        exit 0 ;;
    status)
        if /bin/grep -qE "^[[:space:]]*${2:-}[[:space:]]" "$HS/qm_list" 2>/dev/null; then
            echo "status: stopped"; exit 0
        fi
        exit 2 ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
cat "$HS/pvesm_rows"
EOF

cat > "$HOSTBIN/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
    update) exit 0 ;;
    available) cat "$HS/pveam_available"; exit 0 ;;
    list)
        for f in "$HS/templates"/*; do
            [[ -e "$f" ]] || continue
            printf 'local:vztmpl/%s  3.10MB\n' "$(basename "$f")"
        done
        exit 0 ;;
    download)
        [[ -f "$HS/download_fail" ]] && exit 1
        touch "$HS/templates/$(basename "${*: -1}")"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
if [[ "${1:-}" == "--print-architecture" ]]; then
    cat "$HARNESS_STATE/arch" 2>/dev/null || echo amd64
fi
exit 0
EOF

cat > "$HOSTBIN/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
[[ "${1:-}" == "create" ]] && umask > "$HS/pct_create_umask" 2>/dev/null || true
cmd="${1:-}"; id="${2:-}"
shift || true; shift || true

case "$cmd" in
    list)
        printf 'VMID       Status     Lock         Name\n'
        cat "$HS/ct_list_extra" 2>/dev/null || true
        for f in "$HS"/ct_*.status; do
            [[ -e "$f" ]] || continue
            cid="${f##*/ct_}"; cid="${cid%.status}"
            printf '%s        %s                 %s\n' "$cid" "$(cat "$f")" \
                "$(cat "$HS/ct_${cid}.hostname" 2>/dev/null || echo ct-$cid)"
        done
        exit 0 ;;
    status)
        f="$HS/ct_${id}.status"
        [[ -f "$f" ]] || exit 2
        echo "status: $(cat "$f")"; exit 0 ;;
    config)
        [[ -f "$HS/ct_${id}.status" ]] || exit 2
        echo "hostname: $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
        echo "cores: $(cat "$HS/ct_${id}.cores" 2>/dev/null || echo 4)"
        echo "memory: $(cat "$HS/ct_${id}.memory" 2>/dev/null || echo 4096)"
        echo "swap: $(cat "$HS/ct_${id}.swap" 2>/dev/null || echo 4096)"
        echo "onboot: $(cat "$HS/ct_${id}.onboot" 2>/dev/null || echo 0)"
        echo "unprivileged: $(cat "$HS/ct_${id}.unpriv" 2>/dev/null || echo 1)"
        echo "features: $(cat "$HS/ct_${id}.features" 2>/dev/null || echo nesting=1,keyctl=1)"
        echo "rootfs: $(cat "$HS/ct_${id}.rootfs" 2>/dev/null || echo local-lvm:vm-$id-disk-0,size=8G)"
        echo "net0: $(cat "$HS/ct_${id}.net0" 2>/dev/null || echo eth0)"
        echo "description: $(cat "$HS/ct_${id}.description" 2>/dev/null || echo concat)"
        exit 0 ;;
    set)
        prev=""
        for a in "$@"; do
            case "$prev" in
                --onboot)
                    [[ -f "$HS/set_onboot_fail" ]] || echo "$a" > "$HS/ct_${id}.onboot" ;;
                --memory) echo "$a" > "$HS/ct_${id}.memory" ;;
                --cores) echo "$a" > "$HS/ct_${id}.cores" ;;
            esac
            prev="$a"
        done
        exit 0 ;;
    create)
        if [[ -f "$HS/create_fail" ]]; then echo "mock: pct create fehlgeschlagen" >&2; exit 255; fi
        tmpl="$1"; shift
        tmpl_base="${tmpl##*/}"
        if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
            echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
        fi
        hostname="ct-$id"; rootfs="local-lvm:vm-$id-disk-0,size=8G"; cores=4; memory=4096
        swap=4096; net0=""; unpriv=1; features=""; desc=""; startflag=0; dev0=""; pw=""
        prev=""
        for a in "$@"; do
            case "$prev" in
                --hostname) hostname="$a" ;;
                --cores) cores="$a" ;;
                --memory) memory="$a" ;;
                --swap) swap="$a" ;;
                --rootfs) st="${a%%:*}"; sz="${a##*:}"; rootfs="${st}:vm-${id}-disk-0,size=${sz}G" ;;
                --net0) net0="$a" ;;
                --unprivileged) unpriv="$a" ;;
                --features) features="$a" ;;
                --description) desc="$a" ;;
                --start) startflag="$a" ;;
                --dev0) dev0="$a" ;;
                --password) pw="$a" ;;
            esac
            prev="$a"
        done
        { echo "TEMPLATE=$tmpl"; echo "DEV0=$dev0"; printf 'ARGS=%s\n' "$*"; } > "$HS/ct_${id}.create"
        echo "$hostname" > "$HS/ct_${id}.hostname"
        echo "$cores" > "$HS/ct_${id}.cores"
        echo "$memory" > "$HS/ct_${id}.memory"
        echo "$swap" > "$HS/ct_${id}.swap"
        echo "$rootfs" > "$HS/ct_${id}.rootfs"
        echo "$net0" > "$HS/ct_${id}.net0"
        echo "$unpriv" > "$HS/ct_${id}.unpriv"
        echo "$features" > "$HS/ct_${id}.features"
        echo "$desc" > "$HS/ct_${id}.description"
        echo "0" > "$HS/ct_${id}.onboot"
        if [[ "$startflag" == "1" ]]; then
            echo "running" > "$HS/ct_${id}.status"
        else
            echo "stopped" > "$HS/ct_${id}.status"
        fi
        if [[ "$net0" =~ ip=([0-9.]+)/ ]]; then
            echo "${BASH_REMATCH[1]}" > "$HS/ct_ip"
        fi
        c=$(cat "$HS/create_count" 2>/dev/null || echo 0); echo $((c + 1)) > "$HS/create_count"
        exit 0 ;;
    start)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        echo "running" > "$HS/ct_${id}.status"; exit 0 ;;
    stop|shutdown)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        [[ -f "$HS/stop_fail" ]] && exit 0
        echo "stopped" > "$HS/ct_${id}.status"; exit 0 ;;
    destroy)
        rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname \
              "$HS/ct_${id}".onboot "$HS/ct_${id}".cores "$HS/ct_${id}".memory \
              "$HS/ct_${id}".swap "$HS/ct_${id}".rootfs "$HS/ct_${id}".net0 \
              "$HS/ct_${id}".unpriv "$HS/ct_${id}".features "$HS/ct_${id}".description
        echo "destroy $id $*" >> "$HS/destroy.log"
        exit 0 ;;
    push)
        src="${1:-}"; dst="${2:-}"
        case "$dst" in
            "$MK"/*) : ;;
            /root/*) dst="$MK/root/${dst#/root/}" ;;
            /tmp/*) dst="$MK/tmp/${dst#/tmp/}" ;;
        esac
        mkdir -p "$(dirname "$dst")"
        cp "$src" "$dst"
        # Pfade im Inner-Skript auf den Mock-Root umschreiben (wie bei exec).
        sed -i \
            -e "s|/tmp/|$MK/tmp/|g" \
            -e "s|/var/lib/concat|$MK/var/lib/concat|g" \
            -e "s|/opt/concat|$MK/opt/concat|g" \
            -e "s|/etc/systemd/system|$MK/etc/systemd/system|g" \
            -e "s|/usr/local/bin|$MK/usr/local/bin|g" \
            -e "s|/usr/bin/concat|$MK/usr/bin/concat|g" \
            -e "s|/usr/share/novnc|$MK/usr/share/novnc|g" \
            -e "s|/usr/sbin/runuser|$MK/usr/sbin/runuser|g" \
            -e "s|/var/log/|$MK/var/log/|g" \
            -e "s|/root/|$MK/root/|g" "$dst"
        exit 0 ;;
    exec)
        [[ "${1:-}" == "--" ]] && shift
        if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
            echo "mock: CT $id laeuft nicht" >&2
            echo "pct exec $id (ABGELEHNT - CT gestoppt)" >> "$HS/calls.log"
            exit 255
        fi
        if [[ -f "$HS/exec_fail" ]]; then echo "mock: exec erzwingt Fehler" >&2; exit 255; fi
        rewrite_path() {
            local a="$1"
            case "$a" in "$MK"/*|"$MK") printf '%s' "$a"; return ;; esac
            a="${a//\/tmp\//$MK/tmp/}"
            a="${a//\/var\/lib\/concat/$MK/var/lib/concat}"
            a="${a//\/opt\/concat/$MK/opt/concat}"
            a="${a//\/etc\/systemd\/system/$MK/etc/systemd/system}"
            a="${a//\/usr\/local\/bin/$MK/usr/local/bin}"
            a="${a//\/usr\/bin\/concat/$MK/usr/bin/concat}"
            a="${a//\/usr\/share\/novnc/$MK/usr/share/novnc}"
            a="${a//\/usr\/sbin\/runuser/$MK/usr/sbin/runuser}"
            a="${a//\/var\/log\//$MK/var/log/}"
            a="${a//\/root\//$MK/root/}"
            printf '%s' "$a"
        }
        newargs=()
        for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
        exec env -i PATH="$MK/mocks-inner:$MK/usr/local/bin:$MK/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
            HARNESS_STATE="$HS" MKROOT="$MK" HOME=/root TERM=dumb LANG=C.UTF-8 "${newargs[@]}"
        ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
orig="$*"
url=""; outfile=""; writefmt=""
while (( $# > 0 )); do
    case "$1" in
        -o|--output) outfile="${2:-}"; shift 2 ;;
        -w|--write-out) writefmt="${2:-}"; shift 2 ;;
        --max-time|-m|--connect-timeout|--retry|--retry-delay|-H|--header|-X|--request)
            shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "curl $orig" >> "$HS/calls.log" 2>/dev/null || true
emit_body() {
    if [[ -n "$outfile" ]]; then
        [[ "$outfile" != "/dev/null" ]] && printf '%s' "$1" > "$outfile"
    else
        printf '%s' "$1"
    fi
}
emit_code() { if [[ "$writefmt" == *http_code* ]]; then printf '%s' "$1"; fi; }
asset_arch() {
    case "$(cat "$HS/arch" 2>/dev/null || echo amd64)" in
        arm64) echo aarch64 ;;
        *) echo x86_64 ;;
    esac
}
api_body() { # tag, with_digest(0/1)
    local tag="$1" ver="${1#v}" digest="" arch
    arch=$(asset_arch)
    if [[ "$2" == "1" ]]; then
        digest=$(cat "$HS/fixture_digest" 2>/dev/null || echo "sha256:0")
    fi
    if [[ -n "$digest" ]]; then
        printf '{"tag_name":"%s","assets":[{"name":"Concat-%s-linux-%s.deb","digest":"%s"}]}' "$tag" "$ver" "$arch" "$digest"
    else
        printf '{"tag_name":"%s","assets":[{"name":"Concat-%s-linux-%s.deb"}]}' "$tag" "$ver" "$arch"
    fi
}
case "$url" in
    https://api.github.com/repos/jub0t/Concat/releases/latest)
        if [[ -f "$HS/api_fail" ]]; then emit_code 000; exit 22; fi
        tag=$(cat "$HS/latest_tag" 2>/dev/null || echo v0.2.15)
        wd=1; [[ -f "$HS/api_no_digest" ]] && wd=0
        emit_body "$(api_body "$tag" "$wd")"
        emit_code 200
        exit 0 ;;
    https://api.github.com/repos/jub0t/Concat/releases/tags/*)
        if [[ -f "$HS/api_fail" ]]; then emit_code 000; exit 22; fi
        tag="${url##*/}"
        wd=1; [[ -f "$HS/api_no_digest" ]] && wd=0
        emit_body "$(api_body "$tag" "$wd")"
        emit_code 200
        exit 0 ;;
esac
if [[ "$url" =~ ^http://[0-9A-Za-z.-]+:[0-9]+(/.*)?$ ]]; then
    code=$(cat "$HS/novnc_code" 2>/dev/null || echo 200)
    code="${code//[$'\r\n']/}"
    if [[ "$code" == "000" ]]; then emit_code 000; exit 7; fi
    emit_body '<!-- noVNC mock -->'
    emit_code "$code"
    exit 0
fi
echo "curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

# ── Inner-Container-Mocks ───────────────────────────────────────────────────
cat > "$MOCKS/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$MOCKS/apt-get" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:-$(dirname "$HS")}"
echo "apt-get $*" >> "$HS/calls.log"
sub=""; deb=""
while (( $# > 0 )); do
    case "$1" in
        -o|-t|--target-release) shift 2 ;;
        -*) shift ;;
        update|install|check) sub="$1"; shift ;;
        *.deb) deb="$1"; shift ;;
        *) [[ -z "$sub" ]] || echo "$1" >> "$HS/installed_pkgs"; shift ;;
    esac
done
if [[ "$sub" == "update" && -f "$HS/apt_update_fail" ]]; then exit 100; fi
if [[ "$sub" == "install" && -n "$deb" ]]; then
    mkdir -p "$MK/opt/concat" "$MK/usr/bin"
    cp "$MK/fixtures/mock-concat" "$MK/opt/concat/concat"
    cp "$MK/fixtures/mock-concat" "$MK/usr/bin/concat"
    chmod 755 "$MK/opt/concat/concat" "$MK/usr/bin/concat"
    echo "concat" >> "$HS/installed_pkgs"
fi
exit 0
EOF

cat > "$MOCKS/dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
case "${1:-}" in
    --print-architecture) echo amd64; exit 0 ;;
    -s)
        if /bin/grep -qx -- "${2:-}" "$HS/installed_pkgs" 2>/dev/null; then exit 0; fi
        exit 1 ;;
    -L)
        if [[ "${2:-}" == "novnc" ]]; then
            echo "."
            echo "./usr"
            echo "./usr/share"
            echo "./usr/share/novnc/vnc.html"
            echo "./usr/share/novnc/app/ui.js"
            exit 0
        fi
        exit 1 ;;
esac
exit 0
EOF

cat > "$MOCKS/dpkg-query" <<'EOF'
#!/usr/bin/env bash
echo "4.18.0-1"
exit 0
EOF

cat > "$MOCKS/curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:-$(dirname "$HS")}"
url=""; outfile=""
while (( $# > 0 )); do
    case "$1" in
        -o|--output) outfile="${2:-}"; shift 2 ;;
        --retry|--retry-delay|--max-time|-m|-H|--header) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "inner-curl $url" >> "$HS/calls.log"
case "$url" in
    http://127.0.0.1:*)
        code=$(cat "$HS/novnc_code" 2>/dev/null || echo 200)
        [[ "$code" == "000" ]] && exit 7
        exit 0 ;;
    https://github.com/jub0t/Concat/releases/download/*)
        [[ -f "$HS/inner_download_fail" ]] && exit 22
        if [[ "$url" =~ /releases/download/v([^/]+)/ ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}" > "$HS/concat_version"
        fi
        if [[ -n "$outfile" && "$outfile" != "/dev/null" ]]; then
            cp "$MK/fixtures/Concat-linux-fixture.deb" "$outfile"
        fi
        exit 0 ;;
esac
echo "inner-curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

cat > "$MOCKS/id" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
case "${1:-}" in
    -u)
        if [[ -n "${2:-}" ]]; then
            if [[ "$2" == "concat" && -f "$HS/user_concat" ]]; then echo 999; exit 0; fi
            echo "id: '$2': no such user" >&2; exit 1
        fi
        echo 1000; exit 0 ;;
esac
exit 0
EOF

cat > "$MOCKS/useradd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "useradd $*" >> "$HS/calls.log"
touch "$HS/user_concat"
exit 0
EOF

cat > "$MOCKS/usermod" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "usermod $*" >> "$HS/calls.log"
exit 0
EOF

cat > "$MOCKS/groupadd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "groupadd $*" >> "$HS/calls.log"
if [[ " $* " == *" concat-render "* ]]; then
    touch "$HS/group_concat-render"
fi
exit 0
EOF

cat > "$MOCKS/getent" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
case "${1:-}" in
    group)
        case "${2:-}" in
            video) echo "video:x:44:"; exit 0 ;;
            render) echo "render:x:104:"; exit 0 ;;
            postdrop) echo "postdrop:x:104:"; exit 0 ;;
            concat-render)
                if [ -f "$HS/group_concat-render" ]; then
                    echo "concat-render:x:38999:"
                    exit 0
                fi
                echo "getent: unknown group" >&2; exit 2 ;;
            38999)
                if [ -f "$HS/gid_taken" ] && [ ! -f "$HS/group_concat-render" ]; then
                    echo "belegt:x:38999:"
                    exit 0
                fi
                if [ -f "$HS/group_concat-render" ]; then
                    echo "concat-render:x:38999:"
                    exit 0
                fi
                echo "getent: unknown group" >&2; exit 2 ;;
            *[!0-9]*|"") echo "getent: unknown group" >&2; exit 2 ;;
            *) echo "getent: unknown group" >&2; exit 2 ;;
        esac ;;
    *) exit 2 ;;
esac
EOF

cat > "$MOCKS/chown" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "chown $*" >> "$HS/calls.log"
exit 0
EOF

cat > "$MOCKS/x11vnc" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "x11vnc $*" >> "$HS/calls.log"
if [[ "${1:-}" == "-storepasswd" ]]; then
    pw="${2:-}"; file="${3:-}"
    [[ -n "$file" ]] || exit 1
    umask 077
    printf 'RFB:%s\n' "$pw" > "$file"
    exit 0
fi
exit 0
EOF

cat > "$MOCKS/runuser" <<'EOF'
#!/usr/bin/env bash
set -u
shift 2 2>/dev/null || true   # -u USER
[[ "${1:-}" == "--" ]] && shift
exec "$@"
EOF

cat > "$MOCKS/xvfb-run" <<'EOF'
#!/usr/bin/env bash
set -u
while (( $# > 0 )); do
    case "$1" in
        -a) shift ;;
        -s|-e|--server-args|--error-file) shift 2 ;;
        --) shift; break ;;
        -*) shift ;;
        *) break ;;
    esac
done
exec "$@"
EOF

cat > "$MOCKS/timeout" <<'EOF'
#!/usr/bin/env bash
set -u
while (( $# > 0 )); do
    case "$1" in
        -s|-k|--signal|--kill-after) shift 2 ;;
        -*) shift ;;
        *) shift; break ;;
    esac
done
exec "$@"
EOF

for stub in Xvfb websockify openbox xdpyinfo dbus-launch journalctl pct; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$MOCKS/$stub"
done

cat > "$MOCKS/xwininfo" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/no_window" ]]; then
    echo 'xwininfo: Window id: 0x21f (the root window) (has no name)'
    echo '     0x20011f "Openbox": ("" (none))  1x1+-100+-100  +-100+-100'
    exit 0
fi
echo 'xwininfo: Window id: 0x21f (the root window) (has no name)'
echo '     0x400003 "Concat": ("" "concat")  1440x900+0+0  +0+0'
exit 0
EOF

cat > "$MOCKS/ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
ipaddr=$(cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42)
if [[ "${1:-}" == "-4" ]]; then
    echo "2: eth0    inet ${ipaddr}/24 brd 10.120.5.255 scope global eth0"
    exit 0
fi
echo "1: lo: <LOOPBACK,UP,LOWER_UP> inet 127.0.0.1/8"
echo "2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> inet ${ipaddr}/24"
exit 0
EOF

cat > "$MOCKS/hostname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-I" ]]; then
    cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42
else
    echo concat
fi
exit 0
EOF

cat > "$MOCKS/systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:-$(dirname "$HS")}"
echo "systemctl $*" >> "$HS/calls.log"
sub="${1:-}"; shift || true
quiet=0; svc=""
for a in "$@"; do
    case "$a" in
        --quiet|-q) quiet=1 ;;
        --now|--no-pager|-l) ;;
        -*) ;;
        *) [[ -z "$svc" ]] && svc="$a" ;;
    esac
done
svc="${svc%.service}"
start_unit() {
    [[ -n "$svc" ]] || return 0
    if [[ "$svc" == "concat-gui" ]]; then
        if [[ -f "$HS/svc_fail" ]]; then
            echo "mock: systemctl start concat-gui fehlgeschlagen" >&2
            return 1
        fi
        touch "$HS/gui_running"
    fi
    touch "$HS/svc_${svc}.active"
}
stop_unit() {
    [[ -n "$svc" ]] || return 0
    rm -f "$HS/svc_${svc}.active"
    if [[ "$svc" == "concat-gui" ]]; then rm -f "$HS/gui_running"; fi
}
case "$sub" in
    daemon-reload) exit 0 ;;
    enable) echo "$svc" >> "$HS/enabled_units"; exit 0 ;;
    start) start_unit; exit $? ;;
    stop) stop_unit; exit 0 ;;
    restart) stop_unit; start_unit; echo "restart $svc" >> "$HS/restarts.log"; exit $? ;;
    is-active)
        if [[ -f "$HS/svc_${svc}.active" ]]; then
            ((quiet)) || echo "active"; exit 0
        fi
        ((quiet)) || echo "inactive"; exit 3 ;;
    is-enabled) exit 0 ;;
    status) echo "mock: ${svc:-unknown} active (mock)"; exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MOCKS/pgrep" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/pgrep_fail" ]]; then exit 1; fi
# gui_unstable: erster Aufruf (Fenster da) ok, zweiter Aufruf (Stabilitaets-
# pruefung) schlaegt fehl -> Prozess ist nach dem Fensterstart abgestuerzt.
if [[ -f "$HS/gui_unstable" ]]; then
    n=$(cat "$HS/pgrep_count" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$HS/pgrep_count"
    [[ "$n" -ge 2 ]] && exit 1
fi
if [[ -f "$HS/gui_running" ]]; then
    case " $* " in
        *" -a "*) echo "4242 /opt/concat/concat" ;;
    esac
    exit 0
fi
exit 1
EOF

cat > "$MOCKS/ss" <<'EOF'
#!/usr/bin/env bash
echo "State  Recv-Q Send-Q Local Address:Port Peer Address:Port"
exit 0
EOF

chmod +x "$HOSTBIN"/* "$MOCKS"/*

# Mock-Binaries unter den echten Kommandonamen im PATH bereitstellen
ln -sf "$HOSTBIN/mock-curl"  "$HOSTBIN/curl"
ln -sf "$HOSTBIN/mock-pct"   "$HOSTBIN/pct"
ln -sf "$HOSTBIN/mock-qm"    "$HOSTBIN/qm"
ln -sf "$HOSTBIN/mock-pvesh" "$HOSTBIN/pvesh"
ln -sf "$HOSTBIN/mock-pveam" "$HOSTBIN/pveam"
ln -sf "$HOSTBIN/mock-pvesm" "$HOSTBIN/pvesm"
ln -sf "$HOSTBIN/mock-dpkg"  "$HOSTBIN/dpkg"
ln -sf "$HOSTBIN/mock-sleep" "$HOSTBIN/sleep"

# ── Zustand zuruecksetzen ───────────────────────────────────────────────────
write_default_pvesm() {
    cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        22400000        48726168   31.49%
local-lvm     lvmthin     active       165195776        22000000       143195776   13.32%
EOF
}

reset_state() {
    find "$HS" -maxdepth 1 \( -name 'ct_*' -o -name 'svc_*' -o -name '*.log' -o -name 'installed_pkgs' \
        -o -name 'user_concat' -o -name 'gui_running' -o -name 'create_count' -o -name 'ct_ip' \
        -o -name 'enabled_units' -o -name 'restarts.log' -o -name 'destroy.log' \
        -o -name 'api_fail' -o -name 'api_no_digest' -o -name 'download_fail' -o -name 'inner_download_fail' \
        -o -name 'create_fail' -o -name 'set_onboot_fail' -o -name 'svc_fail' -o -name 'pgrep_fail' \
        -o -name 'exec_fail' -o -name 'stop_fail' -o -name 'smoke_fail' -o -name 'mcp_fail' \
        -o -name 'apt_update_fail' -o -name 'novnc_code' -o -name 'latest_tag' -o -name 'nextid' \
        -o -name 'arch' -o -name 'qm_list' -o -name 'ct_list_extra' -o -name 'concat_version' \
        -o -name 'group_concat-render' -o -name 'gid_taken' \
        -o -name 'no_window' -o -name 'gui_unstable' -o -name 'pgrep_count' \) -delete 2>/dev/null || true
    cat > "$HS/pveam_available" <<'EOF'
system          debian-12-standard_12.12-1_amd64.tar.zst
system          debian-13-standard_13.6-1_amd64.tar.zst
system          debian-13-standard_13.6-1_arm64.tar.zst
system          ubuntu-24.04-standard_24.04-2_amd64.tar.zst
EOF
    printf 'sha256:%s\n' "$FIXTURE_SHA" > "$HS/fixture_digest"
    rm -rf "$HS/templates" "$MK/opt/concat" "$MK/var/lib/concat" "$MK/usr/local/bin/concat-mcp" \
        "$MK/usr/bin/concat" "$MK/usr/bin/concat-mcp" \
        "$MK/etc/systemd/system/concat-gui.service" "$MK/root/concat-setup.sh" \
        "$MK/var/log/concat-setup.log" "$MK/tmp/concat.deb" 2>/dev/null || true
    rm -f "$MK/hostdri"/* 2>/dev/null || true
    mkdir -p "$HS/templates" "$MK/etc/systemd/system" "$MK/var/lib" "$MK/usr/local/bin" "$MK/usr/bin" "$MK/hostdri"
    echo "10.120.5.42" > "$HS/ct_ip"
    write_default_pvesm
}

run_install() { # Argumente an den Installer; Ausgabe in $CUR_DIR/out.log, rc in RC
    local out rc
    out=$(env PATH="$HOSTBIN:$PATH" HARNESS_STATE="$HS" \
        CONCAT_DRI_DIR="$MK/hostdri" CONCAT_LOG_FILE="$MK/logs/installer.log" \
        bash "$UNDER_TEST" "$@" 2>&1)
    rc=$?
    printf '%s\n' "$out" > "$CUR_DIR/out.log"
    RC=$rc
}

run_install_bc() { # wie der veroeffentlichte One-Liner: bash -c "$(cat installer)" "$@"
    local code out rc
    code=$(cat "$UNDER_TEST")
    out=$(env PATH="$HOSTBIN:$PATH" HARNESS_STATE="$HS" \
        CONCAT_DRI_DIR="$MK/hostdri" CONCAT_LOG_FILE="$MK/logs/installer.log" \
        bash -c "$code" "$@" 2>&1)
    rc=$?
    printf '%s\n' "$out" > "$CUR_DIR/out.log"
    RC=$rc
}

# ═══════════════════════════════════════════════════════════════════════════
#  Tests
# ═══════════════════════════════════════════════════════════════════════════

# ── 1) CLI-Grundlagen ───────────────────────────────────────────────────────
t "help"
reset_state
run_install --help
assert_exit 0 "$RC"
assert_out "--non-interactive"
assert_out "--vnc-password"
assert_out "--update"
assert_out "--uninstall"
assert_out "--gpu"

t "unbekannte Option"
reset_state
run_install --gibtwirklichnicht
assert_exit 1 "$RC"
assert_out "Unbekannte Option"
assert_out "--gibtwirklichnicht"

t "fehlender Wert"
reset_state
run_install --port
assert_nonzero "$RC"
assert_out "Wert fehlt fuer --port"

t "ungueltiger Port (80)"
reset_state
run_install --non-interactive --port 80
assert_nonzero "$RC"
assert_out "Port muss zwischen 1024 und 65535"

t "ungueltiger Port (5900 reserviert)"
reset_state
run_install --non-interactive --port 5900
assert_nonzero "$RC"
assert_out "5900"

t "ungueltiger Port (Text)"
reset_state
run_install --non-interactive --port abc
assert_nonzero "$RC"
assert_out "Port muss numerisch sein"

t "ungueltige CPU"
reset_state
run_install --non-interactive --cores 0
assert_nonzero "$RC"
assert_out "CPU-Kerne"

t "ungueltiger RAM"
reset_state
run_install --non-interactive --memory 128
assert_nonzero "$RC"
assert_out "RAM muss"

t "ungueltige Disk"
reset_state
run_install --non-interactive --rootfs 1
assert_nonzero "$RC"
assert_out "Disk muss"

t "ungueltiger Hostname"
reset_state
run_install --non-interactive --hostname "Bad_Host"
assert_nonzero "$RC"
assert_out "Hostname"

t "ungueltige VNC-Passwortlaenge (kurz)"
reset_state
run_install --non-interactive --vnc-password abc
assert_nonzero "$RC"
assert_out "6-8 Zeichen"

t "ungueltige VNC-Passwortlaenge (lang)"
reset_state
run_install --non-interactive --vnc-password "VielZuLangesPasswort"
assert_nonzero "$RC"
assert_out "6-8 Zeichen"

t "ungueltiges VNC-Passwort (Leerzeichen)"
reset_state
run_install --non-interactive --vnc-password "abc defg"
assert_nonzero "$RC"
assert_out "keine Leerzeichen"

t "ungueltiger Screen"
reset_state
run_install --non-interactive --screen "gross"
assert_nonzero "$RC"
assert_out "Screen muss"

t "ungueltige Version"
reset_state
run_install --non-interactive --version "nope/../x"
assert_nonzero "$RC"
assert_out "Ungueltige Version"

t "ungueltige statische IP"
reset_state
run_install --non-interactive --ip "10.0.0.5"
assert_nonzero "$RC"
assert_out "Statische IP muss CIDR sein"

t "ungueltiger GPU-Modus"
reset_state
run_install --non-interactive --gpu immer
assert_nonzero "$RC"
assert_out "GPU-Modus muss"

# ── 2) Erfolgreicher Installationslauf (healthy thin) ──────────────────────
t "install (healthy thin, non-interactive)"
reset_state
run_install --non-interactive --id 240
assert_exit 0 "$RC"
assert_out "Storage automatisch gewaehlt: local-lvm (Thin-Pool"
assert_out "Template: local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_out "Container 240 erstellt und gestartet (onboot=1)"
assert_out "Service concat-gui laeuft"
assert_out "noVNC antwortet: http://10.120.5.42:8093/vnc.html (HTTP 200)"
assert_out "noVNC-App-Assets erreichbar (/app/ui.js HTTP 200)"
assert_out "Concat-GUI laeuft als Benutzer concat, Fenster auf Xvfb :99 sichtbar und stabil"
assert_out "Headless-MCP-Server antwortet (concat-mcp -> JSON-RPC initialize)"
assert_out "Version: concat 0.2.15"
assert_out "GUI-Smoke-Test: concat --smoke zeichnet unter Xvfb einen Frame (Exit 0)"
assert_out "Concat ist bereit!"
assert_out "http://10.120.5.42:8093/vnc.html"
assert_out "ssh -T root@10.120.5.42 concat-mcp"
assert_out "raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh"
assert_out "/var/lib/concat"
assert_out "GPU           : keine (/dev/dri nicht durchgereicht - Software-Rendering)"
# Summaries enthalten die echte RAW_URL (nie $0)
assert_out "-- --update"
assert_out "-- --status"
assert_out "-- --uninstall --yes"
# pct create Argumente
create_log="$HS/ct_240.create"
assert_fcontains "$create_log" "--hostname concat"
assert_fcontains "$create_log" "--cores 4"
assert_fcontains "$create_log" "--memory 4096"
assert_fcontains "$create_log" "--swap 4096"
assert_fcontains "$create_log" "--rootfs local-lvm:8"
assert_fcontains "$create_log" "--unprivileged 1"
assert_fcontains "$create_log" "--features nesting=1,keyctl=1"
assert_fcontains "$create_log" "--onboot 1"
assert_fcontains "$create_log" "--start 1"
assert_fcontains "$create_log" "--net0 name=eth0,bridge=vmbr0,ip=dhcp"
assert_fcontains "$create_log" "--description Concat - https://github.com/jub0t/Concat"
assert_fcontains "$create_log" "--password "
assert_fcontains "$create_log" "TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
if /bin/grep -qx 'DEV0=' "$create_log"; then pass "kein --dev0 ohne Render-Node"; else fail "DEV0 unerwartet gesetzt: $(/bin/grep '^DEV0=' "$create_log")"; fi
[[ "$(cat "$HS/ct_240.onboot")" == "1" ]] && pass "onboot-State = 1" || fail "onboot-State = $(cat "$HS/ct_240.onboot" 2>/dev/null)"
# Kein arm64-Template, kein Debian-12
if /bin/grep -q "arm64" "$HS/calls.log"; then fail "arm64-Template angefasst"; else pass "kein arm64-Template"; fi
if /bin/grep -q "debian-12-standard" "$HS/calls.log"; then fail "Debian-12-Template angefasst"; else pass "kein Debian-12-Template"; fi
# VNC-Passwort in Summary (generiert, 8 Zeichen) + nicht im Logfile
vnc_pw=$(/bin/grep -oE 'VNC-Passwort  : [^ ]+' "$CUR_DIR/out.log" | head -n1 | awk '{print $3}')
assert_nonempty_var "VNC-Passwort (Summary)" "$vnc_pw"
[[ ${#vnc_pw} -eq 8 ]] && pass "VNC-Passwort 8 Zeichen (RFB)" || fail "VNC-Passwort Laenge ${#vnc_pw}: ${vnc_pw}"
root_pw=$(/bin/grep -oE 'Root-PW       : [^ ]+' "$CUR_DIR/out.log" | head -n1 | awk '{print $3}')
assert_nonempty_var "Root-PW (Summary)" "$root_pw"
assert_no_fcontains "$MK/logs/installer.log" "$vnc_pw"
assert_no_fcontains "$MK/logs/installer.log" "$root_pw"

# ── 3) Inner-Setup: Dateien, Rechte, Inhalte ───────────────────────────────
t "inner setup files"
assert_file "$MK/opt/concat/concat"
assert_perm "$MK/opt/concat/concat" "755"
assert_file "$MK/opt/concat/VERSION"
assert_fcontains "$MK/opt/concat/VERSION" "concat 0.2.15"
assert_file "$MK/usr/bin/concat"
assert_perm "$MK/usr/bin/concat" "755"
assert_file "$MK/usr/local/bin/concat-mcp"
assert_perm "$MK/usr/local/bin/concat-mcp" "755"
assert_fcontains "$MK/usr/local/bin/concat-mcp" "REAL=$MK/usr/bin/concat"
assert_fcontains "$MK/usr/local/bin/concat-mcp" "runuser -u \"\$APP_USER\""
assert_fcontains "$MK/usr/local/bin/concat-mcp" "--mcp headless"
assert_fcontains "$MK/usr/local/bin/concat-mcp" "CONCAT_MCP_ROOTS"
assert_fcontains "$MK/usr/local/bin/concat-mcp" "XDG_CONFIG_HOME"
if [[ -L "$MK/usr/bin/concat-mcp" ]]; then pass "/usr/bin/concat-mcp ist Symlink (pct-exec-PATH)"; else fail "/usr/bin/concat-mcp Symlink fehlt"; fi
assert_file "$MK/opt/concat/bin/concat-gui.sh"
assert_perm "$MK/opt/concat/bin/concat-gui.sh" "755"
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" 'Xvfb :99 -screen 0 "${GUI_SCREEN}x24" -ac +extension GLX +render -noreset'
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" "openbox"
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" "x11vnc -display :99 -forever -shared -localhost -rfbauth $MK/var/lib/concat/.vncpass"
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" 'websockify --web="$NOVNC_DIR" "$GUI_PORT" 127.0.0.1:5900 &'
assert_no_fcontains "$MK/opt/concat/bin/concat-gui.sh" 'exec websockify'
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" "export XDG_RUNTIME_DIR=$MK/var/lib/concat/.run"
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" 'GUI_FLAGS=(--software)'
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" "$MK/usr/bin/concat \"\${GUI_FLAGS[@]}\""
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" 'Neustart in 5 s'
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" 'trap cleanup EXIT'
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" "trap 'cleanup; exit 0' INT TERM"
assert_fcontains "$MK/opt/concat/bin/concat-gui.sh" "export LANG=C.UTF-8"
assert_file "$MK/var/lib/concat/.vncpass"
assert_perm "$MK/var/lib/concat/.vncpass" "600"
assert_fcontains "$MK/var/lib/concat/.vncpass" "RFB:"
assert_file "$MK/var/lib/concat/.installer.conf"
assert_perm "$MK/var/lib/concat/.installer.conf" "600"
assert_fcontains "$MK/var/lib/concat/.installer.conf" "PORT=8093"
assert_fcontains "$MK/var/lib/concat/.installer.conf" "SCREEN=1440x900"
assert_perm "$MK/var/lib/concat" "700"
assert_perm "$MK/var/lib/concat/projects" "700"
assert_perm "$MK/var/lib/concat/media" "700"
assert_file "$MK/etc/systemd/system/concat-gui.service"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "User=concat"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Group=concat"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Environment=NOVNC_DIR=$MK/usr/share/novnc"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Environment=GUI_PORT=8093"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Environment=GUI_SCREEN=1440x900"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "ExecStart=$MK/opt/concat/bin/concat-gui.sh"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Restart=always"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "RestartSec=5"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "After=network-online.target"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Wants=network-online.target"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "WantedBy=multi-user.target"
assert_file "$MK/var/log/concat-setup.log"
assert_fcontains "$MK/var/log/concat-setup.log" "SHA256 OK"
assert_fcontains "$MK/var/log/concat-setup.log" "Setup abgeschlossen"
assert_fcontains "$MK/var/log/concat-setup.log" "noVNC antwortet auf Port 8093"
if /bin/grep -qx "concat" "$HS/installed_pkgs" && /bin/grep -qx "libgtk-3-0t64" "$HS/installed_pkgs" \
    && /bin/grep -qx "xvfb" "$HS/installed_pkgs" && /bin/grep -qx "x11vnc" "$HS/installed_pkgs" \
    && /bin/grep -qx "novnc" "$HS/installed_pkgs" && /bin/grep -qx "websockify" "$HS/installed_pkgs" \
    && /bin/grep -qx "openbox" "$HS/installed_pkgs" && /bin/grep -qx "dbus-x11" "$HS/installed_pkgs" \
    && /bin/grep -qx "procps" "$HS/installed_pkgs" && /bin/grep -qx "python3" "$HS/installed_pkgs" \
    && /bin/grep -qx "mesa-vulkan-drivers" "$HS/installed_pkgs" && /bin/grep -qx "libgl1-mesa-dri" "$HS/installed_pkgs" \
    && /bin/grep -qx "xauth" "$HS/installed_pkgs" && /bin/grep -qx "fonts-dejavu-core" "$HS/installed_pkgs"; then
    pass "apt-Pakete (concat libgtk-3-0t64 xvfb x11vnc novnc websockify openbox dbus-x11 procps python3 mesa xauth fonts)"
else
    fail "apt-Pakete unvollstaendig: $(tr '\n' ' ' < "$HS/installed_pkgs" 2>/dev/null)"
fi
assert_calls 1 "useradd --system --create-home --home-dir $MK/var/lib/concat"
assert_calls 1 "usermod -aG video concat"
assert_calls 1 "usermod -aG render concat"
assert_calls 1 "systemctl daemon-reload"
assert_calls 1 "systemctl enable concat-gui"
assert_calls 1 "systemctl restart concat-gui"
assert_calls 1 "x11vnc -storepasswd"
assert_calls 1 "pct exec 240 -- timeout 240 runuser -u concat"
assert_calls 1 "CONCAT_GPU=software xvfb-run"
assert_calls 1 "DISPLAY=:99 xwininfo -root -tree"
assert_calls 1 "concat-mcp"
assert_no_file "$MK/tmp/concat.deb"
# Keine Passwoerter in den pct-exec-Kommandozeilen? (VNC_PASSWORD geht als env-Alias mit, aber
# der Wrapper selbst enthaelt kein Passwort; das Logfile ist bereits oben geprueft.)

# MCP-Wrapper funktional (Mock-Root): initialize -> JSON mit serverInfo
mcp_out=$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
    | env PATH="$MOCKS:$MK/usr/local/bin:$MK/usr/bin:$PATH" HARNESS_STATE="$HS" MKROOT="$MK" HOME=/root \
        "$MK/usr/local/bin/concat-mcp" 2>/dev/null || true)
if [[ "$mcp_out" == *'"serverInfo"'* && "$mcp_out" == *'"concat"'* ]]; then
    pass "MCP-Wrapper: initialize liefert serverInfo"
else
    fail "MCP-Wrapper-Ausgabe: ${mcp_out:0:120}"
fi

# GUI-Skript Syntaxcheck
bash -n "$MK/opt/concat/bin/concat-gui.sh" && pass "GUI-Skript bash -n OK" || fail "GUI-Skript Syntaxfehler"

# ── 4) Storage-Szenarien ────────────────────────────────────────────────────
t "storage fallback auf dir (thin zu voll)"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        60000000        11126168   84.36%
local-lvm     lvmthin     active       165195776       152000000        13195776   92.02%
EOF
run_install --non-interactive --id 241
assert_exit 0 "$RC"
assert_out "Storage automatisch gewaehlt: local (10.6 GB frei)"
assert_fcontains "$HS/ct_241.create" "--rootfs local:8"

t "storage alles voll -> Abbruch vor pct create"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        68000000         3126168   95.60%
local-lvm     lvmthin     active       165195776       152000000        13195776   92.02%
EOF
run_install --non-interactive --id 242
assert_exit 1 "$RC"
assert_out "Kein Storage hat genug freien Platz"
assert_no_file "$HS/ct_242.create"

t "storage explizit vorgegeben"
reset_state
run_install --non-interactive --id 243 --storage local-lvm
assert_exit 0 "$RC"
assert_out "Storage 'local-lvm' explizit vorgegeben"
assert_fcontains "$HS/ct_243.create" "--rootfs local-lvm:8"

t "storage explizit unbekannt"
reset_state
run_install --non-interactive --id 243 --storage gibtEsNicht
assert_nonzero "$RC"
assert_out "existiert nicht"

t "storage inaktiv wird uebersprungen"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     inactive      71126168        22400000        48726168   31.49%
local-lvm     lvmthin     active       165195776        22000000       143195776   13.32%
EOF
run_install --non-interactive --id 244
assert_exit 0 "$RC"
assert_out "Storage automatisch gewaehlt: local-lvm"
assert_fcontains "$HS/ct_244.create" "--rootfs local-lvm:8"

t "storage PVE-9 KiB-Format"
reset_state
run_install --non-interactive --id 245
assert_exit 0 "$RC"
assert_out "local-lvm (Thin-Pool, 136.6 GB frei)"

t "storage Bytes-Format (aeltere PVE)"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total     Used     Available     %
local             dir     active  72882350000  22000000000  50882350000  30.18%
local-lvm     lvmthin     active 170000000000  22000000000 148000000000  12.94%
EOF
run_install --non-interactive --id 246
assert_exit 0 "$RC"
assert_out "Storage automatisch gewaehlt: local-lvm (Thin-Pool, 137.8 GB frei)"

t "storage Reserve-Regel: thin fast voll, dir knapp genug"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        61300000         9826168   86.19%
local-lvm     lvmthin     active       165195776       150000000        15195776   90.80%
EOF
run_install --non-interactive --id 247
assert_exit 0 "$RC"
assert_out "Storage automatisch gewaehlt: local (9.4 GB frei)"

# ── 5) Template-Szenarien ───────────────────────────────────────────────────
t "template arch-filter (arm64-Host -> aarch64-Asset + arm64-Template)"
reset_state
echo arm64 > "$HS/arch"
run_install --non-interactive --id 248
assert_exit 0 "$RC"
assert_out "Version: v0.2.15 (Concat-0.2.15-linux-aarch64.deb"
assert_fcontains "$HS/ct_248.create" "TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst"
assert_calls 1 "releases/download/v0.2.15/Concat-0.2.15-linux-aarch64.deb"
if /bin/grep -q "debian-13-standard_13.6-1_amd64" "$HS/calls.log"; then fail "amd64-Template auf arm64-Host angefasst"; else pass "kein amd64-Template auf arm64-Host"; fi

t "template arch-filter (riscv64-Host -> Abbruch)"
reset_state
echo riscv64 > "$HS/arch"
run_install --non-interactive --id 2481
assert_exit 1 "$RC"
assert_out "Nicht unterstuetzte Host-Architektur"
assert_no_file "$HS/ct_2481.create"

t "template download fehlgeschlagen"
reset_state
touch "$HS/download_fail"
run_install --non-interactive --id 249
assert_exit 1 "$RC"
assert_out "wurde nicht in 'local' gefunden"
assert_no_file "$HS/ct_249.create"

# ── 6) ID-Kollisionen, One-Liner-Formen, Optionen ──────────────────────────
t "ID-Kollision mit VM"
reset_state
cat > "$HS/qm_list" <<'EOF'
       150 VerkaufBareInstanz   stopped    4096              32.00 0
EOF
echo 150 > "$HS/nextid"
run_install --non-interactive
assert_exit 0 "$RC"
if [[ -f "$HS/ct_151.create" ]]; then pass "ID 150 (VM) uebersprungen -> 151"; else fail "kein ct_151.create (150 belegt durch VM)"; fi

t "ID-Kollision mit fremdem CT (anderer Hostname) -> Abbruch"
reset_state
echo "running" > "$HS/ct_150.status"
echo "rybbit" > "$HS/ct_150.hostname"
echo 150 > "$HS/nextid"
run_install --non-interactive --id 150
assert_exit 1 "$RC"
assert_out "ist bereits belegt"
assert_no_calls "pct create 150"

t "one-liner mit --"
reset_state
run_install_bc -- --non-interactive --id 250
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_250.create" "--hostname concat"

t "one-liner ohne Trenner (0-Wert=--non-interactive)"
reset_state
run_install_bc --non-interactive --id 251
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_251.create" "--hostname concat"

t "one-liner 0-Wert-Fallback (--id als 0-Wert)"
reset_state
run_install_bc --id 252 --non-interactive
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_252.create" "--hostname concat"

t "one-liner mit ueberzaehligem Anfuehrungszeichen"
reset_state
run_install_bc -- --non-interactive --id 253 '"'
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_253.create" "--hostname concat"

t "Optionen mit = (--port=9090 --id=254)"
reset_state
run_install --non-interactive --id=254 --port=9090
assert_exit 0 "$RC"
assert_out "http://10.120.5.42:9090/vnc.html"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Environment=GUI_PORT=9090"
assert_fcontains "$MK/var/log/concat-setup.log" "noVNC antwortet auf Port 9090"
assert_fcontains "$MK/var/lib/concat/.installer.conf" "PORT=9090"

t "Custom-Optionen: hostname/cores/memory/rootfs/ip/gateway/screen/port/vnc"
reset_state
run_install --non-interactive --id 255 --hostname editor --cores 6 --memory 8192 --rootfs 12 \
    --ip 10.20.30.40/24 --gateway 10.20.30.1 --screen 1600x1000 --port 9091 --vnc-password "Ab12Cd34"
assert_exit 0 "$RC"
c="$HS/ct_255.create"
assert_fcontains "$c" "--hostname editor"
assert_fcontains "$c" "--cores 6"
assert_fcontains "$c" "--memory 8192"
assert_fcontains "$c" "--swap 8192"
assert_fcontains "$c" "--rootfs local-lvm:12"
assert_fcontains "$c" "--net0 name=eth0,bridge=vmbr0,ip=10.20.30.40/24,gw=10.20.30.1"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Environment=GUI_PORT=9091"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Environment=GUI_SCREEN=1600x1000"
assert_fcontains "$MK/var/log/concat-setup.log" "noVNC antwortet auf Port 9091"
assert_out "VNC-Passwort  : Ab12Cd34"
assert_fcontains "$MK/var/lib/concat/.vncpass" "RFB:Ab12Cd34"
assert_fcontains "$MK/var/lib/concat/.installer.conf" "SCREEN=1600x1000"
assert_out "http://10.20.30.40:9091/vnc.html"
assert_out "6 vCPU, 8192 MB RAM, 12G Disk"

t "Env-Variablen (CTID CPU RAM DISK PORT VNC_PASSWORD)"
reset_state
out=$(env PATH="$HOSTBIN:$PATH" HARNESS_STATE="$HS" CONCAT_DRI_DIR="$MK/hostdri" \
    CONCAT_LOG_FILE="$MK/logs/installer.log" \
    CTID=256 CPU=2 RAM=6144 DISK=10 PORT=9092 VNC_PASSWORD="EnvPass1" \
    bash "$UNDER_TEST" --non-interactive 2>&1)
RC=$?
printf '%s\n' "$out" > "$CUR_DIR/out.log"
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_256.create" "--memory 6144"
assert_fcontains "$HS/ct_256.create" "--rootfs local-lvm:10"
assert_out "http://10.120.5.42:9092/vnc.html"
assert_out "VNC-Passwort  : EnvPass1"

t "GPU-Passthrough auto (Render-Node auf dem Host)"
reset_state
touch "$MK/hostdri/renderD128"
gpu_gid=$(stat -c '%g' "$MK/hostdri/renderD128")
run_install --non-interactive --id 257
assert_exit 0 "$RC"
assert_out "GPU-Geraet auf dem Host gefunden: $MK/hostdri/renderD128 (Host-GID ${gpu_gid}) - wird in den CT durchgereicht (CT-Gruppe concat-render, GID 38999)"
assert_fcontains "$HS/ct_257.create" "DEV0=path=$MK/hostdri/renderD128,gid=38999"
assert_fcontains "$MK/var/log/concat-setup.log" "GPU-Gruppe concat-render (GID 38999) fuer concat."
assert_calls 1 "groupadd -g 38999 concat-render"
assert_calls 1 "usermod -aG concat-render concat"
assert_no_fcontains "$HS/calls.log" "usermod -aG postdrop concat"
assert_out "GPU           : $MK/hostdri/renderD128"

t "GPU-Passthrough GID-Kollision (fremde Gruppe mit GID 38999)"
reset_state
touch "$MK/hostdri/renderD128" "$HS/gid_taken"
run_install --non-interactive --id 259
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_259.create" "DEV0=path=$MK/hostdri/renderD128,gid=38999"
assert_out "GID 38999 ist im CT bereits an eine andere Gruppe vergeben - concat-render kann nicht angelegt werden."
assert_no_fcontains "$HS/calls.log" "groupadd -g 38999 concat-render"
assert_no_fcontains "$HS/calls.log" "usermod -aG concat-render concat"
assert_no_fcontains "$HS/calls.log" "usermod -aG belegt concat"

t "GPU-Passthrough none"
reset_state
touch "$MK/hostdri/renderD128"
run_install --non-interactive --id 258 --gpu none
assert_exit 0 "$RC"
assert_out "GPU-Passthrough deaktiviert (GPU_MODE=none)."
if /bin/grep -qx 'DEV0=' "$HS/ct_258.create"; then pass "kein --dev0 bei --gpu none"; else fail "DEV0 trotz --gpu none: $(/bin/grep '^DEV0=' "$HS/ct_258.create")"; fi
assert_out "keine (/dev/dri nicht durchgereicht - Software-Rendering)"
assert_out "GPU-Passthrough deaktiviert"

# ── 7) Version / Checksumme ─────────────────────────────────────────────────
t "latest mit API-digest"
reset_state
echo v0.9.9 > "$HS/latest_tag"
run_install --non-interactive --id 260
assert_exit 0 "$RC"
assert_out "Version: v0.9.9"
assert_out "Version: v0.9.9 (Concat-0.9.9-linux-x86_64.deb"
assert_calls 1 "releases/download/v0.9.9/Concat-0.9.9-linux-x86_64.deb"
assert_fcontains "$MK/opt/concat/VERSION" "concat 0.9.9"

t "Version pinnen (--version 0.3.0)"
reset_state
run_install --non-interactive --id 261 --version 0.3.0
assert_exit 0 "$RC"
assert_out "Version: v0.3.0"
assert_out "Version: v0.3.0 (Concat-0.3.0-linux-x86_64.deb"
assert_calls 1 "releases/download/v0.3.0/Concat-0.3.0-linux-x86_64.deb"
assert_calls 1 "releases/tags/v0.3.0"

t "SHA256-Mismatch bricht ab, nichts installiert"
reset_state
echo "sha256:0000000000000000000000000000000000000000000000000000000000000000" > "$HS/fixture_digest"
run_install --non-interactive --id 262
assert_exit 1 "$RC"
assert_out "SHA256-Pruefsumme stimmt nicht"
assert_out "Phase: App-Installation"
assert_no_file "$MK/opt/concat/concat"
assert_no_file "$HS/svc_concat-gui.active"

t "API nicht erreichbar -> Fallback v0.2.15 + gepinnter SHA (Mismatch mit Fixture)"
reset_state
touch "$HS/api_fail"
run_install --non-interactive --id 263
assert_exit 1 "$RC"
assert_out "Fallback v0.2.15"
assert_out "SHA256-Pruefsumme stimmt nicht"
assert_no_file "$MK/opt/concat/concat"

t "API ohne digest, latest v0.2.15 -> gepinnter SHA"
reset_state
touch "$HS/api_no_digest"
echo v0.2.15 > "$HS/latest_tag"
run_install --non-interactive --id 264
assert_exit 1 "$RC"
assert_out "Version: v0.2.15 (Concat-0.2.15-linux-x86_64.deb"
assert_out "SHA256-Pruefsumme stimmt nicht"

t "gepinnte unbekannte Version ohne API -> Abbruch ohne Download"
reset_state
touch "$HS/api_fail"
run_install --non-interactive --id 265 --version 1.2.3
assert_exit 1 "$RC"
assert_out "Keine gueltige SHA256-Pruefsumme"
assert_no_calls "https://github.com/jub0t/Concat/releases/download/v1.2.3"

t "Download fehlgeschlagen"
reset_state
touch "$HS/inner_download_fail"
run_install --non-interactive --id 266
assert_nonzero "$RC"
assert_out "Setup-Fehler"
assert_no_file "$MK/opt/concat/concat"

# ── 8) Fehlerketten / Verifikationsfehler ───────────────────────────────────
t "pct create schlaegt fehl -> ERR-Trap mit Phase"
reset_state
touch "$HS/create_fail"
run_install --non-interactive --id 270
assert_nonzero "$RC"
assert_out "Installationsfehler"
assert_out "Exit-Code"
assert_out "Phase: Container-Erstellung"

t "onboot wird nicht gesetzt -> Abbruch"
reset_state
touch "$HS/set_onboot_fail"
run_install --non-interactive --id 271
assert_exit 1 "$RC"
assert_out "onboot konnte nicht auf 1 gesetzt werden"

t "noVNC nicht erreichbar -> Diagnose"
reset_state
echo 000 > "$HS/novnc_code"
run_install --non-interactive --id 272
assert_exit 1 "$RC"
assert_out "Diagnose"
assert_out "Installation unvollstaendig"
assert_out "noVNC antwortet nicht auf Port 8093 (letzter HTTP-Code: 000)"

t "HTTP-Code 503 -> Verifikation scheitert"
reset_state
echo 503 > "$HS/novnc_code"
run_install --non-interactive --id 273
assert_exit 1 "$RC"
assert_out "noVNC antwortet nicht auf Port 8093 (letzter HTTP-Code: 503)"

t "GUI-Prozess fehlt -> Verifikation scheitert"
reset_state
touch "$HS/pgrep_fail"
run_install --non-interactive --id 274
assert_exit 1 "$RC"
assert_out "Concat-GUI-Prozess oder Fenster auf Xvfb :99 fehlt"

t "GUI-Fenster fehlt auf Xvfb -> Verifikation scheitert"
reset_state
touch "$HS/no_window"
run_install --non-interactive --id 2743
assert_exit 1 "$RC"
assert_out "Concat-GUI-Prozess oder Fenster auf Xvfb :99 fehlt"

t "GUI-Prozess stuerzt nach Fensterstart ab -> Verifikation scheitert"
reset_state
touch "$HS/gui_unstable"
run_install --non-interactive --id 2744
assert_exit 1 "$RC"
assert_out "Concat-GUI-Prozess nach dem Fensterstart wieder beendet (Absturz)"

t "MCP-Server antwortet nicht -> Verifikation scheitert"
reset_state
touch "$HS/mcp_fail"
run_install --non-interactive --id 2741
assert_exit 1 "$RC"
assert_out "Headless-MCP-Server (concat-mcp) antwortet nicht"

t "GUI-Smoke-Test fehlgeschlagen -> Verifikation scheitert"
reset_state
touch "$HS/smoke_fail"
run_install --non-interactive --id 2742
assert_exit 1 "$RC"
assert_out "GUI-Smoke-Test (concat --smoke unter Xvfb) fehlgeschlagen"

t "apt update fehlgeschlagen -> Fehlerkette"
reset_state
touch "$HS/apt_update_fail"
run_install --non-interactive --id 275
assert_nonzero "$RC"
assert_out "apt-Versuch 1 fehlgeschlagen"
assert_out "apt-Versuch 5 fehlgeschlagen"
assert_out "Setup-Fehler"

# ── 9) Update ───────────────────────────────────────────────────────────────
t "update auf bestehendem CT (Daten + VNC-Passwort bleiben)"
reset_state
run_install --non-interactive --id 280 --vnc-password "OldPass1"
assert_exit 0 "$RC"
pass_before=$(cat "$MK/var/lib/concat/.vncpass")
mkdir -p "$MK/var/lib/concat/projects/demo" "$MK/var/lib/concat/media"
printf '{"sentinel":true}\n' > "$MK/var/lib/concat/projects/demo/project.json"
printf 'clip' > "$MK/var/lib/concat/media/clip.bin"
echo v0.4.0 > "$HS/latest_tag"
run_install --update
assert_exit 0 "$RC"
assert_out "Container 280 (concat) automatisch gefunden"
assert_out "Version: v0.4.0"
assert_out "Update auf v0.4.0 abgeschlossen"
assert_fcontains "$MK/var/lib/concat/projects/demo/project.json" "sentinel"
assert_file "$MK/var/lib/concat/media/clip.bin"
assert_fcontains "$MK/opt/concat/VERSION" "concat 0.4.0"
[[ "$(cat "$MK/var/lib/concat/.vncpass")" == "$pass_before" ]] && pass "VNC-Passwort unveraendert" || fail "VNC-Passwort geaendert"
assert_out "VNC-Passwort  : (unveraendert"

t "update behaelt eigenen Port/Screen (--port 9090, --screen 1600x1000)"
reset_state
run_install --non-interactive --id 281 --port 9090 --screen 1600x1000 --vnc-password "FirstPw1"
assert_exit 0 "$RC"
run_install --update
assert_exit 0 "$RC"
assert_out "Container 281 (concat) automatisch gefunden"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Environment=GUI_PORT=9090"
assert_fcontains "$MK/etc/systemd/system/concat-gui.service" "Environment=GUI_SCREEN=1600x1000"
assert_fcontains "$MK/var/log/concat-setup.log" "noVNC antwortet auf Port 9090"
assert_out "http://10.120.5.42:9090/vnc.html"
assert_fcontains "$MK/var/lib/concat/.installer.conf" "PORT=9090"

t "update mit neuem VNC-Passwort (--vnc-password)"
reset_state
run_install --non-interactive --id 282 --vnc-password "FirstPw1"
assert_exit 0 "$RC"
run_install --update --id 282 --vnc-password "NewPw234"
assert_exit 0 "$RC"
assert_fcontains "$MK/var/lib/concat/.vncpass" "RFB:NewPw234"
assert_out "VNC-Passwort  : NewPw234"

t "update startet gestoppten CT"
reset_state
run_install --non-interactive --id 283
assert_exit 0 "$RC"
echo stopped > "$HS/ct_283.status"
run_install --update --id 283
assert_exit 0 "$RC"
assert_out "war gestoppt"
[[ "$(cat "$HS/ct_283.status")" == "running" ]] && pass "CT nach Update running" || fail "CT status $(cat "$HS/ct_283.status")"

t "update auf nicht existierendem CT"
reset_state
run_install --update --id 284
assert_exit 1 "$RC"
assert_out "existiert nicht"

t "existierender eigener CT + Install-Aufruf -> Update (non-interactive)"
reset_state
run_install --non-interactive --id 286
assert_exit 0 "$RC"
rm -f "$HS/create_count"
run_install --non-interactive
assert_exit 0 "$RC"
assert_out "existiert bereits"
[[ ! -f "$HS/create_count" ]] && pass "kein zweites pct create" || fail "pct create erneut aufgerufen: $(cat "$HS/create_count")"

# ── 10) Status ──────────────────────────────────────────────────────────────
t "status (laufend)"
reset_state
run_install --non-interactive --id 290
assert_exit 0 "$RC"
run_install --status --id 290
assert_exit 0 "$RC"
assert_out "Zustand   : running"
assert_out "Service   : active (concat-gui)"
assert_out "HTTP 200 -> http://10.120.5.42:8093/vnc.html"
assert_out "GUI       : laeuft - MCP-Wrapper: vorhanden"
assert_out "Version   : concat 0.2.15"

t "status mit eigenem Port (--port 9090)"
reset_state
run_install --non-interactive --id 291 --port 9090
assert_exit 0 "$RC"
run_install --status --id 291
assert_exit 0 "$RC"
assert_out "HTTP 200 -> http://10.120.5.42:9090/vnc.html"

t "status findet CT ueber Hostname"
reset_state
run_install --non-interactive --id 292
assert_exit 0 "$RC"
run_install --status
assert_exit 0 "$RC"
assert_out "Container 292 (concat) automatisch gefunden"

t "status ohne CT -> Fehler"
reset_state
run_install --status --non-interactive
assert_exit 1 "$RC"
assert_out "Kein Container 'concat' gefunden"

t "status Service inaktiv -> exit 1"
reset_state
run_install --non-interactive --id 293
assert_exit 0 "$RC"
rm -f "$HS/svc_concat-gui.active"
run_install --status --id 293
assert_exit 1 "$RC"
assert_out "Service   : inactive"

t "status gestoppter CT -> exit 1"
reset_state
run_install --non-interactive --id 294
assert_exit 0 "$RC"
echo stopped > "$HS/ct_294.status"
run_install --status --id 294
assert_exit 1 "$RC"
assert_out "Zustand   : stopped"

# ── 11) Uninstall ───────────────────────────────────────────────────────────
t "uninstall non-interactive ohne --yes -> Abbruch"
reset_state
run_install --non-interactive --id 300
assert_exit 0 "$RC"
run_install --uninstall --non-interactive --id 300
assert_exit 1 "$RC"
assert_out "benoetigt --yes"
assert_file "$HS/ct_300.status"

t "uninstall mit --yes"
reset_state
run_install --non-interactive --id 301
assert_exit 0 "$RC"
run_install --uninstall --yes --id 301
assert_exit 0 "$RC"
assert_out "Container 301 (Concat) entfernt"
assert_no_file "$HS/ct_301.status"
assert_fcontains "$HS/destroy.log" "destroy 301 --purge"

t "uninstall: CT laesst sich nicht stoppen -> Fehler statt destroy"
reset_state
run_install --non-interactive --id 305
assert_exit 0 "$RC"
touch "$HS/stop_fail"
run_install --uninstall --yes --id 305
assert_exit 1 "$RC"
assert_out "liess sich nicht stoppen"
assert_no_file "$HS/destroy.log"

t "uninstall findet CT ueber Hostname"
reset_state
run_install --non-interactive --id 302
assert_exit 0 "$RC"
run_install --uninstall --yes
assert_exit 0 "$RC"
assert_no_file "$HS/ct_302.status"

t "uninstall auf nicht existierendem CT"
reset_state
run_install --uninstall --yes --id 303
assert_exit 1 "$RC"
assert_out "existiert nicht"

# ── 12) Debug / Logging ─────────────────────────────────────────────────────
t "debug-Trace"
reset_state
run_install --non-interactive --id 310 --debug
assert_exit 0 "$RC"
assert_out_re '\+ (curl|pct|pvesm|pveam)'

t "Logdatei wird geschrieben (ohne Passwoerter)"
reset_state
rm -f "$MK/logs/installer.log"
run_install --non-interactive --id 311
assert_exit 0 "$RC"
assert_file "$MK/logs/installer.log"
vnc_pw=$(/bin/grep -oE 'VNC-Passwort  : [^ ]+' "$CUR_DIR/out.log" | head -n1 | awk '{print $3}')
assert_nonempty_var "VNC-Passwort (Summary)" "$vnc_pw"
assert_no_fcontains "$MK/logs/installer.log" "$vnc_pw"

# ── 13) Interaktive Prompts (per stdin) ─────────────────────────────────────
t "interaktiv: Defaults + VNC-Passwort"
reset_state
input=$(printf '\n\n\n\n\n\n\n\n\nVncPass1\nVncPass1\n\n')
out=$(printf '%s\n' "$input" | env PATH="$HOSTBIN:$PATH" HARNESS_STATE="$HS" CONCAT_DRI_DIR="$MK/hostdri" \
    CONCAT_LOG_FILE="$MK/logs/installer.log" bash "$UNDER_TEST" 2>&1)
RC=$?
printf '%s\n' "$out" > "$CUR_DIR/out.log"
assert_exit 0 "$RC"
assert_out "VNC-Passwort  : VncPass1"
assert_fcontains "$MK/var/lib/concat/.vncpass" "RFB:VncPass1"
assert_out "Container 150 erstellt und gestartet"

# ── 14) Zusammenfassung / RAW_URL ───────────────────────────────────────────
t "summary nutzt RAW_URL statt 0-Wert"
reset_state
run_install --non-interactive --id 330
assert_exit 0 "$RC"
if /bin/grep -q '\$0' "$CUR_DIR/out.log"; then fail "Summary enthaelt \$0"; else pass "Summary ohne \$0"; fi
assert_out "wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Concat-Proxmox/main/install/concat.sh"

# ── 15) Strikter Aufrufer-umask (z. B. umask 077 im Wrapper) ────────────────
# pct create entpackt das Template mit dem umask des Aufrufers; bei 077 wuerde
# /etc im CT 700 bekommen und apt (User _apt) koennte /etc/resolv.conf nicht
# lesen. Der Installer muss fuer seine Unterprozesse auf 022 zuruecksetzen,
# Geheimnisse aber weiterhin explizit mit umask 077 schreiben.
t "umask 077 des Aufrufers -> pct create mit umask 022"
reset_state
rm -f "$HS/pct_create_umask"
( umask 077; run_install --non-interactive --id 332; echo "$RC" > "$CUR_DIR/rc" ) >/dev/null 2>&1
assert_exit 0 "$(cat "$CUR_DIR/rc" 2>/dev/null || echo fehlt)"
assert_fcontains "$HS/pct_create_umask" "0022"
assert_perm "$MK/var/lib/concat/.vncpass" 600
assert_perm "$MK/var/lib/concat/.installer.conf" 600
assert_fcontains "$MK/root/concat-setup.sh" $'set -Eeuo pipefail\numask 022'
if /bin/grep -q '^umask 022$' "$SCRIPT"; then pass "Host-Script setzt umask 022"; else fail "Host-Script setzt kein umask 022"; fi

# ── 16) Shell-Hygiene ───────────────────────────────────────────────────────
t "bash -n + shellcheck"
if bash -n "$SCRIPT" 2>/dev/null; then pass "bash -n Installer OK"; else fail "bash -n Installer"; fi
if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -S warning "$SCRIPT" >/dev/null 2>&1; then pass "shellcheck Installer clean"; else fail "shellcheck Installer"; fi
else
    pass "shellcheck nicht installiert (uebersprungen)"
fi
if bash -n "$MK/root/concat-setup.sh" 2>/dev/null; then pass "bash -n Inner-Script OK (letzter Lauf)"; else
    reset_state; run_install --non-interactive --id 331 >/dev/null 2>&1 || true
    if bash -n "$MK/root/concat-setup.sh" 2>/dev/null; then pass "bash -n Inner-Script OK"; else fail "bash -n Inner-Script"; fi
fi

# ═══════════════════════════════════════════════════════════════════════════
echo
echo "=============================================="
echo "  PASSED: $PASSED   FAILED: $FAILED   CASES: $CASE_N"
echo "=============================================="
if ((FAILED > 0)); then
    echo "ERGEBNIS: FEHLGESCHLAGEN"
    exit 1
fi
echo "ERGEBNIS: ALLE CASES GRUEN"
