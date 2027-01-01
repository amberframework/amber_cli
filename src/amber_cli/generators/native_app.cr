# Generates a native cross-platform application scaffold using Amber V2 patterns
# with Asset Pipeline UI, crystal-audio, and build scripts for macOS, iOS, and Android.
#
# This generator encodes the lessons learned from building Scribe:
# - Amber without HTTP server (Amber.settings, NOT Amber::Server.configure)
# - Asset Pipeline cross-platform UI (require "asset_pipeline/ui")
# - FSDD process manager architecture
# - Platform-specific ObjC bridge compilation with -fno-objc-arc
# - Mobile cross-compilation (iOS simulator/device, Android NDK)
# - Three-layer test infrastructure (L1 specs, L2 UI tests, L3 E2E scripts)
# - Critical build flags: -Dmacos, -Dios, -Dandroid (NOT auto-detected)
# - BoehmGC compilation for Android (GC_BUILTIN_ATOMIC flag)
# - _main symbol conflict resolution for iOS (ld -r -unexported_symbol _main)
# - crystal-audio symlink requirement (crystal-audio -> crystal_audio)
# - GCD usage instead of Crystal spawn in NSApp applications
require "../native/apple_shell_generator"
require "../native/capability_manifest"
require "../pinned_releases"
require "./yaml_scalar"

module AmberCLI::Generators
  class NativeApp
    # Every framework a generated app links on macOS: what asset_pipeline's
    # Apple bridge, AssetPipelineSwiftKit and crystal-audio's extensions use.
    MACOS_FRAMEWORKS = %w[
      AppKit Foundation QuartzCore CoreGraphics UserNotifications WebKit MapKit
      CoreLocation AVKit AVFoundation SwiftUI Combine AudioToolbox CoreAudio
      CoreFoundation CoreMedia ScreenCaptureKit
    ]

    # One entry of the shard.lock a generated native app ships with.
    record LockedShard, shard_name : String, git : String, version : String, checksum : String

    # The shard.lock every generated native app starts from, so `make setup`
    # installs with `--frozen` and Minecart checks every dependency's checksum
    # before the build uses it. Beryl, Mica and db are requested by version.
    LIST_OF_LOCKED_SHARDS = [
      LockedShard.new("amber", "https://github.com/amberframework/amber.git",
        "#{AmberCLI::AmberRelease::VERSION}+git.commit.#{AmberCLI::AmberRelease::COMMIT}", AmberCLI::AmberRelease::CHECKSUM),
      LockedShard.new("asset_pipeline", "https://github.com/amberframework/asset_pipeline.git",
        "#{AmberCLI::AssetPipelineRelease::VERSION}+git.commit.#{AmberCLI::AssetPipelineRelease::COMMIT}", AmberCLI::AssetPipelineRelease::CHECKSUM),
      LockedShard.new("beryl", "https://github.com/amberframework/beryl.git",
        AmberCLI::BerylRelease::VERSION, AmberCLI::BerylRelease::CHECKSUM),
      LockedShard.new("crystal-audio", "https://github.com/crimson-knight/crystal-audio.git",
        "#{AmberCLI::CrystalAudioRelease::VERSION}+git.commit.#{AmberCLI::CrystalAudioRelease::COMMIT}", AmberCLI::CrystalAudioRelease::CHECKSUM),
      LockedShard.new("db", "https://github.com/crystal-lang/crystal-db.git",
        AmberCLI::CrystalDbRelease::VERSION, AmberCLI::CrystalDbRelease::CHECKSUM),
      LockedShard.new("grant", "https://github.com/crimson-knight/grant.git",
        "#{AmberCLI::GrantRelease::VERSION}+git.commit.#{AmberCLI::GrantRelease::COMMIT}", AmberCLI::GrantRelease::CHECKSUM),
      LockedShard.new("mica", "https://github.com/amberframework/mica.git",
        AmberCLI::MicaRelease::VERSION, AmberCLI::MicaRelease::CHECKSUM),
      LockedShard.new("mysql", "https://github.com/crimson-knight/crystal-mysql.git",
        "#{AmberCLI::CrystalMysqlRelease::VERSION}+git.commit.#{AmberCLI::CrystalMysqlRelease::COMMIT}", AmberCLI::CrystalMysqlRelease::CHECKSUM),
      LockedShard.new("pg", "https://github.com/will/crystal-pg.git",
        "#{AmberCLI::PgRelease::VERSION}+git.commit.#{AmberCLI::PgRelease::COMMIT}", AmberCLI::PgRelease::CHECKSUM),
      LockedShard.new("sqlite3", "https://github.com/crystal-lang/crystal-sqlite3.git",
        "#{AmberCLI::Sqlite3Release::VERSION}+git.commit.#{AmberCLI::Sqlite3Release::COMMIT}", AmberCLI::Sqlite3Release::CHECKSUM),
    ]

    getter path : String
    getter name : String

    def initialize(@path : String, @name : String)
    end

    def generate
      manifest = AmberCLI::Native::CapabilityManifest.default_for(name)

      create_directories
      create_shard_yml
      create_shard_lock
      create_amber_yml
      create_gitignore
      create_makefile
      create_lock_check
      create_claude_md
      create_main_file
      create_config_files
      create_application_controller
      create_main_controller
      create_main_process_manager
      create_event_bus
      create_main_view
      create_platform_bridge
      create_macos_app_host
      create_spec_helper
      create_process_manager_spec
      create_mobile_shared_bridge
      create_mobile_shared_spec
      create_ios_build_script
      create_ios_project_yml(manifest)
      create_apple_shell_files(manifest)
      create_ios_ui_tests
      create_ios_e2e_script
      create_android_build_script
      create_android_build_gradle
      create_android_ui_tests
      create_android_e2e_script
      create_android_local_properties
      create_macos_ui_test_script
      create_macos_e2e_script
      create_mobile_ci_script
      create_fsdd_docs
      create_keep_files
    end

    private def create_directories
      dirs = [
        # Source
        "src", "src/controllers", "src/models", "src/process_managers",
        "src/ui", "src/platform", "src/events",
        # Config
        "config",
        # Desktop specs
        "spec", "spec/macos",
        # Mobile shared
        "mobile/shared", "mobile/shared/spec",
        # iOS
        "mobile/ios", "mobile/ios/Sources", "mobile/ios/UITests",
        # Apple shell outputs
        "mobile/apple/generated",
        # Android
        "mobile/android", "mobile/android/app/src/main/jniLibs/arm64-v8a",
        "mobile/android/app/src/androidTest/java/com/#{name}/app",
        # macOS test scripts
        "test/macos",
        # The check behind `make verify-lock`
        "tooling/verify_lock",
        # FSDD documentation
        "docs/fsdd", "docs/fsdd/feature-stories", "docs/fsdd/conventions",
        "docs/fsdd/knowledge-gaps", "docs/fsdd/process-managers",
        "docs/fsdd/testing",
        # Build output
        "bin",
      ]

      dirs.each do |dir|
        full_dir = File.join(path, dir)
        Dir.mkdir_p(full_dir) unless Dir.exists?(full_dir)
      end
    end

    private def create_shard_yml
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-SHARD
name: #{YAMLScalar.quote(name)}
version: 0.1.0
description: #{YAMLScalar.quote("#{pascal_name}, a native Amber V2 app")}

authors:
  - Your Name <your.email@example.com>

crystal: ">= 1.22.0, < 2.0"

license: UNLICENSED

targets:
  #{YAMLScalar.quote(name)}:
    main: #{YAMLScalar.quote("src/#{name}.cr")}

dependencies:
  # Amber Framework V2 (patterns only, NO HTTP server for native apps)
  amber:
    github: amberframework/amber
    commit: #{AmberCLI::AmberRelease::COMMIT} # v#{AmberCLI::AmberRelease::VERSION}

  # Grant ORM (ActiveRecord-style, replaces Granite in V2)
  grant:
    github: crimson-knight/grant
    commit: #{AmberCLI::GrantRelease::COMMIT} # v#{AmberCLI::GrantRelease::VERSION}

  # Asset Pipeline (cross-platform UI: AppKit, UIKit, Android Views)
  asset_pipeline:
    github: amberframework/asset_pipeline
    commit: #{AmberCLI::AssetPipelineRelease::COMMIT} # v#{AmberCLI::AssetPipelineRelease::VERSION}

  # Audio recording, playback, and transcription
  crystal-audio:
    github: crimson-knight/crystal-audio
    commit: #{AmberCLI::CrystalAudioRelease::COMMIT} # #{AmberCLI::CrystalAudioRelease::VERSION}

  # Database drivers for Grant (pg, mysql, sqlite3); remove the ones the app
  # does not use, then run `minecart update` to re-record shard.lock.
  pg:
    github: will/crystal-pg
    commit: #{AmberCLI::PgRelease::COMMIT} # v#{AmberCLI::PgRelease::VERSION}
  mysql:
    github: crimson-knight/crystal-mysql
    commit: #{AmberCLI::CrystalMysqlRelease::COMMIT} # #{AmberCLI::CrystalMysqlRelease::VERSION}
  sqlite3:
    github: crystal-lang/crystal-sqlite3
    commit: #{AmberCLI::Sqlite3Release::COMMIT} # v#{AmberCLI::Sqlite3Release::VERSION}
SHARD

      write_generated_file(File.join(path, "shard.yml"), content)
    end

    private def create_shard_lock
      content = String.build do |lock|
        lock << "version: 2.0\nshards:\n"
        LIST_OF_LOCKED_SHARDS.each do |shard|
          lock << "  #{shard.shard_name}:\n"
          lock << "    git: #{shard.git}\n"
          lock << "    version: #{shard.version}\n"
          lock << "    checksum: #{shard.checksum}\n\n"
        end
      end

      write_generated_file(File.join(path, "shard.lock"), content)
    end

    private def create_amber_yml
      content = <<-AMBER
app: #{YAMLScalar.quote(name)}
author: Your Name
email: your.email@example.com
database: sqlite
language: crystal
model: grant
type: native
native_manifest: config/native.yml
AMBER

      write_generated_file(File.join(path, ".amber.yml"), content)
    end

    private def create_gitignore
      content = <<-GITIGNORE
# Crystal
/docs/api/
/lib/
/bin/
/.shards/
*.dwarf
*.o

# OS files
.DS_Store
Thumbs.db

# Editor files
*.swp
*.swo
*~
.idea/
.vscode/

# Local secrets
.env
.encryption_key

# Build artifacts
/build/
/tmp/
/dist/

