#!/bin/bash
# notebook-ssh-tunnel — one-command SSH access to an ephemeral notebook container.
#
#   cp config.env.example config.env   # fill in your frp server + auth
#   bash deploy.sh                     # that's it
#
# What it does:
#   1. gets frpc (local ./frpc if present, else downloads the frp release)
#   2. writes frpc.toml from your config.env
#   3. starts a key-only (or password) sshd on 127.0.0.1:$SSH_PORT, userspace —
#      no root, no system changes, everything lives in $WORK_DIR
#   4. starts frpc and verifies the tunnel registered
# Idempotent: safe to re-run after every container recycle.
set -u
cd "$(dirname "${BASH_SOURCE[0]}")"
[ -f config.env ] && set -a && . ./config.env && set +a

# ---- config (override in config.env or environment) -------------------------
FRP_VERSION="${FRP_VERSION:-0.72.0}"
FRP_SERVER_ADDR="${FRP_SERVER_ADDR:?set FRP_SERVER_ADDR in config.env (your frp server host)}"
FRP_SERVER_PORT="${FRP_SERVER_PORT:-7000}"
FRP_TOKEN="${FRP_TOKEN:-}"                 # frp auth token, if your server needs one
FRP_USER="${FRP_USER:-}"                   # frp account user, if your service needs one
PROXY_NAME="${PROXY_NAME:-notebook}"
REMOTE_PORT="${REMOTE_PORT:?set REMOTE_PORT in config.env (public port on the frp server)}"
SSH_PORT="${SSH_PORT:-6666}"               # local sshd port (loopback only)
SSH_USER="${SSH_USER:-$(whoami)}"
SSH_AUTH_MODE="${SSH_AUTH_MODE:-key}"      # key | password | both
SSH_PUBKEY="${SSH_PUBKEY:-}"               # your public key line (key mode)
SSH_PASSWORD="${SSH_PASSWORD:-}"          # login password (password mode, needs root/sudo)
WORK_DIR="${WORK_DIR:-$HOME/.notebook-ssh}"
# -----------------------------------------------------------------------------

BIN_DIR="$WORK_DIR/bin"; SSH_DIR="$WORK_DIR/sshd"; mkdir -p "$BIN_DIR" "$SSH_DIR"
ARCH="$(uname -m)"; [ "$ARCH" = "x86_64" ] && ARCH=amd64; [ "$ARCH" = "aarch64" ] && ARCH=arm64

echo "== [1/4] frpc =="
FRPC="$BIN_DIR/frpc"
if [ ! -x "$FRPC" ]; then
  if [ -x ./frpc ]; then
    cp ./frpc "$FRPC"   # offline path: drop a frpc binary next to this script
  else
    TARBALL="frp_${FRP_VERSION}_linux_${ARCH}.tar.gz"
    URL="https://github.com/fatedier/frp/releases/download/v${FRP_VERSION}/${TARBALL}"
    echo "downloading $URL"
    (curl -fL --progress-bar -o "$WORK_DIR/$TARBALL" "$URL" || wget -O "$WORK_DIR/$TARBALL" "$URL") \
      || { echo "ERROR: download failed. Put a frpc binary next to deploy.sh and re-run." >&2; exit 1; }
    tar -xzf "$WORK_DIR/$TARBALL" -C "$WORK_DIR" "frp_${FRP_VERSION}_linux_${ARCH}/frpc"
    cp "$WORK_DIR/frp_${FRP_VERSION}_linux_${ARCH}/frpc" "$FRPC"
  fi
fi
chmod +x "$FRPC"; "$FRPC" --version

echo "== [2/4] frpc.toml =="
{
  echo "serverAddr = \"$FRP_SERVER_ADDR\""
  echo "serverPort = $FRP_SERVER_PORT"
  [ -n "$FRP_USER" ] && echo "user = \"$FRP_USER\""
  if [ -n "$FRP_TOKEN" ]; then
    printf '\n[auth]\nmethod = "token"\ntoken = "%s"\n' "$FRP_TOKEN"
  fi
  printf '\n[[proxies]]\nname = "%s"\ntype = "tcp"\nlocalIP = "127.0.0.1"\nlocalPort = %s\nremotePort = %s\n' \
    "$PROXY_NAME" "$SSH_PORT" "$REMOTE_PORT"
} > "$WORK_DIR/frpc.toml"
chmod 600 "$WORK_DIR/frpc.toml"

echo "== [3/4] sshd on 127.0.0.1:$SSH_PORT =="
SSHD_BIN="$(command -v sshd || echo /usr/sbin/sshd)"
if [ ! -x "$SSHD_BIN" ]; then
  echo "sshd not found; trying to install openssh-server" >&2
  (sudo -n apt-get update && sudo -n apt-get install -y openssh-server) 2>&1 | tail -1 \
    || { echo "ERROR: install openssh-server first." >&2; exit 1; }
  SSHD_BIN="$(command -v sshd || echo /usr/sbin/sshd)"
