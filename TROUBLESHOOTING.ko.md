# 문제 해결: Gen2 에서 VRAM 클럭 405 MHz 고착

> 요약: [README.ko.md](README.ko.md). 방법: [GUIDE.ko.md](GUIDE.ko.md). 이 문서는 [TROUBLESHOOTING.md](TROUBLESHOOTING.md)(영문)의 한국어판이다. 두 문서가 다르면 영문이 정본이다.

공개 Gen2 도구를 그대로 적용하고 여러 카드로 llama.cpp 텐서 병렬을 돌렸을 때 생기는 일과, 앞선 보고와의 관계를 적는다.
동작하는 절차는 [GUIDE.ko.md](GUIDE.ko.md) 에 있다.

## 1. 증상

Gemma 4 31B Q6_K, P104-100 x4, `--split-mode tensor`, 드라이버 패치 + Gen2 전환, keepalive 없음.

| 조건 | 디코드 |
|---|---|
| Gen1 | 12.37~12.78 t/s |
| Gen2 | 2.07~2.16 t/s (측정 5회 모두) |

생성 중 3초 간격 `nvidia-smi`:

| GPU | P-state | VRAM 클럭 | SM 클럭 | 전력 | 사용률 | 클럭 제한 이유 |
|---|---|---|---|---|---|---|
| 0 | P0 | 5005 MHz | 1860 | 65~81 W | 61~100% | 0x0 |
| 1 | P0 | 5005 MHz | 1873~1885 | 60~76 W | 61~100% | 0x0 |
| 2 | P0 | **405 MHz** | 1898 | 56~59 W | 97~100% | **0x0** |
| 3 | P0 | **405 MHz** | 1860 | 53~55 W | 97~100% | **0x0** |

- 405 MHz 는 Pascal 의 VRAM 유휴 클럭이다. 드라이버는 P0 이고 제한 이유가 없다고 보고한다.
- 사용률은 높은데 전력은 낮다. 메모리를 기다리는 상태다.
- 텐서 병렬은 매 토큰 모든 카드가 동기화하므로 한 장만 고착돼도 전체가 묶인다.
- **고착되는 카드는 무작위다.** 같은 서버에서 요청마다 바뀌었다 (GPU 2+3 -> 2 -> 0+2).

감지:

```
nvidia-smi --query-gpu=index,pstate,clocks.mem --format=csv,noheader
```

부하 중 P0 인데 405 MHz 인 카드가 고착된 카드다.

## 2. 선행 보고

[Swederic/nvidia-p104-pcie-gen2-unlock 이슈 #2](https://github.com/Swederic/nvidia-p104-pcie-gen2-unlock/issues/2) (2026-11-26 개설, 미해결)
가 카드 1장에서 같은 증상을 보고했다.

| 항목 | Swederic 이슈 #2 | 이 작업 |
|---|---|---|
| 증상 | P0, SM 약 1900 MHz, VRAM 405 MHz, 간헐적 | 같음 |
| Gen1 대조 | 발생 안 함 | 발생 안 함 |
| 카드 | 1장 | 서버 2대에서 4장씩, 무작위로 1~2장 동시 |
| 해제 방식 | 자체 커널 모듈(레지스터 선언, 재학습) + 드라이버 패치 | WJNKAC 패치 + sergey 전환 스크립트 |
| 드라이버 / 커널 | 580.196.07, 580.178.04 / 7.0.x | 580.196.07, 580.178.04 / 6.8.0 |
| 클럭 제한 이유 | 기록 없음 | 0x0 |
| keepalive | P0, 5005 MHz 유지, 유휴 58 -> 91 W | 켜는 순간 고착, 모델 적재가 풀어 줌 ([GUIDE.ko.md](GUIDE.ko.md) 4단계) |
| 레이어 / 텐서 | 기록 없음 | 레이어는 요청 안에서 회복, 텐서는 회복 못 함 |

해제 방식(레지스터 순서)이 달라도 같은 현상이 나므로, 레지스터 초기화 순서보다
"Gen1 전환을 막는 드라이버 패치 + Gen2 링크" 조합을 의심한다.
Pascal 은 P-state 를 바꿀 때 VRAM 클럭과 PCIe 링크 속도를 함께 바꾸는데, 패치는 Gen1 요청을 실행하지 않고 성공으로 돌려준다.
그 경로에서 VRAM 클럭 전환이 가끔 어긋난다는 가설이다 (검증하지 않음).

## 3. 효과가 없던 것

| 시도 | 결과 |
|---|---|
| `nvidia-smi -lmc` / `-ac` 로 VRAM 클럭 고정 | P104 는 지원하지 않음 |
| 고착된 카드만 Gen1 -> Gen2 재전환 | 효과 없음. 다른 카드가 고착 (2.12 t/s) |
| keepalive 만 켬 (뒤에 모델 적재 없음) | 켜는 순간 자체가 P8 -> P0 전환. 10번 다시 켜도 4장이 동시에 5005 MHz 인 적 없음 |
| LNKCTL2 Hardware Autonomous Speed Disable 비트 | 모든 카드와 루트 포트에서 이미 0 이라 원인이 아님. 일부 Windows 도구([luandapipi91/P104Unlock](https://github.com/luandapipi91/P104Unlock))는 VRAM 클럭이 낮게 잠기지 않도록 이 비트를 되돌린다 |

혼합(2장 Gen1, 2장 Gen2)은 1회 12.83 t/s 였고 반복하지 않았다.

## 4. 카드나 슬롯의 차이가 아니다

4장을 비교했다 (`results/raw-44/diff/`): VBIOS 86.04.7A.00.19, GPU 품번 1B87-100-A1, InfoROM, OEM 객체,
`nvidia-smi -q` 전체(PCI 주소와 칩 ID 제외), 카드와 루트 포트의 PCIe 설정(MaxPayload 256, MaxReadReq 512, ASPM L1,
De-emphasis -6 dB), 토폴로지(모두 PHB)가 같았다.

다른 서버(드라이버 580.178.04, 다른 카드 4장)에서도 Gen2 텐서 병렬이 무너졌다 (Qwen3.8 27B Q3_K_M, 4장 17.89 -> 3.99 t/s).
그 서버에서는 VRAM 클럭을 기록하지 않았고, 느린 경우가 늘 특정 카드 1장을 포함했으며 레이어 분할은 정상이었다.
그래서 같은 현상인지는 확정하지 못했다.
