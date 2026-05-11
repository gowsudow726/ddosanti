#!/bin/bash

APP_NAME="Esger Ghost"
CONF_NAME="esger_ghost"

NGINX_CONF="/etc/nginx/sites-available/$CONF_NAME"
NGINX_LINK="/etc/nginx/sites-enabled/$CONF_NAME"

BASE_DIR="/etc/$CONF_NAME"
SSL_DIR="/etc/nginx/ssl/$CONF_NAME"

ACCESS_LOG="/var/log/nginx/${CONF_NAME}_access.log"
ERROR_LOG="/var/log/nginx/${CONF_NAME}_error.log"

ALLOW_FILE="$BASE_DIR/allow.conf"
CUSTOM_ALLOW_FILE="$BASE_DIR/custom_allow.conf"
STATE_FILE="$BASE_DIR/state.conf"

CERT_KEY="/root/${CONF_NAME}_key.pem"
CERT_FULLCHAIN="/root/${CONF_NAME}_fullchain.pem"

ACME_BIN="/root/.acme.sh/acme.sh"

RED="\033[1;31m"
NC="\033[0m"

print_credit_banner() {
    echo ""
    echo -e "${RED}============================================================${NC}"
    echo -e "${RED}  Bu script döreden @Mr_Silco${NC}"
    echo -e "${RED}  Maksady DDOS atakadan goramak${NC}"
    echo -e "${RED}  Hemde adamlara kömek etmek${NC}"
    echo -e "${RED}  Script satlyk däl her kim ulanyp biler${NC}"
    echo -e "${RED}  Telegramda sagbolsun aýdyp bilersiniz${NC}"
    echo -e "${RED}  Munuň üçin hiç zat gerek däl diňe bir söz${NC}"
    echo -e "${RED}============================================================${NC}"
    echo ""
}

need_root() {
    if [ "$EUID" -ne 0 ]; then
        echo "❌ Bu script root bilen işledilmeli"
        echo "Mysal: sudo bash $0"
        exit 1
    fi
}

parse_panel_url() {
python3 - "$1" <<'PY'
import sys
from urllib.parse import urlparse

url = sys.argv[1].strip()

if not url.startswith(("http://", "https://")):
    print("ERROR")
    sys.exit(0)

u = urlparse(url)

scheme = u.scheme
host = u.hostname or ""
port = u.port
explicit_port = "yes" if u.port else "no"

if not host:
    print("ERROR")
    sys.exit(0)

if not port:
    port = 443 if scheme == "https" else 80

target_base = f"{scheme}://{host}:{port}" if explicit_port == "yes" else f"{scheme}://{host}"

print(scheme)
print(host)
print(port)
print(explicit_port)
print(target_base)
PY
}

clean_domain() {
python3 - "$1" <<'PY'
import sys
from urllib.parse import urlparse

raw = sys.argv[1].strip()

if raw.startswith(("http://", "https://")):
    u = urlparse(raw)
    host = u.hostname or ""
else:
    host = raw.split("/")[0].split(":")[0]

host = host.strip().lower()

if not host or " " in host or "/" in host:
    print("ERROR")
else:
    print(host)
PY
}

install_packages() {
    echo ""
    echo "📦 Gerekli paketler gurnalýar..."

    apt update

    if ! apt install -y nginx python3 cron socat curl openssl dnsutils ca-certificates; then
        echo ""
        echo "❌ Paketler gurnalanda näsazlyk ýüze çykdy"
        echo "⚠️ apt update ýa-da server repository sazlamasyny barlaň"
        return 1
    fi

    systemctl enable cron >/dev/null 2>&1
    systemctl start cron >/dev/null 2>&1

    return 0
}

