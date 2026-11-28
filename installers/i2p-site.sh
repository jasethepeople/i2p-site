#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
NAME="local-server-toolkit-i2p-site"
STATE_DIR="/var/lib/${NAME}"
SITE_ROOT="${STATE_DIR}/public"
APP_DIR="/usr/local/lib/${NAME}"
SERVICE_FILE="/etc/systemd/system/${NAME}.service"
I2P_CONFIG="/var/lib/i2p/i2p-config"
TUNNEL_DIR="${I2P_CONFIG}/i2ptunnel.config.d"
TUNNEL_FILE="${TUNNEL_DIR}/${NAME}.config"
KEY_DIR="${I2P_CONFIG}/${NAME}"
KEY_FILE="${KEY_DIR}/eepsite.dat"
KEYRING="/usr/share/keyrings/i2p-archive-keyring.gpg"
SOURCE_FILE="/etc/apt/sources.list.d/${NAME}.list"
PORT=8766
I2P_USER=i2psvc
I2P_FINGERPRINT=7840E7610F28B904753549D767ECE5605BCF1346
ORIGINAL_ARGS=("$@")

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

supported_os() {
    [[ -r /etc/os-release ]] || fail "This installer supports Debian 12+ and Ubuntu 22.04+ only."
    . /etc/os-release
    case "$ID" in
        debian) dpkg --compare-versions "${VERSION_ID%%.*}" ge 12 || fail "Debian 12 or newer is required." ;;
        ubuntu) dpkg --compare-versions "${VERSION_ID%%.*}" ge 22 || fail "Ubuntu 22.04 or newer is required." ;;
        *) fail "This installer supports Debian 12+ and Ubuntu 22.04+ only." ;;
    esac
    case "$(dpkg --print-architecture)" in
        amd64|arm64) ;;
        *) fail "Only amd64 and arm64 I2P packages are supported." ;;
    esac
}

confirm_install() {
    printf '%s\n' \
        "This installs an I2P router and publishes a static site through an I2P HTTP Server tunnel." \
        "It does not make the server or operator anonymous. SSH, host services, site content, and mistakes remain outside I2P." \
        "The router console and static web server are restricted to loopback; the installer opens no firewall ports."
    read -r -p "Type INSTALL-I2P-SITE to continue: " answer
    [[ "$answer" == INSTALL-I2P-SITE ]] || fail "Cancelled. No I2P site was installed."
}

prepare_repository() {
    . /etc/os-release
    apt-get update
    if [[ "$ID" == debian ]]; then
        DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl gnupg python3
        local temp_key fingerprint codename source_line
        temp_key="$(mktemp)"
        curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 https://i2p.net/i2p-archive-keyring.gpg -o "$temp_key"
        fingerprint="$(gpg --batch --show-keys --with-colons "$temp_key" | awk -F: '$1 == "fpr" {print toupper($10); exit}')"
        [[ "$fingerprint" == "$I2P_FINGERPRINT" ]] || fail "The I2P archive-key fingerprint changed; refusing installation."
        if [[ -e "$KEYRING" ]]; then
            fingerprint="$(gpg --batch --show-keys --with-colons "$KEYRING" | awk -F: '$1 == "fpr" {print toupper($10); exit}')"
            [[ "$fingerprint" == "$I2P_FINGERPRINT" ]] || fail "An existing I2P keyring has a different fingerprint; it was preserved."
        else
            install -D -m 0644 "$temp_key" "$KEYRING"
        fi
        rm -f -- "$temp_key"
        codename="${VERSION_CODENAME:-}"
        [[ -n "$codename" ]] || fail "Could not determine the Debian release codename."
        source_line="deb [signed-by=${KEYRING}] https://deb.i2p.net/ ${codename} main"
        if [[ -e "$SOURCE_FILE" ]]; then
            grep -Fxq "$source_line" "$SOURCE_FILE" || fail "${SOURCE_FILE} already exists with different contents; nothing was replaced."
        else
            printf '%s\n' "$source_line" > "$SOURCE_FILE"
            chmod 0644 "$SOURCE_FILE"
        fi
        apt-get update
        apt-cache policy i2p | grep -Fq 'https://deb.i2p.net' || fail "APT did not offer I2P from deb.i2p.net; refusing an unverified package source."
        DEBIAN_FRONTEND=noninteractive apt-get install -y i2p i2p-keyring gnupg
    else
        DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl gnupg python3 software-properties-common
        if ! grep -RqsF 'ppa.launchpadcontent.net/i2p-maintainers/i2p' /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null; then
            add-apt-repository -y ppa:i2p-maintainers/i2p
        fi
        apt-get update
        apt-cache policy i2p | grep -Fq 'ppa.launchpadcontent.net/i2p-maintainers/i2p' || fail "APT did not offer I2P from the official i2p-maintainers PPA; refusing an unverified package source."
        DEBIAN_FRONTEND=noninteractive apt-get install -y i2p gnupg
    fi
}

