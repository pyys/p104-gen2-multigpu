# Troubleshooting: VRAM Clock Stuck at 405 MHz under Gen2

> Summary: [README.md](README.md). Method: [GUIDE.md](GUIDE.md). Korean translation: [TROUBLESHOOTING.ko.md](TROUBLESHOOTING.ko.md). If the two differ, this English version is authoritative.

This is what happens when the public Gen2 tools are applied as-is and llama.cpp tensor parallelism is run on several cards,
and how it relates to earlier reports. The working procedure is in [GUIDE.md](GUIDE.md).

## 1. Symptom

Gemma 4 31B Q6_K, 4 x P104-100, `--split-mode tensor`, driver patch + Gen2 switch, no keepalive.

| Condition | Decode |
|---|---|
| Gen1 | 12.37-12.78 t/s |
| Gen2 | 2.07-2.16 t/s (all 5 measurements) |

`nvidia-smi` every 3 seconds during generation:

| GPU | P-state | VRAM clock | SM clock | Power | Utilization | Clock event reasons |
|---|---|---|---|---|---|---|
| 0 | P0 | 5005 MHz | 1860 | 65-81 W | 61-100% | 0x0 |
| 1 | P0 | 5005 MHz | 1873-1885 | 60-76 W | 61-100% | 0x0 |
| 2 | P0 | **405 MHz** | 1898 | 56-59 W | 97-100% | **0x0** |
| 3 | P0 | **405 MHz** | 1860 | 53-55 W | 97-100% | **0x0** |

- 405 MHz is the Pascal idle VRAM clock. The driver reports P0 and no limiting reason.
- High utilization with low power: the card is waiting on memory.
- Tensor parallelism synchronizes every card each token, so one stuck card holds the whole model back.
- **Which card sticks is random.** It changed between requests on the same server (GPU 2+3 -> 2 -> 0+2).

Detect it with:

```
nvidia-smi --query-gpu=index,pstate,clocks.mem --format=csv,noheader
```

A card in P0 showing 405 MHz while under load is stuck.

## 2. Prior report

[Swederic/nvidia-p104-pcie-gen2-unlock issue #2](https://github.com/Swederic/nvidia-p104-pcie-gen2-unlock/issues/2) (opened 2026-11-26, open)
reported the same symptom on a single card.

| Item | Swederic issue #2 | This work |
|---|---|---|
| Symptom | P0, SM about 1900 MHz, VRAM 405 MHz, intermittent | Same |
| Gen1 control | Does not occur | Does not occur |
| Cards | 1 | 4, on two servers; 1-2 at random at the same time |
| Unlock method | Own kernel modules (register declaration, retrain) + driver patch | WJNKAC patch + sergey switching script |
| Driver / kernel | 580.196.07, 580.178.04 / 7.0.x | 580.196.07, 580.178.04 / 6.8.0 |
| Clock event reasons | Not recorded | 0x0 |
| keepalive | Held P0 at 5005 MHz, idle 58 -> 91 W | Sticks the moment it starts; model load releases it (see [GUIDE.md](GUIDE.md) step 4) |
| Layer vs tensor | Not recorded | Layer recovers within the request; tensor does not |

The same behavior with a different unlock method (different register sequence) points away from the register initialization order
and toward the combination of "a driver patch that suppresses Gen1 transitions" and a Gen2 link.
Pascal changes VRAM clock and PCIe link speed together when it changes P-state, and the patch returns the Gen1 request as successful
without doing it. The hypothesis, not verified, is that the VRAM clock transition sometimes goes wrong in that path.

## 3. What did not help

| Attempt | Result |
|---|---|
| Lock VRAM clock with `nvidia-smi -lmc` / `-ac` | Not supported on P104 |
| Re-switch the stuck cards Gen1 -> Gen2 | No effect; another card stuck (2.12 t/s) |
| keepalive started alone (no model load after it) | Starting it is itself a P8 -> P0 transition. In 10 restarts, all four cards never reached 5005 MHz together |
| LNKCTL2 Hardware Autonomous Speed Disable bit | Already 0 on all cards and root ports, so not the cause. Some Windows tools ([luandapipi91/P104Unlock](https://github.com/luandapipi91/P104Unlock)) restore this bit to avoid a low VRAM clock |

Mixing (two cards Gen1, two cards Gen2) gave 12.83 t/s once; it was not repeated.

## 4. Not a card or slot difference

The four cards were compared (`results/raw-44/diff/`): VBIOS 86.04.7A.00.19, GPU part number 1B87-100-A1, InfoROM, OEM object,
full `nvidia-smi -q` (except PCI address and chip ID), PCIe configuration of card and root port (MaxPayload 256, MaxReadReq 512, ASPM L1,
de-emphasis -6 dB), and topology (all PHB) were identical.

On the second server (driver 580.178.04, four other cards) tensor parallelism also collapsed under Gen2 (Qwen3.8 27B Q3_K_M, 4 cards 17.89 -> 3.99 t/s).
The VRAM clock was not recorded there, and the slow runs always involved one particular card while layer split stayed normal,
so it is not confirmed to be the same phenomenon.
