# Short prompt + N generated tokens (default 120), sampling the VRAM clock of every card every 3 s.
# Usage: short.py <label> [n_predict=120]. Appends results to $LOG (default ./llmbench.log).
import os, json,urllib.request,subprocess,threading,time,sys
p="<|turn>user\n서울의 골목에 대한 짧은 이야기를 써줘.<turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
samples=[]; done=False
def samp():
    while not done:
        o=subprocess.run(["nvidia-smi","--query-gpu=clocks.mem","--format=csv,noheader,nounits"],capture_output=True,text=True).stdout.split()
        samples.append(o); time.sleep(3)
th=threading.Thread(target=samp); th.start()
r=json.load(urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8080/completion",json.dumps({"prompt":p,"n_predict":int(sys.argv[2]) if len(sys.argv)>2 else 120,"cache_prompt":False,"temperature":0,"ignore_eos":True}).encode(),{"Content-Type":"application/json"}),timeout=900))
done=True; th.join()
t=r["timings"]
line=f"{sys.argv[1]} decode {t['predicted_n']} {t['predicted_per_second']:.2f} t/s | memclk samples " + " ".join("/".join(s) for s in samples[1:6])
print(line); open(os.environ.get("LOG","llmbench.log"),"a").write(time.strftime("%F %T ")+line+"\n")
