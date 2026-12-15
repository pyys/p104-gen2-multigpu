# Guide: PCIe Gen2 on Multi-GPU P104-100 for llama.cpp Tensor Parallelism

> Summary: [README.md](README.md). Korean translation: [GUIDE.ko.md](GUIDE.ko.md). If the two differ, this English version is authoritative.

This guide sets all four P104-100 cards to PCIe Gen2 x4 and runs llama.cpp tensor parallelism on them without the VRAM clock dropping.
The key point is the **start/stop order** in step 4 and 5. Applying only the driver patch and the link switch is not enough for tensor parallelism
(see [TROUBLESHOOTING.md](TROUBLESHOOTING.md)).

## 1. Verified environment

| Item | Value |
|---|---|
| Motherboard | Gigabyte X99P-SLI-CF (BIOS F23) |
| CPU | Intel Xeon E5-2690 v4 (14 cores / 28 threads, 1 socket) |
| PSU | PNC PARTNER EVEREST 1600AP (1600 W) |
| RAM | 16 GB (DDR4-2133 RDIMM 8 GB x2) |
| Storage | Crucial MX500 500 GB SATA SSD, on the chipset SATA controller (C610/X99, AHCI) |
| GPU | P104-100 8 GB x4, VBIOS 86.04.7A.00.19. All four directly on CPU root ports, link Gen1 x4 before the switch |
| OS / kernel | Ubuntu 24.04.5 / 6.8.0-155-generic |
| Driver | nvidia-driver-580 **580.196.07** (Ubuntu repository, DKMS) |
| CUDA / NCCL | 12.8 / 2.26.2 |
| llama.cpp | 465e49b9c, built with `GGML_CUDA_NCCL=ON` |
| Model | Gemma 4 31B Q6_K, `--split-mode tensor`, KV q8_0 |

Measurement: Gemma 4 31B Q6_K was run with `--split-mode tensor`, and VRAM clock, temperature, and power were sampled every 3 seconds.

The driver patch and Gen2 switch (steps 2 and 3) were also confirmed on a second server (GA-X99-UD4P, Xeon E5-2680 v4, driver 580.178.04, four other cards).

## 2. Patch the driver

The patch is from [WJNKAC/nvidia-p104-unlock-gen2-for-linux](https://github.com/WJNKAC/nvidia-p104-unlock-gen2-for-linux).
It stops the driver from returning the link to Gen1 during CUDA initialization by narrowing one range check (2 bytes).
Here it is applied to the DKMS source object instead of the built `.ko`, so a DKMS rebuild keeps it.

1) Find the 32-byte signature in `/usr/src/nvidia-<version>/nvidia/nv-kernel.o_binary`. It must match exactly once.

```
8d42ff415641554989fd41544531e4534883ed404889751089550c83f8020f87
```

| Driver | Signature offset | Bytes to change |
|---|---|---|
| 580.196.07 | `0x106aa6` | `+0x02 ff->fe` (`0x106aa8`), `+0x1d 02->01` (`0x106ac3`) |
| 580.178.04 | `0x106e96` | `+0x02 ff->fe` (`0x106e98`), `+0x1d 02->01` (`0x106eb3`) |

**Difference from the prior work.** The WJNKAC patch was written for 580.178.04. This guide uses 580.196.07. Between the two versions:

| Item | 580.178.04 (prior work) | 580.196.07 (this guide) |
|---|---|---|
| `nv-kernel.o_binary` md5 | `caa613d3...` | `ff57366e...` |
| 32-byte signature | identical | identical |
| Bytes changed by the patch | `ff->fe`, `02->01` | same |
| Signature offset in `nv-kernel.o_binary` | `0x106e96` | `0x106aa6` (-0x3f0) |
| Signature offset in the built `nvidia.ko` | `0x12d8d6` | `0x12d766` (-0x170) |

Only the location moved; the code at the patch site and the two bytes changed are the same.

2) Back up the original, patch, rebuild, reboot.

```
B=/usr/src/nvidia-580.196.07/nvidia/nv-kernel.o_binary
cp -p $B $B.orig
python3 - $B <<'PY'
import sys
p = sys.argv[1]; d = bytearray(open(p, 'rb').read())
sig = bytes.fromhex("8d42ff415641554989fd41544531e4534883ed404889751089550c83f8020f87")
assert d.count(sig) == 1
i = d.find(sig); d[i + 2] = 0xfe; d[i + 0x1d] = 0x01
open(p, 'wb').write(d); print("patched at", hex(i))
PY
dkms build -m nvidia -v 580.196.07 -k $(uname -r) --force
dkms install -m nvidia -v 580.196.07 -k $(uname -r) --force
reboot
```

3) Check: the new `nvidia.ko(.zst)` contains the patched pattern once and the original pattern zero times. After reboot, all cards are still Gen1 and normal.

## 3. Switch every card to Gen2

