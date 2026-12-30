require "../amber_cli_spec"
require "./spec_helper"

private alias Installer = Integration::InstallApplicationDependencies

# Each sleeper has a finite lifetime even when testing a broken supervisor.
private FAKE_INSTALL = <<-SH
  case "$1" in
    finish) sleep 0.4; echo locked > shard.lock; echo installed ;;
    fail) echo refused >&2; exit $2 ;;
    missing) echo skipped ;;
    stall|orphan)
      echo $$ > leader
      echo discarded
      echo a; echo b; echo c; echo d; echo e; echo f; echo g; echo h
      echo fetching
      sh -c 'echo $$ > child; sleep 6 & echo $! > grandchild; echo stalled >&2; wait' &
      if [ "$1" = stall ]; then wait; fi
      ;;
  esac
  SH

private FAKE_MINECART = <<-SH
  #!/bin/sh
  if [ "$1" = install ]; then echo "$FAKE_MINECART_LOCK" > shard.lock; echo refused; exit $FAKE_MINECART_STATUS; fi
  SH

private def run_fake_install(directory : String, mode : String, exit_status : UInt8 = 0_u8,
                             stop_time_limit : Time::Span = Installer::STOP_TIME_LIMIT) : {Process::Status, String}
  File.write(File.join(directory, "install.sh"), FAKE_INSTALL)
  list_of_words = ["/bin/sh", "install.sh", mode, exit_status.to_s]
  Installer.run_command(directory, "Fixture fetch", list_of_words, "shard.lock", 1.second, stop_time_limit)
end

private def with_environment(values : Hash(String, String), & : ->) : Nil
  original = values.keys.to_h { |key| {key, ENV[key]?} }
  values.each { |key, value| ENV[key] = value }
  yield
ensure
  original.try &.each { |key, value| ENV[key] = value }
end

private def with_fake_minecart(directory : String, exit_status : UInt8, & : ->) : Nil
  minecart = File.join(directory, "bin", "minecart")
  Dir.mkdir_p(File.dirname(minecart))
  File.write(minecart, FAKE_MINECART, perm: 0o755)
  path = "#{File.dirname(minecart)}:#{ENV["PATH"]}"
  with_environment({"PATH" => path, "FAKE_MINECART_STATUS" => exit_status.to_s, "FAKE_MINECART_LOCK" => "shards:"}) { yield }
end

