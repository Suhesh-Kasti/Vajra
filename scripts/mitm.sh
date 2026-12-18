#!/data/data/com.termux/files/usr/bin/bash
# ============================================================================
# mitm.sh - automated Android app MITM setup for Burp Suite
#
# Runs inside Termux on a rooted Android device. For each configured package it:
#   * updates frida / frida-server / objection if possible
#   * installs Burp's CA as a system CA (visible inside the app namespace)
#   * starts a transparent TLS relay to Burp (works for Flutter/Dart, which
#     ignores Android's global proxy)
#   * redirects the app's TCP/443 traffic to that relay with iptables
#   * attaches objection and disables Java/OkHttp SSL pinning
#   * reports whether pinning indicators were found in the APK
#
# Usage:
#   ./mitm.sh                 # start with the PACKAGES below
#   ./mitm.sh start pkg1 pkg2 # override packages for this run
#   ./mitm.sh status
#   ./mitm.sh stop            # kill frida/relay/objection, remove rules + CA
#   ./mitm.sh restart
#
# Test device only. SELinux is set permissive while running.
# ============================================================================
set -u

############################ USER CONFIG ######################################
# Burp listener (the PC running Burp)
BURP_IP="${BURP_IP:-10.19.69.107}"
BURP_PORT="${BURP_PORT:-18080}"

# Packages to intercept. Edit this array, or pass package names as arguments.
PACKAGES=(com.nmb.mobile)

# Optional: Android user id (work profile / secondary user), normally 0
ANDROID_USER="${ANDROID_USER:-0}"

# Local frida-server control port
FRIDA_PORT="${FRIDA_PORT:-27042}"

# Local transparent relay port (must not collide with Burp)
RELAY_PORT="${RELAY_PORT:-12345}"

# Destination ports to redirect. 443 is what matters for TLS.
REDIRECT_PORTS=(${REDIRECT_PORTS:-443})

# Reject QUIC/HTTP3 for the app so it falls back to TCP TLS (1 = yes)
BLOCK_QUIC="${BLOCK_QUIC:-1}"

# Try to update frida-server + objection on every start (1 = yes)
UPDATE_TOOLS="${UPDATE_TOOLS:-1}"

# Start each app before attaching objection (1 = yes)
AUTO_START_APPS="${AUTO_START_APPS:-1}"

# Restore SELinux to its original mode in ./mitm.sh stop (1 = yes)
RESTORE_SELINUX="${RESTORE_SELINUX:-1}"

# Clear Android's global proxy (we use iptables, not the system proxy)
CLEAR_GLOBAL_PROXY="${CLEAR_GLOBAL_PROXY:-1}"

# Optional PEM/DER file to use instead of downloading from Burp
# BURP_CA_FILE="/path/to/burp.pem"

# Working directory for logs, APK copies, helper scripts and PIDs
WORKDIR="${MITM_WORKDIR:-$HOME/.burp-mitm}"

# Per-app Frida scripts that must run at spawn time (root/anti-tamper apps).
# The script is started with `frida -f <pkg> -l <script>` instead of objection.
declare -A APP_HOOKS=()
APP_HOOKS["com.f1soft.nepalmobilebanking"]="$HOME/nbl_bypass.js"
[ -f /data/local/tmp/schizo/nbl_bypass.js ] && \
  APP_HOOKS["com.f1soft.nepalmobilebanking"]="/data/local/tmp/schizo/nbl_bypass.js"
###############################################################################

CMD="${1:-start}"
shift || true
if [ "$#" -gt 0 ]; then
  PACKAGES=("$@")
fi

TAG="mitm-$RELAY_PORT"
SELINUX_FILE="$WORKDIR/selinux.before"
RELAY_PID_FILE="$WORKDIR/relay.pid"
APKDIR="$WORKDIR/apks"
FRIDA_LOCAL="/data/local/tmp/frida-server"
IPT_BIN="$(command -v iptables 2>/dev/null || true)"
[ -n "$IPT_BIN" ] || IPT_BIN="/system/bin/iptables"

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------
log()  { printf '\033[1;32m[*]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
root_ok() { su -c 'id' 2>/dev/null | grep -q 'uid=0'; }

require_root() {
  root_ok || die "Root is required (Magisk su)."
}

# ---------------------------------------------------------------------------
# Tooling
# ---------------------------------------------------------------------------
ensure_tools() {
  local need_pkgs=()
  for c in python3 pip curl openssl unzip grep awk sed tmux; do
    have "$c" || need_pkgs+=("$c")
  done
  if [ "${#need_pkgs[@]}" -gt 0 ]; then
    log "Installing base tools: ${need_pkgs[*]}"
    yes | pkg install -y python python-pip curl openssl unzip tmux >/dev/null 2>&1 || \
      warn "pkg install reported errors; continuing"
  fi
  if ! have frida || ! have frida-ps; then
    log "Installing frida + frida-python (Termux root-repo)"
    pkg install -y frida frida-python >/dev/null 2>&1 || die "Could not install frida"
  fi
  if ! have objection; then
    log "Installing objection"
    pip install --no-deps --no-cache-dir objection >/dev/null 2>&1 || die "Could not install objection"
  fi
  # objection's pure-python dependencies
  pip install --no-cache-dir click delegator-py flask litecli packaging \
    prompt-toolkit pygments requests semver setuptools tabulate >/dev/null 2>&1 || true
}

update_tools() {
  [ "$UPDATE_TOOLS" = "1" ] || { log "Tool update disabled"; return; }
  log "Checking for frida / objection updates..."
  yes | pkg update -y >/dev/null 2>&1 || true
  apt-get install -y --only-upgrade frida frida-python python >/dev/null 2>&1 || true
  if pip install --upgrade --no-deps --no-cache-dir objection >/dev/null 2>&1; then
    log "objection updated"
  else
    warn "objection update failed (offline?); using installed version"
  fi
  # dependencies for a fresh objection version
  pip install --no-cache-dir click delegator-py flask litecli packaging \
    prompt-toolkit pygments requests semver setuptools tabulate >/dev/null 2>&1 || true
  log "frida CLI: $(frida --version 2>/dev/null || echo missing)"
  log "objection: $(objection version 2>/dev/null | tail -1 || echo missing)"
}

# ---------------------------------------------------------------------------
# Frida server
# ---------------------------------------------------------------------------
frida_arch() {
  case "$(getprop ro.product.cpu.abi)" in
    arm64-v8a) echo "arm64" ;;
    armeabi-v7a|armeabi) echo "arm" ;;
    x86_64) echo "x86_64" ;;
    x86) echo "x86" ;;
    *) return 1 ;;
  esac
}

