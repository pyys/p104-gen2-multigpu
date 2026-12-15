# 가이드: P104-100 다중 카드 PCIe Gen2 로 llama.cpp 텐서 병렬

> 요약: [README.ko.md](README.ko.md). 이 문서는 [GUIDE.md](GUIDE.md)(영문)의 한국어판이다. 두 문서가 다르면 영문이 정본이다.

이 가이드는 P104-100 4장을 모두 PCIe Gen2 x4 로 올리고, VRAM 클럭이 떨어지지 않게 llama.cpp 텐서 병렬을 돌리는 방법이다.
핵심은 4, 5단계의 **기동, 정지 순서**다. 드라이버 패치와 링크 전환만 하면 텐서 병렬에서는 부족하다
([TROUBLESHOOTING.ko.md](TROUBLESHOOTING.ko.md) 참조).

## 1. 검증 환경

| 항목 | 값 |
|---|---|
| 메인보드 | Gigabyte X99P-SLI-CF (BIOS F23) |
| CPU | Intel Xeon E5-2690 v4 (14코어 / 28스레드, 1소켓) |
| PSU | PNC PARTNER EVEREST 1600AP (1600 W) |
| RAM | 16 GB (DDR4-2133 RDIMM 8 GB x2) |
| 저장장치 | Crucial MX500 500 GB SATA SSD, 칩셋 SATA 컨트롤러(C610/X99, AHCI) 연결 |
| GPU | P104-100 8 GB x4, VBIOS 86.04.7A.00.19. 4장 모두 CPU 루트 포트 직결, 전환 전 링크 Gen1 x4 |
| OS / 커널 | Ubuntu 24.04.5 / 6.8.0-155-generic |
| 드라이버 | nvidia-driver-580 **580.196.07** (Ubuntu 저장소, DKMS) |
| CUDA / NCCL | 12.8 / 2.26.2 |
| llama.cpp | 465e49b9c, `GGML_CUDA_NCCL=ON` 빌드 |
| 모델 | Gemma 4 31B Q6_K, `--split-mode tensor`, KV q8_0 |

측정: Gemma 4 31B Q6_K 를 `--split-mode tensor` 로 돌리며 VRAM 클럭, 온도, 전력을 3초 간격으로 기록했다.

드라이버 패치와 Gen2 전환(2, 3단계)은 다른 서버(GA-X99-UD4P, Xeon E5-2680 v4, 드라이버 580.178.04, 다른 카드 4장)에서도 확인했다.

## 2. 드라이버 패치

패치는 [WJNKAC/nvidia-p104-unlock-gen2-for-linux](https://github.com/WJNKAC/nvidia-p104-unlock-gen2-for-linux) 의 것이다.
범위 검사 하나를 좁혀(2바이트) 드라이버가 CUDA 초기화 때 링크를 Gen1 로 되돌리지 못하게 한다.
여기서는 빌드된 `.ko` 대신 DKMS 원재료에 적용해, DKMS 를 다시 빌드해도 유지되게 했다.

1) `/usr/src/nvidia-<버전>/nvidia/nv-kernel.o_binary` 에서 32바이트 서명을 찾는다. 정확히 1곳이어야 한다.

```
8d42ff415641554989fd41544531e4534883ed404889751089550c83f8020f87
```

| 드라이버 | 서명 위치 | 바꿀 바이트 |
|---|---|---|
| 580.196.07 | `0x106aa6` | `+0x02 ff->fe` (`0x106aa8`), `+0x1d 02->01` (`0x106ac3`) |
| 580.178.04 | `0x106e96` | `+0x02 ff->fe` (`0x106e98`), `+0x1d 02->01` (`0x106eb3`) |

**선행 연구와 다른 점.** WJNKAC 패치는 580.178.04 용이다. 이 가이드는 580.196.07 을 쓴다. 두 버전의 차이:

