#!/usr/bin/env python3
# Sends the same long prompt to llama-server (127.0.0.1:8080) and generates 400 tokens, N times.
# Usage: llmbench.py <label> [runs=3]. Appends results to $LOG (default ./llmbench.log).
# The prompt is intentionally kept in Korean: it defines the 2,476-token measurement condition.
import os, json, sys, urllib.request, subprocess, time
label = sys.argv[1]; n = int(sys.argv[2]) if len(sys.argv) > 2 else 3
body = "\n".join(f"{i}. 서울의 {i}번째 골목에는 작은 서점과 오래된 찻집이 있고, 사람들은 저녁마다 그곳에 모여 하루 이야기를 나눈다." for i in range(1, 61))
prompt = "<|turn>user\n다음 글을 읽고, 이 동네를 배경으로 긴 단편 소설을 써줘.\n\n" + body + "<turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
for k in range(n):
    req = urllib.request.Request("http://127.0.0.1:8080/completion", json.dumps({
        "prompt": prompt, "n_predict": 400, "cache_prompt": False, "temperature": 0, "ignore_eos": True}).encode(),
        {"Content-Type": "application/json"})
    t = json.load(urllib.request.urlopen(req, timeout=900))["timings"]
    smi = subprocess.run(["nvidia-smi", "--query-gpu=temperature.gpu,power.draw", "--format=csv,noheader,nounits"],
                         capture_output=True, text=True).stdout.strip().replace("\n", " | ")
    line = f"{label} run{k+1} prompt {t['prompt_n']} tok {t['prompt_per_second']:.1f} t/s | decode {t['predicted_n']} tok {t['predicted_per_second']:.2f} t/s | smi {smi}"
    print(line, flush=True)
    open(os.environ.get("LOG", "llmbench.log"), "a").write(time.strftime("%F %T ") + line + "\n")