frida_kill() {
  local n lpid
  for n in frida-server frida-server-17 frida-server-17.30.1; do
    su -c "killall -9 '$n' 2>/dev/null" || true
  done
  lpid="$(su -c "ss -tlnp 2>/dev/null | grep ':$FRIDA_PORT ' | sed -n 's/.*pid=\\([0-9]*\\).*/\\1/p' | head -n1")"
  if [ -n "$lpid" ]; then
    su -c "kill -9 $lpid" 2>/dev/null || true
  fi
}

frida_server_setup() {
  local ver arch asset localbin url i
  ver="$(frida --version)" || die "frida CLI not found"
  arch="$(frida_arch)" || die "Unsupported ABI: $(getprop ro.product.cpu.abi)"
  asset="android-$arch"
  localbin="$WORKDIR/frida-server-$ver-$asset"
  mkdir -p "$WORKDIR"

  if [ ! -x "$localbin" ] || [ "$("$localbin" --version 2>/dev/null)" != "$ver" ]; then
    url="https://github.com/frida/frida/releases/download/$ver/frida-server-$ver-$asset.xz"
    log "Downloading frida-server $ver ($asset)..."
    if ! curl -fL --retry 2 --connect-timeout 20 -o "$localbin.xz" "$url"; then
      die "Could not download $url"
    fi
    unxz -f "$localbin.xz" || die "Could not decompress frida-server"
    chmod 755 "$localbin"
  fi

  local runbin="/data/local/tmp/frida-server-$ver"
  log "Installing frida-server $ver"
  frida_kill
  su -c "rm -f '$runbin'" || true
  for i in {1..10}; do
    if su -c "ss -tln 2>/dev/null | grep -q ':$FRIDA_PORT '"; then
      sleep 1
    else
      break
    fi
  done
  su -c "cp '$localbin' '$runbin'; chmod 755 '$runbin'; ln -sfn '$runbin' '$FRIDA_LOCAL'" || \
    die "Could not install frida-server"
  su -c "nohup '$runbin' -l 0.0.0.0:$FRIDA_PORT >'$WORKDIR/frida-server.log' 2>&1 &" || \
    die "Could not start frida-server"
  for i in {1..10}; do
    su -c "ss -tln 2>/dev/null | grep -q ':$FRIDA_PORT '" && break
    sleep 1
  done
  if ! frida-ps -H "127.0.0.1:$FRIDA_PORT" >/dev/null 2>&1; then
    warn "frida-server is not answering on :$FRIDA_PORT"
    su -c "tail -n 20 '$WORKDIR/frida-server.log'" 2>/dev/null || true
  else
    log "frida-server $ver ready on :$FRIDA_PORT"
  fi
}

# ---------------------------------------------------------------------------
# SELinux
# ---------------------------------------------------------------------------
selinux_mode() {
  su -c 'getenforce' 2>/dev/null | tr -d '\r' || getenforce 2>/dev/null || echo Unknown
}

selinux_permissive() {
  local cur
  cur="$(selinux_mode)"
  [ -f "$SELINUX_FILE" ] || echo "$cur" > "$SELINUX_FILE"
  if [ "$cur" != "Permissive" ]; then
    su -c 'setenforce 0' 2>/dev/null || warn "setenforce 0 failed"
    log "SELinux: $(selinux_mode)"
  fi
}

# ---------------------------------------------------------------------------
# Burp CA
# ---------------------------------------------------------------------------
burp_ca_fetch() {
  local der="$WORKDIR/burp.der" pem="$WORKDIR/burp.pem"
  mkdir -p "$WORKDIR"
  if [ -n "${BURP_CA_FILE:-}" ] && [ -f "$BURP_CA_FILE" ]; then
    cp "$BURP_CA_FILE" "$der"
    log "Using CA file: $BURP_CA_FILE"
  else
    log "Fetching Burp CA from http://$BURP_IP:$BURP_PORT"
    curl -sS -m 15 -x "http://$BURP_IP:$BURP_PORT" http://burp/cert -o "$der" || \
      die "Could not fetch Burp's CA. Is Burp listening on $BURP_IP:$BURP_PORT?"
  fi
  # Burp serves DER; always write a PEM for Android's CA store.
  if head -c 40 "$der" 2>/dev/null | grep -q 'BEGIN CERTIFICATE'; then
    cp "$der" "$pem"
  else
    openssl x509 -inform DER -in "$der" -out "$pem" >/dev/null 2>&1 || \
      die "Downloaded CA is not a valid certificate"
  fi
  grep -q 'BEGIN CERTIFICATE' "$pem" 2>/dev/null || die "Invalid CA PEM"
  openssl x509 -in "$pem" -noout -subject >/dev/null 2>&1 || die "Invalid CA PEM"
}

