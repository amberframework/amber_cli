require "digest/sha256"
require "../amber_cli_spec"
require "../../src/amber_cli/generators/native_app"

describe AmberCLI::Generators::NativeApp do
  describe "#generate" do
    it "creates the full native app project structure" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "test_native_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "test_native_app")
        generator.generate

        # Verify top-level files exist
        File.exists?(File.join(project_path, "shard.yml")).should be_true
        File.exists?(File.join(project_path, ".amber.yml")).should be_true
        File.exists?(File.join(project_path, ".gitignore")).should be_true
        File.exists?(File.join(project_path, "Makefile")).should be_true
        File.exists?(File.join(project_path, "CLAUDE.md")).should be_true
        File.exists?(File.join(project_path, "config/native.yml")).should be_true
        File.exists?(File.join(project_path, "mobile/apple/generated/README.md")).should be_true
      end
    end

    it "keeps .env and Amber's .encryption_key out of version control" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "secret_app")
        AmberCLI::Generators::NativeApp.new(project_path, "secret_app").generate

        list_of_ignored_entries = File.read(File.join(project_path, ".gitignore")).lines
        list_of_ignored_entries.should contain(".encryption_key")
        list_of_ignored_entries.should contain(".env")
      end
    end

    it "creates shard.yml with correct dependencies" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        shard_content = File.read(File.join(project_path, "shard.yml"))

        # Must have amber (patterns only)
        shard_content.should contain("amber:")
        shard_content.should contain("github: amberframework/amber")
        shard_content.should contain("commit: #{AmberCLI::AmberRelease::COMMIT} # v#{AmberCLI::AmberRelease::VERSION}")
        shard_content.should contain("github: crimson-knight/grant")
        shard_content.should contain("commit: #{AmberCLI::GrantRelease::COMMIT} # v#{AmberCLI::GrantRelease::VERSION}")
        lock_content = File.read(File.join(project_path, "shard.lock"))
        AmberCLI::Generators::NativeApp::LIST_OF_LOCKED_SHARDS.each do |shard|
          lock_content.should contain("  #{shard.shard_name}:\n    git: #{shard.git}\n    version: #{shard.version}\n    checksum: #{shard.checksum}\n")
        end

        # Every dependency in shard.yml is pinned by a commit the lock records
        shard_content.scan(/^    commit: ([0-9a-f]{40})/m).size.should eq(7)
        shard_content.scan(/^    commit: ([0-9a-f]{40})/m).each do |match|
          lock_content.should contain("+git.commit.#{match[1]}\n")
        end
        shard_content.should_not contain("development_dependencies:")
        shard_content.should_not contain("ameba")

        # asset_pipeline is pinned by commit, the release amber_cli pins
        shard_content.should contain("asset_pipeline:")
        shard_content.should contain("commit: f585e791b462632c8d71d28c6afc1273b2b0d1ba # v0.45.0")
        shard_content.should_not contain("version: ~>")

        # Release manifests must be reproducible; no mutable dependency branches.
        shard_content.should_not contain("branch:")

        # Must have crystal-audio
        shard_content.should contain("crystal-audio:")

        # Must have correct project name
        shard = YAML.parse(shard_content)
        shard["name"].as_s.should eq("my_app")
        shard["crystal"].as_s.should eq(">= 1.22.0, < 2.0")
        shard["description"].as_s.should eq("MyApp, a native Amber V2 app")
        shard["targets"]["my_app"]["main"].as_s.should eq("src/my_app.cr")
      end
    end

    it "creates amber.yml with type: native" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        amber_content = File.read(File.join(project_path, ".amber.yml"))
        amber_content.should contain("type: native")
        YAML.parse(amber_content)["app"].as_s.should eq("my_app")
        amber_content.should contain("native_manifest: config/native.yml")
      end
    end

    it "creates main file WITHOUT HTTP server" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        main_content = File.read(File.join(project_path, "src/my_app.cr"))

        # MUST use Amber.settings directly
        main_content.should contain("Amber.settings.name")

        # MUST NOT start an HTTP server
        main_content.should_not contain("Amber::Server.start")

        # Comments warn about Server.configure but it must not appear as actual code.
        # Filter out comment lines and check no code line invokes it.
        code_lines = main_content.lines.reject { |l| l.strip.starts_with?("#") }
        code_lines.none? { |l| l.includes?("Amber::Server.configure") }.should be_true

        # MUST require asset_pipeline/ui (not just "ui")
        main_content.should contain("require \"asset_pipeline/ui\"")

        # The base controller loads before the glob, which loads files in name order.
        main_content.index!(%(require "./controllers/application_controller")).should be < main_content.index!(%(require "./controllers/**"))
      end
    end

    it "creates config without HTTP server" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        config_content = File.read(File.join(project_path, "config/application.cr"))
        config_content.should contain("Amber.settings.name")

        # Comments warn about Server.configure but it must not appear as actual code.
        code_lines = config_content.lines.reject { |l| l.strip.starts_with?("#") }
        code_lines.none? { |l| l.includes?("Amber::Server.configure") }.should be_true
      end
    end

    it "creates Makefile with correct platform flags" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        makefile_content = File.read(File.join(project_path, "Makefile"))

        # CRITICAL: -Dmacos flag must be present
        makefile_content.should contain("-Dmacos")

        # Must have crystal-alpha compiler
        makefile_content.should contain("crystal-alpha")

        # Must have -fno-objc-arc for ObjC bridge
        makefile_content.should contain("-fno-objc-arc")

        # Must link every framework asset_pipeline, SwiftKit and crystal-audio use
        %w[AppKit Foundation QuartzCore CoreGraphics UserNotifications WebKit MapKit
          CoreLocation AVKit AVFoundation SwiftUI Combine AudioToolbox CoreAudio
          CoreFoundation CoreMedia ScreenCaptureKit].each do |framework|
          makefile_content.should contain("-framework #{framework}")
        end

        # SwiftKit is compiled from the pinned checkout and force-loaded
        makefile_content.should contain("xcrun swiftc -target arm64-apple-macosx$(SWIFTKIT_MACOS_MIN)")
        makefile_content.should contain("OBJC_FLAGS := -fno-objc-arc -mmacosx-version-min=$(MACOS_MIN)")
        makefile_content.should contain(".NOTPARALLEL:")
        makefile_content.should contain("MACOS_MIN := 26.0\n")
        makefile_content.should contain("\tMACOSX_DEPLOYMENT_TARGET=$(MACOS_MIN) $(CRYSTAL) build src/my_app.cr -o $(BIN) -Dmacos\n")
        makefile_content.should contain("\tMACOSX_DEPLOYMENT_TARGET=$(MACOS_MIN) $(CRYSTAL) build src/my_app.cr -o $(BIN) -Dmacos --release\n")
        makefile_content.should contain("ext: check-setup ext-ap ext-app ext-swiftkit ext-audio link-flags\n")

        # The compiler passes --link-flags to macro programs, which cannot link
        # the app's bridges, so the app's own source names them instead.
        makefile_content.should_not contain("--link-flags=")
        makefile_content.should contain("\t@echo '$(MACOS_LINK_FLAGS)' > $(LINK_FLAGS_FILE)\n")
        File.read(File.join(project_path, "src/platform/macos_app_host.cr"))
          .should contain(%q(@[Link(ldflags: "`cat #{__DIR__}/../../build/macos/link_flags`")]) + "\nlib LibMacOSAppHost\n")
        makefile_content.should contain("check-setup: verify-lock")
        makefile_content.should contain("-Wl,-force_load,$(SWIFTKIT_LIB)")
        makefile_content.should contain("AP_BRIDGE := $(AP_BRIDGE_DIR)/libasset_pipeline_bridge.a")
        makefile_content.should contain("/usr/bin/ruby $(AP_BRIDGE_BUILD) --platform macos --minimum-os $(MACOS_MIN) --output $(AP_BRIDGE_DIR)")
        makefile_content.should contain("$(AP_BRIDGE): $(AP_BRIDGE_BUILD) $(wildcard $(AP_NATIVE_DIR)/*.m $(AP_NATIVE_DIR)/*.h)\n")
        makefile_content.should contain("MACOS_LINK_FLAGS = $(AP_BRIDGE) $(APP_BRIDGE) $(CA_EXT_OBJS)")
        makefile_content.should_not contain("objc_bridge.o")
        makefile_content.should contain("-L/usr/lib/swift")

        # Build products stay out of lib/
        makefile_content.should contain("BUILD_DIR := $(PROJECT_DIR)/build/macos")

        # Must have crystal-audio symlink in setup
        makefile_content.should contain("\tln -s crystal-audio lib/crystal_audio\n")

        # Setup checks the lock first, and runs again after a build: Minecart
        # refuses files it did not install
        makefile_content.should contain("\nsetup: verify-lock\n\t@rm -f lib/crystal_audio $(CA_EXT_DIR)/*.o\n\t$(SHARDS) install --frozen\n")

        # A fresh clone has no bin/
        makefile_content.should contain("\nmacos: ext | bin\n")
        makefile_content.should contain("\nmacos-release: ext | bin\n")
        makefile_content.should contain("\nbin:\n\tmkdir -p bin\n")

        # Must have build targets
        makefile_content.should contain("macos:")
        makefile_content.should contain("macos-release:")
        makefile_content.should contain("setup:")
        makefile_content.should contain("spec:")
        makefile_content.should contain("SHARDS := minecart")
        makefile_content.should_not contain("--strict-pinning")
        makefile_content.should contain("$(CRYSTAL) spec spec/ -Dmacos")
      end
    end

    it "creates FSDD process manager structure" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        # Process manager exists
        File.exists?(File.join(project_path, "src/process_managers/main_process_manager.cr")).should be_true

        pm_content = File.read(File.join(project_path, "src/process_managers/main_process_manager.cr"))
        pm_content.should contain("module ProcessManagers")
        pm_content.should contain("class MainProcessManager")

        # Controller delegates to process manager
        ctrl_content = File.read(File.join(project_path, "src/controllers/main_controller.cr"))
        ctrl_content.should contain("@process_manager")
        ctrl_content.should contain("ProcessManagers::MainProcessManager")
      end
    end

    it "creates event bus" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        File.exists?(File.join(project_path, "src/events/event_bus.cr")).should be_true
        content = File.read(File.join(project_path, "src/events/event_bus.cr"))
        content.should contain("module Events")
        content.should contain("class EventBus")
      end
    end

    it "creates ObjC platform bridge with GCD helpers" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        bridge_path = File.join(project_path, "src/platform/my_app_platform_bridge.m")
        File.exists?(bridge_path).should be_true

        bridge_content = File.read(bridge_path)
        # Must have GCD dispatch helpers (never use Crystal spawn in NSApp)
        bridge_content.should contain("dispatch_to_main")
        bridge_content.should contain("dispatch_to_background")
        bridge_content.should contain("dispatch_async")

        # Must document the alias vs type rule for C function pointers
        bridge_content.should contain("alias")
      end
    end

    it "creates L1 Crystal specs" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        # Desktop specs
        File.exists?(File.join(project_path, "spec/spec_helper.cr")).should be_true
        File.exists?(File.join(project_path, "spec/macos/process_manager_spec.cr")).should be_true

        # Mobile bridge specs
        File.exists?(File.join(project_path, "mobile/shared/spec/bridge_spec.cr")).should be_true

        spec_content = File.read(File.join(project_path, "spec/macos/process_manager_spec.cr"))
        spec_content.should contain("ProcessManagers::MainProcessManager")
      end
    end

    it "creates mobile shared bridge with state machine" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        bridge_path = File.join(project_path, "mobile/shared/bridge.cr")
        File.exists?(bridge_path).should be_true

        content = File.read(bridge_path)
        content.should contain("enum AppState")
        content.should contain("class Bridge")
        content.should contain("transition_to")
      end
    end

    it "creates iOS build script with _main fix and correct flags" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        script_path = File.join(project_path, "mobile/ios/build_crystal_lib.sh")
        File.exists?(script_path).should be_true

        content = File.read(script_path)
        # CRITICAL: Must fix _main symbol conflict for iOS
        content.should contain("unexported_symbol _main")
        content.should contain("-Dios")
        content.should contain("crystal-alpha")
        content.should contain("MIN_IOS_VER=\"16.1\"")
        content.should contain("GC_ARCHIVE_URL=")

        # Boehm GC: threads on (Crystal needs GC_pthread_create) and sha256 checked
        content.should contain("-Denable_threads=ON")
        content.should_not contain("-Denable_threads=OFF")
        content.should contain(%(GC_ARCHIVE_SHA256="42e5194ad06ab6ffb806c83eb99c03462b495d979cda782f3c72c08af833cd4e"))
        content.should contain(%(shasum -a 256 "$GC_ARCHIVE"))
        content.should contain(%(if [[ "$actual_sha256" != "$GC_ARCHIVE_SHA256" ]]; then))
        content.should contain("        -Denable_threads=ON \\\n        -DCMAKE_SYSTEM_NAME=iOS \\\n")
        content.should contain(%(rm -rf "$GC_SOURCE_DIR" "$GC_BUILD_DIR"\n    tar -xzf "$GC_ARCHIVE"))
        content.should contain(%(gc_symbols="$(nm -g "$GC_OUTPUT_LIB")"))
        content.should contain(%(curl -fsSL "$GC_ARCHIVE_URL" -o "$GC_ARCHIVE.part"))
        content.should contain("-lmy_app -lgc")
        Process.run("bash", ["-n", script_path]).success?.should be_true
        content.should contain("cmake --build")
        content.should contain("libgc.a")

        # Must be executable
        File.info(script_path).permissions.owner_execute?.should be_true
      end
    end

    it "creates iOS project.yml with correct exclusions" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        content = File.read(File.join(project_path, "mobile/ios/project.yml"))
        # CRITICAL: Crystal only compiles arm64 — must exclude x86_64
        content.should contain("EXCLUDED_ARCHS")
        content.should contain("x86_64")
        content.should contain("../apple/generated/AppIntents")
        content.should contain("../apple/generated/Notifications")
        content.should contain("../apple/generated/WidgetKit")
        content.should contain("../apple/generated/ActivityKit")
        content.should contain("MyAppAppleShellExtension")
        content.should contain("PRODUCT_BUNDLE_IDENTIFIER: com.example.my.app")
        content.should contain("GENERATE_INFOPLIST_FILE: YES")
      end
    end

    it "creates a native capability manifest and generator-owned Apple shell files" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        manifest = File.read(File.join(project_path, "config/native.yml"))
        manifest.should contain("schema_version: 1")
        manifest.should contain("bundle_identifier: com.example.my.app")
        manifest.should contain("minimum_ios_version: \"16.1\"")
        manifest.should contain("widgets:")
        manifest.should contain("live_activities:")
        manifest.should contain("shortcuts:")
        manifest.should contain("notifications:")
        manifest.should contain("quick_actions:")

        ownership = File.read(File.join(project_path, "mobile/apple/generated/README.md"))
        ownership.should contain("generator-owned")
        ownership.should contain("config/native.yml")
        ownership.should contain("mobile/ios/Sources")

        widget_scaffold = File.read(File.join(project_path, "mobile/apple/generated/WidgetKit/WidgetKitScaffold.swift"))
        widget_scaffold.should contain("Generated by amber_cli")
        widget_scaffold.should contain("import WidgetKit")
        widget_scaffold.should contain("enum MyAppWidgetKitScaffold")
        widget_scaffold.should contain("MyAppStatusWidget: Widget")

        widget_bundle = File.read(File.join(project_path, "mobile/apple/generated/WidgetKit/MyAppWidgetBundle.swift"))
        widget_bundle.should contain("@main")
        widget_bundle.should contain("struct MyAppWidgetBundle: WidgetBundle")
        widget_bundle.should contain("MyAppStatusWidget()")

        widget_info_plist = File.read(File.join(project_path, "mobile/apple/generated/WidgetKit/Info.plist"))
        widget_info_plist.should contain("CFBundleIdentifier")
        widget_info_plist.should contain("$(PRODUCT_BUNDLE_IDENTIFIER)")

        activity_scaffold = File.read(File.join(project_path, "mobile/apple/generated/ActivityKit/ActivityKitScaffold.swift"))
        activity_scaffold.should contain("import ActivityKit")
        activity_scaffold.should contain("public enum MyAppLiveActivities")
        activity_scaffold.should contain("public struct MyAppActivityAttributes: ActivityAttributes")

        intents_scaffold = File.read(File.join(project_path, "mobile/apple/generated/AppIntents/AppIntentsScaffold.swift"))
        intents_scaffold.should contain("import AppIntents")
        intents_scaffold.should contain("enum MyAppAppIntentsScaffold")
        intents_scaffold.should contain("struct OpenMyAppIntent: AppIntent")

        intents_provider = File.read(File.join(project_path, "mobile/apple/generated/AppIntents/MyAppAppShortcutsProvider.swift"))
        intents_provider.should contain("struct MyAppAppShortcutsProvider: AppShortcutsProvider")
        intents_provider.should contain("AppShortcut(")
        intents_provider.should contain("\\(.applicationName)")

        notifications_scaffold = File.read(File.join(project_path, "mobile/apple/generated/Notifications/NotificationsScaffold.swift"))
        notifications_scaffold.should contain("import UserNotifications")
        notifications_scaffold.should contain("public enum MyAppNotifications")

        quick_actions = File.read(File.join(project_path, "mobile/apple/generated/QuickActions/UIApplicationShortcutItems.plist.fragment"))
        quick_actions.should contain("UIApplicationShortcutItemType")
        quick_actions.should contain("com.example.my.app.open")

        host_app = File.read(File.join(project_path, "mobile/ios/Sources/MyAppApp.swift"))
        host_app.should contain("@main")
        host_app.should contain("struct MyAppApp: App")

        app_delegate = File.read(File.join(project_path, "mobile/ios/Sources/MyAppAppDelegate.swift"))
        app_delegate.should contain("MyAppNotificationsBootstrap.registerCategories()")
      end
    end

    it "creates Android build script with -laaudio flag" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        script_path = File.join(project_path, "mobile/android/build_crystal_lib.sh")
        File.exists?(script_path).should be_true

        content = File.read(script_path)
        # CRITICAL: -laaudio is required for Android audio
        content.should contain("-laaudio")
        content.should contain("-llog")
        content.should contain("-landroid")
        content.should contain("-Dandroid")
        content.should contain("GC_BUILTIN_ATOMIC")
        content.should contain("crystal-alpha")

        # Must be executable
        File.info(script_path).permissions.owner_execute?.should be_true
      end
    end

    it "creates Android build.gradle.kts with JDK 17 and Compose" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        content = File.read(File.join(project_path, "mobile/android/build.gradle.kts"))
        content.should contain("VERSION_17")
        content.should contain("compose")
        content.should contain("material-icons-extended")
        content.should contain("arm64-v8a")
      end
    end

    it "creates iOS UI test template with test_id convention" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        content = File.read(File.join(project_path, "mobile/ios/UITests/UITests.swift"))
        content.should contain("XCTestCase")
        content.should contain("accessibilityIdentifier")
        content.should contain("{epic}.{story}-{element-name}")
      end
    end

    it "creates Android UI test template with testTag convention" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        content = File.read(File.join(project_path, "mobile/android/app/src/androidTest/java/com/my_app/app/MyAppUITests.kt"))
        content.should contain("onNodeWithTag")
        content.should contain("{epic}.{story}-{element-name}")
      end
    end

    it "creates L3 E2E test scripts" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        # iOS E2E
        ios_script = File.join(project_path, "mobile/ios/test_ios.sh")
        File.exists?(ios_script).should be_true
        File.info(ios_script).permissions.owner_execute?.should be_true

        # Android E2E
        android_script = File.join(project_path, "mobile/android/test_android.sh")
        File.exists?(android_script).should be_true
        File.info(android_script).permissions.owner_execute?.should be_true

        # macOS E2E
        macos_e2e = File.join(project_path, "test/macos/test_macos_e2e.sh")
        File.exists?(macos_e2e).should be_true
        File.info(macos_e2e).permissions.owner_execute?.should be_true

        # macOS UI tests
        macos_ui = File.join(project_path, "test/macos/test_macos_ui.sh")
        File.exists?(macos_ui).should be_true
        File.info(macos_ui).permissions.owner_execute?.should be_true
      end
    end

    it "creates CI orchestrator script" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        ci_script = File.join(project_path, "mobile/run_all_tests.sh")
        File.exists?(ci_script).should be_true
        File.info(ci_script).permissions.owner_execute?.should be_true

        content = File.read(ci_script)
        content.should contain("--e2e")
        content.should contain("L1")
        content.should contain("L2")
        content.should contain("L3")
      end
    end

    it "creates FSDD documentation structure" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        File.exists?(File.join(project_path, "docs/fsdd/_index.md")).should be_true
        File.exists?(File.join(project_path, "docs/fsdd/testing/TESTING_ARCHITECTURE.md")).should be_true

        testing_content = File.read(File.join(project_path, "docs/fsdd/testing/TESTING_ARCHITECTURE.md"))
        testing_content.should contain("Three-Layer Test Strategy")
        testing_content.should contain("L1: Crystal Specs")
        testing_content.should contain("L2: Platform UI Tests")
        testing_content.should contain("L3: E2E Scripts")
        testing_content.should contain("test_id")
      end
    end

    it "uses correct pascal case for project names with underscores" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_cool_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_cool_app")
        generator.generate

        main_content = File.read(File.join(project_path, "src/my_cool_app.cr"))
        main_content.should contain("MyCoolApp")
      end
    end

    it "uses correct pascal case for project names with hyphens" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my-cool-app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my-cool-app")
        generator.generate

        main_content = File.read(File.join(project_path, "src/my-cool-app.cr"))
        main_content.should contain("MyCoolApp")
      end
    end

    it "does not create web-specific directories" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        # Native apps should NOT have these web-specific directories
        Dir.exists?(File.join(project_path, "public")).should be_false
        Dir.exists?(File.join(project_path, "src/views")).should be_false
        Dir.exists?(File.join(project_path, "src/channels")).should be_false
        Dir.exists?(File.join(project_path, "src/sockets")).should be_false
        Dir.exists?(File.join(project_path, "src/mailers")).should be_false
        Dir.exists?(File.join(project_path, "src/jobs")).should be_false
        Dir.exists?(File.join(project_path, "db")).should be_false
      end
    end

    it "creates the correct directory structure" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        generator = AmberCLI::Generators::NativeApp.new(project_path, "my_app")
        generator.generate

        # Native app directories
        Dir.exists?(File.join(project_path, "src/controllers")).should be_true
        Dir.exists?(File.join(project_path, "src/models")).should be_true
        Dir.exists?(File.join(project_path, "src/process_managers")).should be_true
        Dir.exists?(File.join(project_path, "src/ui")).should be_true
        Dir.exists?(File.join(project_path, "src/platform")).should be_true
        Dir.exists?(File.join(project_path, "src/events")).should be_true
        Dir.exists?(File.join(project_path, "spec/macos")).should be_true
        Dir.exists?(File.join(project_path, "mobile/shared")).should be_true
        Dir.exists?(File.join(project_path, "mobile/ios")).should be_true
        Dir.exists?(File.join(project_path, "mobile/android")).should be_true
        Dir.exists?(File.join(project_path, "test/macos")).should be_true
        Dir.exists?(File.join(project_path, "docs/fsdd")).should be_true
      end
    end
    it "generates the macOS app host and the main file that runs it" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        AmberCLI::Generators::NativeApp.new(project_path, "my_app").generate

        main_content = File.read(File.join(project_path, "src/my_app.cr"))
        main_content.should contain(%(require "../config/application"))
        main_content.should contain(%(require "asset_pipeline/ui/renderers/appkit_renderer"))
        main_content.should contain(%(require "./platform/macos_app_host"))
        main_content.should contain(%(will_terminate = -> { controller.handle("app:will_terminate") }))
        main_content.should contain("MacOSAppHost.run(Amber.settings.name, will_terminate: will_terminate) { UI::MainView.new.build }")
        main_content.should contain("exit MyApp.start")

        controller_content = File.read(File.join(project_path, "src/controllers/main_controller.cr"))
        controller_content.should contain("def handle(event : String, payload : Hash(String, String)? = nil) : Nil")

        view_content = File.read(File.join(project_path, "src/ui/main_view.cr"))
        view_content.should contain("def build : UI::View")
        view_content.should contain(%(UI::Label.new("Welcome to MyApp")))
        view_content.should contain(%(get_started_button.test_id = "1.1-get-started-button"))

        host_content = File.read(File.join(project_path, "src/platform/macos_app_host.cr"))
        host_content.should contain("system_quit : SystemQuit, context : Void*) : LibC::Int")
        host_content.should contain("Box(MacOSAppHost).unbox(context).finish_for_system_quit")
        host_content.should contain("    finish\n    exit 0\n")
        host_content.should contain("@@running_host : MacOSAppHost? = nil")
        host_content.should contain("@@running_host = host")
        host_content.should contain("Box(MacOSAppHost).unbox(context).render_root_view")
        # The flag only takes effect when it is set before the first render.
        host_content.should contain("renderer.renders_for_a_live_window = true\n    root_view = renderer.render(@build_view.call)\n")
        host_content.should contain("Box(MacOSAppHost).unbox(context).finish")
        host_content.should contain("return if @finished")
        host_content.should contain("Pointer(Void).null")
        host_content.should contain("src/platform/my_app_platform_bridge.m")

        bridge_content = File.read(File.join(project_path, "src/platform/my_app_platform_bridge.m"))
        bridge_content.should contain("int app_host_run_macos(const char *title, app_host_build_root_view_t build_root_view,")
        bridge_content.should contain("if (![NSThread isMainThread]) return 2;")
        bridge_content.should contain("[app run];")
        bridge_content.should contain("action:@selector(terminate:) keyEquivalent:@\"q\"")
        bridge_content.should contain("action:@selector(copy:) keyEquivalent:@\"c\"")
        bridge_content.should contain("action:@selector(performClose:) keyEquivalent:@\"w\"")
        bridge_content.should contain("if (app_host_is_system_quit() && app_host_system_quit) {")
        bridge_content.should contain("app_host_system_quit(app_host_context);")
        bridge_content.should contain("int stop_signals[] = {SIGTERM, SIGINT, SIGHUP};")
        bridge_content.should contain("sigaction(stop_signals[i], &previous_actions[i], NULL);")
        bridge_content.should contain("if ([app modalWindow]) [app abortModal];")
        bridge_content.should contain(%(NSString *window_title = [NSString stringWithUTF8String:title] ?: @"App";))
        bridge_content.should contain("return NSTerminateCancel;")
        bridge_content.should contain("[delegate release];")
        bridge_content.should contain("[window orderOut:nil];")
        bridge_content.should contain("NSWindowWillCloseNotification")
      end
    end

    it "writes Crystal files that crystal-alpha tool format leaves unchanged" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        AmberCLI::Generators::NativeApp.new(project_path, "my_app").generate

        formatter = Process.find_executable("crystal-alpha") || Process.find_executable("crystal") || "crystal"
        status = Process.run(formatter, ["tool", "format", "--check", "src", "config", "spec", "mobile/shared"],
          chdir: project_path, output: Process::Redirect::Inherit, error: Process::Redirect::Inherit)
        status.success?.should be_true

        Dir.glob(File.join(project_path, "**", "*.{cr,m,sh,yml}"), match: :dot_files).each do |file_path|
          File.read(file_path).should end_with("\n")
        end
        File.read(File.join(project_path, "Makefile")).should end_with("\n")
      end
    end

    it "keeps macOS build products out of version control" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        AmberCLI::Generators::NativeApp.new(project_path, "my_app").generate

        File.read(File.join(project_path, ".gitignore")).lines.should contain("/build/")
      end
    end

    it "checks every shared pin with make verify-lock and crystal-mysql whenever shard.lock carries it" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        AmberCLI::Generators::NativeApp.new(project_path, "my_app").generate

        # Minecart locks Beryl and Mica at their bare version, because Amber and
        # crystal-mysql ask for them by version only.
        list_of_shards_asked_for_by_version = ["beryl", "mica", "db"]
        lock_of = ->(list_of_releases : Array(AmberCLI::PinnedRelease)) do
          String.build do |lock|
            lock << "version: 2.0\nshards:\n"
            list_of_releases.each do |release|
              lock << "  #{release.shard_name}:\n"
              lock << "    git: https://github.com/example/#{release.shard_name}.git\n"
              if list_of_shards_asked_for_by_version.includes?(release.shard_name)
                lock << release.version_line_without_commit << "\n"
              else
                lock << release.version_line_with_commit << "\n"
              end
              lock << "    checksum: #{release.checksum}\n\n"
            end
          end
        end
        lock_path = File.join(project_path, "shard.lock")
        shard_yml_path = File.join(project_path, "shard.yml")
        generated_shard_yml = File.read(shard_yml_path)
        mysql_dependency = "  mysql:\n    github: crimson-knight/crystal-mysql\n" \
                           "    commit: #{AmberCLI::CrystalMysqlRelease::COMMIT} # #{AmberCLI::CrystalMysqlRelease::VERSION}\n"
        generated_shard_yml.should contain(mysql_dependency)
        shard_yml_without_mysql = generated_shard_yml.sub(mysql_dependency, "")
        mysql_commit = AmberCLI::CrystalMysqlRelease::COMMIT
        shared_release_lock = lock_of.call(AmberCLI::LIST_OF_PINNED_RELEASES)
        list_of_native_releases = AmberCLI::LIST_OF_PINNED_RELEASES + AmberCLI::LIST_OF_MYSQL_PINNED_RELEASES
        mysql_app_lock = lock_of.call(list_of_native_releases)
        lock_with_mysql_off_its_pin = mysql_app_lock.sub(mysql_commit, "5" * 40)

        # Every valid way of writing the dependency: the lock decides, so each one fails.
        list_of_mysql_dependency_shapes = [
          "  mysql: # MySQL driver\n    github: crimson-knight/crystal-mysql\n    commit: #{mysql_commit}\n",
          "  mysql: \n    github: crimson-knight/crystal-mysql\n    commit: #{mysql_commit}\n",
          "    mysql:\n        github: crimson-knight/crystal-mysql\n        commit: #{mysql_commit}\n",
          "  mysql: { github: crimson-knight/crystal-mysql, commit: #{mysql_commit} }\n",
          "  \"mysql\":\n    github: crimson-knight/crystal-mysql\n    commit: #{mysql_commit}\n",
        ]
        list_of_mysql_dependency_shapes.each do |mysql_shape|
          File.write(shard_yml_path, shard_yml_without_mysql.sub("dependencies:\n", "dependencies:\n#{mysql_shape}"))
          File.write(lock_path, lock_with_mysql_off_its_pin)
          Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false
        end
        File.write(shard_yml_path, shard_yml_without_mysql + "\ndevelopment_dependencies:\n#{mysql_dependency}")
        File.write(lock_path, lock_with_mysql_off_its_pin)
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false

        File.write(shard_yml_path, generated_shard_yml)
        File.write(lock_path, mysql_app_lock)
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_true

        expect_refusal = ->(lock : String, message : String) do
          File.write(lock_path, lock)
          output = IO::Memory.new
          status = Process.run("make", ["verify-lock"], chdir: project_path, output: output)
          {status.success?, output.to_s}.should eq({false, "#{message}\n"})
        end
        list_of_native_releases.each do |release|
          wrong_version = "shard.lock does not lock #{release.display_name} at v#{release.version} (commit #{release.commit})"
          if AmberCLI::LIST_OF_PINNED_RELEASES.includes?(release)
            expect_refusal.call(lock_of.call(list_of_native_releases.reject { |entry| entry == release }), wrong_version)
          end
          expect_refusal.call(mysql_app_lock.sub(release.version_line_without_commit, "    version: 9.9.9"), wrong_version)
          checksum = release.checksum
          changed = checksum[0...-1] + (checksum.ends_with?('0') ? "1" : "0")
          expect_refusal.call(mysql_app_lock.sub(checksum, changed), "shard.lock does not record the #{release.display_name} checksum #{checksum}")
        end

        # The app drops the MySQL driver and `minecart update` leaves crystal-mysql out.
        File.write(shard_yml_path, shard_yml_without_mysql)
        File.write(lock_path, shared_release_lock)
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_true

        File.write(lock_path, shared_release_lock.sub(AmberCLI::GrantRelease::CHECKSUM, "sha256-v2:#{"0" * 64}"))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false

        # Amber still brings Beryl and Mica, so the lock is held to both.
        File.write(lock_path, shared_release_lock.sub(AmberCLI::BerylRelease::CHECKSUM, "sha256-v2:#{"0" * 64}"))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false

        list_of_releases_without_mica = AmberCLI::LIST_OF_PINNED_RELEASES.reject { |release| release.shard_name == "mica" }
        File.write(lock_path, lock_of.call(list_of_releases_without_mica))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false
      end
    end

    it "gives the app this CLI's own lock decision, byte for byte, and its own pins" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        AmberCLI::Generators::NativeApp.new(project_path, "my_app").generate

        digest_of = ->(path : String) { Digest::SHA256.hexdigest(File.read(path)) }
        digest_of.call(File.join(project_path, "tooling", "verify_lock", "lock_decision.cr"))
          .should eq(digest_of.call(File.join(__DIR__, "..", "..", "src", "amber_cli", "lock_decision.cr")))

        pins = File.read(File.join(project_path, "tooling", "verify_lock", "pins.cr"))
        list_of_releases = AmberCLI::LIST_OF_PINNED_RELEASES + AmberCLI::LIST_OF_OPTIONAL_NATIVE_RELEASES
        list_of_releases.each do |release|
          pins.should contain(<<-CRYSTAL)
              AmberCLI::LockDecision::Release.new(
                shard_name: #{release.shard_name.inspect},
                display_name: #{release.display_name.inspect},
                version: #{release.version.inspect},
                commit: #{release.commit.inspect},
                tree: #{release.tree.inspect},
                checksum: #{release.checksum.inspect},
                pinned_by_commit: #{release.pin.commit?},
              ),
            CRYSTAL
        end
        required, optional = pins.split("OPTIONAL_RELEASES = [")
        {required, optional}.map(&.scan("Release.new(").size).should eq({6, 4})
      end
    end

    it "checks the lock the app ships with, builds the check once, and needs neither amber nor the compiler after that" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        AmberCLI::Generators::NativeApp.new(project_path, "my_app").generate
        verify_lock = ->(list_of_arguments : Array(String), environment : Hash(String, String)) do
          output = IO::Memory.new
          status = Process.run("make", ["verify-lock"] + list_of_arguments, chdir: project_path, env: environment, output: output)
          {status.success?, output.to_s}
        end
        no_settings = {} of String => String
        accepted = "shard.lock records the pinned Amber, Grant, asset_pipeline, Beryl, Mica and db releases, and the pinned crystal-audio, crystal-mysql, crystal-pg and crystal-sqlite3 when it records them\n"

        verify_lock.call(["CRYSTAL=no-such-compiler"], no_settings)
          .should eq({false, "no-such-compiler not found: make verify-lock needs the Crystal compiler to build its check\n"})
        verify_lock.call([] of String, no_settings).should eq({true, "Building the shard.lock check\n#{accepted}"})

        system_folders = {"PATH" => "/usr/bin:/bin"}
        Process.run("/bin/sh", ["-c", "command -v amber"], env: system_folders).success?.should be_false
        verify_lock.call(["CRYSTAL=no-such-compiler"], system_folders).should eq({true, accepted})

        lock_path = File.join(project_path, "shard.lock")
        shipped_lock = File.read(lock_path)
        File.write(lock_path, shipped_lock.gsub("\n", "\r\n"))
        verify_lock.call([] of String, system_folders).should eq({true, accepted})
        local_library = "  helper:\n    path: ../helper\n    version: 0.1.0\n\n"
        File.write(lock_path, shipped_lock.rstrip + "\n\n" + local_library)
        verify_lock.call([] of String, system_folders).should eq({true, accepted})
        File.write(lock_path, shipped_lock.rstrip + "\n\n" + local_library.sub("path:", "git:"))
        verify_lock.call([] of String, system_folders).should eq({false, %(shard.lock records no checksum for "helper"\n)})
        File.write(lock_path, shipped_lock + "\n  amber:\n")
        verify_lock.call([] of String, system_folders).should eq({false, %(shard.lock has more than one entry for "amber"\n)})
        File.delete(lock_path)
        is_accepted, answer = verify_lock.call([] of String, system_folders)
        is_accepted.should be_false
        answer.should start_with("shard.lock cannot be read: ")
      end
    end

    it "fails make setup's lock check unless shard.lock records every pinned release" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        AmberCLI::Generators::NativeApp.new(project_path, "my_app").generate

        pinned_lock = String.build do |lock|
          lock << "version: 2.0\nshards:\n"
          AmberCLI.list_of_pinned_releases_for("mysql").each do |release|
            lock << "  #{release.shard_name}:\n"
            lock << "    git: https://github.com/example/#{release.shard_name}.git\n"
            lock << "    version: #{release.version}+git.commit.#{release.commit}\n"
            lock << "    checksum: #{release.checksum}\n\n"
          end
        end
        lock_path = File.join(project_path, "shard.lock")

        File.write(lock_path, pinned_lock)
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_true

        File.write(lock_path, pinned_lock.sub("+git.commit.#{AmberCLI::AmberRelease::COMMIT}", ""))
        output = IO::Memory.new
        Process.run("make", ["verify-lock"], chdir: project_path, output: output).success?.should be_false
        output.to_s.should contain("shard.lock does not lock Amber at v#{AmberCLI::AmberRelease::VERSION} (commit #{AmberCLI::AmberRelease::COMMIT})")

        File.write(lock_path, pinned_lock.sub(AmberCLI::AssetPipelineRelease::COMMIT, "0" * 40))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false

        File.write(lock_path, pinned_lock.sub(AmberCLI::AssetPipelineRelease::CHECKSUM, "sha256-v2:#{"0" * 64}"))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false

        File.write(lock_path, pinned_lock.sub(AmberCLI::AssetPipelineRelease::CHECKSUM, "git-tree:#{AmberCLI::AssetPipelineRelease::TREE}"))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_true

        File.write(lock_path, pinned_lock.sub(AmberCLI::BerylRelease::CHECKSUM, "sha256-v2:#{"0" * 64}"))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false

        File.write(lock_path, pinned_lock.sub(AmberCLI::CrystalMysqlRelease::COMMIT, "0" * 40))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false

        File.write(lock_path, pinned_lock.sub("  asset_pipeline:\n", "  asset-pipeline-fork:\n"))
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false

        File.delete(lock_path)
        Process.run("make", ["verify-lock"], chdir: project_path).success?.should be_false
      end
    end
  end
end