install_acme() {
    local EMAIL="$1"

    echo ""
    echo "🔐 acme.sh barlanýar..."

    if [ -f "$ACME_BIN" ]; then
        echo "✅ acme.sh öňden bar"
    else
        echo "📥 acme.sh gurnalýar..."

        if ! curl -fsSL https://get.acme.sh | sh -s email="$EMAIL"; then
            echo ""
            echo "❌ acme.sh gurnalyp bilmedi"
            echo "⚠️ Internet birikmesini ýa-da Gmail adresini barlaň"
            return 1
        fi
    fi

    if [ ! -f "$ACME_BIN" ]; then
        echo ""
        echo "❌ acme.sh tapylmady"
        return 1
    fi

    "$ACME_BIN" --set-default-ca --server letsencrypt >/dev/null 2>&1

    return 0
}

check_domain_dns() {
    local DOMAIN="$1"

    echo ""
    echo "🌍 DNS barlanýar: $DOMAIN"

    SERVER_IP="$(hostname -I | awk '{print $1}')"
    DOMAIN_IP="$(dig +short A "$DOMAIN" | head -n 1)"

    if [ -z "$DOMAIN_IP" ]; then
        DOMAIN_IP="$(getent ahosts "$DOMAIN" | awk '/STREAM/ {print $1; exit}')"
    fi

    if [ -z "$DOMAIN_IP" ]; then
        echo "⚠️ Domen IP tapylmady"
        echo "❌ DNS A ýazgysy entek ýaýramady ýa-da domen nädogry"
        echo "➡️ Domeniň A ýazgysyny şu server IP-sine gönükdiriň: $SERVER_IP"
        return 1
    fi

    echo "✅ Domen IP: $DOMAIN_IP"
    echo "🖥 Server IP: $SERVER_IP"

    if [ "$DOMAIN_IP" != "$SERVER_IP" ]; then
        echo ""
        echo "⚠️ Domen IP-si bu server IP-si bilen deň däl"
        echo "Domen IP: $DOMAIN_IP"
        echo "Server IP: $SERVER_IP"
        echo ""
        echo "❌ SSL almak şowsuz bolup biler"
        echo "➡️ Domen A ýazgysy şu IP bolmaly: $SERVER_IP"
        return 1
    fi

    echo "✅ DNS dogry görünýär"
    return 0
}

issue_ssl() {
    local DOMAIN="$1"
    local EMAIL="$2"

    install_acme "$EMAIL" || return 1

    echo ""
    echo "🔐 SSL sertifikat alynýar: $DOMAIN"
    echo "⚠️ Standalone SSL üçin 80 port boş bolmaly"
    echo "🔁 Sertifikat öňden bar bolsa --force bilen täzeden synanyşar"

    if ss -ltnp | grep -q ':80 '; then
        echo ""
        echo "⚠️ 80 port häzirki wagtda ulanylýar:"
        ss -ltnp | grep ':80 ' || true
        echo ""
        echo "🔄 Nginx wagtlaýyn saklanýar..."

        systemctl stop nginx >/dev/null 2>&1 || true
        sleep 2
    fi

    rm -f "$CERT_KEY" "$CERT_FULLCHAIN"

    if "$ACME_BIN" --set-default-ca --server letsencrypt --issue --standalone --force -d "$DOMAIN" \
        --key-file "$CERT_KEY" \
        --fullchain-file "$CERT_FULLCHAIN"; then

        echo ""
        echo "✅ SSL sertifikat üstünlikli alyndy"
    else
        echo ""
        echo "❌ SSL sertifikat alnyp bilmedi"
        echo ""
        echo "Mümkin sebäpler:"
        echo "1. Domeniň A ýazgysy bu server IP-sine gelmeýär"
        echo "2. DNS entek ýaýramady"
        echo "3. 80 port başga programma tarapyndan ulanylýar"
        echo "4. Firewall 80 porty ýapyk"
        echo "5. Cloudflare proxy oranž ýagdaýda bolup biler"
        echo "6. Let's Encrypt rate limit bolup biler"
        echo ""
        echo "Barlamak üçin:"
        echo "ss -ltnp | grep ':80'"
        echo "ufw status"
        echo "dig +short $DOMAIN"
        echo ""
        systemctl start nginx >/dev/null 2>&1 || true
        return 1
    fi

    systemctl start nginx >/dev/null 2>&1 || true

    if [ ! -f "$CERT_KEY" ] || [ ! -f "$CERT_FULLCHAIN" ]; then
        echo ""
        echo "❌ Sertifikat faýllary tapylmady"
        echo "$CERT_KEY"
        echo "$CERT_FULLCHAIN"
        return 1
    fi

    mkdir -p "$SSL_DIR"
    cp "$CERT_KEY" "$SSL_DIR/key.pem"
    cp "$CERT_FULLCHAIN" "$SSL_DIR/fullchain.pem"

    chmod 600 "$SSL_DIR/key.pem"
    chmod 644 "$SSL_DIR/fullchain.pem"

    return 0
}