burp_ca_install() {
  local pem="$WORKDIR/burp.pem" hash rootsh
  [ -f "$pem" ] || die "Burp CA missing"
  hash="$(openssl x509 -in "$pem" -noout -subject_hash_old | head -n1)"
  [ -n "$hash" ] || die "Could not compute CA hash"
  CA_HASH="$hash"

  rootsh="$WORKDIR/install_ca.sh"
  cat > "$rootsh" <<EOF
#!/system/bin/sh
SYS=/system/etc/security/cacerts
APEX=/apex/com.android.conscrypt/cacerts
OVER=/data/local/tmp/mitm-ca-overlay
OVER_APEX=/data/local/tmp/mitm-ca-apex
HASH="$hash"
PEM="$pem"

rm -rf "\$OVER" "\$OVER_APEX"
mkdir -p "\$OVER" "\$OVER_APEX"

# Build a complete store: current system certs + APEX certs + Burp CA.
cp "\$SYS"/* "\$OVER"/ 2>/dev/null || true
cp "\$APEX"/* "\$OVER"/ 2>/dev/null || true
cp "\$PEM" "\$OVER/\$HASH.0"
cp "\$APEX"/* "\$OVER_APEX"/ 2>/dev/null || true
cp "\$PEM" "\$OVER_APEX/\$HASH.0"
chmod 644 "\$OVER"/* "\$OVER_APEX"/* 2>/dev/null || true
chcon -R u:object_r:system_security_cacerts_file:s0 "\$OVER" "\$OVER_APEX" 2>/dev/null || true

# System store used by Flutter/Dart: replace whatever is mounted with a
# populated tmpfs. A lazy unmount is needed on Android 14+ where the boot
# mount can leave the mountpoint in a stale state.
umount -l "\$SYS" 2>/dev/null || true
mount -t tmpfs tmpfs "\$SYS" 2>/dev/null || mount -o bind "\$OVER" "\$SYS" 2>/dev/null || true
cp "\$OVER"/* "\$SYS"/ 2>/dev/null || true
chmod 644 "\$SYS"/* 2>/dev/null || true
chcon -R u:object_r:system_security_cacerts_file:s0 "\$SYS" 2>/dev/null || true

# APEX/Conscrypt store used by Java/OkHttp/Firebase.
if [ -d "\$APEX" ]; then
  if ! mount | grep -q "mitm-ca-apex on \$APEX"; then
    umount -l "\$APEX" 2>/dev/null || true
    mount -o bind "\$OVER_APEX" "\$APEX" 2>/dev/null || \
      mount -t tmpfs tmpfs "\$APEX" 2>/dev/null || true
    cp "\$OVER_APEX"/* "\$APEX"/ 2>/dev/null || true
    chmod 644 "\$APEX"/* 2>/dev/null || true
    chcon -R u:object_r:system_security_cacerts_file:s0 "\$APEX" 2>/dev/null || true
  fi
fi
EOF

  if su --help 2>&1 | grep -q -- '--target'; then
    su -t 0 -c "sh '$rootsh'" || warn "CA mount failed in global namespace"
  else
    su -c "sh '$rootsh'" || warn "CA mount failed"
  fi

  if su -c "test -f /system/etc/security/cacerts/$hash.0" 2>/dev/null; then
    log "Burp CA installed as system CA ($hash.0)"
  else
    warn "System CA was not installed; TLS interception will fail"
  fi
}

# ---------------------------------------------------------------------------
# Transparent relay (Burp HTTP proxy, SNI-aware CONNECT)
# ---------------------------------------------------------------------------
relay_write() {
  cat > "$WORKDIR/burp_relay.py" <<'PY'
#!/usr/bin/env python3
import os, socket, struct, threading, select

BURP = (os.environ.get("BURP_IP", "192.168.1.34"),
        int(os.environ.get("BURP_PORT", "8080")))
LISTEN = ("127.0.0.1", int(os.environ.get("RELAY_PORT", "12345")))
LOG = os.environ.get("RELAY_LOG", "/data/data/com.termux/files/home/burp_relay.log")
_lock = threading.Lock()

def log(msg):
    with _lock:
        try:
            with open(LOG, "a") as f:
                f.write(msg + "\n")
        except Exception:
            pass

def original_dst(s):
    try:
        data = s.getsockopt(socket.SOL_IP, 80, 16)
        port = struct.unpack("!H", data[2:4])[0]
        ip = socket.inet_ntoa(data[4:8])
        return ip, port
    except Exception as e:
        log("original_dst error: %r" % (e,))
        return None, None

def parse_sni(data):
    try:
        if len(data) < 6 or data[0] != 0x16:
            return None
        p = 5
        if data[p] != 0x01:
            return None
        p += 4
        p += 2 + 32
        sid_len = data[p]
        p += 1 + sid_len
        cs_len = int.from_bytes(data[p:p+2], "big")
        p += 2 + cs_len
        comp_len = data[p]
        p += 1 + comp_len
        ext_total = int.from_bytes(data[p:p+2], "big")
        p += 2
        end = min(p + ext_total, len(data))
        while p + 4 <= end:
            etype = int.from_bytes(data[p:p+2], "big")
            elen = int.from_bytes(data[p+2:p+4], "big")
            p += 4
            if etype == 0 and p + 5 <= end:
                ntype = data[p+2]
                nlen = int.from_bytes(data[p+3:p+5], "big")
                if ntype == 0 and p + 5 + nlen <= end:
                    return data[p+5:p+5+nlen].decode("ascii", "ignore")
            p += elen
    except Exception as e:
        log("sni parse error: %r" % (e,))
    return None

def read_hello(c):
    data = b""
    try:
        while len(data) < 5:
            chunk = c.recv(5 - len(data))
            if not chunk:
                return data
            data += chunk
        if data[0] != 0x16:
            rec_len = int.from_bytes(data[3:5], "big")
            while len(data) < 5 + rec_len:
                chunk = c.recv(5 + rec_len - len(data))
                if not chunk:
                    break
                data += chunk
            return data
        rec_len = int.from_bytes(data[3:5], "big")
        need = 5 + rec_len
        while len(data) < need:
            chunk = c.recv(need - len(data))
            if not chunk:
                break
            data += chunk
    except Exception as e:
        log("read_hello error: %r" % (e,))
    return data

def splice(a, b):
    try:
        while True:
            r, _, _ = select.select([a, b], [], [], 300)
            if not r:
                break
            for s in r:
                chunk = s.recv(65536)
                if not chunk:
                    return
                (b if s is a else a).sendall(chunk)
    except Exception:
        pass
    finally:
        for s in (a, b):
            try:
                s.close()
            except Exception:
                pass

def handle(c):
    ip, port = original_dst(c)
    if not ip:
        c.close()
        return
    hello = read_hello(c)
    sni = parse_sni(hello) or ip
    log("conn %s:%d hello_len=%d sni=%r" % (ip, port, len(hello), sni))
    try:
        u = socket.create_connection(BURP, timeout=15)
        req = ("CONNECT %s:%d HTTP/1.1\r\nHost: %s:%d\r\n"
               "Proxy-Connection: keep-alive\r\n\r\n" % (sni, port, sni, port))
        u.sendall(req.encode())
        resp = b""
        while b"\r\n\r\n" not in resp:
            chunk = u.recv(4096)
            if not chunk:
                break
            resp += chunk
        status = resp.split(b"\r\n", 1)[0]
        if b" 200 " not in status:
            log("CONNECT %s:%d rejected: %r" % (sni, port, status))
            u.close(); c.close(); return
        if hello:
            u.sendall(hello)
        splice(c, u)
    except Exception as e:
        log("relay error %s:%d: %r" % (sni, port, e))
        try:
            c.close()
        except Exception:
            pass

def main():
    open(LOG, "w").close()
    log("relay %s:%d -> %s:%d" % (LISTEN[0], LISTEN[1], BURP[0], BURP[1]))
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(LISTEN)
    srv.listen(200)
    while True:
        c, _ = srv.accept()
        threading.Thread(target=handle, args=(c,), daemon=True).start()

if __name__ == "__main__":
    main()
PY
  chmod 700 "$WORKDIR/burp_relay.py"
}

relay_start() {
  local oldpid
  mkdir -p "$WORKDIR"
  relay_write
  if [ -f "$RELAY_PID_FILE" ]; then
    oldpid="$(cat "$RELAY_PID_FILE" 2>/dev/null || true)"
    [ -n "$oldpid" ] && kill "$oldpid" 2>/dev/null || true
    rm -f "$RELAY_PID_FILE"
  fi
  BURP_IP="$BURP_IP" BURP_PORT="$BURP_PORT" RELAY_PORT="$RELAY_PORT" \
  RELAY_LOG="$WORKDIR/relay.log" nohup python3 "$WORKDIR/burp_relay.py" \
    >"$WORKDIR/relay.out" 2>&1 &
  echo $! > "$RELAY_PID_FILE"
  sleep 1
  if su -c "ss -tln 2>/dev/null | grep -q ':$RELAY_PORT '"; then
    log "Transparent relay listening on 127.0.0.1:$RELAY_PORT -> $BURP_IP:$BURP_PORT"
  else
    warn "Relay did not start; see $WORKDIR/relay.out"
    cat "$WORKDIR/relay.out" 2>/dev/null || true
  fi
}

# ---------------------------------------------------------------------------
# iptables
# ---------------------------------------------------------------------------
iptables_clean() {
  local sh="$WORKDIR/clean_iptables.sh"
  cat > "$sh" <<EOF
#!/system/bin/sh
IPT="$IPT_BIN"
TAG="$TAG"
\$IPT -t nat -S OUTPUT 2>/dev/null | while IFS= read -r line; do
  case "\$line" in
    *"\$TAG"*) eval "\$IPT -t nat \${line/-A /-D }" >/dev/null 2>&1 ;;
  esac
done
# QUIC reject rules live in the filter table
\$IPT -S OUTPUT 2>/dev/null | while IFS= read -r line; do
  case "\$line" in
    *"\$TAG"*) eval "\$IPT \${line/-A /-D }" >/dev/null 2>&1 ;;
  esac
done
EOF
  su -c "sh '$sh'" 2>/dev/null || true
}

get_uid() {
  local pkg="$1" uid
  uid="$(su -c "pm list packages -U --user $ANDROID_USER '$pkg'" 2>/dev/null | \
        awk -F'uid:' '/uid:/{print $2; exit}')"
  if [ -z "$uid" ]; then
    uid="$(su -c "dumpsys package '$pkg'" 2>/dev/null | \
          sed -n 's/.*userId=\([0-9]*\).*/\1/p' | head -n1)"
  fi
  [ -n "$uid" ] || return 1
  echo "$uid"
}

