# tft-recorder

TFT 복기 앱 1단계 수집기. TFT 클라이언트 로그를 읽기만 해서 판마다 라운드 전환, 구매, 2성/3성, 아이템 드래그, 라운드별 보드 사본을 로컬 SQLite에 저장한다.

## 빌드

```
swift build -c release
swift test
```

## 사용

```
tft-recorder watch                # 켜 두고 TFT를 한다 (시작할 때 TFT-backup-*.log도 먼저 가져온다)
tft-recorder import [파일...]     # 인자가 없으면 TFT-backup-*.log 전체
tft-recorder list
tft-recorder show <id|last>       # 끝난 판만 볼 수 있다
```

공통 옵션: `--data-dir <경로>` (기본 `~/Library/Application Support/TFTRecorder`), `--log-dir <경로>` (기본 `~/Library/Logs/TFT`).

## 원칙

- 로그 폴더는 읽기만 한다. 로그의 원문 줄은 저장하거나 출력하지 않는다. 정해진 필드만 저장한다.
- 네트워크 코드와 데이터 삭제 명령이 없다.
- `show`는 판이 끝난 뒤에만 내용을 보여 준다. 기록이 끊긴 판은 마지막 이벤트에서 60분이 지나야 보여 준다.
- 라운드는 `draft`/`combat` 표시 하나가 하나다. 표시는 그 단계의 끝이다. 표시 간격이 60초를 넘거나 순서가 규칙과 어긋나면 이름 대신 `?`와 순번을 보여 준다.
- `list`의 `보드/전투`는 (2초 안에 스냅샷이 있는 planning 표시 수)/(planning 표시 수)다. 시작 기록이 없는 판은 상태가 `로그 없음`이다.
- 내 계정은 스냅샷이 있는 판 2개 이상에 공통인 PUUID가 하나일 때만 정해진다. 아니면 보드를 생략한다.