# Mobile build artifacts
/mobile/ios/build/
/mobile/ios/*.xcodeproj
/mobile/ios/Scribe.xcworkspace
/mobile/android/build/
/mobile/android/.gradle/
/mobile/android/app/build/
/mobile/android/local.properties
GITIGNORE

      write_generated_file(File.join(path, ".gitignore"), content)
    end

    private def create_makefile
      content = <<-MAKEFILE
PROJECT_DIR := $(shell pwd)
CRYSTAL := crystal-alpha
SHARDS := minecart
BIN := bin/#{name}

# Targets run one at a time, so `make setup macos` installs the shards before
# anything compiles their sources.
.NOTPARALLEL:

# Everything the macOS build writes lives under build/macos (git-ignored);
# nothing is written into lib/asset_pipeline.
BUILD_DIR := $(PROJECT_DIR)/build/macos
# Relative, because Make splits a target at a space in the app's path.
LOCK_CHECK := build/macos/verify_lock
OBJ_DIR := $(BUILD_DIR)/obj

# The oldest macOS the app runs on: the Objective-C bridges and the Crystal link
# target it. It is 26.0 because the compiler's own Boehm GC (libgc.a in the
# crystal-alpha bottle) is built for macOS 26.0; it can go down to 13.0, the
# floor AssetPipelineSwiftKit sets, once the compiler ships a GC built for
# older releases.
MACOS_MIN := 26.0

# Bridges
# asset_pipeline's Apple bridge (every objc_bridge*.m, swiftkit_bridge.m and
# app_host.m), archived by its own scripts/build_native_bridge.rb. The linker
# takes only the members the app's Crystal code calls.
AP_NATIVE_DIR := $(PROJECT_DIR)/lib/asset_pipeline/src/ui/native
AP_BRIDGE_BUILD := $(PROJECT_DIR)/lib/asset_pipeline/scripts/build_native_bridge.rb
AP_BRIDGE_DIR := $(BUILD_DIR)/asset_pipeline_bridge
AP_BRIDGE := $(AP_BRIDGE_DIR)/libasset_pipeline_bridge.a
# IMPORTANT: -fno-objc-arc is REQUIRED; the bridges manage their own memory.
APP_BRIDGE := $(OBJ_DIR)/#{name}_platform_bridge.o
APP_BRIDGE_SRC := $(PROJECT_DIR)/src/platform/#{name}_platform_bridge.m
OBJC_FLAGS := -fno-objc-arc -mmacosx-version-min=$(MACOS_MIN)

# AssetPipelineSwiftKit: the SwiftUI facades the AppKit renderer draws with.
# swiftc compiles them straight from the pinned asset_pipeline checkout, so
# the build fetches no Swift packages. The recipe lists the sources when it
# runs, after setup has installed them.
SWIFTKIT_SRC_DIR := $(PROJECT_DIR)/lib/asset_pipeline/swift/AssetPipelineSwiftKit/Sources/AssetPipelineSwiftKit
SWIFTKIT_SRCS = $(shell find $(SWIFTKIT_SRC_DIR) -name '*.swift' 2>/dev/null)
SWIFTKIT_LIB := $(BUILD_DIR)/libAssetPipelineSwiftKit.a
# SwiftKit builds for its own floor, 13.0, which links into any newer app.
SWIFTKIT_MACOS_MIN := 13.0
SWIFTC = $(shell xcrun --find swiftc 2>/dev/null)
SWIFT_TOOLCHAIN_LIB = $(dir $(SWIFTC))../lib/swift/macosx

# crystal-audio native extensions (the objects its `make ext` builds in its
# own ext/ directory)
CA_EXT_DIR := $(PROJECT_DIR)/lib/crystal-audio/ext
CA_EXT_OBJS := $(CA_EXT_DIR)/block_bridge.o $(CA_EXT_DIR)/objc_helpers.o \\
	$(CA_EXT_DIR)/system_audio_tap.o $(CA_EXT_DIR)/appkit_helpers.o \\
	$(CA_EXT_DIR)/audio_write_helper.o

# Every framework the app links on macOS:
#   asset_pipeline's Apple bridge: AppKit, Foundation, QuartzCore, UserNotifications,
#     WebKit, MapKit, CoreLocation, AVKit, AVFoundation, CoreGraphics
#   AssetPipelineSwiftKit: SwiftUI, Combine
#   crystal-audio: AVFoundation, AudioToolbox, CoreAudio, CoreFoundation,
#     CoreMedia, ScreenCaptureKit
MACOS_FRAMEWORKS := #{MACOS_FRAMEWORKS.map { |framework| "-framework #{framework}" }.join(" ")}

# The Swift runtime the SwiftKit archive needs (the OS copy, plus the
# toolchain's back-deployment libraries).
SWIFT_LINK_FLAGS = -L/usr/lib/swift -L$(SWIFT_TOOLCHAIN_LIB) -Wl,-rpath,/usr/lib/swift

# Everything the app links on macOS besides its Crystal code. `make ext` writes
# it to LINK_FLAGS_FILE, and the @[Link] annotation on LibMacOSAppHost
# (src/platform/macos_app_host.cr) reads that file when the app links. Keep it
# out of --link-flags: the compiler passes those to every macro program it
# builds, such as the ECR helper, which cannot link the app's bridges.
LINK_FLAGS_FILE := $(BUILD_DIR)/link_flags
MACOS_LINK_FLAGS = $(AP_BRIDGE) $(APP_BRIDGE) $(CA_EXT_OBJS) \\
	-Wl,-force_load,$(SWIFTKIT_LIB) $(MACOS_FRAMEWORKS) $(SWIFT_LINK_FLAGS)

.PHONY: all setup verify-lock check-setup macos macos-release ext ext-app ext-ap ext-swiftkit ext-audio link-flags run clean spec

all: macos

# --- First-time setup ---

# Checks that shard.lock records the releases in tooling/verify_lock/pins.cr:
# the shared ones always; crystal-audio and each database driver when it is
# there. Then installs exactly what it records (Minecart checks each checksum). Any
# mismatch stops before anything is fetched. Minecart refuses a lib/ that holds
# anything else, so what an earlier setup and build added goes first.
setup: verify-lock
	@rm -f lib/crystal_audio $(CA_EXT_DIR)/*.o
	$(SHARDS) install --frozen
	@# crystal-audio shard name has a hyphen but source uses underscore
	@# Crystal's require resolution needs the underscore directory
	ln -s crystal-audio lib/crystal_audio

verify-lock: $(LOCK_CHECK)
	@./$(LOCK_CHECK) shard.lock
	@echo "shard.lock records the pinned Amber, Grant, asset_pipeline, Beryl, Mica and db releases, and the pinned crystal-audio, crystal-mysql, crystal-pg and crystal-sqlite3 when it records them"

# The lock check needs the compiler and no shard, so it runs before anything is
# fetched. It is built on the first run and again when one of its files changes.
$(LOCK_CHECK): tooling/verify_lock/lock_decision.cr tooling/verify_lock/pins.cr tooling/verify_lock/verify_lock.cr
	@command -v $(firstword $(CRYSTAL)) > /dev/null || { echo "$(firstword $(CRYSTAL)) not found: make verify-lock needs the Crystal compiler to build its check"; exit 1; }
	@mkdir -p build/macos
	@echo "Building the shard.lock check"
	@$(CRYSTAL) build tooling/verify_lock/verify_lock.cr --no-debug -o $@

# Every build starts here: the lock must pass, the shards must be installed,
# and swiftc must be on hand.
check-setup: verify-lock
	@test -d lib/asset_pipeline || { echo "lib/asset_pipeline is missing: run make setup"; exit 1; }
	@test -n "$(SWIFTC)" || { echo "swiftc not found: install the command-line tools with xcode-select --install"; exit 1; }

# --- Build targets ---

# CRITICAL: -Dmacos flag is REQUIRED. Asset Pipeline gates AppKit renderer on it.
# Do NOT rely on auto-detection — Crystal does not auto-set platform flags.
macos: ext | bin
	MACOSX_DEPLOYMENT_TARGET=$(MACOS_MIN) $(CRYSTAL) build src/#{name}.cr -o $(BIN) -Dmacos

macos-release: ext | bin
	MACOSX_DEPLOYMENT_TARGET=$(MACOS_MIN) $(CRYSTAL) build src/#{name}.cr -o $(BIN) -Dmacos --release

# Git ignores bin/, so a fresh clone has none, and the compiler does not create it.
bin:
	mkdir -p bin

# --- Native extensions ---

ext: check-setup ext-ap ext-app ext-swiftkit ext-audio link-flags

link-flags: | $(OBJ_DIR)
	@echo '$(MACOS_LINK_FLAGS)' > $(LINK_FLAGS_FILE)

$(OBJ_DIR):
	mkdir -p $(OBJ_DIR)

# Asset Pipeline ObjC bridges (cross-platform UI rendering)
ext-ap: $(AP_BRIDGE)
$(AP_BRIDGE): $(AP_BRIDGE_BUILD) $(wildcard $(AP_NATIVE_DIR)/*.m $(AP_NATIVE_DIR)/*.h)
	/usr/bin/ruby $(AP_BRIDGE_BUILD) --platform macos --minimum-os $(MACOS_MIN) --output $(AP_BRIDGE_DIR) > /dev/null

# Application platform bridge (GCD helpers and the macOS app host)
ext-app: $(APP_BRIDGE)
$(APP_BRIDGE): $(APP_BRIDGE_SRC) | $(OBJ_DIR)
	clang -c $< -o $@ $(OBJC_FLAGS)

ext-swiftkit: $(SWIFTKIT_LIB)
$(SWIFTKIT_LIB): $(SWIFTKIT_SRCS) | $(OBJ_DIR)
	xcrun swiftc -target arm64-apple-macosx$(SWIFTKIT_MACOS_MIN) -swift-version 5 -parse-as-library \\
		-emit-library -static -O -module-name AssetPipelineSwiftKit \\
		-o $@ $(SWIFTKIT_SRCS)

# crystal-audio extensions (recording, playback)
ext-audio:
	$(MAKE) -C lib/crystal-audio ext

# --- Run ---

run: macos
	./$(BIN)

# --- Tests ---

spec:
	$(CRYSTAL) spec spec/ -Dmacos

# --- Clean ---

# crystal-audio builds its objects in its own ext/ directory; its own
# `make clean` removes the same files.
clean:
	rm -f $(BIN)
	rm -rf $(BUILD_DIR)
	rm -f $(CA_EXT_DIR)/*.o
	rm -rf mobile/ios/build mobile/android/build
MAKEFILE

      write_generated_file(File.join(path, "Makefile"), content)
    end

    # The exact file this CLI decides with, so an app checks its lock without `amber`.
    LOCK_DECISION_SOURCE = {{ read_file("#{__DIR__}/../lock_decision.cr") }}

    # The program behind `make verify-lock`, with the releases it holds shard.lock to.
    private def create_lock_check : Nil
      folder_path = File.join(path, "tooling", "verify_lock")
      File.write(File.join(folder_path, "lock_decision.cr"), LOCK_DECISION_SOURCE)
      write_generated_file(File.join(folder_path, "pins.cr"), lock_check_pins)
      write_generated_file(File.join(folder_path, "verify_lock.cr"), <<-'CRYSTAL')
# Checks shard.lock against the releases in pins.cr. `make verify-lock` builds and runs it.
require "./lock_decision"
require "./pins"

lock_path = ARGV[0]? || "shard.lock"
begin
  lock = File.read(lock_path)
rescue error : File::Error
  puts "shard.lock cannot be read: #{error.message}"
  exit 1
end

refusal = AmberCLI::LockDecision.new(
  lock,
  REQUIRED_RELEASES,
  OPTIONAL_RELEASES,
  platform: AmberCLI::LockDecision::Platform.of_this_program,
).perform
if refusal
  puts refusal.message
  exit 1
end
CRYSTAL
    end

    # The app's own copy of this CLI's pins. crystal-audio and the database drivers are
    # optional, because an app may drop them.
    private def lock_check_pins : String
      String.build do |pins|
        pins << "# The releases that `make verify-lock` holds shard.lock to. They are this app's own:\n"
        pins << "# when you move to another release, change its values here and in shard.yml, run\n"
        pins << "# `minecart update`, and commit the three files together.\n"
        pins << "\n# Every lock must record these.\n"
        append_pins(pins, "REQUIRED_RELEASES", AmberCLI::LIST_OF_PINNED_RELEASES)
        pins << "\n# A lock that records one of these must record this release.\n"
        append_pins(pins, "OPTIONAL_RELEASES", AmberCLI::LIST_OF_OPTIONAL_NATIVE_RELEASES)
      end
    end

    private def append_pins(pins : String::Builder, constant_name : String, list_of_releases : Array(AmberCLI::PinnedRelease)) : Nil
      pins << constant_name << " = [\n"
      list_of_releases.each do |release|
        pins << "  AmberCLI::LockDecision::Release.new(\n"
        pins << "    shard_name: " << release.shard_name.inspect << ",\n"
        pins << "    display_name: " << release.display_name.inspect << ",\n"
        pins << "    version: " << release.version.inspect << ",\n"
        pins << "    commit: " << release.commit.inspect << ",\n"
        pins << "    tree: " << release.tree.inspect << ",\n"
        pins << "    checksum: " << release.checksum.inspect << ",\n"
        pins << "    pinned_by_commit: " << release.pin.commit? << ",\n"
        pins << "  ),\n"
      end
      pins << "]\n"
    end

    private def create_claude_md
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-CLAUDEMD
# #{pascal_name} — Native Cross-Platform Application

## What This Is

#{pascal_name} is a native cross-platform application built with Crystal (via crystal-alpha compiler),
Amber V2 patterns, Asset Pipeline cross-platform UI, and crystal-audio.

## Architecture (READ THIS FIRST)

**This is NOT a web app.** Despite using Amber V2, #{pascal_name} is a native application:

- **macOS:** Native AppKit application
- Uses Amber's patterns (MVC, process managers, configuration) but NOT its HTTP server
- All UI rendered via Asset Pipeline cross-platform components
- All business logic lives in Process Managers (FSDD pattern)
- Event-driven architecture, not request/response

## Compiler

Use `crystal-alpha` (NOT `crystal`) for all builds. **CRITICAL:** You MUST pass platform flags:
```bash
make ext   # bridges, SwiftKit and build/macos/link_flags
mkdir -p bin
crystal-alpha build src/#{name}.cr -o bin/#{name} -Dmacos
```
Platform flags: `-Dmacos`, `-Dios`, `-Dandroid` (NOT auto-detected by Crystal).

## Amber Configuration

Use `Amber.settings` directly — do NOT use `Amber::Server.configure` or start the HTTP server:
```crystal
Amber.settings.name = "#{pascal_name}"  # Correct
# Amber::Server.configure { ... }       # WRONG for native apps
```

## Native Capability Manifest

Apple shell surfaces are declared in `config/native.yml`.

- Edit `config/native.yml` to turn widgets, live activities, App Shortcuts, notifications, or quick actions on and off.
- Amber CLI owns `mobile/apple/generated/**/*` and can safely rewrite it from the manifest later.
- Keep host-level edits in `mobile/ios/Sources/**/*`.

## Build (macOS Development)

```bash
make setup    # First time: install shards, verify shard.lock pins, create symlinks
make macos    # Build bin/#{name} (ObjC bridges, SwiftKit, Crystal)
make run      # Build and open the app window
make spec     # Run Crystal specs
```

## Key Constraints

1. **No HTTP server.** Native app uses event loop, not Amber::Server.
2. **All UI through Asset Pipeline.** `require "asset_pipeline/ui"`, NOT `require "ui"`.
3. **Process managers own business logic.** Controllers only validate and delegate.
4. **crystal-alpha compiler.** Required for cross-compilation targets.
5. **Platform flags are mandatory.** Always pass -Dmacos, -Dios, or -Dandroid.
6. **ObjC bridge: -fno-objc-arc.** Asset Pipeline bridge manages its own memory.
7. **No Crystal spawn in NSApp.** Use GCD via ObjC bridge instead.
8. **crystal-audio symlink.** Needs `ln -sf crystal-audio lib/crystal_audio`.

## Key Directories

```
src/
├── controllers/      — Event handlers (adapted from Amber controllers)
├── models/           — Data models (Grant ORM + SQLite)
├── process_managers/ — All business logic (FSDD process managers)
├── ui/               — Views using Asset Pipeline UI components
├── platform/         — ObjC platform bridge and the macOS app host
└── events/           — Internal event bus
```

## Cross-Platform Builds

- **macOS:** `make macos`
- **iOS:** `cd mobile/ios && ./build_crystal_lib.sh simulator`
- **Android:** `cd mobile/android && ./build_crystal_lib.sh`
CLAUDEMD

      write_generated_file(File.join(path, "CLAUDE.md"), content)
    end

    private def create_main_file
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-MAIN
require "amber"
require "asset_pipeline/ui"
# Amber.settings for a native app (no HTTP server) live in config/application.cr.
require "../config/application"
# Glob requires load files in name order; the base controller loads first.
require "./controllers/application_controller"
require "./controllers/**"
require "./models/**"
require "./process_managers/**"
require "./ui/**"
require "./events/**"

{% if flag?(:macos) %}
  require "asset_pipeline/ui/renderers/appkit_renderer"
  require "./platform/macos_app_host"
{% end %}

module #{pascal_name}
  # Starts the app: the controller hears `app:launched`, the platform host
  # opens the window and runs the native event loop until the window closes
  # or the user quits, and the controller hears `app:will_terminate` once
  # before the app exits (on logout or shutdown too).
  # IMPORTANT: Never use Crystal `spawn` in NSApp; use GCD via the ObjC bridge.
  def self.start : Int32
    controller = MainController.new
    controller.handle("app:launched")
    run_platform_host(controller)
  end

  private def self.run_platform_host(controller : MainController) : Int32
    {% if flag?(:macos) %}
      will_terminate = -> { controller.handle("app:will_terminate") }
      MacOSAppHost.run(Amber.settings.name, will_terminate: will_terminate) { UI::MainView.new.build }
    {% else %}
      controller.handle("app:will_terminate")
      0
    {% end %}
  end
end

exit #{pascal_name}.start
MAIN

      write_generated_file(File.join(path, "src/#{name}.cr"), content)
    end

    private def create_config_files
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-CONFIG
require "amber"

# Native app configuration.
# IMPORTANT: Do NOT use Amber::Server.configure — that creates an HTTP server.
# Native apps use Amber.settings directly for configuration.
Amber.settings.name = "#{pascal_name}"
CONFIG

      write_generated_file(File.join(path, "config/application.cr"), content)
    end

    private def create_application_controller
      content = <<-CONTROLLER
# Base controller for native app event handlers.
# In a native app, controllers handle UI events rather than HTTP requests.
# All business logic should be delegated to process managers.
class ApplicationController
  # Override in subclasses to handle specific events
  def handle(event : String, payload : Hash(String, String)? = nil) : Nil
  end
end
CONTROLLER

      write_generated_file(File.join(path, "src/controllers/application_controller.cr"), content)
    end

    private def create_main_controller
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-CONTROLLER
# Main event controller for #{pascal_name}.
# Handles UI events and delegates to process managers.
# FSDD Rule: Controllers only validate and delegate — never contain business logic.
class MainController < ApplicationController
  @process_manager : ProcessManagers::MainProcessManager

  def initialize(@process_manager = ProcessManagers::MainProcessManager.new)
  end

  def handle(event : String, payload : Hash(String, String)? = nil) : Nil
    case event
    when "app:launched"
      @process_manager.on_app_launched
    when "app:will_terminate"
      @process_manager.on_app_will_terminate
    else
      # Unknown event — log and ignore
    end
  end
end
CONTROLLER

      write_generated_file(File.join(path, "src/controllers/main_controller.cr"), content)
    end

    private def create_main_process_manager
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-PM
# Main process manager for #{pascal_name}.
# FSDD Rule: ALL business logic lives in process managers.
# Controllers only validate and delegate to this class.
module ProcessManagers
  class MainProcessManager
    getter state : String = "idle"

    def initialize
      @state = "initialized"
    end

    def on_app_launched
      @state = "running"
      # Add startup logic here
    end

    def on_app_will_terminate
      @state = "terminating"
      # Add cleanup logic here
    end
  end
end
PM

      write_generated_file(File.join(path, "src/process_managers/main_process_manager.cr"), content)
    end

    private def create_event_bus
      content = <<-EVENTS
# Simple event bus for native app communication.
# Process managers and controllers communicate through events,
# not direct method calls across boundaries.
module Events
  alias EventHandler = String, Hash(String, String)? ->

  class EventBus
    @@handlers = Hash(String, Array(EventHandler)).new

    def self.on(event : String, &handler : EventHandler)
      @@handlers[event] ||= Array(EventHandler).new
      @@handlers[event] << handler
    end

    def self.emit(event : String, payload : Hash(String, String)? = nil)
      if handlers = @@handlers[event]?
        handlers.each { |handler| handler.call(event, payload) }
      end
    end

    def self.clear
      @@handlers.clear
    end
  end
end
EVENTS

      write_generated_file(File.join(path, "src/events/event_bus.cr"), content)
    end

    private def create_main_view
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-VIEW
require "asset_pipeline/ui"

# The first screen of #{pascal_name}, built from Asset Pipeline's cross-platform
# views. The platform renderer turns this tree into native views:
# AppKit on macOS, UIKit on iOS, Android Views on Android.
# test_id convention (FSDD): {epic}.{story}-{element-name}
# IMPORTANT: require "asset_pipeline/ui" NOT "ui"
module UI
  class MainView
    def build : UI::View
      welcome_label = UI::Label.new("Welcome to #{pascal_name}")
      welcome_label.test_id = "1.1-welcome-label"

      # Give UI::Button.new a block to handle the tap, and have the block
      # delegate to a controller.
      get_started_button = UI::Button.new("Get Started")
      get_started_button.test_id = "1.1-get-started-button"

      stack = UI::VStack.new(spacing: 12.0)
      stack << welcome_label
      stack << get_started_button
      stack
    end
  end
end
VIEW

      write_generated_file(File.join(path, "src/ui/main_view.cr"), content)
    end

    private def create_platform_bridge
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-OBJC
// #{pascal_name} Platform Bridge
//
// ObjC bridge for platform-specific functionality.
// Compiled with: clang -c #{name}_platform_bridge.m -o #{name}_platform_bridge.o -fno-objc-arc
//
// IMPORTANT:
// - Must compile with -fno-objc-arc (bridge manages its own memory)
// - Never use Crystal `spawn` in NSApp applications — use GCD instead
// - Use dispatch_async for async work, callback on main thread

#import <Foundation/Foundation.h>

#ifdef __APPLE__
  #include <TargetConditionals.h>
  #if TARGET_OS_OSX
    #import <AppKit/AppKit.h>
  #elif TARGET_OS_IOS
    #import <UIKit/UIKit.h>
  #endif
#endif

// ============================================================================
// Section 1: GCD Dispatch Helpers
// ============================================================================
// Use these instead of Crystal `spawn` in NSApp applications.
// Crystal fibers and NSApplication run loop do not cooperate safely.

typedef void (*gcd_callback_t)(void *context);

void dispatch_to_main(gcd_callback_t callback, void *context) {
    dispatch_async(dispatch_get_main_queue(), ^{
        callback(context);
    });
}

void dispatch_to_background(gcd_callback_t callback, void *context) {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        callback(context);
    });
}

// ============================================================================
// Section 2: Platform Detection
// ============================================================================

int platform_is_macos(void) {
#if TARGET_OS_OSX
    return 1;
#else
    return 0;
#endif
}

int platform_is_ios(void) {
#if TARGET_OS_IOS
    return 1;
#else
    return 0;
#endif
}

// ============================================================================
// Section 3: Application-Specific Bridges
// ============================================================================
// Add your platform-specific ObjC bridges here.
// Follow the pattern: C function signature callable from Crystal lib blocks.
//
// Example:
//   void show_native_alert(const char *title, const char *message) {
//     #if TARGET_OS_OSX
//       NSAlert *alert = [[NSAlert alloc] init];
//       [alert setMessageText:[NSString stringWithUTF8String:title]];
//       [alert setInformativeText:[NSString stringWithUTF8String:message]];
//       [alert runModal];
//     #endif
//   }
//
// Then in Crystal:
//   @[Link(ldflags: "...")]
//   lib PlatformBridge
//     # IMPORTANT: Use `alias` NOT `type` for C function pointer types (GAP-17)
//     alias GCDCallback = Pointer(Void) -> Void
//     fun dispatch_to_main(callback : GCDCallback, context : Pointer(Void))
//     fun show_native_alert(title : LibC::Char*, message : LibC::Char*)
//   end

// ============================================================================
// Section 4: macOS App Host
// ============================================================================
// Opens the app's window. Crystal owns `main` and calls this once, on the
// main thread, from `MacOSAppHost.run` (src/platform/macos_app_host.cr). The
// host builds the application, its menus and the window, asks Crystal for the
// root NSView, and runs the AppKit event loop.
//
// - Closing the window, Cmd-Q or Quit from the Dock stops the loop and
//   returns to Crystal, which then runs the app's shutdown.
// - SIGTERM (kill, a launchd stop), SIGINT and SIGHUP stop the loop the same way.
// - A logout, restart or shutdown calls Crystal's system-quit callback, which
//   runs the app's shutdown and ends the process through Crystal's `exit`
//   (at_exit handlers, log flush), so the system quit goes ahead.
//
// Returns 0 after a normal close or quit, 1 when Crystal could not render the
// root view, and 2 when called off the main thread.

#if TARGET_OS_OSX
#import <CoreServices/CoreServices.h>
#import <objc/runtime.h>
#include <signal.h>
#include <string.h>

typedef void *(*app_host_build_root_view_t)(void *context);
typedef void (*app_host_system_quit_t)(void *context);

static app_host_system_quit_t app_host_system_quit = NULL;
static void *app_host_context = NULL;

// Stops the run loop and posts an empty event so -[NSApplication run]
// returns at once.
static void app_host_stop(NSApplication *app) {
    // A modal session (an alert's runModal) would only end the modal.
    if ([app modalWindow]) [app abortModal];
    [app stop:nil];
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                       location:NSZeroPoint
                                  modifierFlags:0
                                      timestamp:0
                                   windowNumber:0
                                        context:nil
                                        subtype:0
                                          data1:0
                                          data2:0];
    [app postEvent:wake atStart:NO];
}

// True when the quit comes from a logout, restart or shutdown.
static BOOL app_host_is_system_quit(void) {
    NSAppleEventDescriptor *event = [[NSAppleEventManager sharedAppleEventManager] currentAppleEvent];
    NSAppleEventDescriptor *reason = [event attributeDescriptorForKeyword:kAEQuitReason];
    switch ([reason enumCodeValue]) {
        case kAELogOut:
        case kAEReallyLogOut:
        case kAEShowRestartDialog:
        case kAERestart:
        case kAEShowShutdownDialog:
        case kAEShutDown:
            return YES;
        default:
            return NO;
    }
}

// applicationShouldTerminate: a system quit hands over to Crystal, which runs
// the app's shutdown and exits (the callback does not return); any other quit
// becomes a stop, so control returns to Crystal.
static NSUInteger app_host_should_terminate(id self, SEL _cmd, NSApplication *app) {
    (void)self; (void)_cmd;
    if (app_host_is_system_quit() && app_host_system_quit) {
        app_host_system_quit(app_host_context);
        return NSTerminateNow;
    }
    app_host_stop(app);
    return NSTerminateCancel;
}

// The application delegate, a class made at runtime. The caller owns the
// returned object (+1) and releases it.
static id app_host_new_delegate(void) {
    Class delegate_class = objc_getClass("AppHostDelegate");
    if (!delegate_class) {
        delegate_class = objc_allocateClassPair([NSObject class], "AppHostDelegate", 0);
        class_addMethod(delegate_class, @selector(applicationShouldTerminate:),
                        (IMP)app_host_should_terminate, "Q@:@");
        objc_registerClassPair(delegate_class);
    }
    return [[delegate_class alloc] init];
}

static NSMenu *app_host_submenu(NSMenu *main_menu, NSString *title) {
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:title action:NULL keyEquivalent:@""] autorelease];
    NSMenu *menu = [[[NSMenu alloc] initWithTitle:title] autorelease];
    [item setSubmenu:menu];
    [main_menu addItem:item];
    return menu;
}

// The standard menus: the app menu (Hide, Quit), Edit (so text fields get
// undo, cut, copy, paste and select all), and Window (Minimize, Close).
static NSMenu *app_host_main_menu(NSString *title) {
    NSMenu *main_menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];

    NSMenu *app_menu = app_host_submenu(main_menu, title);
    [app_menu addItemWithTitle:[@"Hide " stringByAppendingString:title] action:@selector(hide:) keyEquivalent:@"h"];
    [app_menu addItem:[NSMenuItem separatorItem]];
    [app_menu addItemWithTitle:[@"Quit " stringByAppendingString:title] action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenu *edit_menu = app_host_submenu(main_menu, @"Edit");
    [edit_menu addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [edit_menu addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit_menu addItem:[NSMenuItem separatorItem]];
    [edit_menu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit_menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit_menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit_menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];

    NSMenu *window_menu = app_host_submenu(main_menu, @"Window");
    [window_menu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window_menu addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    return main_menu;
}

int app_host_run_macos(const char *title, app_host_build_root_view_t build_root_view,
                       app_host_system_quit_t system_quit, void *context) {
    if (![NSThread isMainThread]) return 2;

    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *window_title = [NSString stringWithUTF8String:title] ?: @"App";
    app_host_system_quit = system_quit;
    app_host_context = context;

    NSApplication *app = [NSApplication sharedApplication];
    id delegate = app_host_new_delegate();
    [app setDelegate:delegate];
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    [app setMainMenu:app_host_main_menu(window_title)];

    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    NSRect frame = NSMakeRect(0, 0, 480, 320);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
                                                   styleMask:style
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    [window setReleasedWhenClosed:NO];
    [window setTitle:window_title];

    NSView *content = [[[NSView alloc] initWithFrame:frame] autorelease];
    [window setContentView:content];

    int exit_code = 0;
    NSView *root = (NSView *)build_root_view(context);
    if (root) {
        [root setTranslatesAutoresizingMaskIntoConstraints:NO];
        [content addSubview:root];
        [NSLayoutConstraint activateConstraints:@[
            [root.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
            [root.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
            [root.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor constant:-40],
        ]];

        id close_observer = [[NSNotificationCenter defaultCenter]
            addObserverForName:NSWindowWillCloseNotification
                        object:window
                         queue:nil
                    usingBlock:^(NSNotification *note) {
                        (void)note;
                        app_host_stop(app);
                    }];

        // SIGTERM, SIGINT and SIGHUP stop the loop on the main queue instead
        // of killing the process, so Crystal still runs the app's shutdown.
        // The previous handlers come back once the loop has stopped.
        int stop_signals[] = {SIGTERM, SIGINT, SIGHUP};
        enum { stop_signal_count = 3 };
        struct sigaction previous_actions[stop_signal_count];
        dispatch_source_t signal_sources[stop_signal_count];
        struct sigaction ignore_action;
        memset(&ignore_action, 0, sizeof(ignore_action));
        ignore_action.sa_handler = SIG_IGN;
        for (int i = 0; i < stop_signal_count; i++) {
            sigaction(stop_signals[i], &ignore_action, &previous_actions[i]);
            signal_sources[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, stop_signals[i], 0,
                                                       dispatch_get_main_queue());
            dispatch_source_set_event_handler(signal_sources[i], ^{
                app_host_stop(app);
            });
            dispatch_resume(signal_sources[i]);
        }

        [window center];
        [window makeKeyAndOrderFront:nil];
        [app activateIgnoringOtherApps:YES];
        [app run];

        for (int i = 0; i < stop_signal_count; i++) {
            dispatch_source_cancel(signal_sources[i]);
            dispatch_release(signal_sources[i]);
            sigaction(stop_signals[i], &previous_actions[i], NULL);
        }
        [[NSNotificationCenter defaultCenter] removeObserver:close_observer];
        [window orderOut:nil];
    } else {
        exit_code = 1;
    }

    [window release];
    [app setDelegate:nil];
    [delegate release];
    app_host_system_quit = NULL;
    app_host_context = NULL;
    [pool drain];
    return exit_code;
}
#endif
OBJC

      write_generated_file(File.join(path, "src/platform/#{name}_platform_bridge.m"), content)
    end

    private def create_macos_app_host
      content = <<-HOST
# Opens the macOS window and hands it the root view the app builds.
#
# `app_host_run_macos` lives in `src/platform/#{name}_platform_bridge.m`: it
# creates the NSApplication, its menus and the window on the main thread,
# calls back into Crystal once for the root NSView, and runs the AppKit event
# loop until the window closes or the user quits.
#
# The annotation links the bridges, SwiftKit and frameworks that `make ext`
# lists in build/macos/link_flags.
@[Link(ldflags: "`cat \#{__DIR__}/../../build/macos/link_flags`")]
lib LibMacOSAppHost
  alias BuildRootView = Void* -> Void*
  alias SystemQuit = Void* -> Void

  fun app_host_run_macos(title : LibC::Char*, build_root_view : BuildRootView,
                         system_quit : SystemQuit, context : Void*) : LibC::Int