Use `p104_pcie_gen_unlock.py` from [sergey-automation/P104-Gen2-Linux](https://github.com/sergey-automation/P104-Gen2-Linux).
Do this while **no CUDA program is running**.

```
python3 p104_pcie_gen_unlock.py --gen 2 --devices 4b:00.0
lspci -vv -s 4b:00.0 | grep LnkSta      # repeat the command until "Speed 5GT/s"
```

On every card tested (8 of 8), the first run only opened the device capability and **the second run trained the link to 5 GT/s.**
Switch the cards one at a time and check each.

Bandwidth after the switch (512 MiB x 15, pinned, median, same on all cards):

| Link | H2D | D2H |
|---|---|---|
| Gen1 x4 | 0.815 GB/s | 0.839 GB/s |
| Gen2 x4 | 1.633 GB/s | 1.679 GB/s |

The switch does not survive a reboot. Run it again after each boot.

## 4. Start order

**Always in this order:**

1) Start the keepalive ([scripts/keepalive.py](scripts/keepalive.py)) on all cards used by the model.
2) Start llama-server and let it load the model.
3) Check that every card shows 5005 MHz VRAM clock.

```
CUDA_VISIBLE_DEVICES=<gpus> setsid python3 scripts/keepalive.py 0.005 &
CUDA_VISIBLE_DEVICES=<gpus> llama-server -m <model> -ngl 99 --split-mode tensor ... &
# after /health returns ok:
nvidia-smi --query-gpu=index,pstate,clocks.mem --format=csv,noheader
```

`keepalive.py` launches an empty kernel on each card every 5 ms (standard library + `libcuda`, no other dependency), so the cards stay in P0.

What to expect at each point (6 cycles):

| Point | VRAM clock |
|---|---|
| Right after keepalive starts | Often 405 MHz on one to four cards. This is normal at this point |
| Right after the model is loaded | 5005 MHz on all cards in 5 of 6 cycles |
| During the first request | The remaining card reached 5005 MHz in the other cycle |
| While serving | 5005 MHz on all cards |

The model load is what raises the clock; keepalive keeps it from dropping again. If a card still shows 405 MHz after the first request,
stop llama-server and keepalive and repeat steps 1-3.

## 5. Stop order

1) Stop llama-server.
2) Stop the keepalive.

Do not stop keepalive while the model is loaded. An idle card that falls to P8 can stick at 405 MHz when the next request brings it back to P0.

## 6. Results

Repeat test: the start order above, 3 minutes of continuous requests (2,476-token prompt + 200 generated tokens), then the stop order. Six cycles.

| Cycle | VRAM clock during test | Decode | Prefill |
|---|---|---|---|
| 1 | 5005 MHz (one card reached it during the first request) | 13.06-13.76 t/s | 196-207 t/s |
| 2 | 5005 MHz all samples | 13.02-13.63 t/s | 196-207 t/s |
| 3 | 5005 MHz all samples | 13.24-13.75 t/s | 196-207 t/s |
| 4 | 5005 MHz all samples | 13.51-13.80 t/s | 198-210 t/s |
| 5 | 5005 MHz all samples | 13.30-13.76 t/s | 197-208 t/s |
| 6 | 5005 MHz all samples | 13.36-13.80 t/s | 196-208 t/s |

Gen1 baseline on the same server and model: decode 12.37-12.78 t/s, prefill 146-153 t/s.
**Decode about +6%, prefill about +33%.** No Xid or AER errors.

`scripts/ka_cycle.sh` runs this test. Raw logs: [results/raw-44/](results/raw-44/).

## 7. Side effects and how to keep them small

| Side effect | Size | How to keep it small |
|---|---|---|
| Idle power | P8 about 7 W -> P0 about 50-58 W per card | Run keepalive only while a model is loaded (step 4 and 5) |
| VRAM | 87 MiB per card (keepalive context) | Lower `-c` if the model was near the VRAM limit. Gemma 4 31B Q6_K on 4 x 8 GB: `-c 40000` -> `-c 32768` |
| Heat | Peaks 82-88 C, software thermal slowdown at times on the two hottest cards | Same as Gen1 in this case. Decode stayed 13.3-13.8 t/s. Check airflow |

## 8. Revert

```
cp -p $B.orig $B
dkms build -m nvidia -v 580.196.07 -k $(uname -r) --force
dkms install -m nvidia -v 580.196.07 -k $(uname -r) --force
reboot
```

## 9. Notes

- Do not distribute patched driver files. Verify the signature and patch locally.
- Do not retrain the link while CUDA is in use.
- Verified scope: 6 cycles of 3 minutes on one server and one driver version. Long-running operation and automatic switching at boot were not tested.

## 10. Acknowledgments

- [WJNKAC/nvidia-p104-unlock-gen2-for-linux](https://github.com/WJNKAC/nvidia-p104-unlock-gen2-for-linux): the 2-byte driver patch used in step 2
- [sergey-automation/P104-Gen2-Linux](https://github.com/sergey-automation/P104-Gen2-Linux): the per-card Gen2 switching script used in step 3
- [Swederic/nvidia-p104-pcie-gen2-unlock (issue #2)](https://github.com/Swederic/nvidia-p104-pcie-gen2-unlock/issues/2): first report of the 405 MHz VRAM clock problem,
  and the CUDA keepalive observation that this workaround builds on
- [luandapipi91/P104Unlock](https://github.com/luandapipi91/P104Unlock): the LNKCTL2 autonomous speed bit hint checked in [TROUBLESHOOTING.md](TROUBLESHOOTING.md)