copy_site() {
    local source_dir="${1:-}"
    install -d -m 0755 -o "$I2P_USER" -g "$I2P_USER" "$SITE_ROOT"
    if [[ -n "$source_dir" ]]; then
        [[ -d "$source_dir" && ! -L "$source_dir" ]] || fail "The site directory must be a real directory, not a symbolic link."
        [[ -z "$(find "$source_dir" -type l -print -quit)" ]] || fail "The selected site contains symbolic links. Remove them before publishing."
        cp -a -- "$source_dir"/. "$SITE_ROOT"/
    else
        cat > "$SITE_ROOT/index.html" <<'HTML'
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>My I2P site</title></head>
<body><main><h1>My I2P site</h1><p>This static page is published through I2P.</p><p>Replace the files in this site's public directory with your own static site.</p></main></body></html>
HTML
    fi
    [[ -z "$(find "$SITE_ROOT" -type l -print -quit)" ]] || fail "The site's public directory contains a symbolic link; refusing to publish it."
    chown -R "$I2P_USER:$I2P_USER" "$SITE_ROOT"
    find "$SITE_ROOT" -type d -exec chmod 0755 {} +
    find "$SITE_ROOT" -type f -exec chmod 0644 {} +
}

write_service() {
    [[ -f "$SCRIPT_DIR/i2p-site-server.py" ]] || fail "i2p-site-server.py must be beside this installer."
    if [[ -e "$SERVICE_FILE" ]] && ! grep -qF "${NAME}-managed" "$SERVICE_FILE"; then
        fail "${SERVICE_FILE} already exists and is not managed by this installer; nothing was overwritten."
    fi
    install -d -m 0755 "$APP_DIR"
    install -m 0644 "$SCRIPT_DIR/i2p-site-server.py" "$APP_DIR/server.py"
    cat > "$SERVICE_FILE" <<UNIT
# ${NAME}-managed
[Unit]
Description=Loopback-only static site for I2P
After=network.target

[Service]
Type=simple
User=${I2P_USER}
Group=${I2P_USER}
ExecStart=/usr/bin/python3 ${APP_DIR}/server.py --root ${SITE_ROOT} --bind 127.0.0.1 --port ${PORT}
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
ReadOnlyPaths=${SITE_ROOT}

[Install]
WantedBy=multi-user.target
UNIT
    chmod 0644 "$SERVICE_FILE"
    systemctl daemon-reload
    systemctl enable --now "${NAME}.service"
}

