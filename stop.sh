#!/bin/bash
# Stop the tunnel + sshd started by deploy.sh.
WORK_DIR="${WORK_DIR:-$HOME/.notebook-ssh}"
pkill -f "frpc -c $WORK_DIR/frpc.toml" 2>/dev/null && echo "frpc stopped"
if [ -f "$WORK_DIR/sshd/sshd.pid" ]; then
  kill "$(cat "$WORK_DIR/sshd/sshd.pid")" 2>/dev/null && echo "sshd stopped"
fi
