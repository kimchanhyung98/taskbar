#!/usr/bin/env python3
"""소스의 현지화 키와 번역 카탈로그 대조. 한자가 포함된 문자열은 별도 집계.

실행: python3 Scripts/check_localization.py [--remaining]

누락된 번역은 컴파일 오류 없이 영어로 표시되므로 모든 지원 언어의 값 확인 필요.
언어 추가 시 LANGUAGES, AppLanguageOption.localizationIdentifier, knownRegions를 함께 갱신.
"""
import json, pathlib, plistlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CATALOG = ROOT / 'Resources/Localizable.xcstrings'
INFOPLIST_CATALOG = ROOT / 'Resources/InfoPlist.xcstrings'
DIRS = ['App', 'Core', 'Platform', 'UI']
# 원문 영어도 명시해 en.lproj/Localizable.strings 생성과 시스템의 앱별 언어 선택 지원.
LANGUAGES = ['en', 'ko', 'ja']

STR = r'"((?:[^"\\]|\\.)*)"'
# 생성자 내부 줄바꿈을 허용하고 일치 위치로 원본 행 번호 계산.
RE_LOCALIZED = re.compile(r'String\(\s*localized:\s*(?!""")' + STR)
RE_SWIFTUI = re.compile(r'\b(?:Text|Button|Toggle|Label|Picker|TextField|alert)\(\s*' + STR)
# UI 문구·로그·앱 이름의 문자열을 함께 추출. 한자 포함 여부는 scan()에서 판별.
RE_CHINESE = re.compile(STR)


def unescape(s):
    """Swift 문자열에서 사용하는 따옴표·줄바꿈·역슬래시 이스케이프 복원."""
    return s.replace('\\"', '"').replace('\\n', '\n').replace('\\\\', '\\')


def strip_comments(text):
    """주석 행을 빈 행으로 바꿔 검사에서 제외하고 원본 행 번호 유지."""
    out = []
    in_block = False
    for line in text.splitlines():
        s = line.strip()
        if in_block:
            out.append('')
            if '*/' in line:
                in_block = False
            continue
        if s.startswith('/*'):
            out.append('')
            if '*/' not in line:
                in_block = True
            continue
        if s.startswith('//'):
            out.append('')
            continue
        out.append(line)
    return '\n'.join(out)


def lineno_of(text, pos):
    """문자 위치를 1부터 시작하는 원본 행 번호로 변환."""
    return text.count('\n', 0, pos) + 1


def eval_multiline(block_lines, closing_indent):
    """닫는 구분자의 들여쓰기와 행 끝 연결 규칙을 적용해 다중 행 키 복원."""
    out = []
    for line in block_lines:
        line = line[closing_indent:] if len(line) >= closing_indent else line.lstrip()
        out.append(line)
    text = '\n'.join(out)
    # 행 끝 역슬래시와 줄바꿈을 제거해 Swift의 행 연결 결과 재현.
    text = re.sub(r'\\\n', '', text)
    return text


def extract_multiline(path):
    """String(localized:)의 다중 행 문자열에서 현지화 키 추출."""
    text = pathlib.Path(path).read_text(encoding='utf-8')
    lines = text.splitlines()
    keys = []
    for match in re.finditer(r'\bString\(\s*localized:\s*"""[ \t]*$', text, re.MULTILINE):
        # swift-format이 String( 다음 줄에 배치한 localized:도 같은 키로 처리.
        first_body_line = lineno_of(text, match.end())
        j = first_body_line
        while j < len(lines) and lines[j].strip() != '"""' and not lines[j].strip().startswith('""")'):
            j += 1
        closing = len(lines[j]) - len(lines[j].lstrip()) if j < len(lines) else 0
        keys.append(eval_multiline(lines[first_body_line:j], closing))
    return keys


def scan():
    """제품 소스에서 현지화 키의 사용 위치와 한자가 포함된 문자열 수집."""
    used, chinese = {}, []
    for d in DIRS:
        for f in sorted((ROOT / d).rglob('*.swift')):
            rel = str(f.relative_to(ROOT))
            text = strip_comments(f.read_text(encoding='utf-8'))
            for rx in (RE_LOCALIZED, RE_SWIFTUI):
                for m in rx.finditer(text):
                    key = unescape(m.group(1))
                    if rx is RE_SWIFTUI and re.fullmatch(r'[a-z0-9]+(?:\.[a-z0-9]+)+', key):
                        continue   # folder.badge.plus 형태의 SF Symbol 이름 제외.
                    used.setdefault(key, []).append(f'{rel}:{lineno_of(text, m.start())}')
            for key in extract_multiline(f):
                used.setdefault(key, []).append(rel)
            for m in RE_CHINESE.finditer(text):
                if re.search(r'[一-龥]', m.group(1)):
                    chinese.append((f'{rel}:{lineno_of(text, m.start())}', m.group(1)))
    return used, chinese


def value_of(entry, lang):
    """지정 언어의 번역값 반환. 없는 값은 누락 검사에서 처리."""
    return entry.get('localizations', {}).get(lang, {}).get('stringUnit', {}).get('value')