write_tunnel() {
    install -d -m 0750 -o "$I2P_USER" -g "$I2P_USER" "$TUNNEL_DIR" "$KEY_DIR"
    if [[ -e "$TUNNEL_FILE" ]] && ! grep -qF "# ${NAME}-managed" "$TUNNEL_FILE"; then
        fail "${TUNNEL_FILE} already exists and is not managed by this installer; nothing was overwritten."
    fi
    cat > "$TUNNEL_FILE" <<TUNNEL
# ${NAME}-managed
name=Local Server Toolkit site
description=Static site published only through I2P
type=httpserver
targetHost=127.0.0.1
targetPort=${PORT}
privKeyFile=${NAME}/eepsite.dat
i2cpHost=127.0.0.1
i2cpPort=7654
sharedClient=false
option.inbound.length=3
option.inbound.lengthVariance=0
option.inbound.quantity=2
option.inbound.backupQuantity=1
option.outbound.length=3
option.outbound.lengthVariance=0
option.outbound.quantity=2
option.outbound.backupQuantity=1
startOnLoad=true
TUNNEL
    chown "$I2P_USER:$I2P_USER" "$TUNNEL_FILE" "$KEY_DIR"
    chmod 0640 "$TUNNEL_FILE"
    chmod 0700 "$KEY_DIR"
    systemctl restart i2p.service
}

listener_is_loopback() {
    local port="$1" lines address line
    lines="$(ss -ltnH "sport = :${port}" 2>/dev/null || true)"
    [[ -n "$lines" ]] || return 1
    while IFS= read -r line; do
        address="$(awk '{print $4}' <<< "$line")"
        grep -Eq '^(127\.0\.0\.1|\[::1\]|::1):' <<< "$address" || return 1
    done <<< "$lines"
}

verify_loopback() {
    local port="$1" label="$2"
    if ! listener_is_loopback "$port"; then
        printf '%s\n' "WARNING: ${label} is not listening only on loopback TCP ${port}. Do not open a firewall port." >&2
        return 1
    fi
}

backup_key() {
    local directory="${1:-/root/local-server-toolkit-i2p-backups}" stamp output temp
    [[ -s "$KEY_FILE" ]] || fail "The I2P tunnel has not created its persistent key yet. Run status, wait for I2P, then retry backup."
    [[ -d /dev/shm && -w /dev/shm ]] || fail "A writable memory-backed /dev/shm is required for the restore test."
    command -v gpg >/dev/null 2>&1 || fail "GnuPG is required to encrypt the site-key backup."
    install -d -m 0700 "$directory"
    stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    output="${directory%/}/eepsite-key-${stamp}.gpg"
    [[ ! -e "$output" && ! -L "$output" ]] || fail "The backup already exists; no file was overwritten."
    temp="$(mktemp -d /dev/shm/${NAME}-backup.XXXXXX)"
    chmod 0700 "$temp"
    if ! gpg --symmetric --cipher-algo AES256 --output "$temp/key.gpg" "$KEY_FILE"; then
        rm -rf -- "$temp"
        fail "Encrypted backup failed. The original I2P key was left untouched."
    fi
    if ! gpg --output "$temp/restored" --decrypt "$temp/key.gpg" || ! cmp -s "$KEY_FILE" "$temp/restored"; then
        rm -rf -- "$temp"
        fail "The backup restore test failed. The original I2P key was left untouched."
    fi
    chmod 0600 "$temp/key.gpg"
    mv --no-clobber -- "$temp/key.gpg" "$output"
    rm -rf -- "$temp"
    chmod 0600 "$output"
    printf 'Encrypted site-key backup created and restore-tested: %s\n' "$output"
    printf '%s\n' "Copy this encrypted file off the server and store its passphrase separately."
}

show_address() {
    local page address
    page="$(curl --silent --show-error --max-time 5 http://127.0.0.1:7657/i2ptunnelmgr 2>/dev/null || true)"
    address="$(grep -oE '[a-z2-7]{52,62}\.b32\.i2p' <<< "$page" | head -n 1 || true)"
    if [[ -n "$address" ]]; then
        printf 'I2P address: http://%s/\n' "$address"
    else
        printf '%s\n' "I2P address is not displayed yet. Open the local router console at http://127.0.0.1:7657/i2ptunnelmgr and select 'Local Server Toolkit site'."
    fi
}