describe Integration::InstallApplicationDependencies do
  context "when the next action is chosen" do
    list_of_limits = [Installer::TIME_LIMIT, Installer::STOP_TIME_LIMIT, Time::Span.zero]

    context "at the boundary" do
      list_of_limits.each do |limit|
        it "goes on at zero and at the limit of #{limit.total_seconds} seconds" do
          [Time::Span.zero, limit].each do |elapsed|
            Installer.next_action(elapsed, limit, true).should eq(Installer::Action::Finish)
            Installer.next_action(elapsed, limit, false).should eq(Installer::Action::Wait)
          end
        end
      end
    end

    context "just past the boundary" do
      list_of_limits.each do |limit|
        it "stops one nanosecond past the limit of #{limit.total_seconds} seconds" do
          [true, false].each do |has_finished|
            Installer.next_action(limit + 1.nanosecond, limit, has_finished).should eq(Installer::Action::Stop)
          end
        end
      end

      it "stops at once with a limit just below zero" do
        [true, false].each do |has_finished|
          Installer.next_action(Time::Span.zero, -1.nanosecond, has_finished).should eq(Installer::Action::Stop)
        end
      end
    end
  end

  context "when the output is cut to its last lines" do
    ten_lines = (1..10).join("\n")

    context "at the boundary" do
      it "returns nothing for no output" do
        Installer.last_lines("").should eq("")
      end

      it "keeps ten lines whole" do
        Installer.last_lines(ten_lines).should eq(ten_lines)
      end

      it "keeps a long line whole" do
        long_line = "a" * 100_000
        Installer.last_lines("#{long_line}\n").should eq(long_line)
      end
    end

    context "just past the boundary" do
      it "drops the first of eleven lines" do
        Installer.last_lines("0\n#{ten_lines}\n").should eq(ten_lines)
      end

      it "marks a character that was cut off" do
        Installer.last_lines(String.new(Bytes[0x61, 0xC3])).should eq("a\uFFFD")
      end
    end
  end

  context "when a command passes its time limit" do
    it "names the phase, the limit, the command and the last lines" do
      Installer.time_limit_message("Fetch", ["minecart", "install"], 60.seconds, "one\ntwo\n")
        .should eq("Fetch exceeded 60.0 seconds running minecart install\none\ntwo")
    end

    it "names a process group that is still there" do
      Installer.time_limit_message("Fetch", ["minecart", "install"], 60.seconds, "", 42_i64)
        .should eq("Fetch exceeded 60.0 seconds running minecart install\nProcess group 42 was not gone in time after KILL\n")
    end
  end

  describe ".run_command" do
    it "returns the output of a finished command and keeps its shard.lock" do
      SpecHelper.within_temp_directory do |directory|
        status, output = run_fake_install(directory, "finish")
        status.success?.should be_true
        output.should eq("installed\n")
        File.read("shard.lock").should eq("locked\n")
      end
    end

    context "at the boundary" do
      [1_u8, 7_u8, 255_u8].each do |exit_status|
        it "returns the output and the exit status #{exit_status}" do
          SpecHelper.within_temp_directory do |directory|
            status, output = run_fake_install(directory, "fail", exit_status)
            status.exit_code.should eq(exit_status)
            output.should eq("refused\n")
          end
        end
      end

      it "names a missing shard.lock after a successful exit" do
        SpecHelper.within_temp_directory do |directory|
          message = "Fixture fetch finished without shard.lock running /bin/sh install.sh missing 0\nskipped\n"
          error = expect_raises(Installer::DependencyCommandFailed) { run_fake_install(directory, "missing") }
          error.message.should eq(message)
        end
      end

      %w[stall orphan].each do |mode|
        it "stops the whole group on #{mode}, reports the last lines and accepts the next install" do
          SpecHelper.within_temp_directory do |directory|
            message = "Fixture fetch exceeded 1.0 seconds running /bin/sh install.sh #{mode} 0\na\nb\nc\nd\ne\nf\ng\nh\nfetching\nstalled"
            started_at = Time.instant
            error = expect_raises(Installer::DependencyCommandFailed) { run_fake_install(directory, mode) }
            (Time.instant - started_at).should be < 4.seconds
            error.message.should eq(message)
            list_of_pids = %w[leader child grandchild].map { |role| File.read(role).strip.to_i64 }
            list_of_pids.uniq.size.should eq(3)
            list_of_pids.each { |pid| Process.exists?(pid).should be_false }

            status, output = run_fake_install(directory, "finish")
            status.success?.should be_true
            output.should eq("installed\n")
            File.read("shard.lock").should eq("locked\n")
          end
        end
      end
    end

    context "just past the boundary" do
      it "says so when the group is not gone within the stop limit" do
        SpecHelper.within_temp_directory do |directory|
          error = expect_raises(Installer::DependencyCommandFailed) do
            run_fake_install(directory, "stall", stop_time_limit: Time::Span.zero)
          end
          group = File.read("leader").strip
          error.message.to_s.lines[1].should eq("Process group #{group} was not gone in time after KILL")
        end
      end
    end
  end

  context "when an application is created" do
    it "asks for Minecart when it is not installed" do
      SpecHelper.within_temp_directory do |directory|
        with_environment({"PATH" => directory}) do
          error = expect_raises(Installer::DependencyCommandFailed) { Installer.create_application("shop") }
          error.message.should eq("Minecart is required to install the pinned Amber for this spec")
        end
      end
    end

    it "reports a refused install with its status and output" do
      SpecHelper.within_temp_directory do |directory|
        with_fake_minecart(directory, 7_u8) do
          expect_raises(Installer::DependencyCommandFailed, /\ADependency install failed \(.*7.*\) running .*minecart install --strict-pinning\nrefused\n\z/) do
            Installer.create_application("shop")
          end
        end
      end
    end

    it "reports a lock without the pinned releases" do
      SpecHelper.within_temp_directory do |directory|
        with_fake_minecart(directory, 0_u8) do
          error = expect_raises(Installer::DependencyCommandFailed) { Installer.create_application("shop") }
          error.message.should eq("Dependency install failed. Minecart did not lock every dependency with exactly one checksum")
        end
      end
    end
  end
end