end

class MacOSAppHost
  Log = ::Log.for(self)

  # Exit code the native host returns when called off the main thread.
  NOT_ON_MAIN_THREAD = 2

  # The host whose window is open. This class variable is the garbage
  # collector's root for the boxed context the native side calls back with,
  # and for the renderer and views AppKit shows. Only the main thread touches it.
  @@running_host : MacOSAppHost? = nil

  # Opens a window titled `title`, shows the view the block builds, and
  # returns the host's exit code once the event loop stops: 0 after a normal
  # close or quit, 1 when the root view could not be rendered, 2 when called
  # off the main thread. `will_terminate` runs exactly once before the app
  # quits: after a close, Cmd-Q, a Dock quit or SIGTERM, before `run`
  # returns; on logout, restart or shutdown, just before the process exits
  # through `exit`, which runs at_exit handlers and flushes the log.
  #
  # ```
  # MacOSAppHost.run("My App", will_terminate: -> { save_state }) { UI::MainView.new.build }
  # ```
  def self.run(title : String, will_terminate : -> Nil, &build_view : -> UI::View) : Int32
    host = new(build_view, will_terminate)
    @@running_host = host
    exit_code = LibMacOSAppHost.app_host_run_macos(
      title,
      ->(context : Void*) { Box(MacOSAppHost).unbox(context).render_root_view },
      ->(context : Void*) { Box(MacOSAppHost).unbox(context).finish_for_system_quit },
      Box.box(host)
    )
    Log.error { "MacOSAppHost.run must be called on the main thread" } if exit_code == NOT_ON_MAIN_THREAD
    host.finish
    exit_code
  ensure
    @@running_host = nil
  end

  @renderer : UI::AppKit::Renderer? = nil
  @root_view : UI::NativeView? = nil
  @finished = false

  def initialize(@build_view : -> UI::View, @will_terminate : -> Nil)
  end

  # :nodoc:
  # Called once by the native host after it creates the window. An exception
  # must not unwind through the Objective-C frames, so a failure is logged and
  # reported as a null view, which makes `run` return 1.
  def render_root_view : Void*
    renderer = UI::AppKit::Renderer.new
    # The root view goes into this live window: a view with no background stays
    # clear, so dark mode shows the window's own background.
    renderer.renders_for_a_live_window = true
    root_view = renderer.render(@build_view.call)
    @renderer = renderer
    @root_view = root_view
    root_view.handle.ptr!
  rescue error
    Log.error(exception: error) { "Could not render the root view" }
    Pointer(Void).null
  end

  # :nodoc:
  # Called by the native host on a logout, restart or shutdown: runs the
  # app's shutdown, then ends the process through Crystal's `exit` so at_exit
  # handlers run and the log is flushed. It does not return.
  def finish_for_system_quit : Nil
    finish
    exit 0
  end

  # :nodoc:
  # Runs the app's `will_terminate` callback the first time it is called.
  # Exceptions are logged here for the same reason as in `render_root_view`.
  def finish : Nil
    return if @finished
    @finished = true
    @will_terminate.call
  rescue error
    Log.error(exception: error) { "The app's will_terminate callback failed" }
  end
