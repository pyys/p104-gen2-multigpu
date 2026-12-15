# P104-100 다중 카드 PCIe Gen2 로 llama.cpp 텐서 병렬

> 이 문서는 [README.md](README.md)(영문)의 한국어판이다. 두 문서가 다르면 영문이 정본이다. 재현 방법: [GUIDE.ko.md](GUIDE.ko.md). 실패 사례와 선행 연구: [TROUBLESHOOTING.ko.md](TROUBLESHOOTING.ko.md). 측정 상세: [FINDINGS.ko.md](FINDINGS.ko.md).

**배경.** P104-100 채굴 카드는 PCIe Gen1 x4 로 묶여 있다. 선행 연구
([WJNKAC/nvidia-p104-unlock-gen2-for-linux](https://github.com/WJNKAC/nvidia-p104-unlock-gen2-for-linux),
[sergey-automation/P104-Gen2-Linux](https://github.com/sergey-automation/P104-Gen2-Linux))에서 이를 Gen2 로 전환하는 방법이
공개되어 있으나, 이 과정에서 VRAM 클럭이 저하되는 등의 문제가 보고되었다 ([Swederic 이슈 #2](https://github.com/Swederic/nvidia-p104-pcie-gen2-unlock/issues/2)).

> 참고: 공개 도구를 그대로 따라 적용했을 때는 일부 카드의 VRAM 클럭이 하단값(405 MHz)에 고정되고 디코드가 2.1 t/s 수준이었다.
> [TROUBLESHOOTING.ko.md](TROUBLESHOOTING.ko.md) 참조.

**목적.** 다중 GPU llama.cpp 텐서 병렬 구성에서, 모든 GPU 에 Gen2 를 설정하고 다른 부작용을 최소화하는 방안을 실험했다.

**방법.** P104-100 8 GB 4장에 대해 드라이버 패치와 Gen2 전환 뒤, 가벼운 CUDA keepalive 를 켜고 모델 적재 / 실사용 / 사용 후 모델을 내린 뒤 keepalive 도 끈다.

**결과.** P104 GPU 4개를 장착한 조건에서 4개 동시에 Gen2 인식 후 모델 적재와 프리필, 디코드에 반복적으로 성공했다.
아래 표는 달성한 개선 수준이다.

| 구성 | 디코드 | 프리필 |
|---|---|---|
| P104 8 GB Gen1 x4, 텐서 x4 | 12.4~12.8 t/s | 146~153 t/s |
| P104 8 GB Gen2 x4, 텐서 x4 (keepalive 세트) | 13.0~13.8 t/s | 194~210 t/s |

- 부하 시험 6회(회당 3분) 반복에서 모두 4장이 VRAM 5005 MHz 를 유지했다.
- 부작용: 모델이 떠 있는 동안 카드당 유휴 전력 약 +45 W, 모델 적재 시 VRAM 87 MiB 추가 소비. 모델을 내리면 유휴전력 증가는 해소된다.

**결론.** "keepalive 켬 -> 모델 적재 -> 사용 -> 모델 내림 -> keepalive 끔" 순서로 4장 모두 VRAM 클럭이 떨어지지 않은 채
Gen2 로 동작했고, 처리량이 증가했다.