get_pid() {
  su -c "pidof '$1'" 2>/dev/null | awk '{print $1}'
}

iptables_setup() {
  local pkg uid port
  for pkg in "${PACKAGES[@]}"; do
    if ! su -c "pm path '$pkg'" >/dev/null 2>&1; then
      warn "Package not installed: $pkg"
      continue
    fi
    uid="$(get_uid "$pkg")" || { warn "Could not find UID for $pkg"; continue; }
    for port in "${REDIRECT_PORTS[@]}"; do
      log "Redirecting uid $uid ($pkg) tcp/$port -> 127.0.0.1:$RELAY_PORT"
      su -c "$IPT_BIN -t nat -A OUTPUT -p tcp -m owner --uid-owner $uid \
        ! -d 127.0.0.0/8 -m comment --comment '$TAG' --dport $port \
        -j REDIRECT --to-ports $RELAY_PORT" || \
        warn "iptables rule failed for $pkg:$port"
    done
    if [ "$BLOCK_QUIC" = "1" ]; then
      su -c "$IPT_BIN -A OUTPUT -p udp -m owner --uid-owner $uid --dport 443 \
        -m comment --comment '$TAG' -j REJECT" 2>/dev/null || true
    fi
  done
}

# ---------------------------------------------------------------------------
# Pinning detection
# ---------------------------------------------------------------------------
detect_pinning() {
  local pkg="$1" apkdir="$APKDIR/$pkg" paths path i apk
  local java_pin=0 flutter_pin=0 is_flutter=0
  rm -rf "$apkdir"; mkdir -p "$apkdir"

  paths="$(su -c "pm path '$pkg'" 2>/dev/null | sed 's/^package://')"
  [ -n "$paths" ] || { warn "No APK path for $pkg"; PINNING="unknown"; return; }

  i=0
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    i=$((i+1))
    apk="$apkdir/$i.apk"
    su -c "cat '$path'" > "$apk" 2>/dev/null || continue
    unzip -l "$apk" 2>/dev/null | grep -q 'libflutter.so' && is_flutter=1

    # Manifest network-security-config pins
    if unzip -l "$apk" 2>/dev/null | grep -q 'network_security_config'; then
      if unzip -p "$apk" 'res/xml/network_security_config*' 2>/dev/null | \
           grep -a -q -E 'pin-set|sha256/'; then
        java_pin=1
      fi
    fi
    # Java / OkHttp / TrustKit
    if unzip -p "$apk" 'classes*.dex' 2>/dev/null | \
         grep -a -q -E 'CertificatePinner|TrustKit|sslPinning|ssl_pinning|sha256/[A-Za-z0-9+/=]{20,}'; then
      java_pin=1
    fi
    # Flutter native pinning indicators
    if unzip -p "$apk" 'lib/*/libapp.so' 2>/dev/null | \
         grep -a -q -E 'sha256/[A-Za-z0-9+/=]{20,}|CertificatePinner|TrustKit|sslPinning|ssl_pinning|[A-Za-z0-9+/]{43}='; then
      flutter_pin=1
    fi
  done <<< "$paths"

  IS_FLUTTER="$is_flutter"
  if [ "$java_pin" = "1" ] && [ "$flutter_pin" = "1" ]; then
    PINNING="java+flutter"
  elif [ "$java_pin" = "1" ]; then
    PINNING="java"
  elif [ "$flutter_pin" = "1" ]; then
    PINNING="flutter"
  elif [ "$is_flutter" = "1" ]; then
    PINNING="none"
    log "Pinning check [$pkg]: none (Flutter app, no pinning indicators)"
  else
    PINNING="none"
    log "Pinning check [$pkg]: none"
  fi
  [ "$PINNING" = "none" ] && [ "$is_flutter" = "1" ] && \
    log "Flutter detected; system CA trust should be sufficient."
}

