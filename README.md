# P104-100 Multi-GPU PCIe Gen2 for llama.cpp Tensor Parallelism

> Korean translation: [README.ko.md](README.ko.md). Reproduction: [GUIDE.md](GUIDE.md). Failure case and prior work: [TROUBLESHOOTING.md](TROUBLESHOOTING.md). Measurement details: [FINDINGS.md](FINDINGS.md).

**Background.** P104-100 mining cards are locked to PCIe Gen1 x4. Prior work
([WJNKAC/nvidia-p104-unlock-gen2-for-linux](https://github.com/WJNKAC/nvidia-p104-unlock-gen2-for-linux),
[sergey-automation/P104-Gen2-Linux](https://github.com/sergey-automation/P104-Gen2-Linux)) has published a way to switch them to Gen2,
but problems such as a degraded VRAM clock have been reported in the process ([Swederic issue #2](https://github.com/Swederic/nvidia-p104-pcie-gen2-unlock/issues/2)).

> Note: when the public tools were applied as-is, the VRAM clock of some cards stayed at its lowest value (405 MHz) and decode was about 2.1 t/s.
> See [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

**Purpose.** In a multi-GPU llama.cpp tensor-parallel setup, we tested a way to set Gen2 on every GPU while keeping other side effects to a minimum.

**Method.** On four P104-100 8 GB cards, after the driver patch and Gen2 switch, a lightweight CUDA keepalive is turned on, then the model is loaded / used,
and after use the model is unloaded and the keepalive is turned off too.

**Results.** With four P104 GPUs installed, all four were recognized at Gen2 at the same time, and model loading, prefill, and decode succeeded repeatedly.
The table shows the improvement achieved.

| Configuration | Decode | Prefill |
|---|---|---|
| P104 8 GB Gen1 x4, tensor x4 | 12.4-12.8 t/s | 146-153 t/s |
| P104 8 GB Gen2 x4, tensor x4 (keepalive set) | 13.0-13.8 t/s | 194-210 t/s |

- In 6 repeated load tests (3 minutes each), all four cards held a 5005 MHz VRAM clock every time.
- Side effects: while a model is loaded, about +45 W idle power per card, and 87 MiB of additional VRAM when the model is loaded. Unloading the model removes the idle-power increase.

**Conclusion.** With the order "keepalive on -> load model -> serve -> unload model -> keepalive off", all four cards ran at Gen2
without the VRAM clock dropping, and throughput increased.
