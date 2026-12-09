#!/usr/bin/env python3
"""DOCK_* 환경 변수와 DebugSwitch 등록·사용 위치 일치 여부 검사.

실행: python3 Scripts/check_debug_switches.py

App/Core/Platform의 직접 문자열 접근, 보조 파일의 미등록 이름, 사용하지 않는 case를 실패 처리.
등록 파일 자체의 문자열은 검사에서 제외.
"""
import pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
REGISTRY = ROOT / 'Core/Support/DebugSwitch.swift'
SRC_DIRS = ['App', 'Core', 'Platform']
AUX_DIRS = ['Tests', 'Tools', 'Scripts']

LITERAL = re.compile(r'"(DOCK_[A-Z0-9_]+)"')
CASE = re.compile(r'^\s*case\s+([A-Za-z0-9_]+)\s*=\s*"(DOCK_[A-Z0-9_]+)"', re.M)
NAME = re.compile(r'\bDOCK_[A-Z0-9_]+\b')


def swift_files(dirs):
    """지정한 프로젝트 디렉터리 아래의 Swift 파일 순회."""
    for d in dirs:
        yield from (ROOT / d).rglob('*.swift')


def main() -> int:
    """등록값과 사용 위치를 대조하고 불일치가 있으면 종료 코드 1 반환."""
    text = REGISTRY.read_text()
    registered = {raw: case for case, raw in CASE.findall(text)}
    if not registered:
        print(f'❌ {REGISTRY}에서 등록된 디버그 스위치를 찾을 수 없습니다.')
        return 1
    problems = []

    # 제품 코드의 환경 변수 접근을 DebugSwitch로 제한.
    for f in swift_files(SRC_DIRS):
        if f == REGISTRY:
            continue
        for i, line in enumerate(f.read_text().splitlines(), 1):
            for raw in LITERAL.findall(line):
                problems.append(f'{f.relative_to(ROOT)}:{i}: 문자열 "{raw}" 대신 DebugSwitch.{registered.get(raw, "<등록할 스위치명>")} 참조를 사용하세요.')

    # 테스트·도구·스크립트가 삭제되거나 미등록된 스위치를 참조하는지 확인.
    for d in AUX_DIRS:
        for f in (ROOT / d).rglob('*'):
            if not f.is_file() or f.suffix not in ('.swift', '.sh', '.py') or f.name == 'check_debug_switches.py':
                continue
            for i, line in enumerate(f.read_text(errors='ignore').splitlines(), 1):
                for raw in NAME.findall(line):
                    if raw not in registered:
                        problems.append(f'{f.relative_to(ROOT)}:{i}: 등록되지 않은 스위치 {raw}를 참조합니다.')

    # 등록돼 있지만 제품 코드에서 읽지 않는 스위치 검출.
    src = '\n'.join(f.read_text() for f in swift_files(SRC_DIRS) if f != REGISTRY)
    for raw, case in registered.items():
        if f'DebugSwitch.{case}' not in src:
            problems.append(f'등록된 {raw}(.{case})를 사용하는 곳이 없습니다. 등록 항목을 삭제하세요.')

    print(f'등록된 디버그 스위치 {len(registered)}개')
    if problems:
        print('\n'.join('❌ ' + p for p in problems))
        return 1
    print('✅ 디버그 스위치 등록과 사용 위치가 일치합니다.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
