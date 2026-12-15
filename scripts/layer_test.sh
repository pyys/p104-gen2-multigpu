#!/bin/bash
# Layer split test at Gen2 or Gen1. Usage: layer_test.sh <gen> (1 or 2). FINDINGS.md section 2.
# The prompt is intentionally kept in Korean (it defines the 2,476-token condition).
# SWITCH: path to p104_pcie_gen_unlock.py from sergey-automation/P104-Gen2-Linux (default ./p104_pcie_gen_unlock.py)
# DEVICES: PCI addresses to switch (default: every GPU listed by nvidia-smi)
G=$1
# Environment: MODEL (required, gguf path), LLAMA_SERVER (default llama-server), GPUS (default 0,1,2,3), LOG (default ./llmbench.log)
: "${MODEL:?set MODEL to the gguf path}"
LLAMA_SERVER=${LLAMA_SERVER:-llama-server}
GPUS=${GPUS:-0,1,2,3}
export LOG=${LOG:-$PWD/llmbench.log}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
SWITCH=${SWITCH:-./p104_pcie_gen_unlock.py}
DEVICES=${DEVICES:-$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader | sed -E 's/^[0-9A-Fa-f]{8}://' | tr A-F a-f)}
spd(){ for d in $DEVICES; do echo -n "$d $(lspci -vv -s $d | grep -oE 'LnkSta:[^,]*' | grep -oE '[0-9.]+GT/s') "; done; echo; }
# switch (up to 3 tries per card)
want=$([ "$G" = 2 ] && echo 5GT/s || echo 2.5GT/s)
for d in $DEVICES; do
  for t in 1 2 3; do
    [ "$(lspci -vv -s $d | grep -oE 'LnkSta:[^,]*' | grep -oE '[0-9.]+GT/s')" = "$want" ] && break
    python3 "$SWITCH" --gen $G --devices $d >> switch_layer.log 2>&1; sleep 2
  done
done
echo "link: $(spd)"
CUDA_VISIBLE_DEVICES=$GPUS setsid "$LLAMA_SERVER" \
  -m "$MODEL" -ngl 99 -c 40000 -np 1 \
  --host 127.0.0.1 --port 8080 --split-mode layer -ctk q8_0 -ctv q8_0 --cache-ram 4096 \
  --chat-template-kwargs '{"enable_thinking": false}' > layer_gen${G}_llama.log 2>&1 < /dev/null &
LP=$!
for i in $(seq 1 90); do sleep 5; curl -s localhost:8080/health | grep -q ok && break; kill -0 $LP 2>/dev/null || { echo "llama-server died"; tail -5 layer_gen${G}_llama.log; exit 1; }; done
echo "started in $((i*5)) s, VRAM $(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | paste -sd/)"
python3 - $G <<'PY'
import json, os, sys, urllib.request, subprocess, threading, time
g = sys.argv[1]
body = "\n".join(f"{i}. 서울의 {i}번째 골목에는 작은 서점과 오래된 찻집이 있고, 사람들은 저녁마다 그곳에 모여 하루 이야기를 나눈다." for i in range(1, 61))
prompt = "<|turn>user\n다음 글을 읽고, 이 동네를 배경으로 긴 단편 소설을 써줘.\n\n" + body + "<turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
for k in range(3):
    s = []; done = False
    def samp():
        while not done:
            s.append(subprocess.run(["nvidia-smi", "--query-gpu=clocks.mem", "--format=csv,noheader,nounits"], capture_output=True, text=True).stdout.split())
            time.sleep(3)
    th = threading.Thread(target=samp); th.start()
    t = json.load(urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8080/completion", json.dumps({
        "prompt": prompt, "n_predict": 200, "cache_prompt": False, "temperature": 0, "ignore_eos": True}).encode(),
        {"Content-Type": "application/json"}), timeout=1800))["timings"]
    done = True; th.join()
    low = sorted({i for row in s[1:] for i, v in enumerate(row) if v == "405"})
    line = (f"layer-gen{g} run{k+1} prompt {t['prompt_n']} {t['prompt_per_second']:.1f} t/s | decode {t['predicted_n']} "
            f"{t['predicted_per_second']:.2f} t/s | 405MHz GPU {low or 'none'} | samples " + " ".join("/".join(r) for r in s[1:7]))
    print(line, flush=True)
    open(os.environ["LOG"], "a").write(time.strftime("%F %T ") + line + "\n")
PY
kill $LP; sleep 5; kill -0 $LP 2>/dev/null && kill -9 $LP
echo "xid/aer: $(dmesg | grep -ciE 'NVRM: Xid|AER: (Corr|Uncorr)')"