# ---------------------------------------------------------------------------
# App start + objection
# ---------------------------------------------------------------------------
start_app() {
  local pkg="$1" component pid i
  component="$(su -c "cmd package resolve-activity --brief '$pkg'" 2>/dev/null | tail -n1)"
  if [ -n "$component" ]; then
    su -c "am start -W -n '$component'" >/dev/null 2>&1 || true
  fi
  for i in {1..15}; do
    pid="$(get_pid "$pkg")"
    [ -n "$pid" ] && break
    sleep 1
  done
  [ -n "${pid:-}" ] || warn "App $pkg is not running"
  echo "${pid:-}"
}

check_app_ca() {
  local pkg="$1" pid="$2"
  [ -n "$pid" ] || return 1
  if su -c "nsenter -t $pid -m -- test -f /system/etc/security/cacerts/$CA_HASH.0" 2>/dev/null; then
    log "CA visible inside $pkg (pid $pid)"
  else
    warn "CA NOT visible inside $pkg's mount namespace; restart the app or check the mount"
  fi
}

objection_attach() {
  local pkg="$1" sess
  sess="mitm-$(echo "$pkg" | tr '.:' '__')"
  tmux kill-session -t "$sess" 2>/dev/null || true
  log "Attaching objection to $pkg (tmux: $sess)"
  tmux new-session -d -s "$sess" \
    "objection -N -h 127.0.0.1 -P $FRIDA_PORT -n '$pkg' explore" || \
    { warn "Could not start objection session for $pkg"; return; }
  sleep 5
  tmux send-keys -t "$sess" "android sslpinning disable" Enter
  sleep 4
  if tmux capture-pane -p -t "$sess" 2>/dev/null | grep -q 'Registering job'; then
    log "SSL pinning hooks installed for $pkg"
  else
    warn "Objection did not report installed hooks for $pkg (check: tmux attach -t $sess)"
  fi
}

# ---------------------------------------------------------------------------
# Status / stop
# ---------------------------------------------------------------------------
check_burp() {
  log "Checking Burp at $BURP_IP:$BURP_PORT..."
  curl -sS -m 8 -x "http://$BURP_IP:$BURP_PORT" -o /dev/null http://example.com || \
    die "Burp is not reachable at $BURP_IP:$BURP_PORT"
}

remove_burp_ca() {
  local chash
  if [ ! -f "$WORKDIR/burp.pem" ]; then
    warn "No cached Burp CA in $WORKDIR"
    return 0
  fi
  chash="$(openssl x509 -in "$WORKDIR/burp.pem" -noout -subject_hash_old 2>/dev/null | head -n1)"
  if [ -n "$chash" ]; then
    su -c "rm -f /system/etc/security/cacerts/$chash.0 /apex/com.android.conscrypt/cacerts/$chash.0" 2>/dev/null || true
    log "Removed Burp CA ($chash.0) from system stores"
  fi
}

do_tool_frida_start() {
  require_root
  ensure_tools
  selinux_permissive
  frida_server_setup
}

do_tool_frida_stop() {
  require_root
  frida_kill
  log "frida-server stopped"
}

do_tool_ca_install() {
  require_root
  ensure_tools
  burp_ca_fetch
  burp_ca_install
}

do_tool_ca_remove() {
  require_root
  remove_burp_ca
}

do_tool_selinux_permissive() {
  require_root
  su -c 'setenforce 0' 2>/dev/null || die "setenforce failed"
  log "SELinux: $(selinux_mode)"
}

do_tool_selinux_enforcing() {
  require_root
  su -c 'setenforce 1' 2>/dev/null || die "setenforce failed"
  log "SELinux: $(selinux_mode)"
}

do_tool_scan() {
  require_root
  mkdir -p "$APKDIR"
  local pkg
  for pkg in "${PACKAGES[@]}"; do
    log "=== $pkg ==="
    if su -c "pm path '$pkg'" >/dev/null 2>&1; then
      detect_pinning "$pkg"
    else
      warn "Not installed: $pkg"
    fi
  done
}

first_pkg() {
  if [ "${#PACKAGES[@]}" -gt 0 ]; then echo "${PACKAGES[0]}"; fi
}

apk_paths() {
  su -c "pm path '$1'" 2>/dev/null | sed 's/^package://'
}

pull_apks() {
  local pkg="$1" dir="$2" i=0 p
  mkdir -p "$dir"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    i=$((i+1))
    su -c "cat '$p'" > "$dir/$i.apk" 2>/dev/null || true
  done <<< "$(apk_paths "$pkg")"
}

