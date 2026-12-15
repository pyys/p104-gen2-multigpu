#!/usr/bin/env python3
# GPU keepalive: launches an empty kernel on every visible card every INTERVAL seconds to hold P0 (P104 Gen2 405 MHz workaround).
# Usage: keepalive.py [interval_seconds=0.005]   Stop: kill <PID>
import ctypes as C, sys, threading, time
INTERVAL = float(sys.argv[1]) if len(sys.argv) > 1 else 0.005
PTX = b""".version 6.0
.target sm_61
.address_size 64
.visible .entry k() { ret; }
"""
cu = C.CDLL("libcuda.so.1")
def ok(r, what):
    if r != 0: raise SystemExit(f"{what} failed: {r}")
ok(cu.cuInit(0), "cuInit")
n = C.c_int(); ok(cu.cuDeviceGetCount(C.byref(n)), "cuDeviceGetCount")
def run(i):
    dev = C.c_int(); ok(cu.cuDeviceGet(C.byref(dev), i), "cuDeviceGet")
    ctx = C.c_void_p(); ok(cu.cuCtxCreate_v2(C.byref(ctx), 0, dev), "cuCtxCreate")
    mod = C.c_void_p(); ok(cu.cuModuleLoadData(C.byref(mod), C.c_char_p(PTX)), "cuModuleLoadData")
    fn = C.c_void_p(); ok(cu.cuModuleGetFunction(C.byref(fn), mod, b"k"), "cuModuleGetFunction")
    while True:
        ok(cu.cuLaunchKernel(fn, 1, 1, 1, 1, 1, 1, 0, None, None, None), "cuLaunchKernel")
        ok(cu.cuCtxSynchronize(), "cuCtxSynchronize")
        time.sleep(INTERVAL)
for i in range(n.value):
    threading.Thread(target=run, args=(i,), daemon=True).start()
print(f"keepalive: {n.value} GPUs, interval {INTERVAL}s", flush=True)
while True: time.sleep(3600)
