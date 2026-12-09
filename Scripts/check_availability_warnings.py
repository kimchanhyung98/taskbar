#!/usr/bin/env python3
"""최소 지원 macOS보다 높은 버전을 요구하는 API·프로토콜 준수 경고 검출.

실행: python3 Scripts/check_availability_warnings.py <빌드 로그> [추가 로그...]

새 SDK의 CGRect 등 Hashable·Codable 준수는 macOS 15 이상에서만 제공.
macOS 12 배포 대상에서 컴파일 경고를 무시하면 이전 OS에서 실행 시 충돌 가능.
증분 빌드는 변경하지 않은 파일의 경고를 생략하므로 전체 컴파일 로그 사용 필요.
"""
import pathlib
import re
import sys

# 컴파일러의 API·프로토콜 가용성 진단 문구와 일치 여부 검사.
PATTERN = re.compile(r'is only available in macOS')
# 프로젝트의 앱·테스트·CLI 소스만 검사. SDK와 외부 의존성은 제외.
OURS = re.compile(r'/(App|Core|Platform|Tests|UI|Tools)/[^ ]*\.swift')


def main() -> int:
    """모든 입력 로그를 읽고 프로젝트 소스의 가용성 경고가 있으면 실패 처리."""
    logs = [pathlib.Path(a) for a in sys.argv[1:]]
    if not logs:
        print(__doc__)
        return 2

    hits = []
    for log in logs:
        if not log.exists():
            print(f'❌ 빌드 로그를 찾을 수 없습니다: {log}')
            return 1
        for line in log.read_text(errors='replace').splitlines():
            if PATTERN.search(line) and OURS.search(line):
                hits.append(line.strip())

    if hits:
        print('❌ 빌드 로그에서 더 높은 macOS 버전이 필요한 API 또는 프로토콜 준수 경고를 발견했습니다.')
        print('   빌드가 성공해도 최소 지원 버전에서는 앱이 비정상 종료될 수 있습니다. 아래 경고를 수정하세요.')
        for line in dict.fromkeys(hits):
            print(f'   {line}')
        return 1

    print(f'✅ 빌드 로그 {len(logs)}개에서 macOS 버전 호환성 경고가 발견되지 않았습니다.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
