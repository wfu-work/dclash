# dclash Flutter 常用开发入口。
#
# 原生 hook 会在构建时生成 Rust / Go 产物；所有 build/test 目标都通过
# 工作区脚本串行执行，并使用独立 Cargo home，避免修改用户全局配置。

FLUTTER_HOME ?=
ifeq ($(OS),Windows_NT)
# Keep recipes deterministic when make is launched from PowerShell, cmd.exe,
# or Git Bash.  The Windows branch below uses cmd syntax consistently.
SHELL := cmd.exe
endif
ifeq ($(origin FLUTTER),undefined)
ifeq ($(OS),Windows_NT)
# Windows exposes Flutter as flutter.bat.  Keep the command shell out of the
# variable itself; recipes quote it and cmd.exe resolves it through PATH.
ifneq ($(strip $(FLUTTER_HOME)),)
FLUTTER := $(FLUTTER_HOME)/bin/flutter.bat
else
FLUTTER := flutter.bat
endif
else
FLUTTER := $(shell \
	if command -v flutter >/dev/null 2>&1; then command -v flutter; \
	elif [ -n "$(FLUTTER_HOME)" ] && [ -x "$(FLUTTER_HOME)/bin/flutter" ]; then printf '%s' "$(FLUTTER_HOME)/bin/flutter"; \
	elif [ -n "$$FLUTTER_HOME" ] && [ -x "$$FLUTTER_HOME/bin/flutter" ]; then printf '%s' "$$FLUTTER_HOME/bin/flutter"; \
	elif [ -x "$$HOME/Documents/applications/flutter/bin/flutter" ]; then printf '%s' "$$HOME/Documents/applications/flutter/bin/flutter"; \
	elif [ -x "$$HOME/Development/flutter/bin/flutter" ]; then printf '%s' "$$HOME/Development/flutter/bin/flutter"; \
	elif [ -x "$$HOME/development/flutter/bin/flutter" ]; then printf '%s' "$$HOME/development/flutter/bin/flutter"; \
	elif [ -x "$$HOME/.local/flutter/bin/flutter" ]; then printf '%s' "$$HOME/.local/flutter/bin/flutter"; \
	else printf '%s' flutter; fi)
endif
endif

DART ?= dart
ifeq ($(OS),Windows_NT)
PYTHON ?= python
else
PYTHON ?= python3
endif
DEVICE ?=
CARGO_HOME ?= .dart_tool/cargo-home
ANDROID_TARGET_PLATFORM ?= android-arm64
ANDROID_SYMBOLS_DIR ?= build/symbols/android
TEST_CONCURRENCY ?= 2
TEST_ARGS ?=
RUN_ARGS ?=
PREVIEW ?= false
DMG_DIR ?= build/releases
DMG_VOLUME_NAME ?= dclash
WINDOWS_BUILD_DIR ?= build/windows/x64/runner/Release
WINDOWS_DIST_DIR ?= dist/windows-nsis
WINDOWS_NSI ?= installer/windows.nsi
WINDOWS_VERSION ?=
NSIS ?= makensis.exe
ifeq ($(OS),Windows_NT)
MACOS_ARCH ?= x86_64
else
MACOS_ARCH ?= $(shell uname -m)
endif

