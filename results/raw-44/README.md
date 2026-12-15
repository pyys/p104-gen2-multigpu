# Raw logs: server B

Raw output from server B (Gigabyte X99P-SLI-CF, Xeon E5-2690 v4, P104-100 x4, driver 580.196.07), 2026-12-14.
GPU index 0-3 in these files corresponds to cards B1-B4 in [FINDINGS.md](../../FINDINGS.md).

**Edits made for publication.** Labels in the logs were originally Korean and were translated to English on 2026-12-15;
every number and timestamp is unchanged. Internal install paths were replaced with `llama-server` in `diff/smi_q_*.txt`,
GPU UUIDs and chip IDs (PDI) in `diff/smi_q_*.txt` were redacted, and lines printed by the job runner (`[exited with code 0]`) were removed. The benchmark prompts in `scripts/` are intentionally kept in Korean,
because they define the 2,476-token measurement condition.

| File | Contents | Produced by |
|---|---|---|
| `gen1_4?.log`, `gen2_4?.log` | Host bandwidth per card, Gen1 and Gen2 (512 MiB x 15, pinned) | `p104_pcie_transfer_bench.py` (sergey-automation) |
| `switch_*.log` | Output of each Gen2 / Gen1 switch | `p104_pcie_gen_unlock.py` (sergey-automation) |
| `dkms_build.log` | DKMS rebuild after the driver patch | `dkms build` |
| `llmbench.log` | All benchmark lines in time order (Gen1 baseline, failure tests, layer split, keepalive sessions, 6 cycles) | `scripts/llmbench.py`, `short.py`, `layer_test.sh`, `ka_cycle.sh` |
| `gen2_tensor_first.log` | First Gen2 tensor runs without keepalive (llama-server timing lines) | llama-server log |
| `throttle.csv` | Clock event reasons during a stuck run (TROUBLESHOOTING.md section 1) | `nvidia-smi` |
| `layer_gen2.log` | Layer split under Gen2 (FINDINGS.md section 2) | `scripts/layer_test.sh` |
| `keepalive_reroll.log` | keepalive restarted 10 times without a model load | inline loop |
| `ka_cycles_run1.log`, `ka_cycles_run2.log` | The 6 keepalive cycles (GUIDE.md section 6), 3 per file | `scripts/ka_cycle.sh` |
| `thermal_run2.csv` | Temperature, fan, power, VRAM clock, clock event reasons every 3 s during cycles 4-6 | `nvidia-smi` loop |
| `diff/` | `nvidia-smi -q` and `lspci -vvv` of the four cards and their root ports (TROUBLESHOOTING.md section 4) | `nvidia-smi`, `lspci` |