save_state() {
    local FRONT_HOST="$1"
    local FRONT_PORT="$2"
    local TARGET_URL="$3"
    local TARGET_HOST="$4"

    mkdir -p "$BASE_DIR"

    cat > "$STATE_FILE" <<EOF
FRONT_HOST="$FRONT_HOST"
FRONT_PORT="$FRONT_PORT"
TARGET_URL="$TARGET_URL"
TARGET_HOST="$TARGET_HOST"
EOF
}

load_state() {
    if [ ! -f "$STATE_FILE" ]; then
        echo "❌ Öňki gurnama maglumatlary tapylmady"
        echo "Ilki bilen gurnama etmeli"
        return 1
    fi

    source "$STATE_FILE"
    return 0
}

create_empty_allow_files() {
    mkdir -p "$BASE_DIR"

    if [ ! -f "$ALLOW_FILE" ]; then
        cat > "$ALLOW_FILE" <<EOF
# Esger Ghost rugsat sanawy
# Gorag güýçlendirilmedik ýagdaýda bu faýl boş bolýar
EOF
    fi

    if [ ! -f "$CUSTOM_ALLOW_FILE" ]; then
        cat > "$CUSTOM_ALLOW_FILE" <<EOF
# Ulanyjy tarapyndan goşulan rugsatly IP-ler
EOF
    fi
}

write_nginx_config() {
    local FRONT_HOST="$1"
    local FRONT_PORT="$2"
    local TARGET_URL="$3"

    create_empty_allow_files

    cat > "$NGINX_CONF" <<NGINX
limit_req_zone \$binary_remote_addr zone=esger_ghost_limit:10m rate=20r/s;

map \$http_upgrade \$connection_upgrade {
    default upgrade;
    "" close;
}

map \$http_user_agent \$blocked_agent {
    default 0;
    "~*TelegramBot" 1;
    "~*TwitterBot" 1;
    "~*facebookexternalhit" 1;
    "~*python-requests" 1;
    "~*Go-http-client" 1;
    "~*nikto" 1;
    "~*sqlmap" 1;
    "~*masscan" 1;
    "~*zgrab" 1;
}

server {
    listen $FRONT_PORT ssl http2;
    server_name $FRONT_HOST;

    ssl_certificate $SSL_DIR/fullchain.pem;
    ssl_certificate_key $SSL_DIR/key.pem;

    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 10m;

    access_log $ACCESS_LOG;
    error_log $ERROR_LOG;

    server_tokens off;
    client_max_body_size 50m;

    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;

    if (\$blocked_agent = 1) {
        return 403;
    }

    location ~* "(\\]|app-emailsubscribe|app-newsletter-widget|newsletter-image|newsletter-cta|data-newsletter|gannett-atoms-component)" {
        return 204;
    }

    location = /favicon.ico {
        access_log off;
        log_not_found off;
        return 204;
    }

    location / {
        include $ALLOW_FILE;
        include $CUSTOM_ALLOW_FILE;

        limit_req zone=esger_ghost_limit burst=60 nodelay;

        proxy_pass $TARGET_URL;
        proxy_ssl_server_name on;
        proxy_ssl_verify off;

        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;

        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Forwarded-Port \$server_port;
        proxy_set_header X-Forwarded-Proto \$scheme;

        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;

        proxy_set_header Accept-Encoding "";

        proxy_connect_timeout 30s;
        proxy_send_timeout 120s;
        proxy_read_timeout 120s;

        proxy_buffering off;
        proxy_request_buffering off;

        proxy_redirect $TARGET_URL https://\$host:$FRONT_PORT;
        proxy_redirect default;
    }
}
NGINX
}

