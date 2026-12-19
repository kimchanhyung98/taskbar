---
type: Reference
title: 배포
description: 정식·베타 릴리스의 빌드 번호, 서명·공증, 산출물과 업데이트 피드 게시 절차.
tags: [release, packaging, updates]
sources:
  - id: workflow
    resource: taskbar 저장소의 .github/workflows/release.yml 및 Scripts/release_feed.py
    title: 배포 순서와 업데이트 피드 검증
  - id: packaging
    resource: taskbar 저장소의 Scripts/package_release.sh 및 Scripts/lib/release_binary.sh
    title: 서명·공증·패키지 검증
---

# 배포

Taskbar의 공개 배포는 GitHub Releases의 DMG 하나와 Sparkle 업데이트 피드를 사용한다.
같은 DMG를 수동 설치와 자동 업데이트에 사용한다.
앱과 DMG에 Developer ID 서명과 Apple 공증을 적용한다.
자동화는 정식 태그 `vX.Y.Z`와 베타 태그 `vX.Y.Z-beta.N`을 지원하며, `N`은 1 이상의 정수다.
소스에 배포 도구가 있다는 사실은 공개 배포·다운로드·업데이트 설치의 성공을 의미하지 않는다.[^workflow][^packaging]

## 배포 흐름

1. 검증한 변경을 `main`에 반영하고 배포할 커밋에 승인한 정식 또는 베타 태그를 만든다.
2. [Release 워크플로](/.github/workflows/release.yml)가 태그의 형식과 `main` 포함 여부를 검사한다.
   수동 실행도 기존 태그만 받는다.
3. Swift 포맷, 현지화, 배포 로직, 앱 단위 테스트를 검사한다.
4. Intel·Apple Silicon 통합 Release 앱을 빌드한다.
   파일명과 업데이트 표시 버전은 태그에서 맨 앞의 `v`를 제외한 값으로 정한다.
   새 빌드 번호는 준비 빌드 62와 기존 피드의 최대 빌드 번호 중 큰 값에 1을 더한다.
5. Developer ID 서명 → 앱 공증·티켓 첨부 → DMG 공증·티켓 첨부 → Gatekeeper 검사를 진행한다.
6. DMG의 Sparkle 서명을 생성하고 파일 해시·dSYM UUID를 확인한다.
7. 파일 업로드가 완료된 초안을 GitHub 릴리스로 공개한다.
   베타는 Pre-release로 표시하고 Latest로 지정하지 않는다.
   이후 `gh-pages`에 피드 이력을 저장하고 GitHub Pages에 게시한다.
8. 공개 HTTPS 피드가 검증한 파일과 같은지 확인한다.

`main` push만으로는 배포하지 않는다.
승인한 태그를 원격에 push하면 워크플로가 시작되며 검사를 통과한 파일은 자동으로 공개된다.[^workflow]