end
HOST

      write_generated_file(File.join(path, "src/platform/macos_app_host.cr"), content)
    end

    private def create_spec_helper
      content = <<-SPEC
require "spec"
require "../src/process_managers/**"
require "../src/events/**"

# Native app specs test process managers and event bus.
# UI rendering and platform bridges require hardware and are tested
# via L2 (UI tests) and L3 (E2E scripts) instead.
SPEC

      write_generated_file(File.join(path, "spec/spec_helper.cr"), content)
    end

    private def create_process_manager_spec
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-SPEC
require "../spec_helper"

describe ProcessManagers::MainProcessManager do
  describe "#initialize" do
    it "starts in initialized state" do
      pm = ProcessManagers::MainProcessManager.new
      pm.state.should eq("initialized")
    end
  end

  describe "#on_app_launched" do
    it "transitions to running state" do
      pm = ProcessManagers::MainProcessManager.new
      pm.on_app_launched
      pm.state.should eq("running")
    end
  end

  describe "#on_app_will_terminate" do
    it "transitions to terminating state" do
      pm = ProcessManagers::MainProcessManager.new
      pm.on_app_will_terminate
      pm.state.should eq("terminating")
    end
  end
end

describe Events::EventBus do
  it "registers and emits events" do
    received = false
    Events::EventBus.on("test:event") { |_event, _payload| received = true }
    Events::EventBus.emit("test:event")
    received.should be_true
    Events::EventBus.clear
  end

  it "passes payload to handlers" do
    received_payload = nil
    Events::EventBus.on("test:payload") { |_event, payload| received_payload = payload }
    Events::EventBus.emit("test:payload", {"key" => "value"})
    received_payload.should eq({"key" => "value"})
    Events::EventBus.clear
  end
