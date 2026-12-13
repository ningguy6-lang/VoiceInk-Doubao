# Define a directory for dependencies in the user's home folder
DEPS_DIR := $(HOME)/VoiceInk-Dependencies
WHISPER_CPP_DIR := $(DEPS_DIR)/whisper.cpp
FRAMEWORK_PATH := $(WHISPER_CPP_DIR)/build-apple/whisper.xcframework
LOCAL_DERIVED_DATA := $(CURDIR)/.local-build
LOCAL_TEST_DERIVED_DATA ?=
LOCAL_CODESIGN_IDENTITY ?=
export LOCAL_CODESIGN_IDENTITY
RELEASE_BUNDLE_ID := com.prakashjoshipax.VoiceInk
TEST_HOST_BUNDLE_ID := $(RELEASE_BUNDLE_ID).dev
RELEASE_APP := $(LOCAL_DERIVED_DATA)/Build/Products/Release/VoiceInk.app
LOCAL_XCODEBUILD = xcodebuild -project VoiceInk.xcodeproj -scheme VoiceInk \
	-destination "platform=macOS,arch=$$(uname -m)" \
	-clonedSourcePackagesDirPath "$(CURDIR)/.local-build/SourcePackages" \
	-skipPackageUpdates -skipPackagePluginValidation -skipMacroValidation
LOCAL_SETTINGS = -xcconfig LocalBuild.xcconfig VOICEINK_APP_ENTITLEMENTS="$(CURDIR)/VoiceInk/VoiceInk.local.entitlements"
UNIT_TESTS = -parallel-testing-enabled NO -only-testing:VoiceInkTests

.PHONY: all clean whisper setup build local local-build local-test pin-signing check healthcheck help dev run

# Default target
all: check build

# Both commands build the signed app for normal use.
build dev: local-build

# Prerequisites
check:
	@echo "Checking prerequisites..."
	@command -v git >/dev/null 2>&1 || { echo "git is not installed"; exit 1; }
	@command -v xcodebuild >/dev/null 2>&1 || { echo "xcodebuild is not installed (need Xcode)"; exit 1; }
	@command -v swift >/dev/null 2>&1 || { echo "swift is not installed"; exit 1; }
	@echo "Prerequisites OK"

healthcheck: check

# Build process
whisper:
	@mkdir -p $(DEPS_DIR)
	@if [ ! -d "$(FRAMEWORK_PATH)" ]; then \
		echo "Building whisper.xcframework in $(DEPS_DIR)..."; \
		if [ ! -d "$(WHISPER_CPP_DIR)" ]; then \
			git clone https://github.com/ggerganov/whisper.cpp.git $(WHISPER_CPP_DIR); \
		else \
			(cd $(WHISPER_CPP_DIR) && git pull); \
		fi; \
		cd $(WHISPER_CPP_DIR) && ./build-xcframework.sh; \
	else \
		echo "whisper.xcframework already built in $(DEPS_DIR), skipping build"; \
	fi

setup: whisper
	@echo "Whisper framework is ready at $(FRAMEWORK_PATH)"
	@echo "Please ensure your Xcode project references the framework from this new location."

SIGNING_SETTINGS = CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$$signer" DEVELOPMENT_TEAM="" OTHER_CODE_SIGN_FLAGS="--timestamp=none"

# Pin the signer in this user's login-keychain workflow and this checkout's xcconfig.
pin-signing: check
	@/usr/bin/python3 scripts/local-signing.py pin

local-build: check setup
	@set -eu; \
	signer=$$(/usr/bin/python3 scripts/local-signing.py resolve); \
	$(LOCAL_XCODEBUILD) -derivedDataPath "$(LOCAL_DERIVED_DATA)" -configuration Release \
		$(LOCAL_SETTINGS) $(SIGNING_SETTINGS) build; \
	/usr/bin/python3 scripts/local-signing.py verify "$$signer" "$(RELEASE_APP)" "$(RELEASE_BUNDLE_ID)"