do_tool_selinux_toggle() {
  require_root
  local cur
  cur="$(selinux_mode)"
  if [ "$cur" = "Permissive" ]; then
    su -c 'setenforce 1'
    log "SELinux -> Enforcing"
  else
    su -c 'setenforce 0'
    log "SELinux -> Permissive"
  fi
}

do_tool_frida_toggle() {
  require_root
  if su -c "ss -tln 2>/dev/null | grep -q ':$FRIDA_PORT '"; then
    frida_kill
    log "frida-server stopped"
  else
    have frida || ensure_tools
    selinux_permissive
    frida_server_setup
  fi
}

do_tool_ca_toggle() {
  require_root
  local h=9a5ba575
  if [ -f "$WORKDIR/burp.pem" ]; then
    h="$(openssl x509 -in "$WORKDIR/burp.pem" -noout -subject_hash_old 2>/dev/null | head -n1)"
  fi
  if su -c "test -f /system/etc/security/cacerts/$h.0" 2>/dev/null; then
    remove_burp_ca
  else
    burp_ca_fetch
    burp_ca_install
  fi
}

do_tool_objection() {
  require_root
  if ! su -c "ss -tln 2>/dev/null | grep -q ':$FRIDA_PORT '"; then
    have frida || ensure_tools
    selinux_permissive
    frida_server_setup
  fi
  local pkg pid
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  pid="$(get_pid "$pkg")"
  [ -n "$pid" ] || pid="$(start_app "$pkg")"
  objection_attach "$pkg"
}

do_tool_hook_start() {
  require_root
  if ! su -c "ss -tln 2>/dev/null | grep -q ':$FRIDA_PORT '"; then
    have frida || ensure_tools
    selinux_permissive
    frida_server_setup
  fi
  local pkg hook sess pid
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  hook="${APP_HOOKS[$pkg]:-}"
  if [ -z "$hook" ] || [ ! -f "$hook" ]; then
    hook="/data/local/tmp/schizo/root_bypass.js"
    [ -f "$hook" ] || hook="$HOME/root_bypass.js"
  fi
  [ -f "$hook" ] || die "No hook script found for $pkg"
  have tmux || die "tmux is required"
  sess="mitm-hook-$(echo "$pkg" | tr '.:' '__')"
  tmux kill-session -t "$sess" 2>/dev/null || true
  su -c "am force-stop '$pkg'" >/dev/null 2>&1 || true
  log "Spawning $pkg with $hook"
  tmux new-session -d -s "$sess" \
    "frida -H 127.0.0.1:$FRIDA_PORT -f '$pkg' -l '$hook'"
  sleep 6
  pid="$(get_pid "$pkg")"
  log "PID: ${pid:-not running}  session: $sess"
  check_app_ca "$pkg" "${pid:-}"
}

do_tool_hook_stop() {
  if have tmux; then
    tmux ls 2>/dev/null | awk -F: '/^mitm-hook-/{print $1}' | while read -r s; do
      tmux kill-session -t "$s" 2>/dev/null || true
    done
  fi
  log "Hook sessions stopped"
}

do_tool_denylist_add() {
  require_root
  local pkg
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  su -c "magisk --denylist add '$pkg'" 2>&1 || warn "Magisk denylist add failed"
}

do_tool_denylist_remove() {
  require_root
  local pkg
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  su -c "magisk --denylist rm '$pkg'" 2>&1 || warn "Magisk denylist remove failed"
}

do_tool_app_info() {
  require_root
  local pkg
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  echo "== $pkg =="
  su -c "dumpsys package '$pkg'" 2>/dev/null | grep -E 'versionName|versionCode|userId=|targetSdk|minSdk|firstInstallTime|lastUpdateTime|installerPackageName|flags=|pkgFlags|dataDir|codePath' | head -30
  echo "-- apk path --"
  apk_paths "$pkg"
  echo "-- badging --"
  local apk
  apk="$(apk_paths "$pkg" | head -1)"
  [ -n "$apk" ] && aapt dump badging "$apk" 2>/dev/null | grep -E 'package:|application-label:|launchable-activity:|native-code:' | head -6
}

do_tool_components() {
  require_root
  local pkg
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  su -c "dumpsys package '$pkg'" 2>/dev/null | \
    grep -E '^\s+(Activity|Service|Receiver|Provider)|exported=true|android\.intent\.action' | head -140
}

do_tool_permissions() {
  require_root
  local pkg
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  su -c "dumpsys package '$pkg'" 2>/dev/null | \
    sed -n '/requested permissions:/,/install permissions:/p' | head -120
}

do_tool_cert() {
  require_root
  local pkg apk
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  apk="$(apk_paths "$pkg" | head -1)"
  [ -n "$apk" ] || die "APK not found"
  apksigner verify --print-certs "$apk" 2>&1 | head -20
}

do_tool_secrets() {
  require_root
  local pkg dir f
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  dir="$WORKDIR/recon/$pkg"
  rm -rf "$dir"; pull_apks "$pkg" "$dir"
  echo "== possible secrets / URLs: $pkg =="
  for f in "$dir"/*.apk; do
    [ -f "$f" ] || continue
    unzip -p "$f" 'classes*.dex' 'assets/*' 'lib/*/libapp.so' 2>/dev/null | \
      grep -a -o -E 'https?://[A-Za-z0-9._:/?=&%-]+|AIza[0-9A-Za-z_-]{35}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]+PRIVATE KEY-----|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}' | \
      sort -u | head -100
  done
}

do_tool_strings() {
  require_root
  local pkg dir f
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  dir="$WORKDIR/recon/$pkg"
  rm -rf "$dir"; pull_apks "$pkg" "$dir"
  echo "== hosts / endpoints: $pkg =="
  for f in "$dir"/*.apk; do
    [ -f "$f" ] || continue
    unzip -p "$f" 'classes*.dex' 'assets/*' 'lib/*/libapp.so' 2>/dev/null | \
      grep -a -o -E 'https?://[A-Za-z0-9._:/?=&%-]+|[a-z0-9.-]+\.(com|net|np|io|org)' | \
      sort -u | head -120
  done
}

