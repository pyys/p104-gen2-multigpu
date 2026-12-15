# Findings

> Summary: [README.md](README.md). Method: [GUIDE.md](GUIDE.md). Failure case and prior work: [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
> Korean translation: [FINDINGS.ko.md](FINDINGS.ko.md). If the two differ, this English version is authoritative.

Measurements and observations that are not part of the step-by-step method in [GUIDE.md](GUIDE.md).

## 1. Two test servers

| | Server A (2026-11-18) | Server B (2026-12-14, used in GUIDE) |
|---|---|---|
| Motherboard / CPU | Gigabyte GA-X99-UD4P / Xeon E5-2680 v4 | Gigabyte X99P-SLI-CF / Xeon E5-2690 v4 |
| RAM | DDR4-2400 16 GB | DDR4-2133 RDIMM 16 GB |
| GPU | P104-100 x4 (cards A1-A4) | P104-100 x4 (cards B1-B4, different from A) |
| Connection | All four directly on CPU root ports, Gen1 x4 | Same |
| VBIOS | 86.04.7A.00.19 | 86.04.7A.00.19 |
| OS / kernel | Ubuntu 24.04.5 / 6.8.0-149 | Ubuntu 24.04.5 / 6.8.0-155 |
| Driver | 580.178.04 (DKMS) | 580.196.07 (DKMS) |
| CUDA / NCCL / llama.cpp | 12.8 / 2.26.2 / 465e49b9c | Same |
| Gen2 switch | 4 of 4, on the second run | 4 of 4, on the second run |
| Bandwidth Gen1 -> Gen2 | H2D 0.815 -> 1.633, D2H 0.839 -> 1.679 GB/s | Same |
| keepalive procedure | Not tested | 6 of 6 (GUIDE step 4-6) |

On server A tensor parallelism collapsed under Gen2 (Qwen3.8 27B Q3_K_M, 4 cards 17.89 -> 3.99 t/s), but the VRAM clock was not recorded.
The slow runs always included one particular card, and three-card tensor runs without it were faster than Gen1 (decode +13%, prefill +34%).
Whether this was the same 405 MHz phenomenon is not confirmed.

## 2. Layer split under Gen2 (server B, no keepalive)

4 cards Gen2, `--split-mode layer`, 2,476-token prompt + 200 generated tokens, 3 runs.

| Run | Prefill | Decode | 405 MHz |
|---|---|---|---|
| 1 | **88.2 t/s** | 5.51 t/s | B3, B4 during prefill -> recovered to 5005 MHz in the generation phase |
| 2 | 166.3 t/s | 5.54 t/s | None |
| 3 | 166.4 t/s | 5.51 t/s | None |

With layer split a stuck clock recovered within the request and decode was not affected; only prefill was halved in the affected run.
On server A, layer split under Gen2 was also normal (+0.5-2%). A layer-split Gen1 baseline was not measured on server B.

## 3. Additional tensor measurements with keepalive (server B)

Before the 6-cycle test in GUIDE, two single sessions were measured with keepalive already running.

| Session | Context | Request | Decode | Prefill | 405 MHz |
|---|---|---|---|---|---|
| a | `-c 40000` | Short prompt, 120 tokens x 2 | 13.25 / 14.55 t/s | - | None |
| b | `-c 32768` | 2,476-token prompt, 400 tokens x 3 | 13.51 / 13.31 / 12.93 t/s | 195.8 / 203.3 / 194.3 t/s | None (0 of 43 samples) |

In session a, the same `-c 40000` as the Gen1 baseline later failed on a long prompt with out-of-memory (keepalive uses 87 MiB per card),
which is why GUIDE uses `-c 32768`. In session b, the decode drop in the third request coincided with B1 reaching 89-91 C.

## 4. Temperature, power, and clock event reasons (server B, cycles 4-6)

314 samples every 3 seconds over about 16 minutes (`results/raw-44/thermal_run2.csv`).

| GPU | Peak temperature | SW thermal slowdown (0x20) | SW power cap (0x4, 180 W) | Peak power | Fan |
|---|---|---|---|---|---|
| B1 | 88 C | 85 samples | 14 | 203 W | Usually 37-93%, one sample 161% |
| B2 | 84 C | 70 | 1 | 186 W | Usually 37-89%, four samples above 100% (max 177%) |
| B3 | 82 C | 0 | 36 | 210 W | Max 88% |
| B4 | 83 C | 8 | 24 | 211 W | One sample 104% |

- Card thresholds: target 83 C, slowdown 93 C, shutdown 96 C.
- B1 and B2 were always hotter than B3 and B4, also under Gen1 (91 C peak). Likely their position in the case.
- Decode stayed 13.3-13.8 t/s despite the slowdowns.
- Fan readings above 100% look like reporting glitches; neighbouring samples are in the normal range.

## 5. Limitations

- About 20 minutes of cumulative load in the 6-cycle test. Long-running operation, requests after long idle periods, and automatic switching at boot were not tested.
- One server and one driver version for the keepalive procedure.
- It is not known why loading the model releases the stuck clock. There is no automatic detection or recovery when a card stays stuck after loading.
- The keepalive measurements use `-c 32768`; the Gen1 baseline uses `-c 40000`. At this prompt length the context limit has little effect on decode.
- Mixed operation (two cards Gen1, two Gen2) was measured once; layer split under Gen2 three times.
- Image generation (diffusion), other models, and concurrent use were not tested.

## 6. Scripts and raw data

| File | Contents |
|---|---|
| `scripts/keepalive.py` | Empty kernel on each card every 5 ms (holds P0) |
| `scripts/ka_cycle.sh` | GUIDE steps 4-6 (keepalive -> load -> 3-minute test -> cleanup), 3 cycles |
| `scripts/llmbench.py` | 2,476-token prompt + 400 generated tokens x N |
| `scripts/short.py` | Short prompt + 120 generated tokens, VRAM clock sampled every 3 s |
| `scripts/layer_test.sh` | Layer split test (section 2) |
| `results/raw-44/` | Server B raw logs: benchmarks, bandwidth, switching, temperature, card comparison |