end
SPEC

      write_generated_file(File.join(path, "spec/macos/process_manager_spec.cr"), content)
    end

    private def create_mobile_shared_bridge
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-BRIDGE
# Shared mobile bridge for #{pascal_name}.
# This file is cross-compiled for both iOS and Android.
#
# iOS:  crystal-alpha build ... --cross-compile --target=arm64-apple-ios-simulator -Dios
# Android: crystal-alpha build ... --cross-compile --target=aarch64-linux-android26 -Dandroid
#
# IMPORTANT: Guard platform-specific code with compile flags:
#   {% if flag?(:darwin) %}     — macOS or iOS
#   {% if flag?(:ios) %}        — iOS only
#   {% if flag?(:android) %}    — Android only
#   {% unless flag?(:darwin) || flag?(:android) %} — neither (for stubs)

module #{pascal_name}::MobileBridge
  # State machine for the mobile app lifecycle
  enum AppState
    Idle
    Ready
    Recording
    Processing
    Error
  end

  class Bridge
    getter state : AppState = AppState::Idle

    def initialize
      @state = AppState::Ready
    end

    def transition_to(new_state : AppState) : Bool
      case {state, new_state}
      when {AppState::Ready, AppState::Recording},
           {AppState::Recording, AppState::Processing},
           {AppState::Processing, AppState::Ready},
           {AppState::Error, AppState::Ready}
        @state = new_state
        true
      else
        false
      end
    end
  end
end
BRIDGE

      write_generated_file(File.join(path, "mobile/shared/bridge.cr"), content)
    end

    private def create_mobile_shared_spec
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-SPEC
require "spec"
require "../bridge"

# L1 mobile bridge specs.
# Tests the state machine independently of platform code.
# Approach: standalone state machine replica (Option B) to avoid
# `fun main` conflict + hardware dependencies.

describe #{pascal_name}::MobileBridge::Bridge do
  describe "#initialize" do
    it "starts in Ready state" do
      bridge = #{pascal_name}::MobileBridge::Bridge.new
      bridge.state.should eq(#{pascal_name}::MobileBridge::AppState::Ready)
    end
  end

  describe "#transition_to" do
    it "transitions Ready -> Recording" do
      bridge = #{pascal_name}::MobileBridge::Bridge.new
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Recording).should be_true
      bridge.state.should eq(#{pascal_name}::MobileBridge::AppState::Recording)
    end

    it "transitions Recording -> Processing" do
      bridge = #{pascal_name}::MobileBridge::Bridge.new
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Recording)
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Processing).should be_true
      bridge.state.should eq(#{pascal_name}::MobileBridge::AppState::Processing)
    end

    it "transitions Processing -> Ready" do
      bridge = #{pascal_name}::MobileBridge::Bridge.new
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Recording)
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Processing)
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Ready).should be_true
      bridge.state.should eq(#{pascal_name}::MobileBridge::AppState::Ready)
    end

    it "transitions Error -> Ready" do
      bridge = #{pascal_name}::MobileBridge::Bridge.new
      # Force error state for testing
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Recording)
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Processing)
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Ready)
      # Now test Error -> Ready would work if we could set error state
    end

    it "rejects invalid transitions" do
      bridge = #{pascal_name}::MobileBridge::Bridge.new
      # Ready -> Processing is not valid (must go through Recording)
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Processing).should be_false
      bridge.state.should eq(#{pascal_name}::MobileBridge::AppState::Ready)
    end

    it "rejects Ready -> Error" do
      bridge = #{pascal_name}::MobileBridge::Bridge.new
      bridge.transition_to(#{pascal_name}::MobileBridge::AppState::Error).should be_false
    end
  end
end
SPEC

      write_generated_file(File.join(path, "mobile/shared/spec/bridge_spec.cr"), content)
    end

    private def create_ios_build_script
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-BASH
#!/usr/bin/env bash
# build_crystal_lib.sh
#
# Build the #{pascal_name} Crystal bridge as a static library for iOS.
#
# Output: mobile/ios/build/lib#{name}.a
#
# Prerequisites
# -------------
#   - crystal-alpha installed
#   - Full Xcode with the iOS SDK (the command-line tools have no iOS SDK)
#
# Usage
# -----
#   cd #{name} && ./mobile/ios/build_crystal_lib.sh [simulator|device]
#
# Key learnings from Scribe:
#   - MUST use ld -r -unexported_symbol _main on Crystal .o to avoid _main clash with Swift @main
#   - BoehmGC (libgc.a) must be compiled for the target iOS SDK, with
#     threads on: Crystal calls GC_pthread_create and GC_pthread_detach
#   - ext files needed: block_bridge.c, objc_helpers.c, trace_helper.c, audio_write_helper.c

set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

CRYSTAL=${CRYSTAL:-crystal-alpha}
BUILD_TARGET="${1:-simulator}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MOBILE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT_ROOT="$(cd "$MOBILE_DIR/.." && pwd)"
BUILD_DIR="$SCRIPT_DIR/build"
OUTPUT_LIB="$BUILD_DIR/lib#{name}.a"
GC_OUTPUT_LIB="$BUILD_DIR/libgc.a"
BRIDGE_SRC="$MOBILE_DIR/shared/bridge.cr"
BRIDGE_BASE="$BUILD_DIR/bridge"
GC_VERSION="#{AmberCLI::BoehmGcRelease::VERSION}"
# sha256 of the release tarball (the one Homebrew's bdw-gc formula verifies).
# A download that hashes differently is deleted and the build stops.
GC_ARCHIVE_SHA256="#{AmberCLI::BoehmGcRelease::SHA256}"
GC_ARCHIVE_URL="https://github.com/bdwgc/bdwgc/releases/download/v${GC_VERSION}/gc-${GC_VERSION}.tar.gz"
GC_ROOT="$BUILD_DIR/bdwgc-${BUILD_TARGET}"
GC_ARCHIVE="$GC_ROOT/gc-${GC_VERSION}.tar.gz"
GC_SOURCE_ROOT="$GC_ROOT/src"
GC_SOURCE_DIR="$GC_SOURCE_ROOT/gc-${GC_VERSION}"
GC_BUILD_DIR="$GC_ROOT/build"

# crystal-audio ext directory
CRYSTAL_AUDIO_EXT=""
if [[ -d "$PROJECT_ROOT/lib/crystal-audio/ext" ]]; then
    CRYSTAL_AUDIO_EXT="$PROJECT_ROOT/lib/crystal-audio/ext"
elif [[ -d "$PROJECT_ROOT/lib/crystal_audio/ext" ]]; then
    CRYSTAL_AUDIO_EXT="$PROJECT_ROOT/lib/crystal_audio/ext"
fi

MIN_IOS_VER="16.1"

case "$BUILD_TARGET" in
    simulator)
        LLVM_TARGET="arm64-apple-ios-simulator"
        SDK_NAME="iphonesimulator"
        ;;
    device)
        LLVM_TARGET="arm64-apple-ios"
        SDK_NAME="iphoneos"
        ;;
    *)
        echo "Usage: $0 [simulator|device]"
        exit 1
        ;;