| 항목 | 580.178.04 (선행 연구) | 580.196.07 (이 가이드) |
|---|---|---|
| `nv-kernel.o_binary` md5 | `caa613d3...` | `ff57366e...` |
| 32바이트 서명 | 같음 | 같음 |
| 패치로 바꾸는 바이트 | `ff->fe`, `02->01` | 같음 |
| `nv-kernel.o_binary` 안의 서명 위치 | `0x106e96` | `0x106aa6` (-0x3f0) |
| 빌드된 `nvidia.ko` 안의 서명 위치 | `0x12d8d6` | `0x12d766` (-0x170) |

위치만 옮겨졌고, 패치 지점의 코드와 바꾸는 2바이트는 같다.

2) 원본을 백업하고, 패치하고, 다시 빌드하고, 재부팅한다.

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

3) 확인: 새 `nvidia.ko(.zst)` 에 패치된 형태가 1곳, 원래 형태가 0곳. 재부팅 뒤 모든 카드는 아직 Gen1 이고 정상이다.

## 3. 모든 카드를 Gen2 로 전환

[sergey-automation/P104-Gen2-Linux](https://github.com/sergey-automation/P104-Gen2-Linux) 의 `p104_pcie_gen_unlock.py` 를 쓴다.
**CUDA 프로그램이 돌지 않을 때** 한다.

```
python3 p104_pcie_gen_unlock.py --gen 2 --devices 4b:00.0
lspci -vv -s 4b:00.0 | grep LnkSta      # "Speed 5GT/s" 가 될 때까지 같은 명령을 반복
```

시험한 카드 8장 모두 1회차에는 장치 능력만 열리고 **2회차에 5 GT/s 로 학습**됐다.
카드를 한 장씩 전환하고 확인한다.

전환 뒤 대역폭 (512 MiB x 15, pinned, 중앙값, 모든 카드 같음):

| 링크 | H2D | D2H |
|---|---|---|
| Gen1 x4 | 0.815 GB/s | 0.839 GB/s |
| Gen2 x4 | 1.633 GB/s | 1.679 GB/s |

전환은 재부팅하면 사라진다. 부팅할 때마다 다시 한다.

## 4. 기동 순서

**반드시 이 순서로:**

1) 모델이 쓸 모든 카드에 keepalive([scripts/keepalive.py](scripts/keepalive.py))를 켠다.
2) llama-server 를 켜고 모델을 적재한다.
3) 모든 카드의 VRAM 클럭이 5005 MHz 인지 확인한다.

```
CUDA_VISIBLE_DEVICES=<gpus> setsid python3 scripts/keepalive.py 0.005 &
CUDA_VISIBLE_DEVICES=<gpus> llama-server -m <model> -ngl 99 --split-mode tensor ... &
# /health 가 ok 가 된 뒤:
nvidia-smi --query-gpu=index,pstate,clocks.mem --format=csv,noheader
```

`keepalive.py` 는 카드마다 빈 커널을 5 ms 간격으로 실행해 P0 를 유지한다 (표준 라이브러리 + `libcuda`, 다른 의존성 없음).

단계별 예상 (6회):

| 시점 | VRAM 클럭 |
|---|---|
| keepalive 를 켠 직후 | 1~4장이 405 MHz 인 경우가 많다. 이 시점에서는 정상이다 |
| 모델 적재 직후 | 6회 중 5회 모든 카드 5005 MHz |
| 첫 요청 중 | 나머지 1회도 남은 카드가 5005 MHz 로 올라갔다 |
| 서비스 중 | 모든 카드 5005 MHz |

클럭을 올리는 것은 모델 적재이고, keepalive 는 다시 떨어지지 않게 붙잡는다. 첫 요청 뒤에도 405 MHz 인 카드가 있으면
llama-server 와 keepalive 를 끄고 1~3단계를 다시 한다.

## 5. 정지 순서

1) llama-server 를 끈다.
2) keepalive 를 끈다.