install_proxy() {
    echo ""
    echo "🎯 Goralmaly panel adresi ýazyň"
    echo "Mysal üçin:"
    echo "https://nasa.nz5.org"
    echo "https://nasa.nz5.org:8080"
    echo "http://13.53.95.23"
    echo ""
    read -rp "Panel adresi: " TARGET_INPUT

    PANEL_PARSED="$(parse_panel_url "$TARGET_INPUT")"

    if [ "$PANEL_PARSED" = "ERROR" ]; then
        echo ""
        echo "❌ Panel adresi nädogry"
        echo "✅ http:// ýa-da https:// bilen başlamaly"
        return
    fi

    TARGET_HOST="$(echo "$PANEL_PARSED" | sed -n '2p')"
    TARGET_PORT="$(echo "$PANEL_PARSED" | sed -n '3p')"
    TARGET_EXPLICIT_PORT="$(echo "$PANEL_PARSED" | sed -n '4p')"
    TARGET_URL="$(echo "$PANEL_PARSED" | sed -n '5p')"

    if [ "$TARGET_EXPLICIT_PORT" = "yes" ]; then
        FRONT_PORT="$TARGET_PORT"
    else
        FRONT_PORT="443"
    fi

    echo ""
    echo "🌐 Gorag domeni ýaz, ulanyljak domain"
    echo "Mysal üçin:"
    echo "tazedomwj.ru"
    echo "tetfogid.com"
    echo ""
    read -rp "Gorag domeni: " FRONT_INPUT

    FRONT_HOST="$(clean_domain "$FRONT_INPUT")"

    if [ "$FRONT_HOST" = "ERROR" ] || [ -z "$FRONT_HOST" ]; then
        echo ""
        echo "❌ Gorag domeni nädogry"
        return
    fi

    echo ""
    echo "📧 SSL sertifikat üçin Gmail adresiňizi ýazyň"
    read -rp "Gmail: " ACME_EMAIL

    if [ -z "$ACME_EMAIL" ]; then
        echo "❌ Gmail boş bolup bilmez"
        return
    fi

    install_packages || return

    check_domain_dns "$FRONT_HOST"
    DNS_STATUS="$?"

    if [ "$DNS_STATUS" -ne 0 ]; then
        echo ""
        read -rp "⚠️ DNS doly dogry däl. Dowam edilsinmi? hawa/ýok: " CONTINUE_DNS
        if [[ ! "$CONTINUE_DNS" =~ ^(hawa|HAWA|yes|YES|y|Y)$ ]]; then
            echo "❌ Gurnama duruzyldy"
            return
        fi
    fi

    issue_ssl "$FRONT_HOST" "$ACME_EMAIL" || return

    mkdir -p /var/log/nginx
    mkdir -p "$BASE_DIR"

    create_empty_allow_files

    rm -f /etc/nginx/sites-enabled/default

    write_nginx_config "$FRONT_HOST" "$FRONT_PORT" "$TARGET_URL"

    ln -sf "$NGINX_CONF" "$NGINX_LINK"

    echo ""
    echo "🔎 Nginx sazlamasy barlanýar..."

    if ! nginx -t; then
        echo ""
        echo "❌ Nginx sazlamasynda näsazlyk bar"
        echo "📄 Config faýly: $NGINX_CONF"
        return
    fi

    systemctl enable nginx >/dev/null 2>&1

    if systemctl restart nginx; then
        save_state "$FRONT_HOST" "$FRONT_PORT" "$TARGET_URL" "$TARGET_HOST"

        echo ""
        echo "✅ Esger Ghost üstünlikli gurnaldy"
        echo ""
        echo "🌐 Gorag panel adresi:"
        if [ "$FRONT_PORT" = "443" ]; then
            echo "https://$FRONT_HOST"
        else
            echo "https://$FRONT_HOST:$FRONT_PORT"
        fi
        echo ""
        echo "🎯 Goralmaly panel:"
        echo "$TARGET_URL"

        print_credit_banner
    else
        echo ""
        echo "❌ Nginx başlap bilmedi"
        systemctl status nginx --no-pager
        return
    fi
}