local-test: check setup
	@/usr/bin/python3 -B -m unittest discover -s Tests/Signing
	@set -eu; \
	signer=$$(/usr/bin/python3 scripts/local-signing.py resolve); \
	test_parent="$(LOCAL_TEST_DERIVED_DATA)"; \
	test_parent=$${test_parent:-$${TMPDIR:-/tmp}}; \
	mkdir -p "$$test_parent" "$(LOCAL_DERIVED_DATA)/TestResults"; \
	scratch=$$(mktemp -d "$$test_parent/voiceink-unit.XXXXXXXX"); \
	host="$$scratch/Build/Products/Debug/VoiceInkTestsHost.app"; \
	cleanup() { \
		if [ -d "$$host" ]; then \
			/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$$host" >/dev/null 2>&1 || :; \
		fi; \
		rm -rf "$$scratch"; \
	}; \
	trap cleanup EXIT; trap 'exit 1' HUP INT TERM; \
	mkdir "$$scratch/home"; \
	build_tests() { \
		$(LOCAL_XCODEBUILD) -derivedDataPath "$$scratch" -configuration Debug \
			$(LOCAL_SETTINGS) $(SIGNING_SETTINGS) $(UNIT_TESTS) "$$@"; \
	}; \
	build_tests build-for-testing; \
	/usr/bin/python3 scripts/local-signing.py verify "$$signer" "$$host" "$(TEST_HOST_BUNDLE_ID)"; \
	TEST_RUNNER_CFFIXED_USER_HOME="$$scratch/home" TEST_RUNNER_VOICEINK_UNIT_TEST_HOST=1 \
		build_tests -resultBundlePath "$(LOCAL_DERIVED_DATA)/TestResults/$${scratch##*/}.xcresult" test-without-building

local: local-build
	@set -e; \
	APP_PATH="$(LOCAL_DERIVED_DATA)/Build/Products/Release/VoiceInk.app"; \
	rm -rf "$$HOME/Downloads/VoiceInk.app"; \
	ditto "$$APP_PATH" "$$HOME/Downloads/VoiceInk.app"; \
	echo "Build complete: $$HOME/Downloads/VoiceInk.app"

# Run application
run:
	@set -eu; \
	signer=$$(/usr/bin/python3 scripts/local-signing.py resolve); \
	for app in "/Applications/VoiceInk.app" "$$HOME/Downloads/VoiceInk.app" "$(RELEASE_APP)"; do \
		if [ -d "$$app" ]; then \
			/usr/bin/python3 scripts/local-signing.py verify "$$signer" "$$app" "$(RELEASE_BUNDLE_ID)"; \
			exec open "$$app"; \
		fi; \
	done; \
	echo "Build VoiceInk before running it." >&2; exit 1

# Cleanup
clean:
	@echo "Cleaning build artifacts..."
	@rm -rf $(DEPS_DIR)
	@echo "Clean complete"

# Help
help:
	@echo "Available targets:"
	@echo "  check/healthcheck  Check if required CLI tools are installed"
	@echo "  whisper            Clone and build whisper.cpp XCFramework"
	@echo "  setup              Copy whisper XCFramework to VoiceInk project"
	@echo "  build              Build and verify the signed Release app"
	@echo "  local              Build with the saved Release identity and copy the verified app to Downloads"
	@echo "  local-build        Build and verify the Release app in .local-build"
	@echo "  local-test         Run unit tests in a temporary host and save the test report"
	@echo "  pin-signing        Select the local signing certificate (LOCAL_CODESIGN_IDENTITY=<SHA or name>)"
	@echo "  run                Launch the built VoiceInk app"
	@echo "  dev                Alias for build"
	@echo "  all                Run full build process (default)"
	@echo "  clean              Remove build artifacts"
	@echo "  help               Show this help message"