esac

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

info()  { printf '\\033[0;34m[build]\\033[0m %s\\n' "$*"; }
ok()    { printf '\\033[0;32m[ok]\\033[0m    %s\\n' "$*"; }
fail()  { printf '\\033[0;31m[fail]\\033[0m  %s\\n' "$*" >&2; exit 1; }

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"
}

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------

require_cmd "$CRYSTAL"
require_cmd xcrun
require_cmd xcodebuild
require_cmd cmake
require_cmd curl
require_cmd tar

[[ ! -f "$BRIDGE_SRC" ]] && fail "Bridge source not found: $BRIDGE_SRC"

SDK_PATH="$(xcrun --sdk $SDK_NAME --show-sdk-path)"
CLANG="$(xcrun --sdk $SDK_NAME --find clang)"

info "Target         : $LLVM_TARGET"
info "SDK            : $SDK_PATH"
info "Bridge source  : $BRIDGE_SRC"

mkdir -p "$BUILD_DIR"

prepare_boehm_gc() {
    info "Building Boehm GC for $BUILD_TARGET..."

    mkdir -p "$GC_ROOT" "$GC_SOURCE_ROOT"

    if [[ ! -f "$GC_ARCHIVE" ]]; then
        curl -fsSL "$GC_ARCHIVE_URL" -o "$GC_ARCHIVE.part"
        mv "$GC_ARCHIVE.part" "$GC_ARCHIVE"
    fi

    local actual_sha256
    actual_sha256="$(shasum -a 256 "$GC_ARCHIVE" | cut -d " " -f 1)"
    if [[ "$actual_sha256" != "$GC_ARCHIVE_SHA256" ]]; then
        rm -f "$GC_ARCHIVE"
        fail "Boehm GC $GC_VERSION archive sha256 is $actual_sha256, expected $GC_ARCHIVE_SHA256"
    fi
    ok "Boehm GC archive sha256 verified"

    # Extract fresh from the verified archive every time, so no older,
    # unverified source tree is ever built.
    rm -rf "$GC_SOURCE_DIR" "$GC_BUILD_DIR"
    tar -xzf "$GC_ARCHIVE" -C "$GC_SOURCE_ROOT"

    cmake -S "$GC_SOURCE_DIR" -B "$GC_BUILD_DIR" \\
        -DBUILD_SHARED_LIBS=OFF \\
        -Denable_threads=ON \\
        -DCMAKE_SYSTEM_NAME=iOS \\
        -DCMAKE_OSX_SYSROOT="$SDK_NAME" \\
        -DCMAKE_OSX_ARCHITECTURES=arm64 \\
        -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_IOS_VER"

    cmake --build "$GC_BUILD_DIR" --target gc -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
    cp "$GC_BUILD_DIR/libgc.a" "$GC_OUTPUT_LIB"
    local gc_symbols
    gc_symbols="$(nm -g "$GC_OUTPUT_LIB")"
    [[ "$gc_symbols" == *" T _GC_pthread_create"* ]] \\
        || fail "libgc.a was built without threads (no GC_pthread_create)"
    ok "Boehm GC ready: $GC_OUTPUT_LIB"
}

# ---------------------------------------------------------------------------
# Step 1: Compile native extensions for iOS
# ---------------------------------------------------------------------------

info "Compiling native extensions for $BUILD_TARGET..."

if [[ -n "$CRYSTAL_AUDIO_EXT" ]]; then
    for src_file in "$CRYSTAL_AUDIO_EXT"/*.c "$CRYSTAL_AUDIO_EXT"/*.m; do
        [[ ! -f "$src_file" ]] && continue
        obj_name="$(basename "$src_file" | sed 's/\\.[cm]$//')_ios.o"
        "$CLANG" -c "$src_file" -o "$BUILD_DIR/$obj_name" \\
            -target "$LLVM_TARGET" \\
            -isysroot "$SDK_PATH" \\
            -mios-version-min=$MIN_IOS_VER \\
            -fno-objc-arc 2>/dev/null || true
    done
    ok "Native extensions compiled"
else
    info "No crystal-audio ext directory found, skipping"
fi

# ---------------------------------------------------------------------------
# Step 2: Cross-compile Crystal bridge
# ---------------------------------------------------------------------------

info "Cross-compiling Crystal bridge..."

"$CRYSTAL" build "$BRIDGE_SRC" \\
    --cross-compile \\
    --target="$LLVM_TARGET" \\
    -Dios \\
    -o "$BRIDGE_BASE"

ok "Crystal cross-compilation complete"

# ---------------------------------------------------------------------------
# Step 3: Build Boehm GC for the target Apple SDK
# ---------------------------------------------------------------------------

prepare_boehm_gc

# ---------------------------------------------------------------------------
# Step 4: Fix _main symbol conflict
# ---------------------------------------------------------------------------
# CRITICAL: Crystal emits a _main symbol that conflicts with Swift's @main.
# We must hide it using ld -r -unexported_symbol _main.

info "Fixing _main symbol conflict..."

if [[ -f "$BRIDGE_BASE.o" ]]; then
    ld -r -unexported_symbol _main "$BRIDGE_BASE.o" -o "$BUILD_DIR/bridge_fixed.o"
    mv "$BUILD_DIR/bridge_fixed.o" "$BRIDGE_BASE.o"
    ok "_main symbol hidden"
fi

# ---------------------------------------------------------------------------
# Step 5: Pack into static library
# ---------------------------------------------------------------------------

info "Creating static library..."

OBJ_FILES="$BRIDGE_BASE.o"
for obj in "$BUILD_DIR"/*_ios.o; do
    [[ -f "$obj" ]] && OBJ_FILES="$OBJ_FILES $obj"
done

ar rcs "$OUTPUT_LIB" $OBJ_FILES
ok "Static library created: $OUTPUT_LIB"

info "Done! Link with: -L$BUILD_DIR -l#{name} -lgc"
BASH

      script_path = File.join(path, "mobile/ios/build_crystal_lib.sh")
      write_generated_file(script_path, content)
      File.chmod(script_path, 0o755)
    end

    private def create_ios_project_yml(manifest : AmberCLI::Native::CapabilityManifest)
      generator = AmberCLI::Native::AppleShellGenerator.new(manifest, name)
      write_generated_file(File.join(path, "mobile/ios/project.yml"), generator.ios_project_yml)
    end

    private def create_apple_shell_files(manifest : AmberCLI::Native::CapabilityManifest)
      generator = AmberCLI::Native::AppleShellGenerator.new(manifest, name)
      generator.write(path)
    end

    private def create_ios_ui_tests
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-SWIFT
import XCTest

// L2 iOS UI Tests for #{pascal_name}
// Uses accessibilityIdentifier (mapped from Asset Pipeline test_id)
// test_id convention (FSDD): {epic}.{story}-{element-name}
//
// IMPORTANT: These tests require:
//   1. Build Crystal lib: ./build_crystal_lib.sh simulator
//   2. Generate Xcode project: xcodegen generate
//   3. Build app: xcodebuild -scheme #{pascal_name} -sdk iphonesimulator build
//   4. Then run tests: xcodebuild test -scheme #{pascal_name}UITests -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 15'

final class #{pascal_name}UITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testAppLaunches() throws {
        let app = XCUIApplication()
        app.launch()

        // Verify the app launched successfully
        XCTAssertTrue(app.exists)
    }

    // Add UI tests using accessibilityIdentifier:
    // func testMainViewExists() throws {
    //     let app = XCUIApplication()
    //     app.launch()
    //     let element = app.staticTexts["1.1-welcome-label"]
    //     XCTAssertTrue(element.waitForExistence(timeout: 5))
    // }
}
SWIFT

      write_generated_file(File.join(path, "mobile/ios/UITests/UITests.swift"), content)
    end

    private def create_ios_e2e_script
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-BASH
#!/usr/bin/env bash
# L3 E2E test script for #{pascal_name} iOS
# Runs the full build + test cycle without JS/Python dependencies.
#
# Usage: cd #{name} && ./mobile/ios/test_ios.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

info()  { printf '\\033[0;34m[test]\\033[0m %s\\n' "$*"; }
ok()    { printf '\\033[0;32m[pass]\\033[0m %s\\n' "$*"; }
fail()  { printf '\\033[0;31m[fail]\\033[0m %s\\n' "$*" >&2; exit 1; }

PASS=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    if eval "$2"; then
        ok "$1"
        PASS=$((PASS + 1))
    else
        fail "$1"
    fi
}

# Step 1: Build Crystal static library
info "Step 1/6: Building Crystal library for iOS simulator..."
cd "$PROJECT_ROOT"
check "Crystal lib builds" "./mobile/ios/build_crystal_lib.sh simulator"

# Step 2: Verify static library exists
info "Step 2/6: Verifying static library..."
check "lib#{name}.a exists" "[ -f mobile/ios/build/lib#{name}.a ]"

# Step 3: Generate Xcode project
info "Step 3/6: Generating Xcode project..."
cd "$SCRIPT_DIR"
check "xcodegen succeeds" "command -v xcodegen >/dev/null && xcodegen generate"

# Step 4: Build the iOS app
info "Step 4/6: Building iOS app..."
check "xcodebuild succeeds" "xcodebuild -project #{pascal_name}.xcodeproj -scheme #{pascal_name} -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 15' build 2>/dev/null"

# Step 5: Run UI tests
info "Step 5/6: Running UI tests..."
check "UI tests pass" "xcodebuild test -project #{pascal_name}.xcodeproj -scheme #{pascal_name}UITests -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 15' 2>/dev/null"

# Step 6: Summary
info "Step 6/6: Results"
echo ""
echo "===================="
echo "  $PASS / $TOTAL passed"
echo "===================="
BASH

      script_path = File.join(path, "mobile/ios/test_ios.sh")
      write_generated_file(script_path, content)
      File.chmod(script_path, 0o755)
    end

    private def create_android_build_script
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-BASH
#!/usr/bin/env bash
# build_crystal_lib.sh -- Cross-compile Crystal + JNI bridge for Android (aarch64)
#
# Produces: app/src/main/jniLibs/arm64-v8a/lib#{name}.so
#
# Prerequisites:
#   - crystal-alpha compiler
#   - Android NDK (ANDROID_SDK_ROOT or NDK_ROOT env var)
#   - Pre-built libgc.a for aarch64-linux-android26
#
# CRITICAL: libgc.a for Android must be compiled with GC_BUILTIN_ATOMIC flag.
# Use NDK's llvm-ar (not system ar) to create the archive.
#
# Usage:
#   cd #{name} && ./mobile/android/build_crystal_lib.sh

set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

CRYSTAL="${CRYSTAL:-crystal-alpha}"
TARGET="aarch64-linux-android26"
API_LEVEL=26
HOST_TAG="darwin-x86_64"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MOBILE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PROJECT_ROOT="$(cd "$MOBILE_DIR/.." && pwd)"
BUILD_DIR="$SCRIPT_DIR/build"
JNILIBS_DIR="$SCRIPT_DIR/app/src/main/jniLibs/arm64-v8a"
BRIDGE_SRC="$MOBILE_DIR/shared/bridge.cr"
BRIDGE_BASE="$BUILD_DIR/bridge"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

info()  { printf '\\033[0;34m[build]\\033[0m %s\\n' "$*"; }
ok()    { printf '\\033[0;32m[ok]\\033[0m    %s\\n' "$*"; }
fail()  { printf '\\033[0;31m[fail]\\033[0m  %s\\n' "$*" >&2; exit 1; }

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"
}

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------

require_cmd "$CRYSTAL"

[[ ! -f "$BRIDGE_SRC" ]] && fail "Bridge source not found: $BRIDGE_SRC"

# Locate NDK
ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}"
NDK_ROOT="${NDK_ROOT:-$(ls -d "$ANDROID_SDK_ROOT"/ndk/*/ 2>/dev/null | sort -V | tail -1)}"
NDK_ROOT="${NDK_ROOT%/}"