베타 항목에는 `sparkle:channel=beta`를 기록하고 정식 항목에는 채널을 기록하지 않는다.
앱의 베타 참여 설정은 기본 꺼짐이며, 켜면 다음 업데이트 검색부터 베타 항목도 포함한다.
이미 발견·다운로드한 업데이트는 설정을 꺼도 설치될 수 있다.
자세한 적용 범위는 [업데이트 설정](/docs/system/integrations.md#업데이트-시작과-선택) 참조.

앱 번들의 `CFBundleShortVersionString`에는 태그에서 `v`와 베타 접미사를 제외한 숫자 버전 `X.Y.Z`를 기록한다.
전체 버전은 `TaskbarReleaseVersion`에 저장하고 앱의 버전 표시에도 사용한다.
이 값이 없는 기존 베타 빌드는 `TaskbarReleaseChannel`을 확인해 숫자 버전 뒤에 `-beta`를 표시한다.
베타 접미사는 릴리스 태그·파일명·appcast 표시에도 유지하며, 업데이트 순서는 증가하는 빌드 번호로 판단한다.
같은 버전의 순서는 `1.0.0-beta.1` → `1.0.0-beta.2` → `1.0.0`이다.
모든 신규 릴리스는 기존 피드보다 표시 버전과 빌드 번호가 모두 높아야 한다.
GitHub의 Pre-release 표시와 태그가 다르면 게시를 중단한다.[^workflow]

## Apple에서 준비할 항목

### 1. 계정과 Team ID 확인

[Apple Developer 계정](https://developer.apple.com/account/)에 로그인한 뒤 Membership details를 연다.
Apple Developer Program 가입 상태, 갱신일, 10자리 Team ID를 확인한다.
계정에 새 약관 동의 요청이 있으면 처리한다.

이미 같은 팀의 Developer ID Application 인증서를 사용 중이면 Taskbar용으로 인증서를 새로 만들 필요가 없다.
인증서와 공증 계정의 Team ID가 같아야 한다.
[Apple Team ID 안내](https://developer.apple.com/help/glossary/team-id/)

### 2. 기존 인증서를 개인 키와 함께 내보내기

Mac의 키체인 접근에서 인증서와 개인 키를 함께 내보내기.

1. 키체인 접근 → 로그인 키체인 → 나의 인증서를 선택한다.
2. Developer ID Application: 이름 (Team ID)를 찾는다.
   펼쳤을 때 개인 키가 있어야 한다.
3. 해당 인증서를 선택하고 파일 → 항목 내보내기를 누른다.
4. 파일 형식을 개인 정보 교환(.p12)으로 선택한다.
5. 내보내기 암호를 설정한다.
   이 암호는 Apple 계정 암호와 별개다.

필요한 결과는 `.p12` 파일과 내보내기 암호다.
개발자 사이트에서 받은 `.cer`만으로는 CI에서 서명할 수 없다.
개인 키는 인증서를 만든 Mac에 있다.

기존 인증서가 없거나 개인 키를 복구할 수 없을 때만 다음 순서로 새로 발급한다.

1. 키체인 접근 → 인증서 지원 → 인증 기관에서 인증서 요청에서 CSR을 디스크에 저장한다.
2. [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/certificates/list) → Certificates → + → Developer ID → Developer ID Application을 선택한다.
3. 화면 안내에 따라 CSR을 업로드하고 `.cer`를 내려받는다.
4. CSR을 만든 Mac에서 `.cer`를 열어 키체인에 추가한 뒤 위 절차로 `.p12`를 내보낸다.

인증서 발급 권한은 Apple 계정의 역할에 따라 다르다.
현재 DMG 배포에는 Developer ID Installer 인증서가 필요하지 않다.
[Apple 인증서 안내](https://developer.apple.com/help/account/certificates/create-developer-id-certificates)

### 3. 공증용 앱 암호 만들기

1. [Apple 계정](https://account.apple.com/)에 로그인한다.
2. 로그인 및 보안(Sign-In and Security) → 앱 암호(App-Specific Passwords)를 연다.
3. 앱 암호 생성을 선택하고 이름을 `Taskbar notarization`처럼 지정한다.
4. 생성된 암호를 공증용 비밀 값으로 저장한다.
   일반 Apple 계정 암호를 입력하지 않는다.

필요한 결과는 Apple 계정 이메일과 앱 암호다.
2단계 인증이 필요하며, Apple 계정의 기본 암호를 변경하면 앱 암호가 취소된다.
[Apple 앱 암호 안내](https://support.apple.com/102654)

현재 앱은 App Store Connect에 앱을 생성하거나 iCloud 프로비저닝 프로필을 발급받지 않고 직접 배포한다.
기능에 필요한 접근성·화면 기록 권한은 사용자의 Mac에서 허용하는 권한이며, 개발자 사이트에서 발급하는 권한이 아니다.

## GitHub 최초 설정

[저장소 Actions secrets](https://github.com/kimchanhyung98/taskbar/settings/secrets/actions)에 다음 이름으로 등록한다.
비밀 값은 문서·커밋·대화에 넣지 않는다.

| 이름 | 값 |
|---|---|
| `APPLE_CERTIFICATE` | 개인 키를 포함한 `.p12` 파일의 Base64 값 |
| `APPLE_CERTIFICATE_PASSWORD` | `.p12` 내보내기 암호 |
| `APPLE_ID` | 공증할 Apple 계정 이메일 |
| `APPLE_PASSWORD` | Apple 계정에서 생성한 앱 암호 |
| `APPLE_TEAM_ID` | 인증서와 같은 팀의 10자리 Team ID |
| `SPARKLE_PRIVATE_KEY` | Taskbar 전용 Sparkle 개인 키의 Base64 문자열 |
| `SPARKLE_PUBLIC_KEY` | 위 키에 대응하는 공개 키 |

인증서 파일은 터미널에서 출력하지 않고 바로 등록할 수 있다.

```sh
base64 < /인증서/경로/DeveloperID.p12 | gh secret set APPLE_CERTIFICATE --repo kimchanhyung98/taskbar
gh secret set APPLE_CERTIFICATE_PASSWORD --repo kimchanhyung98/taskbar
gh secret set APPLE_ID --repo kimchanhyung98/taskbar
gh secret set APPLE_PASSWORD --repo kimchanhyung98/taskbar
```

뒤의 세 명령은 입력창에서 값을 받는다.
이미 등록된 Team ID와 Sparkle 키를 불필요하게 바꾸지 않는다.

### 업데이트 키

다른 제품의 Sparkle 키를 공유하지 않는다.
이 프로젝트의 키체인 계정 이름은 `taskbar-release`다.
처음 만들 때만 다음 명령을 사용한다.
이미 있으면 같은 키를 사용한다.

```sh
xcodebuild -resolvePackageDependencies -project Taskbar.xcodeproj -scheme Taskbar \
  -clonedSourcePackagesDirPath build/DerivedData/SourcePackages -onlyUsePackageVersionsFromResolvedFile
build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account taskbar-release
```

개인 키는 로그인 키체인의 Private key for signing Sparkle updates, 계정 `taskbar-release`에 저장된다.
암호 관리자의 보안 저장소에도 복구 가능한 사본을 보관한다.
GitHub에는 등록한 비밀 값을 다시 내려받는 기능이 없다.
공개 배포 후 키를 잃거나 바꾸면 기존 설치의 업데이트를 막을 수 있다.
[Sparkle 키 관리](https://sparkle-project.org/documentation/)

CI는 별도 임시 파일로 업데이트에 서명한다.
키체인 확인 창이 떠서 작업이 멈추는 것을 방지하며, 조회한 공개 키의 계정과 파일의 개인 키가 같은지도 검사한다.
작업 종료 시 임시 파일을 삭제한다.

### Pages

1. [Settings → Pages](https://github.com/kimchanhyung98/taskbar/settings/pages) → Build and deployment → Source: GitHub Actions로 설정한다.
2. Settings → Environments → `github-pages` → Deployment branches and tags에 태그 `v*`를 허용한다.
   수동 실행을 위해 `main` 브랜치도 허용한다.
3. Settings → Pages → Custom domain에 `taskbar.chanhyung.kim`을 등록한다.
4. DNS에서 `taskbar.chanhyung.kim`의 CNAME 레코드를 `kimchanhyung98.github.io`로 지정한다.

앱의 업데이트 피드 주소는 `https://taskbar.chanhyung.kim/appcast.xml`이다.
이미 공개된 beta.1 앱은 이전 주소 `https://chanhyung.kim/taskbar/appcast.xml`을 사용한다.
이 앱도 업데이트를 받을 수 있도록 Cloudflare에서 이전 피드 경로를 새 주소로 보내는 301 리디렉션을 유지한다.
리디렉션은 해당 호스트와 경로에만 적용하고 쿼리 문자열을 보존한다.
워크플로는 HTTPS에서 HTTP로 이동하는 응답을 거부한다.
Pages의 Enforce HTTPS는 인증서가 준비된 뒤 켤 수 있다.
실제 인증서·외부 응답은 첫 게시 후 다시 확인한다.

## 재시도와 실패 복구

Actions → Release → Run workflow에서 같은 기존 태그를 선택한다.

- 릴리스 공개 후 피드 게시가 실패했으면 공개된 파일을 내려받아 버전·빌드 번호를 확인한다.
  Sparkle 서명을 생성·검증한 뒤 SHA-256을 계산한다.
  피드에 이미 있는 버전은 파일 길이·해시·서명 등 기존 항목과 모든 값이 일치해야 한다.
  기존 파일을 덮어쓰지 않는다.
  파일 재사용 시 소스 검사·빌드를 반복하지 않으며, 아래 산출물 검증은 다시 수행한다.
- 파일이 모두 올라간 초안도 재사용한다.
  DMG와 내부 앱의 서명·공증을 검사하고 앱의 숫자 버전·빌드 번호·채널·공개 키를 확인한다.
  재배포 정보는 DMG 안의 앱과 기존 피드에서 복원하므로 별도의 공개 JSON·해시 목록·dSYM은 필요하지 않다.
  업로드가 중단되어 파일이 빠진 초안은 공개하지 않는다.
  해당 미공개 초안을 제거한 뒤 같은 태그를 재실행한다.
- 패키징과 피드 생성에서 검사를 마친 DMG가 사용 중이면 1초, 2초, 3초, 4초 간격으로 분리를 재시도한다.
  다섯 번째에도 실패하거나 다른 오류가 발생하면 강제로 분리하지 않고 중단한다.
- 피드 게시가 끝나지 않은 릴리스가 있으면 다음 버전의 배포를 막는다.
  먼저 실패한 태그를 복구한다.
- 과거 태그를 재실행해도 더 최신인 피드 항목을 제거하지 않는다.
  사이트의 다운로드 링크도 피드에서 가장 높은 빌드의 태그를 유지한다.
  같은 표시 버전의 파일·빌드 번호·키 변경도 거부한다.
- 공증 업로드는 최대 3회 시도.
  접수 ID를 출력·저장한 뒤 같은 ID의 결과를 기다리며, 거부 결과는 재제출하지 않는다.
  접수·결과 JSON은 `build/ReleaseDD/taskbar-notary-*.json`에 보존한다.
- Apple 공증이 거부되면 제출 ID로 `notarytool log`를 확인하고 원인을 해결한다.
  실패한 파일은 공개하지 않는다.
- Pages 게시 뒤 외부 HTTPS 피드가 다르면 워크플로가 실패한다.
  GitHub Actions 성공 여부와 다운로드·업데이트 실제 동작을 함께 확인한다.

GitHub 릴리스에는 DMG만 첨부한다.
GitHub가 자동으로 제공하는 소스 ZIP·tar.gz는 별도로 표시된다.
검증 로그, dSYM ZIP, 로컬 해시 목록과 `.release.json`은 `release-validation-<실행 ID>` Actions artifact에 90일간 보관한다.
크래시 분석에 더 오래 필요한 dSYM은 만료 전에 내려받아 보관한다.
`.release.json`에는 해당 실행에서 검증한 버전·빌드·업데이트 파일 정보와 서명이 있으며 개인 키는 포함하지 않는다.
기존 ZIP 기반 피드 항목과 다운로드 파일은 유지한다.
해당 버전을 재배포할 때만 기존 ZIP도 내려받아 원래 서명·해시·URL이 바뀌지 않았는지 검증한다.

## 첫 배포 확인

- 내려받은 DMG에 대해 `xcrun stapler validate`, `spctl --assess --type open --context context:primary-signature`가 통과하는지 확인한다.
- 설치한 앱의 서명·Team ID·버전·업데이트 URL을 확인한다.
- `lipo -archs`로 Taskbar 본체와 Sparkle의 `Sparkle`, `Autoupdate`, `Updater.app/Contents/MacOS/Updater` 실행 파일에 `arm64`와 `x86_64`가 모두 포함됐는지 확인.
  실행 검사는 Mac의 기본 아키텍처로 진행.
  Apple Silicon에서 `arch -x86_64`를 지정하면 Rosetta가 사용되어 macOS 호환성 알림이 뜰 수 있다.
- 접근성 허용, 작업표시줄·시작 메뉴, 설정 저장, 선택한 경우 화면 기록 허용과 미리보기를 확인한다.
- 다음 버전에서 이전 설치가 Sparkle 업데이트를 받아 정상 교체되는지 확인한다.
  베타 참여를 켠 경우와 끈 경우의 검색 대상도 확인한다.
  Debug 앱이나 피드 없는 로컬 패키지는 이 검증을 대신하지 못한다.

[Apple 공증 절차](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow), [GitHub Pages 배포](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages), [Sparkle 배포](https://sparkle-project.org/documentation/publishing/).

[^workflow]: [Release 워크플로](/.github/workflows/release.yml), [피드 검증](/Scripts/release_feed.py), [배포 검사](/Scripts/tests/test_release_feed.py).
[^packaging]: [패키징](/Scripts/package_release.sh), [공유 서명·바이너리 검사](/Scripts/lib/release_binary.sh).