fi
[ -f "$SSH_DIR/ssh_host_ed25519_key" ] || \
  ssh-keygen -t ed25519 -N "" -C "notebook-ssh" -f "$SSH_DIR/ssh_host_ed25519_key" -q

AUTH_LINES="PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes"
GENERATED_KEY=""
if [ "$SSH_AUTH_MODE" = "password" ] || [ "$SSH_AUTH_MODE" = "both" ]; then
  if [ -n "$SSH_PASSWORD" ]; then
    if [ "$(id -u)" = "0" ] || sudo -n true 2>/dev/null; then
      echo "$SSH_USER:$SSH_PASSWORD" | (sudo -n chpasswd 2>/dev/null || chpasswd)
      AUTH_LINES="PasswordAuthentication yes
KbdInteractiveAuthentication yes
PubkeyAuthentication yes"
      echo "password login enabled for user $SSH_USER"
    else
      echo "WARNING: password mode needs root/sudo (sshd must read shadow). Falling back to key-only." >&2
    fi
  else
    echo "WARNING: SSH_AUTH_MODE=$SSH_AUTH_MODE but SSH_PASSWORD is empty. Key-only." >&2
  fi
fi
if [ -n "$SSH_PUBKEY" ]; then
  echo "$SSH_PUBKEY" > "$SSH_DIR/authorized_keys"
elif [ "$SSH_AUTH_MODE" != "password" ]; then
  # no key given: generate one and show the private key ONCE
  [ -f "$SSH_DIR/client_key" ] || ssh-keygen -t ed25519 -N "" -C "notebook-ssh-client" -f "$SSH_DIR/client_key" -q
  cat "$SSH_DIR/client_key.pub" > "$SSH_DIR/authorized_keys"
  GENERATED_KEY="$SSH_DIR/client_key"
fi
SFTP_BIN="$(ls /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/lib/ssh/sftp-server 2>/dev/null | head -1)"
cat > "$SSH_DIR/sshd_config" <<EOF
Port $SSH_PORT
ListenAddress 127.0.0.1
Protocol 2
HostKey $SSH_DIR/ssh_host_ed25519_key
PidFile $SSH_DIR/sshd.pid
AuthorizedKeysFile $SSH_DIR/authorized_keys
$AUTH_LINES
StrictModes no
UsePAM no
${SFTP_BIN:+Subsystem sftp $SFTP_BIN}
EOF
if [ -f "$SSH_DIR/sshd.pid" ] && kill -0 "$(cat "$SSH_DIR/sshd.pid")" 2>/dev/null; then
  echo "sshd already running (pid $(cat "$SSH_DIR/sshd.pid"))"
else
  "$SSHD_BIN" -f "$SSH_DIR/sshd_config" -E "$SSH_DIR/sshd.log"; sleep 1
fi
if command -v ss >/dev/null 2>&1; then
  ss -tln 2>/dev/null | grep -q ":$SSH_PORT " \
    || { echo "ERROR: sshd not listening; see $SSH_DIR/sshd.log" >&2; exit 1; }
else
  (exec 3<>"/dev/tcp/127.0.0.1/$SSH_PORT" && head -c 20 <&3) 2>/dev/null | grep -q SSH \
    || { echo "ERROR: sshd not answering; see $SSH_DIR/sshd.log" >&2; exit 1; }
fi

echo "== [4/4] frpc =="
pkill -f "frpc -c $WORK_DIR/frpc.toml" 2>/dev/null; sleep 1
setsid nohup "$FRPC" -c "$WORK_DIR/frpc.toml" > "$WORK_DIR/frpc.log" 2>&1 &
sleep 5
if grep -q "start proxy success" "$WORK_DIR/frpc.log"; then
  echo "tunnel up: [$PROXY_NAME] $FRP_SERVER_ADDR:$REMOTE_PORT -> 127.0.0.1:$SSH_PORT"
else
  echo "WARNING: proxy not confirmed; last frpc log lines:" >&2
  tail -5 "$WORK_DIR/frpc.log" >&2
fi
echo
echo "Connect from your own machine:"
if [ -n "$GENERATED_KEY" ]; then
  echo "  (save this private key — it will not be shown again; it also stays at $GENERATED_KEY)"
  echo "-----"; cat "$GENERATED_KEY"; echo "-----"
  echo "  ssh -i <saved-key-file> -p $REMOTE_PORT $SSH_USER@$FRP_SERVER_ADDR"
elif [ "$SSH_AUTH_MODE" = "password" ]; then
  echo "  ssh -p $REMOTE_PORT $SSH_USER@$FRP_SERVER_ADDR   # then type your SSH_PASSWORD"
else
  echo "  ssh -i <your-private-key> -p $REMOTE_PORT $SSH_USER@$FRP_SERVER_ADDR"
fi