download_tm_ip_ranges() {
    local TMP_FILE="/tmp/esger_ghost_tm_ranges.txt"
    local PY_FILE="/tmp/esger_ghost_parse_tm.py"

    rm -f "$TMP_FILE" "$PY_FILE"

    cat > "$PY_FILE" <<'PY'
import ipaddress
import urllib.request

urls = [
    "https://ftp.ripe.net/pub/stats/ripencc/delegated-ripencc-latest",
    "https://ftp.apnic.net/stats/apnic/delegated-apnic-latest",
    "https://ftp.arin.net/pub/stats/arin/delegated-arin-extended-latest",
    "https://ftp.afrinic.net/pub/stats/afrinic/delegated-afrinic-latest",
    "https://ftp.lacnic.net/pub/stats/lacnic/delegated-lacnic-latest",
]

country = "TM"
ranges = set()

for url in urls:
    try:
        with urllib.request.urlopen(url, timeout=20) as r:
            data = r.read().decode("utf-8", errors="ignore")
    except Exception:
        continue

    for line in data.splitlines():
        if not line or line.startswith("#"):
            continue

        parts = line.split("|")
        if len(parts) < 7:
            continue

        registry, cc, rtype, start, value, date, status = parts[:7]

        if cc.upper() != country:
            continue

        if rtype != "ipv4":
            continue

        try:
            count = int(value)
            start_ip = ipaddress.IPv4Address(start)
            end_ip = ipaddress.IPv4Address(int(start_ip) + count - 1)

            for net in ipaddress.summarize_address_range(start_ip, end_ip):
                ranges.add(str(net))
        except Exception:
            continue

for item in sorted(ranges, key=lambda x: ipaddress.IPv4Network(x)):
    print(item)
PY

    if ! python3 "$PY_FILE" > "$TMP_FILE"; then
        echo "❌ Türkmenistan IP sanawy alnyp bilmedi"
        return 1
    fi

    if [ ! -s "$TMP_FILE" ]; then
        echo "❌ Türkmenistan IP sanawy boş geldi"
        echo "⚠️ Internet birikmesini barlaň"
        return 1
    fi

    cat "$TMP_FILE"
    return 0
}

resolve_target_ips() {
    local TARGET_HOST="$1"

    if [ -z "$TARGET_HOST" ]; then
        return
    fi

    getent ahosts "$TARGET_HOST" | awk '/STREAM/ {print $1}' | sort -u
}

