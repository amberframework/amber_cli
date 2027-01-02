# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require "stringio"
require_relative "check_kept_uploads"

class CheckKeptUploadsTest < Minitest::Test
  def test_pull_requests_and_releases_check_both_databases_and_macs_check_sqlite
    %w[build release].each do |workflow|
      config = YAML.safe_load(File.read(File.join(__dir__, "../.github/workflows/#{workflow}.yml")))
      assert config.fetch(true).key?(workflow == "build" ? "pull_request" : "release")
      jobs = config.fetch("jobs")
      linux = jobs.fetch("build")
      assert_match(/\Apostgres:17\.12@sha256:[a-f0-9]{64}\z/, linux.dig("services", "postgres", "image"))
      mac = jobs.fetch(workflow == "build" ? "build-macos" : "macos-smoke")
      [linux, mac].each do |job|
        steps = job.fetch("steps").reject { |step| step["if"] || step["continue-on-error"] }
        check = steps.find { |step| step["run"] == "ruby scripts/check_kept_uploads.rb ./amber" }
        refute_nil check
        if job == linux
          assert_match(%r{\Apostgres://.+@127\.0\.0\.1:5432/}, check.dig("env", "DATABASE_URL"))
          assert steps.any? { |step| step["run"] == "ruby scripts/check_kept_uploads_test.rb" }
        else
          assert_nil check.dig("env", "DATABASE_URL")
        end
      end
    end
  end

  def test_gemma_pin
    assert_nil CheckKeptUploads.gemma_source(nil)
    url = "file:///tmp/gemma.git"
    assert_equal [url, "a" * 40], CheckKeptUploads.gemma_source("#{url}##{"a" * 40}")
    ["", "a" * 39, "a" * 41, "z" * 40, "main", "a" * 40 + "\n"].each do |bad|
      error = assert_raises(ArgumentError) { CheckKeptUploads.gemma_source("#{url}##{bad}") }
      assert_equal "expected GEMMA_SOURCE=git-url#full-commit", error.message
    end
  end

  def test_only_the_commit_reply_disappears
    Timeout.timeout(4) do
      TCPServer.open("127.0.0.1", 0) do |database|
        relay = CheckKeptUploads::LoseCommitAnswer.new(database.addr[1])
        relay.with_relay do |port|
          commit = ["C", 11, "COMMIT\0"].pack("aNa*")
          2.times do |attempt|
            TCPSocket.open("127.0.0.1", port) do |client|
              database.accept.tap do |server|
                client.write("COMMIT")
                assert_equal "COMMIT", server.read(6)
                insert = ["C", 15, "INSERT 0 1\0"].pack("aNa*")
                rollback = ["C", 13, "ROLLBACK\0"].pack("aNa*")
                neighbor = commit + insert + rollback + commit + insert + commit.sub("C", "D")
                server.write(neighbor + commit[0, 7])
                assert_equal neighbor, client.read(neighbor.bytesize)
                assert_equal attempt == 1, relay.answer_lost?
                server.write(commit[7..-1])
                assert_equal attempt.zero? ? "" : commit, client.read(12).to_s
                assert relay.answer_lost?
              ensure
                server.close
              end
            end
          end
        end
      end
    end
  end

  def test_relay_refuses_bad_lengths
    relay = CheckKeptUploads::LoseCommitAnswer
    [4, 1_048_576].each do |length|
      reply = ["D", length].pack("aN") + "b" * (length - 4)
      assert_equal reply, relay.read_reply(StringIO.new(reply))
    end
    [3, 1_048_577, 0xffff_ffff].each do |length|
      error = assert_raises(IOError) { relay.read_reply(StringIO.new(["D", length].pack("aN"))) }
      assert_equal "invalid PostgreSQL reply length", error.message
    end
    error = assert_raises(IOError) { relay.read_reply(StringIO.new(["D", 5].pack("aN"))) }
    assert_equal "short PostgreSQL reply", error.message
  end

  def test_server_url
    base = "postgres://user@127.0.0.1"
    [1, 65_535].each do |port|
      assert_equal port, CheckKeptUploads.postgres_url("#{base}:#{port}/db").port
    end
    ["", base, "#{base}:0/db", "#{base}:65536/db", "#{base}:1/db?host=other", "postgres://other:1/db"].each do |url|
      error = assert_raises(ArgumentError) { CheckKeptUploads.postgres_url(url) }
      assert_equal "expected DATABASE_URL=postgres://user@127.0.0.1:port/database", error.message
    end
  end

  def test_another_port_keeps_the_user_and_password
    %w[user user:secret].each do |userinfo|
      url = CheckKeptUploads.postgres_url("postgres://#{userinfo}@127.0.0.1:5432/db")
      assert_equal "postgres://#{userinfo}@127.0.0.1:6000/db", CheckKeptUploads.address_on_port(url, 6000).to_s
      assert_equal 5432, url.port
    end
  end

  def test_missing_and_damaged_photos
    png = CheckKeptUploads::REPLACEMENT
    intact = {record: "new.png", disk: png, page: true, served: png}
    CheckKeptUploads.check_photo("new.png", png, **intact)
    {
      {disk: nil} => "missing permanent file new.png (wanted new.png)",
      {record: "old.png", disk: nil} => "missing permanent file old.png (wanted new.png)",
      {record: "old.png"} => "record names old.png instead of new.png",
      {disk: png.chop} => "wrong permanent bytes for new.png",
      {disk: png + "x"} => "wrong permanent bytes for new.png",
      {page: false} => "record page missing new.png",
      {served: false} => "photo response missing new.png",
      {served: CheckKeptUploads::ORIGINAL} => "photo response missing new.png"
    }.each do |fault, message|
      error = assert_raises(CheckKeptUploads::ReportMissingUpload) do
        CheckKeptUploads.check_photo("new.png", png, **intact.merge(fault))
      end
      assert_equal message, error.message
    end
  end
end
