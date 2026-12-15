#!/bin/bash
# keepalive cycle test: (idle P8) -> keepalive on -> load model -> 3-minute test -> stop llama-server -> keepalive off. 3 cycles.
# GUIDE.md steps 4-6. The prompt is intentionally kept in Korean (it defines the 2,476-token condition).
# Environment: MODEL (required, gguf path), LLAMA_SERVER (default llama-server), GPUS (default 0,1,2,3), LOG (default ./llmbench.log)
: "${MODEL:?set MODEL to the gguf path}"
LLAMA_SERVER=${LLAMA_SERVER:-llama-server}
GPUS=${GPUS:-0,1,2,3}
export LOG=${LOG:-$PWD/llmbench.log}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
mc(){ nvidia-smi --query-gpu=clocks.mem --format=csv,noheader,nounits | paste -sd/; }
ps_(){ nvidia-smi --query-gpu=pstate --format=csv,noheader | paste -sd/; }
wait_p8(){ for i in $(seq 1 30); do [ "$(ps_)" = "P8/P8/P8/P8" ] && return 0; sleep 2; done; return 1; }
for c in 1 2 3; do
  echo "===== cycle $c ($(date +%T))"
  wait_p8 && echo "idle: $(ps_) $(mc)" || echo "idle, not P8: $(ps_) $(mc)"
  CUDA_VISIBLE_DEVICES=$GPUS setsid python3 "$SCRIPT_DIR/keepalive.py" 0.005 >> keepalive.log 2>&1 < /dev/null &
  KP=$!; sleep 6
  echo "right after keepalive on: $(ps_) $(mc)"
  CUDA_VISIBLE_DEVICES=$GPUS setsid "$LLAMA_SERVER" \
    -m "$MODEL" -ngl 99 -c 32768 -np 1 \
    --host 127.0.0.1 --port 8080 --split-mode tensor -ctk q8_0 -ctv q8_0 --cache-ram 4096 \
    --chat-template-kwargs '{"enable_thinking": false}' > ka_cycle${c}_llama.log 2>&1 < /dev/null &
  LP=$!
  for i in $(seq 1 90); do sleep 5; curl -s localhost:8080/health | grep -q ok && break; kill -0 $LP 2>/dev/null || { echo "llama-server died"; break; }; done
  echo "right after load ($((i*5)) s): $(ps_) $(mc)"
  python3 - $c <<'PY'
import json, os, sys, urllib.request, subprocess, threading, time
c = sys.argv[1]
body = "\n".join(f"{i}. 서울의 {i}번째 골목에는 작은 서점과 오래된 찻집이 있고, 사람들은 저녁마다 그곳에 모여 하루 이야기를 나눈다." for i in range(1, 61))
prompt = "<|turn>user\n다음 글을 읽고, 이 동네를 배경으로 긴 단편 소설을 써줘.\n\n" + body + "<turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
s = []; done = False
def samp():
    while not done:
        s.append(subprocess.run(["nvidia-smi", "--query-gpu=clocks.mem", "--format=csv,noheader,nounits"], capture_output=True, text=True).stdout.split())
        time.sleep(3)
th = threading.Thread(target=samp); th.start()
t0 = time.time(); dec = []; pre = []
while time.time() - t0 < 180:
    t = json.load(urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8080/completion", json.dumps({
        "prompt": prompt, "n_predict": 200, "cache_prompt": False, "temperature": 0, "ignore_eos": True}).encode(),
        {"Content-Type": "application/json"}), timeout=900))["timings"]
    dec.append(t["predicted_per_second"]); pre.append(t["prompt_per_second"])
done = True; th.join()
bad = [i for i, row in enumerate(s) if "405" in row]
cards = sorted({j for row in s for j, v in enumerate(row) if v == "405"})
line = (f"cycle{c} test {time.time()-t0:.0f} s, {len(dec)} requests | prefill " + "/".join(f"{x:.0f}" for x in pre) +
        " | decode " + "/".join(f"{x:.2f}" for x in dec) + f" | {len(bad)} of {len(s)} samples contain 405 (GPU {cards or '-'})")
print(line, flush=True)
open(os.environ["LOG"], "a").write(time.strftime("%F %T ") + line + "\n")
PY
  kill $LP; for i in $(seq 1 10); do sleep 2; kill -0 $LP 2>/dev/null || break; done; kill -0 $LP 2>/dev/null && kill -9 $LP
  kill $KP; sleep 2; kill -0 $KP 2>/dev/null && kill -9 $KP
  echo "after test: llama-server and keepalive stopped"
done
wait_p8; echo "final idle: $(ps_) $(mc)"
echo "xid/aer: $(dmesg | grep -ciE 'NVRM: Xid|AER: (Corr|Uncorr)')"