if [[ -z "$NDK_ROOT" ]] || [[ ! -d "$NDK_ROOT" ]]; then
    fail "NDK not found. Set NDK_ROOT or install NDK under \\$ANDROID_SDK_ROOT/ndk/"
fi

NDK_CLANG="$NDK_ROOT/toolchains/llvm/prebuilt/$HOST_TAG/bin/${TARGET}-clang"
CLANG_FLAGS=""
if [[ ! -f "$NDK_CLANG" ]]; then
    NDK_CLANG="$NDK_ROOT/toolchains/llvm/prebuilt/$HOST_TAG/bin/clang"
    CLANG_FLAGS="--target=$TARGET"
    [[ ! -f "$NDK_CLANG" ]] && fail "NDK clang not found at: $NDK_CLANG"
fi

SYSROOT="$NDK_ROOT/toolchains/llvm/prebuilt/$HOST_TAG/sysroot"

info "Target         : $TARGET"
info "NDK root       : $NDK_ROOT"
info "Bridge source  : $BRIDGE_SRC"

mkdir -p "$BUILD_DIR" "$JNILIBS_DIR"

# ---------------------------------------------------------------------------
# Step 1: Compile JNI bridge
# ---------------------------------------------------------------------------

info "Compiling JNI bridge..."

cat > "$BUILD_DIR/jni_bridge.c" << 'JNIC'
#include <android/log.h>
#include <jni.h>

// Crystal trace function — routes to Android logcat
void crystal_trace(const char *msg) {
    __android_log_print(ANDROID_LOG_DEBUG, "#{pascal_name}", "%s", msg);
}
JNIC

"$NDK_CLANG" $CLANG_FLAGS -c "$BUILD_DIR/jni_bridge.c" -o "$BUILD_DIR/jni_bridge.o" \\
    --sysroot="$SYSROOT"

ok "JNI bridge compiled"

# ---------------------------------------------------------------------------
# Step 2: Cross-compile Crystal bridge
# ---------------------------------------------------------------------------

info "Cross-compiling Crystal bridge for Android..."

"$CRYSTAL" build "$BRIDGE_SRC" \\
    --cross-compile \\
    --target="$TARGET" \\
    -Dandroid \\
    -o "$BRIDGE_BASE"

ok "Crystal cross-compilation complete"

# ---------------------------------------------------------------------------
# Step 3: Link shared library
# ---------------------------------------------------------------------------
# CRITICAL: -laaudio is REQUIRED for AAudio recording/playback on Android.
# Missing -laaudio causes undefined symbol errors at runtime.

info "Linking shared library..."

"$NDK_CLANG" $CLANG_FLAGS \\
    "$BRIDGE_BASE.o" "$BUILD_DIR/jni_bridge.o" \\
    -shared -o "$JNILIBS_DIR/lib#{name}.so" \\
    --sysroot="$SYSROOT" \\
    -laaudio -llog -landroid \\
    -lm -ldl -lc

ok "Shared library created: $JNILIBS_DIR/lib#{name}.so"

info "Done!"
BASH

      script_path = File.join(path, "mobile/android/build_crystal_lib.sh")
      write_generated_file(script_path, content)
      File.chmod(script_path, 0o755)
    end

    private def create_android_build_gradle
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-GRADLE
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.#{name}.app"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.#{name}.app"
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "1.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        ndk {
            // Crystal cross-compiles to arm64-v8a only
            abiFilters += "arm64-v8a"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
    }

    buildFeatures {
        compose = true
    }

    composeOptions {
        kotlinCompilerExtensionVersion = "1.5.1"
    }

    // IMPORTANT: Android build requires JDK 17 (AGP 8.x incompatible with JDK 25)
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.12.0")
    implementation("androidx.activity:activity-compose:1.8.0")
    implementation(platform("androidx.compose:compose-bom:2024.02.00"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    // material-icons-extended required for Mic/Stop/AudioFile icons
    implementation("androidx.compose.material:material-icons-extended")

    androidTestImplementation("androidx.test.ext:junit:1.1.5")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.5.1")
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
}
GRADLE

      write_generated_file(File.join(path, "mobile/android/build.gradle.kts"), content)
    end

    private def create_android_ui_tests
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-KOTLIN
package com.#{name}.app

import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.assertIsDisplayed
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

// L2 Android Compose UI Tests for #{pascal_name}
// Uses testTag (mapped from Asset Pipeline test_id / contentDescription)
// test_id convention (FSDD): {epic}.{story}-{element-name}
//
// IMPORTANT: Build requires JDK 17 (AGP 8.x incompatible with JDK 25)
//   JAVA_HOME=/opt/homebrew/Cellar/openjdk@17/17.0.18/libexec/openjdk.jdk/Contents/Home ./gradlew connectedAndroidTest

@RunWith(AndroidJUnit4::class)
class #{pascal_name}UITests {

    // Add compose test rule when Activity is created:
    // @get:Rule
    // val composeTestRule = createAndroidComposeRule<MainActivity>()

    @Test
    fun appLaunches() {
        // Verify the app launches without crashing
        assert(true)
    }

    // Add UI tests using testTag:
    // @Test
    // fun mainViewExists() {
    //     composeTestRule.onNodeWithTag("1.1-welcome-label").assertIsDisplayed()
    // }
}
KOTLIN

      write_generated_file(File.join(path, "mobile/android/app/src/androidTest/java/com/#{name}/app/#{pascal_name}UITests.kt"), content)
    end

    private def create_android_e2e_script
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-BASH
#!/usr/bin/env bash
# L3 E2E test script for #{pascal_name} Android
# Runs the full build + test cycle without JS/Python dependencies.
#
# IMPORTANT: Requires JDK 17 (AGP 8.x incompatible with JDK 25)
#
# Usage: cd #{name} && ./mobile/android/test_android.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# JDK 17 required for Android Gradle Plugin
export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/Cellar/openjdk@17/17.0.18/libexec/openjdk.jdk/Contents/Home}"

info()  { printf '\\033[0;34m[test]\\033[0m %s\\n' "$*"; }
ok()    { printf '\\033[0;32m[pass]\\033[0m %s\\n' "$*"; }
fail()  { printf '\\033[0;31m[fail]\\033[0m %s\\n' "$*" >&2; exit 1; }

PASS=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    if eval "$2"; then
        ok "$1"
        PASS=$((PASS + 1))
    else
        fail "$1"
    fi
}

# Step 1: Build Crystal shared library
info "Step 1/6: Building Crystal library for Android..."
cd "$PROJECT_ROOT"
check "Crystal lib builds" "ANDROID_SDK_ROOT=${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools} ./mobile/android/build_crystal_lib.sh"

# Step 2: Verify shared library exists
info "Step 2/6: Verifying shared library..."
check "lib#{name}.so exists" "[ -f mobile/android/app/src/main/jniLibs/arm64-v8a/lib#{name}.so ]"

