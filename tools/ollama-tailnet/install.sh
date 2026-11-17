#!/usr/bin/env bash
# Makes the Mac's Ollama reachable from the iPad on any network, over Tailscale only:
#   proxy.py runs at login (LaunchAgent) on 127.0.0.1:11435, and `tailscale serve` publishes it to the tailnet as
#   http://<this-mac>.<tailnet>.ts.net. Re-running is safe. Pass --uninstall to undo both.
set -euo pipefail

LABEL="com.cadenwarren.etch.ollama-proxy"
HERE="$(cd "$(dirname "$0")" && pwd)"
SUPPORT="$HOME/Library/Application Support/Etch"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/etch-ollama-proxy.log"
PORT=11435

if [[ "${1:-}" == "--uninstall" ]]; then
  echo "Stopping $LABEL and removing the tailnet serve on port 80"
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  [[ -f "$AGENT" ]] && mkdir -p "$SUPPORT/archive" && mv "$AGENT" "$SUPPORT/archive/$LABEL.$(date -u +%Y-%m-%dT%H-%M-%SZ).plist"
  tailscale serve --http=80 off || true
  exit 0
fi

command -v tailscale >/dev/null || { echo "tailscale CLI not found; install Tailscale for Mac first" >&2; exit 1; }
PYTHON="$(command -v python3)" || { echo "python3 not found" >&2; exit 1; }

mkdir -p "$SUPPORT" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
# The proxy runs from Application Support, so it keeps working when the repo moves or switches branches.
cp "$HERE/proxy.py" "$SUPPORT/ollama-proxy.py"

if [[ ! -s "$SUPPORT/ollama-token" ]]; then
  echo "No token at $SUPPORT/ollama-token: the proxy will accept any tailnet device."
  echo "Put the token from Etch's math settings there (one line, chmod 600) to require it."
fi

echo "Writing $AGENT"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PYTHON</string>
    <string>$SUPPORT/ollama-proxy.py</string>
    <string>--listen</string><string>127.0.0.1:$PORT</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>$LOG</string>
  <key>StandardOutPath</key><string>$LOG</string>
</dict>
</plist>
PLIST

echo "Restarting $LABEL"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT"

echo "Publishing 127.0.0.1:$PORT to the tailnet on port 80"
tailscale serve --yes --bg --http=80 "http://127.0.0.1:$PORT"

NAME="$(tailscale status --json | "$PYTHON" -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')"
for attempt in 1 2 3 4 5; do
  if curl -fs -o /dev/null "http://127.0.0.1:$PORT/api/version" -H "x-etch-token: $(cat "$SUPPORT/ollama-token" 2>/dev/null || true)"; then
    echo "Proxy is up. In Etch's math settings use: http://$NAME"
    exit 0
  fi
  sleep 1
done
echo "The proxy didn't answer on 127.0.0.1:$PORT; see $LOG" >&2
exit 1
