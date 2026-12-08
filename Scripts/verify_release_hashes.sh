#!/usr/bin/env bash
# 패키징할 때 기록한 목록과 현재 로컬 ZIP, DMG, dSYM의 SHA-256을 비교.
set -euo pipefail

[[ $# -ge 1 && $# -le 2 ]] || { echo "usage: $0 <X.Y.Z or X.Y.Z-beta.N> [artifact-directory]" >&2; exit 2; }
version="$1"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-beta\.[1-9][0-9]*)?$ ]] || { echo "error: expected X.Y.Z or X.Y.Z-beta.N" >&2; exit 2; }
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${2:-$root/dist}"
stem="Taskbar-$version"
manifest="$stem.sha256"
[[ -f "$manifest" ]] || { echo "error: missing $PWD/$manifest" >&2; exit 1; }

# 목록 안의 경로를 입력 파일로 사용하지 않고, 이 버전의 세 파일만 직접 확인.
if ! shasum -a 256 "$stem.zip" "$stem.dmg" "$stem.app.dSYM.zip" | cmp - "$manifest"; then
  echo "error: release files do not match $PWD/$manifest" >&2
  exit 1
fi
echo "verify_release_hashes: PASS ($version)"