do_tool_network() {
  require_root
  local pkg pid
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  pid="$(get_pid "$pkg")"
  [ -n "$pid" ] || die "$pkg is not running"
  echo "== sockets for $pkg (pid $pid) =="
  su -c "ss -tnp 2>/dev/null | grep 'pid=$pid' | head -60"
  su -c "ss -tlnp 2>/dev/null | grep 'pid=$pid' | head -20"
}

do_tool_rootcheck() {
  require_root
  echo "== device root indicators =="
  su -c '
    for p in /system/app/Superuser.apk /sbin/su /system/bin/su /system/xbin/su \
             /data/local/xbin/su /data/local/bin/su /data/adb/magisk /data/adb/modules \
             /system/xbin/daemonsu /system/bin/busybox; do
      [ -e "$p" ] && echo "FOUND $p"
    done
    echo "SELinux: $(getenforce)"
    echo "ro.build.tags: $(getprop ro.build.tags)"
    echo "ro.debuggable: $(getprop ro.debuggable)"
    echo "ro.secure: $(getprop ro.secure)"
    magisk -v 2>/dev/null || true
    ss -tln 2>/dev/null | grep -E ":27042|:12345" || true
    ps -A 2>/dev/null | grep -i frida || true
  '
}

do_tool_logcat() {
  require_root
  local pkg
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  su -c "logcat -d -v brief 2>/dev/null | grep -i '$pkg' | tail -120"
}


do_tool_deeplinks() {
  require_root
  local pkg apk
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  apk="$(apk_paths "$pkg" | head -1)"
  [ -n "$apk" ] || die "APK not found"
  echo "== deep links / exported intent filters: $pkg =="
  aapt dump xmltree "$apk" AndroidManifest.xml 2>/dev/null | \
    grep -E 'android.intent.action.VIEW|android.intent.action.SEND|android:scheme|android:host|android:pathPrefix|android:pathPattern|android:exported' | head -140
}

do_tool_pull_apk() {
  require_root
  local pkg dir p i=0
  pkg="$(first_pkg)"
  [ -n "$pkg" ] || die "Select a package first"
  dir="/sdcard/Download/VAJRA/apks"
  su -c "mkdir -p '$dir'" || die "Could not create $dir"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    i=$((i+1))
    su -c "cp '$p' '$dir/$pkg-$i.apk'" || warn "copy failed: $p"
  done <<< "$(apk_paths "$pkg")"
  log "APK copied to $dir"
  su -c "ls -la '$dir' | tail -5"
}

do_tool_denylist_status() {
  require_root
  echo "== Magisk DenyList =="
  su -c 'magisk --denylist status; magisk --denylist ls' 2>&1
}

do_tool_frida_detect() {
  require_root
  echo "== Frida surface =="
  su -c 'ss -tlnp 2>/dev/null | grep -E ":27042|frida" || echo "no frida listener"; ps -A 2>/dev/null | grep -i frida || true'
}

do_status() {
  mkdir -p "$WORKDIR"
  if [ -z "${CA_HASH:-}" ] && [ -f "$WORKDIR/burp.pem" ]; then
    CA_HASH="$(openssl x509 -in "$WORKDIR/burp.pem" -noout -subject_hash_old 2>/dev/null | head -n1)"
  fi
  echo "== config =="
  echo "Burp:       $BURP_IP:$BURP_PORT"
  echo "Packages:   ${PACKAGES[*]}"
  echo "Frida port: $FRIDA_PORT"
  echo "Relay port: $RELAY_PORT"
  echo "CA hash:    ${CA_HASH:-not computed}"
  echo
  echo "== tools =="
  echo "frida:      $(frida --version 2>/dev/null || echo missing)"
  echo "objection:  $(objection version 2>/dev/null | tail -1 || echo missing)"
  echo "frida-srv:  $("$FRIDA_LOCAL" --version 2>/dev/null || echo missing)"
  echo "SELinux:    $(selinux_mode)"
  echo
  echo "== processes =="
  su -c "ss -tlnp 2>/dev/null | grep -E ':$FRIDA_PORT|:$RELAY_PORT'" || true
  echo
  echo "== iptables ($TAG) =="
  su -c "$IPT_BIN -t nat -S OUTPUT 2>/dev/null | grep -- '$TAG'" || echo "  (none)"
  su -c "$IPT_BIN -S OUTPUT 2>/dev/null | grep -- '$TAG'" || true
  echo
  echo "== objection sessions =="
  tmux ls 2>/dev/null | grep '^mitm-' || echo "  (none)"
  echo
  echo "== apps =="
  local pkg uid pid
  for pkg in "${PACKAGES[@]}"; do
    uid="$(get_uid "$pkg" 2>/dev/null || echo '?')"
    pid="$(get_pid "$pkg")"
    echo "  $pkg uid=$uid pid=${pid:-not running}"
    if [ -n "$pid" ] && [ -n "${CA_HASH:-}" ]; then
      su -c "nsenter -t $pid -m -- test -f /system/etc/security/cacerts/$CA_HASH.0" 2>/dev/null && \
        echo "    CA: visible" || echo "    CA: NOT visible"
    fi
  done
  echo
  echo "== relay log (tail) =="
  tail -n 8 "$WORKDIR/relay.log" 2>/dev/null || echo "  (no log)"
}