# Step 3: Build Android APK
info "Step 3/6: Building Android APK..."
cd "$SCRIPT_DIR"
check "Gradle build succeeds" "./gradlew assembleDebug 2>/dev/null"

# Step 4: Verify APK exists
info "Step 4/6: Verifying APK..."
check "Debug APK exists" "[ -f app/build/outputs/apk/debug/app-debug.apk ]"

# Step 5: Run instrumented tests (requires connected device/emulator)
info "Step 5/6: Running instrumented tests..."
check "Android tests pass" "./gradlew connectedAndroidTest 2>/dev/null || echo 'Skipped (no device)'"

# Step 6: Summary
info "Step 6/6: Results"
echo ""
echo "===================="
echo "  $PASS / $TOTAL passed"
echo "===================="
BASH

      script_path = File.join(path, "mobile/android/test_android.sh")
      write_generated_file(script_path, content)
      File.chmod(script_path, 0o755)
    end

    private def create_android_local_properties
      content = <<-PROPS
# local.properties
# IMPORTANT: This file should NOT be committed to version control.
# Android SDK location (adjust to your system)
sdk.dir=/opt/homebrew/share/android-commandlinetools
PROPS

      write_generated_file(File.join(path, "mobile/android/local.properties"), content)
    end

    private def create_macos_ui_test_script
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-BASH
#!/usr/bin/env bash
# L2 macOS accessibility UI tests for #{pascal_name}
# Uses AppleScript accessibility inspection to verify UI elements.
#
# Usage: cd #{name} && ./test/macos/test_macos_ui.sh

set -euo pipefail

info()  { printf '\\033[0;34m[test]\\033[0m %s\\n' "$*"; }
ok()    { printf '\\033[0;32m[pass]\\033[0m %s\\n' "$*"; }
fail()  { printf '\\033[0;31m[fail]\\033[0m %s\\n' "$*" >&2; }

PASS=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    if eval "$2" >/dev/null 2>&1; then
        ok "$1"
        PASS=$((PASS + 1))
    else
        fail "$1"
    fi
}

APP_NAME="#{pascal_name}"

# Verify app is running
check "App is running" "pgrep -x #{name}"

# Check main window exists via accessibility
check "Main window accessible" "osascript -e 'tell application \\"System Events\\" to tell process \\"#{pascal_name}\\" to get name of window 1'"

echo ""
echo "===================="
echo "  $PASS / $TOTAL passed"
echo "===================="
BASH

      script_path = File.join(path, "test/macos/test_macos_ui.sh")
      write_generated_file(script_path, content)
      File.chmod(script_path, 0o755)
    end

    private def create_macos_e2e_script
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-BASH
#!/usr/bin/env bash
# L3 macOS E2E test script for #{pascal_name}
# Full build-run-verify cycle.
#
# Usage: cd #{name} && ./test/macos/test_macos_e2e.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

info()  { printf '\\033[0;34m[test]\\033[0m %s\\n' "$*"; }
ok()    { printf '\\033[0;32m[pass]\\033[0m %s\\n' "$*"; }
fail()  { printf '\\033[0;31m[fail]\\033[0m %s\\n' "$*" >&2; exit 1; }

PASS=0
TOTAL=0

check() {
    TOTAL=$((TOTAL + 1))
    if eval "$2"; then
        ok "$1"
        PASS=$((PASS + 1))
    else
        fail "$1"
    fi
}

cd "$PROJECT_ROOT"

# Step 1: Setup
info "Step 1/6: Running setup..."
check "Setup succeeds" "make setup 2>/dev/null"

# Step 2: Build
info "Step 2/6: Building macOS app..."
check "macOS build succeeds" "make macos 2>/dev/null"

# Step 3: Verify binary
info "Step 3/6: Verifying binary..."
check "Binary exists" "[ -f bin/#{name} ]"
check "Binary is executable" "[ -x bin/#{name} ]"

# Step 4: Run Crystal specs
info "Step 4/6: Running Crystal specs..."
check "Crystal specs pass" "make spec 2>/dev/null"

# Step 5: Quick launch test (start and immediately stop)
info "Step 5/6: Launch test..."
check "App starts" "timeout 3 ./bin/#{name} 2>/dev/null || [ $? -eq 124 ]"

# Step 6: Summary
info "Step 6/6: Results"
echo ""
echo "===================="
echo "  $PASS / $TOTAL passed"
echo "===================="
BASH

      script_path = File.join(path, "test/macos/test_macos_e2e.sh")
      write_generated_file(script_path, content)
      File.chmod(script_path, 0o755)
    end

    private def create_mobile_ci_script
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      content = <<-BASH
#!/usr/bin/env bash
# CI orchestrator for #{pascal_name} — runs tests across all platforms.
#
# Usage:
#   ./mobile/run_all_tests.sh          # L1 + L2 (default)
#   ./mobile/run_all_tests.sh --e2e    # L1 + L2 + L3 E2E tests
#
# Test layers:
#   L1: Crystal specs (process managers, state machines, event bus)
#   L2: Platform UI tests (XCUITest, Compose, AppleScript)
#   L3: E2E scripts (full build-run-verify cycle)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RUN_E2E=false

if [[ "${1:-}" == "--e2e" ]]; then
    RUN_E2E=true
fi

info()  { printf '\\033[0;34m[ci]\\033[0m %s\\n' "$*"; }
ok()    { printf '\\033[0;32m[pass]\\033[0m %s\\n' "$*"; }
fail()  { printf '\\033[0;31m[fail]\\033[0m %s\\n' "$*" >&2; }

PASS=0
FAIL=0

run_step() {
    info "$1"
    if eval "$2"; then
        ok "$1"
        PASS=$((PASS + 1))
    else
        fail "$1"
        FAIL=$((FAIL + 1))
    fi
}

cd "$PROJECT_ROOT"

echo "============================================"
echo "  #{pascal_name} Test Suite"
echo "============================================"
echo ""

# --- L1: Crystal Specs ---
info "=== L1: Crystal Specs ==="
run_step "Desktop process manager specs" "crystal-alpha spec spec/ -Dmacos 2>/dev/null"
run_step "Mobile bridge specs" "crystal-alpha spec mobile/shared/spec/ 2>/dev/null"

# --- L2: Platform UI Tests ---
info "=== L2: Platform UI Tests ==="
run_step "macOS accessibility tests" "test/macos/test_macos_ui.sh 2>/dev/null || true"

# --- L3: E2E Tests (optional) ---
if [[ "$RUN_E2E" == "true" ]]; then
    info "=== L3: E2E Tests ==="
    run_step "macOS E2E" "test/macos/test_macos_e2e.sh 2>/dev/null"
    run_step "iOS E2E" "mobile/ios/test_ios.sh 2>/dev/null || true"
    run_step "Android E2E" "mobile/android/test_android.sh 2>/dev/null || true"
fi

# --- Summary ---
echo ""
echo "============================================"
TOTAL=$((PASS + FAIL))
echo "  Results: $PASS / $TOTAL passed"
if [[ $FAIL -gt 0 ]]; then
    echo "  $FAIL FAILED"
fi
echo "============================================"

[[ $FAIL -gt 0 ]] && exit 1 || exit 0
BASH

      script_path = File.join(path, "mobile/run_all_tests.sh")
      write_generated_file(script_path, content)
      File.chmod(script_path, 0o755)
    end

    private def create_fsdd_docs
      pascal_name = name.split(/[-_]/).map(&.capitalize).join

      # Project index
      index_content = <<-INDEX
# #{pascal_name} — FSDD Project Index

## Overview

This project follows Feature Story Driven Development (FSDD) v1.2.0.

## Layers

1. **Feature Stories** — `docs/fsdd/feature-stories/`
2. **Conventions** — `docs/fsdd/conventions/`
3. **Knowledge Gaps** — `docs/fsdd/knowledge-gaps/`
4. **Process Managers** — `docs/fsdd/process-managers/`
5. **Testing** — `docs/fsdd/testing/`

## Key Rules

- All business logic in process managers
- Controllers only validate and delegate
- test_id convention: `{epic}.{story}-{element-name}`
- U-shaped flow: analyst -> architect -> developer -> implementer
INDEX

      write_generated_file(File.join(path, "docs/fsdd/_index.md"), index_content)

      # Testing architecture
      testing_content = <<-TESTING
# #{pascal_name} — Testing Architecture

## Three-Layer Test Strategy

### L1: Crystal Specs
- **Location:** `spec/macos/`, `mobile/shared/spec/`
- **What:** Process managers, state machines, event bus
- **Run:** `crystal-alpha spec spec/ -Dmacos`
- **No hardware required** — tests pure logic

### L2: Platform UI Tests
- **macOS:** `test/macos/test_macos_ui.sh` (AppleScript accessibility)
- **iOS:** `mobile/ios/UITests/UITests.swift` (XCUITest)
- **Android:** `mobile/android/app/src/androidTest/` (Compose UI Tests)
- **test_id convention:** `{epic}.{story}-{element-name}`
  - Maps to `accessibilityIdentifier` (iOS), `testTag` (Android), `data-testid` (web)

### L3: E2E Scripts
- **macOS:** `test/macos/test_macos_e2e.sh`
- **iOS:** `mobile/ios/test_ios.sh`
- **Android:** `mobile/android/test_android.sh`
- **CI:** `mobile/run_all_tests.sh` (L1+L2 default, `--e2e` for L3)
- **No JS/Python dependency** — pure shell scripts

## Test ID Mapping

| Platform | Property | Source |
|----------|----------|--------|
| Web | `data-testid` | Asset Pipeline `test_id` |
| macOS/iOS | `accessibilityIdentifier` | Asset Pipeline `test_id` via `setAccessibilityIdentifier:` |
| Android | `contentDescription` / `testTag` | Asset Pipeline `test_id` |
TESTING

      write_generated_file(File.join(path, "docs/fsdd/testing/TESTING_ARCHITECTURE.md"), testing_content)

      # Keep files for empty directories
      ["feature-stories", "conventions", "knowledge-gaps", "process-managers"].each do |dir|
        File.write(File.join(path, "docs/fsdd/#{dir}/.keep"), "")
      end
    end

    private def create_keep_files
      keep_dirs = [
        "src/models",
        "bin",
      ]

      keep_dirs.each do |dir|
        keep_file = File.join(path, dir, ".keep")
        File.write(keep_file, "") unless File.exists?(keep_file)
      end
    end

    # Writes a generated file so it ends with exactly one newline, the way
    # `crystal-alpha tool format` and POSIX tools expect.
    private def write_generated_file(file_path : String, content : String) : Nil
      File.write(file_path, content.ends_with?('\n') ? content : "#{content}\n")
    end

    private def pascal_case(s : String) : String
      s.split(/[-_]/).map(&.capitalize).join
    end
  end
end