ifeq ($(OS),Windows_NT)
# `dir` splits on whitespace, so derive the directory with string
# substitutions to keep paths such as `C:/Program Files/Flutter` intact.
FLUTTER_DIR := $(subst /flutter.bat,,$(subst \,/,$(FLUTTER)))
ifeq ($(FLUTTER_DIR),$(FLUTTER))
FLUTTER_DIR :=
else
FLUTTER_DIR := $(FLUTTER_DIR)/
endif
# tool/build.dart and tool/test.dart start flutter.bat through cmd.exe, so the
# Flutter bin directory must be available in PATH for wrapper-driven targets.
# cmd.exe accepts forward slashes in PATH entries, which also preserves spaces
# in FLUTTER_HOME without relying on make's backslash escaping.
ifneq ($(strip $(FLUTTER_DIR)),)
FLUTTER_PATH = set "PATH=$(FLUTTER_DIR);%PATH%" &&
else
FLUTTER_PATH =
endif
ifneq ($(findstring :,$(CARGO_HOME)),)
CARGO_HOME_PATH := $(CARGO_HOME)
else
CARGO_HOME_PATH := $(CURDIR)/$(CARGO_HOME)
endif
CARGO_ENV = set "CARGO_HOME=$(CARGO_HOME_PATH)" &&
FLUTTER_ENV = set "DCLASH_FLUTTER=$(FLUTTER)" &&
else
FLUTTER_DIR := $(dir $(FLUTTER))
FLUTTER_PATH = PATH="$(FLUTTER_DIR):$${PATH}"
CARGO_ENV =
FLUTTER_ENV = DCLASH_FLUTTER="$(FLUTTER)"
endif
CARGO_ARG = --isolated-cargo-home="$(CARGO_HOME)"
PREVIEW_ARG = $(if $(filter true 1 yes,$(PREVIEW)),--dart-define=DC_PREVIEW=true,)
FLUTTER_RUN = $(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/flutter_command.dart

.DEFAULT_GOAL := help
.PHONY: help require-flutter get run preview dev doctor analyze format test check clean \
	icons core android-signing-init apk apk-debug apk-release apk-release-universal aab-release verify-apk apk-preview \
	macos macos-release macos-preview linux windows windows-run windows-release \
	windows-run-release windows-nsis windows-package dmg verify-macos

ifeq ($(OS),Windows_NT)
require-flutter:
	@if exist "$(FLUTTER)" (exit /b 0) else (where "$(FLUTTER)" >NUL 2>NUL && exit /b 0 || (echo 未找到 Flutter SDK（需要 Flutter 3.44+）。请安装后执行： && echo   make dev FLUTTER=C:\path\to\flutter\bin\flutter.bat && exit /b 127))
else
require-flutter:
	@if { [ -f "$(FLUTTER)" ] && [ -x "$(FLUTTER)" ]; } || command -v "$(FLUTTER)" >/dev/null 2>&1; then \
		exit 0; \
	fi; \
	printf '未找到 Flutter SDK（需要 Flutter 3.44+）。请安装后执行：\n  make dev FLUTTER=/path/to/flutter/bin/flutter\n' >&2; \
	exit 127
endif

get run preview dev doctor analyze format test clean icons core apk apk-debug apk-release apk-release-universal aab-release apk-preview macos macos-release macos-preview linux windows windows-run windows-release dmg verify-macos: require-flutter

ifeq ($(OS),Windows_NT)
help: ## 显示命令说明（直接执行 make 也会显示）
	@echo dclash Flutter
	@echo.
	@echo 用法：make ^<命令^> [参数=值]
	@echo.
	@echo 命令：get run preview dev doctor analyze format test check clean icons core apk apk-debug apk-preview macos macos-release macos-preview linux windows windows-run windows-release windows-run-release windows-nsis windows-package dmg verify-macos
	@echo.
	@echo Windows 下可使用 FLUTTER_HOME=C:\path\to\flutter 或直接把 flutter.bat 加入 PATH；NSIS 需要 makensis.exe。
else
help: ## 显示命令说明（直接执行 make 也会显示）
	@printf 'dclash Flutter\n\n用法：make <命令> [参数=值]\n\n命令：\n'
	@awk 'BEGIN { FS = ":.*## " } /^[a-zA-Z0-9_-]+:.*## / { printf "  %-20s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
	@printf '\n参数：\n  FLUTTER       Flutter 可执行文件，默认自动查找 PATH、FLUTTER_HOME 和常用安装目录\n  DART          Dart 可执行文件，默认 dart\n  DEVICE        run 时使用的设备 ID\n  PREVIEW       设为 true 为只读界面预览，不接管网络\n  CARGO_HOME    隔离 Cargo 目录，默认 .dart_tool/cargo-home\n  DMG_DIR       DMG 输出目录，默认 build/releases\n  DMG_VOLUME_NAME  DMG 卷名，默认 dclash\n  MACOS_ARCH    macOS 架构，默认本机；支持 arm64 或 x86_64\n  TEST_ARGS     追加给测试脚本的参数\n  RUN_ARGS      追加给 flutter run 的参数\n\n示例：\n  make get\n  make dev\n  make preview\n  make run DEVICE=emulator-5554\n  make apk-preview\n  make macos-preview\n  make dmg\n  make dmg DMG_DIR=/tmp/dclash-releases MACOS_ARCH=arm64\n  make check\n'
endif

get: ## 安装 Flutter 依赖
	$(FLUTTER_RUN) pub get

run: ## 启动应用；未指定 DEVICE 时由 Flutter 选择
	$(FLUTTER_RUN) run $(if $(strip $(DEVICE)),-d "$(DEVICE)") $(PREVIEW_ARG) $(RUN_ARGS)

preview: PREVIEW=true
preview: ## 启动只读界面预览（DC_PREVIEW=true）
	$(MAKE) run PREVIEW=true DEVICE="$(DEVICE)" RUN_ARGS="$(RUN_ARGS)"

ifeq ($(OS),Windows_NT)
dev: ## 启动当前宿主的桌面调试版并支持热重载
	$(CARGO_ENV) $(FLUTTER_RUN) run -d windows $(PREVIEW_ARG) $(RUN_ARGS)
else
dev: ## 启动当前宿主的桌面调试版并支持热重载
	@case "$(OS):$$(uname -s 2>/dev/null)" in \
		*:Darwin) desktop=macos ;; \
		*:Linux) desktop=linux ;; \
		Windows_NT:*|*:MINGW*|*:MSYS*|*:CYGWIN*) desktop=windows ;; \
		*) printf '当前宿主没有可识别的桌面目标。\n' >&2; exit 1 ;; \
	esac; \
	$(FLUTTER_RUN) run -d "$$desktop" $(PREVIEW_ARG) $(RUN_ARGS)
