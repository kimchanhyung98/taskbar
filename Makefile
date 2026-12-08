.PHONY: help check lint test build run format format-check init

.DEFAULT_GOAL := help

PROJECT := Taskbar.xcodeproj
SCHEME := Taskbar
DERIVED_DATA := build/VerificationDerivedData
TEST_LOG := build/xcodebuild-test.log
SWIFT_SOURCE_DIRS := App Core Platform UI Tools Tests
NPM_CACHE ?= /tmp/taskbar-npm-cache
# 대상 파일 지정: make format FILES="App/A.swift Core/B.swift"
FILES ?=

help: ## 사용 가능한 명령어 목록 출력
	@awk 'BEGIN {FS = ":.*##"; printf "\n사용법:\n  make \033[36m<target>\033[0m\n\n명령어:\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

check: lint format-check test ## Python·Swift 포맷 검사와 단위 테스트 실행

lint: ## 현지화·디버그 스위치·배포 로직 검사
	python3 Scripts/check_localization.py
	python3 Scripts/check_debug_switches.py
	python3 -m unittest discover -s Scripts/tests -p 'test_release_*.py'

test: SHELL := /bin/bash
test: ## 단위 테스트 실행(서명 없음)과 가용성 경고 검사
	@mkdir -p build
	@set -o pipefail; \
	xcodebuild test \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Debug \
		-derivedDataPath $(DERIVED_DATA) \
		-destination 'platform=macOS' \
		CODE_SIGNING_ALLOWED=NO \
		2>&1 | tee "$(TEST_LOG)"
	python3 Scripts/check_availability_warnings.py "$(TEST_LOG)"

build: ## 앱 빌드(서명 없음, 컴파일 확인용)
	xcodebuild build \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Debug \
		-derivedDataPath $(DERIVED_DATA) \
		CODE_SIGNING_ALLOWED=NO

run: ## 개발 앱 재빌드·실행(자동 구성 파일이 없으면 현재 테마 기본값 복원)
	Scripts/build_and_run.sh run

format: ## 지정한 Swift 파일 포매팅(FILES 필수)
	@test -n "$(FILES)" || { echo "[format] FILES is required"; exit 1; }
	swift format format --in-place --configuration .swift-format $(FILES)

format-check: ## Swift 포맷 검사(FILES 생략 시 전체 소스, 경고도 실패 처리)
	swift format lint --strict --recursive --configuration .swift-format $(if $(strip $(FILES)),$(FILES),$(SWIFT_SOURCE_DIRS))

init: ## 로컬 개발 환경 설정(Git 훅 설치, 패키지 확인)
	@if ! command -v xcodebuild >/dev/null 2>&1; then \
		echo "[init] xcodebuild not found"; \
		exit 1; \
	fi
	@if ! command -v npm >/dev/null 2>&1; then \
		echo "[init] npm not found"; \
		exit 1; \
	fi
	@NPM_CONFIG_CACHE="$(NPM_CACHE)" npm ci
	@xcodebuild -resolvePackageDependencies -project $(PROJECT) -scheme $(SCHEME) >/dev/null
	@echo "[init] development environment ready"
