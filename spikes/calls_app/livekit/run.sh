#!/usr/bin/env bash
# Starts the spike LiveKit server. Usage: [PUBLISH_UDP=0] run.sh [node_ip]   (default node_ip 127.0.0.1)
# Writes livekit.local.yaml (gitignored): the API key/secret is generated only when the file is
# missing; node_ip is always rewritten from the argument. Container: yap-livekit-spike, loopback only.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
NODE_IP="${1:-127.0.0.1}"
IMAGE="livekit/livekit-server:v1.14.0"
NAME="yap-livekit-spike"
if [ ! -f "$DIR/livekit.local.yaml" ]; then
  cp "$DIR/livekit.yaml" "$DIR/livekit.local.yaml"
  sed -i "s|^keys: {}.*|keys:\n  APIspike$(openssl rand -hex 4): $(openssl rand -hex 32)|" "$DIR/livekit.local.yaml"
fi
sed -i "s|^  node_ip: .*|  node_ip: ${NODE_IP}|" "$DIR/livekit.local.yaml"
docker rm -f "$NAME" >/dev/null 2>&1 || true
# PUBLISH_UDP=0 leaves 17882/udp unpublished: experiment for "is ICE-TCP alone enough" (docs/spikes/calls.md).
UDP_PUBLISH=(-p 127.0.0.1:17882:17882/udp)
if [ "${PUBLISH_UDP:-1}" = "0" ]; then UDP_PUBLISH=(); fi
# Config goes in via env, not a bind mount: a bind mount failed with "permission denied" on this SELinux
# host (a :ro,Z mount would also work). Note that docker inspect then shows the secret.
docker run -d --name "$NAME" \
  -p 127.0.0.1:17880:17880/tcp \
  -p 127.0.0.1:17881:17881/tcp \
  "${UDP_PUBLISH[@]}" \
  -e LIVEKIT_CONFIG="$(cat "$DIR/livekit.local.yaml")" \
  "$IMAGE" >/dev/null
echo "started $NAME (node_ip $NODE_IP)"
