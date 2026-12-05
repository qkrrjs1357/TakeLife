# TakeLife

일정 간격으로 **모든 화면 스크린샷 + 웹캠 사진**을 찍어 한 장의 JPG로 합쳐 저장하는 macOS 앱입니다.
기존 `takelife` 셸 스크립트를 GUI 앱으로 옮긴 것으로, ffmpeg·ImageMagick 없이 동작합니다.

## 설치 / 업데이트

터미널에 붙여넣기:

```bash
curl -fsSL https://raw.githubusercontent.com/qkrrjs1357/TakeLife/main/install.sh | bash
```

이후 업데이트는 앱 창 아래 **업데이트 확인** 버튼으로 할 수 있습니다.

## 기능

- 촬영 간격: 시간 / 분 / 초 단위 설정 (최소 5초, 기본 1분)
- 저장 폴더 선택 (기본 `~/Pictures/takelife`)
- **이동하기**: 저장 폴더의 촬영 이미지를 원하는 폴더로 한 번에 이동 (기본 `~/Syncthing/SyncPixelB`), 용량 초과 시 자동 이동 옵션
- 화면이 꺼져 있거나 잠겨 있거나 전부 검은색이면 촬영 생략
- 보조 모니터 자동 포함, 웹캠 선택/좌우반전/끄기
- 메뉴 막대 아이콘으로 백그라운드 동작, 로그인 시 자동 실행

## 필요한 권한

시스템 설정 › 개인정보 보호 및 보안 › **화면 및 시스템 오디오 녹음**, **카메라**에서 TakeLife 허용.

## 빌드

`main`에 푸시하면 GitHub Actions가 빌드해 Release(`TakeLife.zip`)로 올립니다. 로컬 빌드는 `./build.sh 1.0.0`.
