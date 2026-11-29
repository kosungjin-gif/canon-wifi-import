# Canon Wi-Fi 가져오기 + 카메라 뷰어

Canon EOS 200D로 찍은 사진을 EOS Utility 없이 Wi-Fi로 Mac에 바로 가져오고, 찍자마자 화면에 띄워 주는 프로그램입니다. Swift로 만들었고 외부 라이브러리는 쓰지 않습니다.

- `main.swift`: 가져오기 프로그램(`canon-wifi-import`). PTP/IP로 카메라에 연결하고, 메뉴 막대 아이콘을 띄움
- `viewer/main.swift`: 카메라 뷰어 앱. 썸네일 목록, 확대·축소, 다중 선택, 삭제, 끌어서 복사
- `icon/make_icon.swift`: 앱 아이콘 생성

## 빌드와 실행
```bash
./build.sh                # canon-wifi-import 와 '카메라 뷰어.app' 빌드
./canon-wifi-import       # 한 번만 가져오기 (--ip, --out, --debug 옵션)
./install-auto.sh         # 로그인할 때 자동 감시 시작 (끄기: ./uninstall-auto.sh)
```

## 카메라 설정
카메라 메뉴에서 **무선 통신 설정 → Wi-Fi 기능 → 컴퓨터 아이콘(EOS Utility)**을 고르고 Mac과 같은 공유기에 연결합니다. 처음 연결할 때 카메라 화면에 확인 메시지가 뜨면 OK를 누르세요.

## 저장 위치
- 사진: `~/Desktop/cannon200d/날짜/`
- 설정: `~/Library/Application Support/CanonWifiImport/` (페어링 GUID, 마지막 IP, 지운 사진 목록)
- 로그: `~/Library/Logs/CanonWifiImport.log`

버전별 변경 사항은 [CHANGELOG.md](CHANGELOG.md)에 있습니다.
