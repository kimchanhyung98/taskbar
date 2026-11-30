.PHONY: help check lint test build run init

.DEFAULT_GOAL := help

PROJECT := macos-dock-cc-v2.xcodeproj
SCHEME := macos-dock-cc-v2
DERIVED_DATA := build/DerivedData
TEST_LOG := build/xcodebuild-test.log
NPM_CACHE ?= /tmp/taskbar-npm-cache

help: ## 사용 가능한 명령어 목록 출력
	@awk 'BEGIN {FS = ":.*##"; printf "\n사용법:\n  make \033[36m<target>\033[0m\n\n명령어:\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

check: lint test ## Python 검사와 단위 테스트 실행

lint: ## 현지화·디버그 스위치 검사
	python3 Scripts/check_localization.py
	python3 Scripts/check_debug_switches.py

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

run: ## 빌드·서명 후 앱 실행(Scripts/build_and_run.sh). 실행 전 Taskbar 종료 필요
	Scripts/build_and_run.sh run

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