status() {
    if [[ ! -f "$STATE_DIR/install-state" ]]; then
        printf '%s\n' "No managed I2P site installation was found."
        return 1
    fi
    systemctl --no-pager --full status "${NAME}.service" 2>/dev/null | sed -n '1,8p' || true
    systemctl --no-pager --full status i2p.service 2>/dev/null | sed -n '1,8p' || true
    if [[ -s "$KEY_FILE" ]]; then
        printf 'Persistent I2P site key: present (%s)\n' "$KEY_FILE"
    else
        printf '%s\n' "Persistent I2P site key: waiting for router initialization."
    fi
    verify_loopback "$PORT" "Static site server" || true
    verify_loopback 7657 "I2P router console" || true
    show_address
    printf '%s\n' "External I2P reachability cannot be established from this local status command."
}

install_site() {
    local source_dir="${1:-}" attempt
    supported_os
    if [[ -f "$STATE_DIR/install-state" ]]; then
        [[ -f "$TUNNEL_FILE" && -f "$SERVICE_FILE" ]] || fail "Managed installation is incomplete. Inspect the preserved key before repairing it."
        systemctl enable --now "${NAME}.service"
        systemctl restart i2p.service
        status
        return
    fi
    if dpkg-query -W -f='${Status}' i2p 2>/dev/null | grep -q 'install ok installed'; then
        fail "I2P is already installed but this site's state file is absent. Refusing to alter an existing router."
    fi
    [[ ! -e "$TUNNEL_FILE" ]] || fail "A tunnel config already exists at ${TUNNEL_FILE}; refusing to overwrite it."
    [[ ! -e "$SERVICE_FILE" ]] || fail "A systemd unit already exists at ${SERVICE_FILE}; refusing to overwrite it."
    [[ ! -e "$SITE_ROOT" ]] || fail "The site directory already exists without an install marker; refusing to overwrite it."
    confirm_install
    prepare_repository
    id -u "$I2P_USER" >/dev/null 2>&1 || fail "The official I2P package did not create its service account (${I2P_USER})."
    systemctl enable --now i2p.service || fail "I2P did not start. The signed packages were left installed for inspection."
    for attempt in $(seq 1 90); do
        [[ -d "$I2P_CONFIG" ]] && break
        sleep 2
    done
    [[ -d "$I2P_CONFIG" ]] || fail "I2P did not create its configuration directory. Check systemctl status i2p."
    copy_site "$source_dir"
    write_service
    write_tunnel
    install -d -m 0700 "$STATE_DIR"
    printf 'version=1\nsite_root=%s\nkey_file=%s\n' "$SITE_ROOT" "$KEY_FILE" > "$STATE_DIR/install-state"
    chmod 0600 "$STATE_DIR/install-state"
    for attempt in $(seq 1 120); do
        [[ -s "$KEY_FILE" ]] && break
        sleep 2
    done
    if [[ -s "$KEY_FILE" ]]; then
        chmod 0600 "$KEY_FILE"
        chown "$I2P_USER:$I2P_USER" "$KEY_FILE"
        backup_key
    else
        printf '%s\n' "I2P is still initializing. Run status and later run backup to encrypt and restore-test the site key."
    fi
    if ! verify_loopback "$PORT" "Static site server"; then
        systemctl stop "${NAME}.service" 2>/dev/null || true
        fail "The static web server was stopped because it is not loopback-only. No firewall ports were opened."
    fi
    if ! verify_loopback 7657 "I2P router console"; then
        systemctl stop i2p.service 2>/dev/null || true
        systemctl stop "${NAME}.service" 2>/dev/null || true
        fail "I2P was stopped because its router console is not loopback-only. No firewall ports were opened."
    fi
    status
    printf '%s\n' "No firewall ports were opened. The source remains freely available."
}

