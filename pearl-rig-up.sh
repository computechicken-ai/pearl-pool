#!/usr/bin/env bash
# ============================================================
# pearl-rig-up.sh  --  ONE command to point any rig at YOUR Pearl pool.
# Run on any vast rig:   bash pearl-rig-up.sh
# Auto-detects vast instance id + GPU model. No per-rig editing.
# Safe to re-run: it kills old miners/reporters first (no stacking).
# ============================================================

# ---- your pool (the only things hardcoded; change here if your IP changes) ----
MAC_IP="173.239.94.174"
POOL_PORT="3333"
STATS_PORT="9101"
WALLET="prl1pslert7uwnue75e7kwgcx3438rlefyue74f336ls5f0yzemtxnpksesrw52"
SRB_VER="3.3.4"
SRB_DIR="/root/SRBMiner-Multi-3-3-4"
SRB_URL="https://github.com/doktor83/SRBMiner-Multi/releases/download/${SRB_VER}/SRBMiner-Multi-3-3-4-Linux.tar.gz"
API_PORT="21555"

echo "==> [1/6] killing any old miners / reporters (clean slate)"
pkill -9 -f alpha-miner    2>/dev/null
pkill -9 -f SRBMiner-MULTI  2>/dev/null
pkill -9 -f srb-report.sh   2>/dev/null
sleep 2

echo "==> [2/6] detecting this rig's vast id + GPU model"
# vast id: try common env vars, then the C.XXXXXXXX in the hostname, else 'rig'
VASTID="${CONTAINER_ID:-${VAST_CONTAINERLABEL:-}}"
VASTID="$(echo "$VASTID" | grep -oE '[0-9]{5,}' | head -1)"
if [ -z "$VASTID" ]; then
  VASTID="$(hostname | grep -oE '[0-9]{5,}' | head -1)"
fi
[ -z "$VASTID" ] && VASTID="$(date +%s | tail -c 7)"   # last-resort unique-ish

# GPU model from nvidia-smi -> compact tag like RTX5090, RTX4090, RTX3090
GPU_RAW="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1)"
GPU_TAG="$(echo "$GPU_RAW" | grep -oiE 'RTX *[0-9]{4} *(Ti|SUPER)?' | head -1 | tr -d ' ' | tr 'a-z' 'A-Z')"
[ -z "$GPU_TAG" ] && GPU_TAG="GPU"
NGPU="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | wc -l | tr -d ' ')"

WORKER="${GPU_TAG}-${VASTID}"
echo "    rig id:   $VASTID"
echo "    gpu:      $GPU_RAW  (x$NGPU)"
echo "    worker:   $WORKER"

echo "==> [3/6] ensuring SRBMiner is installed"
if [ ! -x "$SRB_DIR/SRBMiner-MULTI" ]; then
  cd /root
  curl -L -o srbminer.tar.gz "$SRB_URL" && tar xzf srbminer.tar.gz
fi
if [ ! -x "$SRB_DIR/SRBMiner-MULTI" ]; then
  echo "    ERROR: SRBMiner not found at $SRB_DIR after download. Check the URL/version."
  exit 1
fi

echo "==> [4/6] writing the reporter (pushes real hashrate to your Mac)"
cat > /root/srb-report.sh << 'REPEOF'
#!/usr/bin/env bash
MAC_IP="${MAC_IP:-173.239.94.174}"
STATS_PORT="${STATS_PORT:-9101}"
API_PORT="${API_PORT:-21555}"
WORKER="${WORKER:-$(hostname)}"
while true; do
  J="$(curl -s --max-time 4 http://127.0.0.1:${API_PORT}/ 2>/dev/null)"
  if [ -n "$J" ]; then
    python3 - "$J" "$WORKER" "$MAC_IP" "$STATS_PORT" << 'PYEOF'
import sys, json, urllib.request
raw, worker, mac, port = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
try:
    d = json.loads(raw); alg = d.get("algorithms",[{}])[0]
    hr = alg.get("hashrate",{}).get("gpu",{})
    total_hs = float(hr.get("total",0) or 0)
    ngpu = len([k for k in hr if k.startswith("gpu") and k!="total"])
    acc = sum((alg.get("gpu_accepted_shares",{}) or {}).values())
    rej = sum((alg.get("gpu_rejected_shares",{}) or {}).values())
    payload = json.dumps({"worker":worker,"hashrate_ths":total_hs/1e12,
                          "gpu":"","gpu_count":max(ngpu,1),"accepted":acc,"rejected":rej}).encode()
    req = urllib.request.Request(f"http://{mac}:{port}/report", data=payload,
                                 headers={"Content-Type":"application/json"})
    urllib.request.urlopen(req, timeout=4).read()
except Exception:
    pass
PYEOF
  fi
  sleep 15
done
REPEOF
chmod +x /root/srb-report.sh

echo "==> [5/6] starting the reporter (detached, survives logout)"
WORKER="$WORKER" MAC_IP="$MAC_IP" STATS_PORT="$STATS_PORT" API_PORT="$API_PORT" \
  nohup bash /root/srb-report.sh > /root/reporter.log 2>&1 &
echo "    reporter pid $!"

echo "==> [6/6] launching SRBMiner (foreground) -> pool ${MAC_IP}:${POOL_PORT}, worker ${WORKER}"
echo "    (Ctrl-C stops the miner; the reporter keeps running. Re-run this script to restart clean.)"
sleep 1
cd "$SRB_DIR"
exec ./SRBMiner-MULTI --algorithm pearlhash \
  --pool stratum+tcp://${MAC_IP}:${POOL_PORT} \
  --wallet ${WALLET} \
  --worker ${WORKER} \
  --api-enable --api-port ${API_PORT}