enable_strong_protection() {
    echo ""
    echo "🛡 Goragy güýçlendirme başlanýar..."

    load_state || return

    mkdir -p "$BASE_DIR"

    echo ""
    echo "🇹🇲 Türkmenistan IP aralyklary alynýar..."

    TM_RANGES="$(download_tm_ip_ranges)"

    if [ -z "$TM_RANGES" ]; then
        echo "❌ Türkmenistan IP aralyklary tapylmady"
        return
    fi

    echo ""
    echo "🎯 Panel IP adresi tapylýar: $TARGET_HOST"
    TARGET_IPS="$(resolve_target_ips "$TARGET_HOST")"

    cat > "$ALLOW_FILE" <<EOF
# Esger Ghost güýçli gorag
# Diňe Türkmenistan IP-leri we panel IP-si rugsat
# Bu faýl awtomatik döredildi

EOF

    echo "$TM_RANGES" | while read -r cidr; do
        [ -z "$cidr" ] && continue
        echo "        allow $cidr;" >> "$ALLOW_FILE"
    done

    if [ -n "$TARGET_IPS" ]; then
        echo "" >> "$ALLOW_FILE"
        echo "# Panel IP adresleri" >> "$ALLOW_FILE"

        echo "$TARGET_IPS" | while read -r ip; do
            [ -z "$ip" ] && continue
            echo "        allow $ip;" >> "$ALLOW_FILE"
        done
    else
        echo ""
        echo "⚠️ Panel IP tapylmady, diňe Türkmenistan IP-leri goşuldy"
    fi

    echo "" >> "$ALLOW_FILE"
    echo "# Ulanyjy goşan rugsatly IP-ler başga faýlda saklanýar" >> "$ALLOW_FILE"
    echo "        deny all;" >> "$ALLOW_FILE"

    echo ""
    echo "🔎 Nginx sazlamasy barlanýar..."

    if ! nginx -t; then
        echo "❌ Nginx sazlamasynda näsazlyk bar"
        return
    fi

    systemctl restart nginx

    echo ""
    echo "✅ Gorag güýçlendirildi"
    echo "🇹🇲 Diňe Türkmenistan IP-leri rugsat"
    echo "🎯 Panel IP hem rugsatly sanawa goşuldy"
    echo "🚫 Galan ähli IP adresleri bloklandy"
}

add_allowed_ip() {
    echo ""
    echo "➕ Rugsatly IP goş"
    echo "Mysal:"
    echo "185.10.10.10"
    echo "185.10.10.0/24"
    echo ""

    read -rp "IP ýa-da CIDR: " NEW_IP

    if [ -z "$NEW_IP" ]; then
        echo "❌ IP boş bolup bilmez"
        return
    fi

    mkdir -p "$BASE_DIR"
    create_empty_allow_files

    if grep -q "allow $NEW_IP;" "$CUSTOM_ALLOW_FILE" 2>/dev/null; then
        echo "⚠️ Bu IP eýýäm sanawda bar"
        return
    fi

    echo "        allow $NEW_IP;" >> "$CUSTOM_ALLOW_FILE"

    echo ""
    echo "🔎 Nginx sazlamasy barlanýar..."

    if ! nginx -t; then
        echo "❌ IP nädogry bolup biler, yzyna alynýar"
        sed -i "\|allow $NEW_IP;|d" "$CUSTOM_ALLOW_FILE"
        nginx -t >/dev/null 2>&1 || true
        return
    fi

    systemctl restart nginx

    echo "✅ IP rugsatly sanawa goşuldy: $NEW_IP"
}

show_allowed_ips() {
    echo ""
    echo "📄 Rugsatly IP sanawy:"
    echo ""

    if [ -f "$ALLOW_FILE" ]; then
        echo "===== Esasy gorag sanawy ====="
        cat "$ALLOW_FILE"
    else
        echo "❌ Esasy gorag sanawy ýok"
    fi

    echo ""

    if [ -f "$CUSTOM_ALLOW_FILE" ]; then
        echo "===== Goşmaça rugsatly IP-ler ====="
        cat "$CUSTOM_ALLOW_FILE"
    else
        echo "❌ Goşmaça IP sanawy ýok"
    fi
}

disable_strong_protection() {
    echo ""
    echo "🛡 Gorag öçürilýär..."

    mkdir -p "$BASE_DIR"

    cat > "$ALLOW_FILE" <<EOF
# Esger Ghost rugsat sanawy
# Gorag häzirki wagtda öçürilen
EOF

    echo ""
    echo "🔎 Nginx sazlamasy barlanýar..."

    if ! nginx -t; then
        echo "❌ Nginx sazlamasynda näsazlyk bar"
        return
    fi

    systemctl restart nginx

    echo "✅ Gorag öçürildi"
    echo "⚠️ Indi ähli IP adresleri panel proxy-ä girip biler"
}