RE_PLACEHOLDER = re.compile(r'%(?:(\d+)\$)?(@|d|lld|ld|u|f|s|%)')


def placeholder_signature(value):
    """위치 지정은 순서 변경을 허용하고 %%는 인자 번호를 소비하지 않음."""
    tokens = RE_PLACEHOLDER.findall(value)
    arguments = [(position, kind) for position, kind in tokens if kind != '%']
    numbered = [bool(position) for position, _ in arguments]
    if any(numbered) and not all(numbered):
        return None
    signature = [(int(position) if position else i, kind)
                 for i, (position, kind) in enumerate(arguments, 1)]
    return sorted(signature), len(tokens) - len(arguments)


def placeholder_mismatches(catalog):
    """소스 키와 각 번역의 서식 인자 번호·타입을 대조해 실행 오류와 정보 누락 검출."""
    out = []
    for key, entry in catalog.items():
        expected = placeholder_signature(key)
        for lang in LANGUAGES:
            value = value_of(entry, lang)
            if value is None:
                continue
            actual = placeholder_signature(value)
            if expected is None or actual != expected:
                out.append((key, lang, value))
    return out


def main():
    """키·언어별 값·서식 인자를 검사하고 불일치가 있으면 종료 코드 1 반환."""
    catalog = json.loads(CATALOG.read_text(encoding='utf-8'))['strings']
    used, chinese = scan()

    missing = {k: v for k, v in used.items() if k not in catalog}
    unused = [k for k in catalog if k not in used]
    untranslated = {lang: [k for k, v in catalog.items() if not value_of(v, lang)] for lang in LANGUAGES}
    infoplist = json.loads(INFOPLIST_CATALOG.read_text(encoding='utf-8'))['strings']
    bundle = plistlib.loads((ROOT / 'Resources/Info.plist').read_bytes())
    bundle_keys = {key for key in bundle if key in ('CFBundleDisplayName', 'CFBundleName') or key.endswith('UsageDescription')}
    missing_bundle_keys = sorted(bundle_keys - infoplist.keys())
    infoplist_untranslated = {lang: [k for k, v in infoplist.items() if not value_of(v, lang)] for lang in LANGUAGES}
    placeholder_drift = placeholder_mismatches(catalog)
    chinese_key = [k for k in used if re.search(r'[一-龥]', k)]

    print(f'소스 키 {len(used)}개 | 카탈로그 {len(catalog)}개 × {len(LANGUAGES)}개 언어 | 한자 포함 문자열 {len(chinese)}개\n')

    ok = True
    shared_text = {'OK', 'Taskbar app name', 'Windows 10', 'Windows 11', 'CFBundleDisplayName', 'CFBundleName'}
    for name, entries in [('Localizable', catalog), ('InfoPlist', infoplist)]:
        for key, entry in entries.items():
            if set(entry.get('localizations', {})) != set(LANGUAGES):
                ok = False
                print(f'❌ {name}: 지원 언어와 카탈로그 언어 불일치: {key}')
            for lang in ['ko', 'ja']:
                if key not in shared_text and value_of(entry, lang) in (key, value_of(entry, 'en')):
                    ok = False
                    print(f'❌ {name}: {lang} 번역에 영어 원문이 남음: {key}')
    if missing:
        ok = False
        print(f'❌ 카탈로그 키 {len(missing)}개 누락:')
        for k, locs in sorted(missing.items()):
            print(f'   {k[:70]!r}  ← {locs[0]}')
    for lang, keys in untranslated.items():
        if keys:
            ok = False
            print(f'\n❌ {lang} 번역 {len(keys)}개 누락:')
            for k in keys:
                print(f'   {k[:70]!r}')
    if missing_bundle_keys:
        ok = False
        print(f'\n❌ InfoPlist.xcstrings의 키 {len(missing_bundle_keys)}개 누락: {missing_bundle_keys}')
    for lang, keys in infoplist_untranslated.items():
        if keys:
            ok = False
            print(f'\n❌ InfoPlist.xcstrings의 {lang} 값 {len(keys)}개 누락: {keys}')
    if placeholder_drift:
        ok = False
        print(f'\n❌ 번역 서식 인자가 소스 키와 다른 항목 {len(placeholder_drift)}개:')
        for k, lang, value in placeholder_drift:
            print(f'   [{lang}] source={k!r}  {lang}={value!r}')
    if chinese_key:
        ok = False
        print(f'\n❌ 영어가 아닌 현지화 키 {len(chinese_key)}개:')
        for k in chinese_key:
            print(f'   {k[:70]!r}  ← {used[k][0]}')
    if unused:
        ok = False
        print(f'\n❌ 카탈로그에 참조되지 않은 키 {len(unused)}개:')
        for k in unused:
            print(f'   {k[:70]!r}')

    if '--remaining' in sys.argv and chinese:
        print(f'\n--- 한자 포함 문자열 {len(chinese)}개 ---')
        for loc, s in chinese:
            print(f'   {loc}  {s[:60]}')

    print()
    print('✅ 현지화 검사 통과' if ok else '⛔ 위 오류 확인 필요')
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