do_stop() {
  mkdir -p "$WORKDIR"
  log "Stopping MITM setup..."
  local sess pid
  if have tmux; then
    tmux ls 2>/dev/null | awk -F: '/^mitm-/{print $1}' | while read -r sess; do
      tmux kill-session -t "$sess" 2>/dev/null || true
    done
  fi
  if [ -f "$RELAY_PID_FILE" ]; then
    pid="$(cat "$RELAY_PID_FILE" 2>/dev/null || true)"
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
    rm -f "$RELAY_PID_FILE"
  fi
  iptables_clean
  if root_ok; then
    frida_kill
    # Remove only the Burp CA. The system/APEX stores are left populated with
    # the platform roots; a reboot restores Android's original mount layout.
    if [ -f "$WORKDIR/burp.pem" ]; then
      local chash
      chash="$(openssl x509 -in "$WORKDIR/burp.pem" -noout -subject_hash_old 2>/dev/null | head -n1)"
      if [ -n "$chash" ]; then
        su -c "rm -f /system/etc/security/cacerts/$chash.0 /apex/com.android.conscrypt/cacerts/$chash.0" 2>/dev/null || true
        log "Removed Burp CA ($chash.0) from system stores"
      fi
    fi
    # Remove overlay directories that are not actively mounted.
    for d in /data/local/tmp/mitm-ca-overlay /data/local/tmp/mitm-ca-apex \
             /data/local/tmp/mitm-cacerts-system /data/local/tmp/mitm-cacerts-apex; do
      if ! su -t 0 -c "mount | grep -q '$d'"; then
        su -c "rm -rf '$d'" 2>/dev/null || true
      fi
    done
  fi
  if [ "$CLEAR_GLOBAL_PROXY" = "1" ]; then
    su -c 'settings put global http_proxy :0; settings delete global global_http_proxy_host; settings delete global global_http_proxy_port' >/dev/null 2>&1 || true
  fi
  if [ "$RESTORE_SELINUX" = "1" ] && [ -f "$SELINUX_FILE" ]; then
    local orig
    orig="$(cat "$SELINUX_FILE" 2>/dev/null || true)"
    if [ "$orig" = "Enforcing" ]; then
      su -c 'setenforce 1' 2>/dev/null || true
    fi
  fi
  log "Stopped. SELinux: $(selinux_mode)"
  log "Logs kept in $WORKDIR"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
do_start() {
  require_root
  mkdir -p "$WORKDIR" "$APKDIR"
  ensure_tools
  update_tools
  check_burp
  [ "$CLEAR_GLOBAL_PROXY" = "1" ] && \
    su -c 'settings put global http_proxy :0; settings delete global global_http_proxy_host; settings delete global global_http_proxy_port' >/dev/null 2>&1 || true

  # clean leftovers from a previous run
  iptables_clean
  if have tmux; then
    tmux ls 2>/dev/null | awk -F: '/^mitm-/{print $1}' | while read -r s; do
      tmux kill-session -t "$s" 2>/dev/null || true
    done
  fi

  selinux_permissive
  frida_server_setup
  burp_ca_fetch
  burp_ca_install
  relay_start
  iptables_setup

  local pkg pid
  for pkg in "${PACKAGES[@]}"; do
    echo
    log "=== $pkg ==="
    if ! su -c "pm path '$pkg'" >/dev/null 2>&1; then
      warn "Not installed: $pkg"
      continue
    fi
    detect_pinning "$pkg"
    local hook="${APP_HOOKS[$pkg]:-}"
    if [ -n "$hook" ] && [ -f "$hook" ]; then
      local hsess
      hsess="mitm-hook-$(echo "$pkg" | tr '.:' '__')"
      tmux kill-session -t "$hsess" 2>/dev/null || true
      su -c "am force-stop '$pkg'" >/dev/null 2>&1 || true
      log "Spawning $pkg with custom Frida hook: $hook"
      tmux new-session -d -s "$hsess" \
        "frida -H 127.0.0.1:$FRIDA_PORT -f '$pkg' -l '$hook'"
      sleep 7
      pid="$(get_pid "$pkg")"
      check_app_ca "$pkg" "${pid:-}"
      log "Custom hook session: $hsess"
      continue
    fi
    if [ "$AUTO_START_APPS" = "1" ]; then
      pid="$(start_app "$pkg")"
    else
      pid="$(get_pid "$pkg")"
    fi
    check_app_ca "$pkg" "${pid:-}"
    objection_attach "$pkg"
    if [ "$PINNING" = "flutter" ] || [ "$PINNING" = "java+flutter" ]; then
      warn "Flutter pinning indicators found in $pkg; objection only covers Java/OkHttp."
      warn "A version-specific BoringSSL hook may still be needed for native Dart pinning."
    fi
  done

  echo
  log "Ready. Burp: $BURP_IP:$BURP_PORT  (Proxy > HTTP history)"
  log "Relay log: tail -f $WORKDIR/relay.log"
  log "Status:    $0 status"
  log "Stop:      $0 stop"
}

case "$CMD" in
  start)   do_start ;;
  restart) do_stop; do_start ;;
  stop)    do_stop ;;
  status)  do_status ;;
  doctor)  do_status ;;
  burp)    check_burp ;;
  frida-start) do_tool_frida_start ;;
  frida-stop)  do_tool_frida_stop ;;
  frida-toggle) do_tool_frida_toggle ;;
  ca-install)  do_tool_ca_install ;;
  ca-remove)   do_tool_ca_remove ;;
  ca-toggle)   do_tool_ca_toggle ;;
  selinux-permissive) do_tool_selinux_permissive ;;
  selinux-enforcing)  do_tool_selinux_enforcing ;;
  selinux-toggle)     do_tool_selinux_toggle ;;
  scan)    do_tool_scan ;;
  objection-attach) do_tool_objection ;;
  hook-start) do_tool_hook_start ;;
  hook-stop)  do_tool_hook_stop ;;
  denylist-add)    do_tool_denylist_add ;;
  denylist-remove) do_tool_denylist_remove ;;
  app-info)   do_tool_app_info ;;
  components) do_tool_components ;;
  permissions) do_tool_permissions ;;
  cert)       do_tool_cert ;;
  secrets)    do_tool_secrets ;;
  strings)    do_tool_strings ;;
  network)    do_tool_network ;;
  rootcheck)  do_tool_rootcheck ;;
  logcat)     do_tool_logcat ;;
  deeplinks)  do_tool_deeplinks ;;
  pull-apk)   do_tool_pull_apk ;;
  denylist-status) do_tool_denylist_status ;;
  frida-detect)    do_tool_frida_detect ;;
  *)
    cat <<EOF
Usage: $0 {start|stop|restart|status|doctor|burp|
          frida-start|frida-stop|ca-install|ca-remove|
          selinux-permissive|selinux-enforcing|scan} [package ...]

Edit the CONFIG block at the top of this script (BURP_IP, PACKAGES, ...),
or pass package names for a one-off run.
EOF
    exit 1
    ;;
esac