show_status() {
    echo ""
    echo "📊 Esger Ghost ýagdaýy:"
    echo ""

    if [ -f "$STATE_FILE" ]; then
        source "$STATE_FILE"

        echo "🌐 Gorag domeni: $FRONT_HOST"
        echo "🔌 Port: $FRONT_PORT"
        echo "🎯 Panel: $TARGET_URL"
        echo "🎯 Panel host: $TARGET_HOST"
    else
        echo "❌ Gurnama maglumatlary ýok"
    fi

    echo ""

    if systemctl is-active --quiet nginx; then
        echo "✅ Nginx işleýär"
    else
        echo "❌ Nginx işlemeýär"
    fi

    echo ""

    if [ -f "$NGINX_CONF" ]; then
        echo "✅ Config bar: $NGINX_CONF"
    else
        echo "❌ Config ýok"
    fi

    if [ -f "$SSL_DIR/fullchain.pem" ] && [ -f "$SSL_DIR/key.pem" ]; then
        echo "✅ SSL faýllary bar"
    else
        echo "❌ SSL faýllary ýok"
    fi
}

mods_menu() {
    while true
    do
        echo ""
        echo "=============================="
        echo " Esger Ghost Modlar"
        echo "=============================="
        echo "1. Goragy güýçlendirme"
        echo "2. Rugsatly IP goş"
        echo "3. Rugsatly IP sanawy görkez"
        echo "4. Goragy öçür"
        echo "0. Yza dolan"
        echo "=============================="
        read -rp "Saýla: " MOD_CHOICE

        case "$MOD_CHOICE" in
            1) enable_strong_protection ;;
            2) add_allowed_ip ;;
            3) show_allowed_ips ;;
            4) disable_strong_protection ;;
            0) return ;;
            *) echo "❌ Ýalňyş saýlaw" ;;
        esac
    done
}

show_logs() {
    echo ""
    echo "📜 Log görkezilýär. Çykmak üçin CTRL+C"
    touch "$ACCESS_LOG" "$ERROR_LOG"
    tail -f "$ERROR_LOG" "$ACCESS_LOG"
}

show_config() {
    echo ""
    echo "📄 Häzirki sazlama:"
    echo ""

    if [ -f "$NGINX_CONF" ]; then
        cat "$NGINX_CONF"
    else
        echo "❌ Sazlama tapylmady"
    fi
}

remove_proxy() {
    echo ""
    echo "🗑 Esger Ghost aýrylýar..."

    rm -f "$NGINX_LINK"
    rm -f "$NGINX_CONF"
    rm -rf "$SSL_DIR"
    rm -rf "$BASE_DIR"
    rm -f "$ACCESS_LOG" "$ERROR_LOG"

    if nginx -t; then
        systemctl restart nginx
        echo "✅ Hemmesi aýryldy"
    else
        echo "⚠️ Nginx sazlamasynda başga näsazlyk bar"
    fi
}

need_root

while true
do
    echo ""
    echo "============================"
    echo "Dos tg @Mr_Silco"
    echo "============================"
    echo "1. Gurnama et"
    echo "2. Log görkez"
    echo "3. Sazlamany görkez"
    echo "4. Aýyr"
    echo "5. Modlar"
    echo "6. Ýagdaý görkez"
    echo "0. Çyk"
    echo "============================"
    read -rp "Saýla: " CHOICE

    case "$CHOICE" in
        1) install_proxy ;;
        2) show_logs ;;
        3) show_config ;;
        4) remove_proxy ;;
        5) mods_menu ;;
        6) show_status ;;
        0) exit 0 ;;
        *) echo "❌ Ýalňyş saýlaw" ;;
    esac
done