restore_test() {
    local backup="$1" temp
    [[ -f "$backup" && ! -L "$backup" ]] || fail "Choose a regular encrypted backup file."
    [[ -d /dev/shm && -w /dev/shm ]] || fail "A writable memory-backed /dev/shm is required for the restore test."
    temp="$(mktemp -d /dev/shm/${NAME}-restore.XXXXXX)"
    chmod 0700 "$temp"
    if ! gpg --output "$temp/restored" --decrypt "$backup" || [[ ! -s "$temp/restored" ]]; then
        rm -rf -- "$temp"
        fail "Backup restore test failed. Check its passphrase and file."
    fi
    if [[ -s "$KEY_FILE" ]] && ! cmp -s "$KEY_FILE" "$temp/restored"; then
        rm -rf -- "$temp"
        fail "The backup decrypted but does not match the installed I2P key. No key was changed."
    fi
    rm -rf -- "$temp"
    printf '%s\n' "Encrypted backup restored in memory-backed temporary storage; the temporary key copy was removed."
}

uninstall_site() {
    [[ -f "$STATE_DIR/install-state" ]] || fail "No managed I2P site installation was found. Nothing was removed."
    if [[ -f "$SERVICE_FILE" ]]; then
        grep -qF "${NAME}-managed" "$SERVICE_FILE" || fail "The service unit changed; it was preserved for manual review."
        systemctl disable --now "${NAME}.service" 2>/dev/null || true
        rm -f -- "$SERVICE_FILE"
    fi
    systemctl daemon-reload
    if [[ -f "$TUNNEL_FILE" ]]; then
        grep -qF "# ${NAME}-managed" "$TUNNEL_FILE" || fail "The I2P tunnel config changed; it was preserved for manual review."
        rm -f -- "$TUNNEL_FILE"
        systemctl restart i2p.service 2>/dev/null || true
    fi
    if [[ -f "$APP_DIR/server.py" ]]; then
        rm -f -- "$APP_DIR/server.py"
        rmdir "$APP_DIR" 2>/dev/null || true
    fi
    rm -f -- "$STATE_DIR/install-state"
    printf '%s\n' "Only this site's service and tunnel config were removed. The I2P package/router, private site key, site files, and encrypted backups were preserved."
    printf 'Preserved site files: %s\nPreserved site key: %s\n' "$SITE_ROOT" "$KEY_FILE"
}

usage() {
    cat <<'USAGE'
i2p-site.sh install [--site-dir DIRECTORY]
i2p-site.sh status
i2p-site.sh backup [DIRECTORY]
i2p-site.sh restore-test ENCRYPTED_BACKUP
i2p-site.sh uninstall

Install runs on Debian 12+ or Ubuntu 22.04+. It uses the official I2P repository or the official Ubuntu PPA, starts an I2P HTTP Server tunnel, and keeps the web server and router console on loopback.
USAGE
}

main() {
    if [[ ${EUID} -ne 0 ]]; then
        exec sudo bash "$SCRIPT_DIR/i2p-site.sh" "${ORIGINAL_ARGS[@]}"
    fi
    local command="${1:-install}"
    shift || true
    case "$command" in
        install)
            local site_dir=""
            if [[ "${1:-}" == --site-dir && -n "${2:-}" ]]; then
                site_dir="$2"
                shift 2
            fi
            [[ $# -eq 0 ]] || fail "Unknown install option."
            install_site "$site_dir"
            ;;
        status)
            status
            ;;
        backup)
            [[ $# -le 1 ]] || fail "backup accepts at most one output directory."
            backup_key "${1:-/root/local-server-toolkit-i2p-backups}"
            ;;
        restore-test)
            [[ $# -eq 1 ]] || fail "Provide one encrypted backup file."
            restore_test "$1"
            ;;
        uninstall)
            [[ $# -eq 0 ]] || fail "uninstall takes no options."
            uninstall_site
            ;;
        -h|--help|help)
            usage
            ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
}

main "$@"
