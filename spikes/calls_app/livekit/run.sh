#!/usr/bin/env bash
# Starts the spike LiveKit server. Usage: run.sh [node_ip]   (default node_ip 127.0.0.1)
# Generates livekit.local.yaml (gitignored) with a fresh 32-byte API secret, then runs the
# container named yap-livekit-spike bound to loopback only.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
NODE_IP="${1:-127.0.0.1}"
IMAGE="livekit/livekit-server:v1.14.0"
NAME="yap-livekit-spike"
if [ ! -f "$DIR/livekit.local.yaml" ]; then
  SECRET="$(openssl rand -hex 32)"
  cp "$DIR/livekit.yaml" "$DIR/livekit.local.yaml"
  sed -i "s|^keys: {}.*|keys:\n  APIspike$(openssl rand -hex 4): ${SECRET}|" "$DIR/livekit.local.yaml"
  sed -i "s|node_ip: 127.0.0.1 |node_ip: ${NODE_IP} |" "$DIR/livekit.local.yaml"
fi
docker rm -f "$NAME" >/dev/null 2>&1 || true
# PUBLISH_UDP=0 leaves 17882/udp unpublished: an experiment for "is ICE-TCP alone enough" (see docs/spikes/calls.md).
UDP_PUBLISH=(-p 127.0.0.1:17882:17882/udp)
if [ "${PUBLISH_UDP:-1}" = "0" ]; then UDP_PUBLISH=(); fi
docker run -d --name "$NAME" \
  -p 127.0.0.1:17880:17880/tcp \
  -p 127.0.0.1:17881:17881/tcp \
  "${UDP_PUBLISH[@]}" \
  -e LIVEKIT_CONFIG="$(cat "$DIR/livekit.local.yaml")" \
  "$IMAGE"
