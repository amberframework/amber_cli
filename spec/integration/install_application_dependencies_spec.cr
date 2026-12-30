require "../amber_cli_spec"
require "./spec_helper"

private alias Installer = Integration::InstallApplicationDependencies

# Each sleeper has a finite lifetime even when testing a broken supervisor.
private FAKE_INSTALL = <<-SH
  case "$1" in
    finish) sleep 0.8; echo locked > shard.lock; echo installed ;;
    fail) echo refused >&2; exit 7 ;;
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

private def run_fake_install(directory : String, mode : String) : {Process::Status, String}
  File.write("install.sh", FAKE_INSTALL)
  Installer.run_command(directory, "Fixture fetch", ["/bin/sh", "install.sh", mode], "shard.lock", 1.second)
end

describe Integration::InstallApplicationDependencies do
  it "accepts completion through the limit and stops one nanosecond later" do
    limit = Installer::TIME_LIMIT
    [limit - 1.nanosecond, limit].each do |elapsed|
      Installer.next_action(elapsed, limit, true).should eq(Installer::Action::Finish)
      Installer.next_action(elapsed, limit, false).should eq(Installer::Action::Wait)
    end
    [true, false].each do |has_finished|
      Installer.next_action(limit + 1.nanosecond, limit, has_finished).should eq(Installer::Action::Stop)
    end
  end

  it "returns the command's failure status and output" do
    SpecHelper.within_temp_directory do |directory|
      status, output = run_fake_install(directory, "fail")
      status.exit_code.should eq(7)
      output.should eq("refused\n")
    end
  end

  it "names a missing shard.lock after a successful exit" do
    SpecHelper.within_temp_directory do |directory|
      expect_raises(Installer::DependencyCommandFailed, "Fixture fetch finished without shard.lock running /bin/sh install.sh missing\nskipped\n") do
        run_fake_install(directory, "missing")
      end
    end
  end

  %w[stall orphan].each do |mode|
    it "stops the whole group on #{mode}, reports the tail and accepts the next install just inside the limit" do
      SpecHelper.within_temp_directory do |directory|
        message = "Fixture fetch exceeded 1.0 seconds running /bin/sh install.sh #{mode}\na\nb\nc\nd\ne\nf\ng\nh\nfetching\nstalled"
        started_at = Time.instant
        error = expect_raises(Installer::DependencyCommandFailed, message) do
          run_fake_install(directory, mode)
        end
        (Time.instant - started_at).should be < 4.seconds
        error.message.should eq(message)
        list_of_pids = %w[leader child grandchild].map { |role| File.read(role).strip.to_i64 }
        list_of_pids.uniq.size.should eq(3)
        list_of_pids.each do |pid|
          Process.exists?(pid).should be_false
        end

        status, output = run_fake_install(directory, "finish")
        status.success?.should be_true
        output.should eq("installed\n")
        File.read("shard.lock").should eq("locked\n")
      end
    end
  end
end