endif

doctor: ## 检查 Flutter 与原生工具链
	$(FLUTTER_RUN) doctor -v

analyze: ## 运行 Dart 静态分析
	$(FLUTTER_RUN) analyze --no-pub

format: ## 格式化 Dart 源码
	"$(DART)" format lib test tool

test: ## 运行单元和 Widget 测试（使用项目测试包装脚本）
	$(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/test.dart --no-pub --concurrency=$(TEST_CONCURRENCY) $(TEST_ARGS)

check: ## 串行执行格式化、静态分析和测试
	$(MAKE) format
	$(MAKE) analyze
	$(MAKE) test

clean: ## 清理 Flutter 构建缓存
	$(FLUTTER_RUN) clean

icons: ## 生成 dclash 各平台应用图标
	"$(PYTHON)" tool/generate_icons.py

core: ## 构建 Go / mihomo sidecar
	"$(DART)" tool/build_core.dart

android-signing-init: ## 初始化本地 Android Release 签名密钥与 android/key.properties
	"$(DART)" tool/init_android_signing.dart

apk: apk-release ## 构建已签名且开启代码混淆的 Android Release APK

apk-debug: ## 构建 Android Debug APK；使用隔离 Cargo home
	$(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build.dart apk $(CARGO_ARG) --debug --no-pub --target-platform=$(ANDROID_TARGET_PLATFORM) --split-per-abi $(PREVIEW_ARG)

apk-release: ## 构建已签名、R8 + Dart 混淆并剥离符号表的 Android Release APK（分 ABI）
	$(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build.dart apk $(CARGO_ARG) --release --obfuscate --split-debug-info="$(ANDROID_SYMBOLS_DIR)" --no-pub --target-platform=$(ANDROID_TARGET_PLATFORM) --split-per-abi $(PREVIEW_ARG)

apk-release-universal: ## 构建已签名且混淆的 Android 通用 Release APK（不拆 ABI）
	$(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build.dart apk $(CARGO_ARG) --release --obfuscate --split-debug-info="$(ANDROID_SYMBOLS_DIR)" --no-pub --target-platform=$(ANDROID_TARGET_PLATFORM) $(PREVIEW_ARG)

aab-release: ## 构建已签名且混淆的 Android App Bundle (.aab)
	$(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build.dart appbundle $(CARGO_ARG) --release --obfuscate --split-debug-info="$(ANDROID_SYMBOLS_DIR)" --no-pub --target-platform=$(ANDROID_TARGET_PLATFORM) $(PREVIEW_ARG)

verify-apk: ## 使用 apksigner 校验 Release APK 签名完整性
	@apksigner_bin="$$(ls -1d "$${ANDROID_HOME:-$$HOME/Documents/applications/android/sdk}"/build-tools/*/apksigner "$${HOME}/Library/Android/sdk"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -n 1)"; \
	if [ -z "$$apksigner_bin" ]; then printf '未找到 apksigner，请配置 ANDROID_HOME。\n' >&2; exit 1; fi; \
	found=0; \
	for apk_file in build/app/outputs/flutter-apk/dclash-*-android-*.apk build/app/outputs/flutter-apk/*-release.apk; do \
		[ -f "$$apk_file" ] || continue; \
		case "$$apk_file" in *-debug.apk|*-profile.apk) continue ;; esac; \
		found=1; \
		printf 'Verifying %s\n' "$$apk_file"; \
		"$$apksigner_bin" verify --verbose --print-certs "$$apk_file"; \
	done; \
	if [ "$$found" -eq 0 ]; then printf '未找到 Release APK，请先执行 make apk-release。\n' >&2; exit 1; fi

apk-preview: ## 构建带 DC_PREVIEW=true 的 Android 预览 APK
	$(MAKE) apk-debug PREVIEW=true

macos: ## 构建 macOS Debug App
	$(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build_macos.dart $(CARGO_ARG) --debug --no-pub $(PREVIEW_ARG)

macos-release: ## 构建 macOS Release App
	FLUTTER_XCODE_ARCHS="$(MACOS_ARCH)" FLUTTER_MACOS_ARM64_ONLY="$(if $(filter arm64,$(MACOS_ARCH)),true,false)" $(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build_macos.dart $(CARGO_ARG) --release --no-pub

macos-preview: ## 构建带 DC_PREVIEW=true 的 macOS 预览 App
	$(MAKE) macos PREVIEW=true

linux: ## 构建 Linux Debug 目录
	$(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build.dart linux $(CARGO_ARG) --debug --no-pub $(PREVIEW_ARG)

windows: ## 构建 Windows Debug 目录（需在 Windows 宿主执行）
	$(CARGO_ENV) $(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build.dart windows $(CARGO_ARG) --debug --no-pub $(PREVIEW_ARG)

ifeq ($(OS),Windows_NT)
windows-run: ## 启动 Windows 桌面调试版并支持热重载
	$(CARGO_ENV) $(FLUTTER_RUN) run -d windows $(PREVIEW_ARG) $(RUN_ARGS)
else
windows-run: ## 启动 Windows 桌面调试版并支持热重载
	@echo windows-run 只能在 Windows 宿主执行。 1>&2
	@exit 1
endif

windows-release: ## 构建 Windows Release 目录（需在 Windows 宿主执行）
	if exist "$(WINDOWS_BUILD_DIR)/Cloudrift.exe" (echo 检测到旧的 Cloudrift.exe，正在清理 Windows 构建缓存... && $(CARGO_ENV) $(FLUTTER_RUN) clean)
	$(CARGO_ENV) $(FLUTTER_PATH) $(FLUTTER_ENV) "$(DART)" tool/build.dart windows $(CARGO_ARG) --release --no-pub $(PREVIEW_ARG)

ifeq ($(OS),Windows_NT)
windows-run-release: windows-release ## 构建并运行 Windows Release 桌面版
	if not exist "$(WINDOWS_BUILD_DIR)/dclash.exe" (echo 未找到 Windows Release 可执行文件：$(WINDOWS_BUILD_DIR)/dclash.exe && exit /b 1)
	"$(WINDOWS_BUILD_DIR)/dclash.exe" $(RUN_ARGS)

windows-nsis: windows-release ## 构建 Windows Release NSIS 安装包
	powershell -NoProfile -ExecutionPolicy Bypass -File "script/package_windows_nsis.ps1" -BuildDir "$(WINDOWS_BUILD_DIR)" -OutputDir "$(WINDOWS_DIST_DIR)" -Nsis "$(NSIS)" -NsiScript "$(WINDOWS_NSI)" -Version "$(WINDOWS_VERSION)"
else
windows-run-release: ## 构建并运行 Windows Release 桌面版
	@echo windows-run-release 只能在 Windows 宿主执行。 1>&2
	@exit 1

windows-nsis: ## 构建 Windows Release NSIS 安装包
	@echo windows-nsis 只能在 Windows 宿主执行。 1>&2
	@exit 1
endif

windows-package: windows-nsis ## windows-nsis 的别名

dmg: ## 构建 macOS Release App、DMG 安装包和 SHA-256 校验文件
	FLUTTER_BIN="$(FLUTTER)" DART_BIN="$(DART)" CARGO_HOME="$(CARGO_HOME)" MACOS_ARCH="$(MACOS_ARCH)" DMG_OUTPUT_DIR="$(DMG_DIR)" DMG_VOLUME_NAME="$(DMG_VOLUME_NAME)" ./script/package_macos_dmg.sh

verify-macos: ## 验证已构建 macOS App 的深度签名
	"$(DART)" tool/verify_macos_bundle.dart build/macos/Build/Products/Debug/dclash.app
