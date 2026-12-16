#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/pages_site_links_test.rb
require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative 'pages_site_links'

class PagesSiteLinksTest < Minitest::Test
  SCRIPT = File.expand_path('pages_site_links.rb', __dir__)

  def with_site(index_html, files = [])
    Dir.mktmpdir do |site|
      File.write(File.join(site, 'index.html'), index_html) unless index_html.nil?
      files.each do |path|
        FileUtils.mkdir_p(File.dirname(File.join(site, path)))
        File.write(File.join(site, path), 'x')
      end
      yield site
    end
  end

  def run_check(site)
    _out, err, status = Open3.capture3('ruby', SCRIPT, site)
    [err, status.exitstatus]
  end

  def test_passes_when_every_relative_target_exists
    html = '<img src="docs/brand/hero-light.svg"><source srcset="docs/brand/hero-dark.svg">' \
           '<a href="docs/ONBOARDING.md#start">guide</a>'
    with_site(html, %w[docs/brand/hero-light.svg docs/brand/hero-dark.svg docs/ONBOARDING.md]) do |site|
      assert_equal ['', 0], run_check(site)
    end
  end

  def test_fails_naming_each_missing_target
    html = '<img src="docs/brand/hero-light.svg"><source srcset="docs/brand/hero-dark.svg">'
    with_site(html, %w[docs/brand/hero-light.svg]) do |site|
      err, status = run_check(site)
      assert_equal 1, status
      assert_includes err, 'docs/brand/hero-dark.svg is not in'
      refute_includes err, 'hero-light.svg'
    end
  end

  def test_fails_for_a_repository_link_outside_the_site
    with_site('<a href=".github/CONTRIBUTING.md">contributing</a><a href="LICENSE">MIT</a>') do |site|
      err, status = run_check(site)
      assert_equal 1, status
      assert_includes err, '.github/CONTRIBUTING.md is not in'
      assert_includes err, 'LICENSE is not in'
    end
  end

  def test_leaves_absolute_root_and_anchor_links_alone
    html = '<a href="https://github.com/amberframework/amber_cli/blob/main/LICENSE">MIT</a>' \
           '<a href="mailto:a@example.com">mail</a><a href="#install">install</a>' \
           '<a href="/amber_cli/">home</a><img src="data:image/png;base64,AA==">'
    with_site(html) { |site| assert_equal ['', 0], run_check(site) }
  end

  def test_reads_every_candidate_of_a_srcset_list
    assert_equal %w[a.svg b.svg], PagesSiteLinks.relative_targets('<img srcset="a.svg 1x, b.svg 2x">')
  end

  def test_refuses_a_site_without_an_index_page
    with_site(nil) do |site|
      err, status = run_check(site)
      assert_equal 2, status
      assert_includes err, 'index.html does not exist'
    end
  end
end