모델이 떠 있는 동안 keepalive 를 끄지 않는다. 쉬다가 P8 로 내려간 카드는 다음 요청에서 P0 로 올라갈 때 405 MHz 에 고착될 수 있다.

## 6. 결과

반복 시험: 위 기동 순서 -> 3분간 연속 요청(프롬프트 2,476 토큰 + 200 토큰 생성) -> 정지 순서. 6회.

| 회차 | 시험 중 VRAM 클럭 | 디코드 | 프리필 |
|---|---|---|---|
| 1 | 5005 MHz (1장은 첫 요청 중에 올라감) | 13.06~13.76 t/s | 196~207 t/s |
| 2 | 모든 샘플 5005 MHz | 13.02~13.63 t/s | 196~207 t/s |
| 3 | 모든 샘플 5005 MHz | 13.24~13.75 t/s | 196~207 t/s |
| 4 | 모든 샘플 5005 MHz | 13.51~13.80 t/s | 198~210 t/s |
| 5 | 모든 샘플 5005 MHz | 13.30~13.76 t/s | 197~208 t/s |
| 6 | 모든 샘플 5005 MHz | 13.36~13.80 t/s | 196~208 t/s |

같은 서버, 같은 모델의 Gen1 기준: 디코드 12.37~12.78 t/s, 프리필 146~153 t/s.
**디코드 약 +6%, 프리필 약 +33%.** Xid, AER 오류 없음.

`scripts/ka_cycle.sh` 가 이 시험을 실행한다. 원시 기록: [results/raw-44/](results/raw-44/).

## 7. 부작용과 줄이는 방법

| 부작용 | 크기 | 줄이는 방법 |
|---|---|---|
| 유휴 전력 | P8 약 7 W -> P0 약 50~58 W (카드당) | 모델이 떠 있는 동안만 keepalive 를 켠다 (4, 5단계) |
| VRAM | 카드당 87 MiB (keepalive 컨텍스트) | 모델이 VRAM 한계에 가까우면 `-c` 를 줄인다. Gemma 4 31B Q6_K, 8 GB x4: `-c 40000` -> `-c 32768` |
| 열 | 최고 82~88 C, 가장 뜨거운 두 장에 소프트웨어 열 감속이 간간이 걸림 | 이 경우 Gen1 에서도 같았다. 디코드는 13.3~13.8 t/s 유지. 공기 흐름 확인 |

## 8. 되돌리기

```
cp -p $B.orig $B
dkms build -m nvidia -v 580.196.07 -k $(uname -r) --force
dkms install -m nvidia -v 580.196.07 -k $(uname -r) --force
reboot
```

## 9. 참고

- 패치된 드라이버 파일을 배포하지 않는다. 서명을 확인하고 로컬에서만 패치한다.
- CUDA 가 쓰는 중에 링크를 재학습하지 않는다.
- 검증 범위: 서버 1대, 드라이버 1개 버전에서 3분 x 6회. 장시간 운용과 부팅 시 자동 전환은 시험하지 않았다.

## 10. 감사

- [WJNKAC/nvidia-p104-unlock-gen2-for-linux](https://github.com/WJNKAC/nvidia-p104-unlock-gen2-for-linux): 2단계에서 쓴 2바이트 드라이버 패치
- [sergey-automation/P104-Gen2-Linux](https://github.com/sergey-automation/P104-Gen2-Linux): 3단계에서 쓴 카드별 Gen2 전환 스크립트
- [Swederic/nvidia-p104-pcie-gen2-unlock (이슈 #2)](https://github.com/Swederic/nvidia-p104-pcie-gen2-unlock/issues/2): 405 MHz VRAM 클럭 문제의 첫 보고,
  그리고 이 우회책의 출발점이 된 CUDA keepalive 관찰
- [luandapipi91/P104Unlock](https://github.com/luandapipi91/P104Unlock): [TROUBLESHOOTING.ko.md](TROUBLESHOOTING.ko.md) 에서 확인한 LNKCTL2 자율 변속 비트 단서
