#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/pages_site_links.rb SITE_DIR
#
# Checks the generated GitHub Pages site before it is published: every
# relative link and image in SITE_DIR/index.html (the README as rendered by
# `crystal docs`) must name a file inside SITE_DIR. Links with a scheme
# (https:, mailto:, data:), root-relative links and in-page anchors are left
# alone. Prints one line per missing target and exits 1 when any is missing,
# 2 when SITE_DIR/index.html does not exist.
module PagesSiteLinks
  ATTRIBUTE = /\b(href|src|srcset)\s*=\s*"([^"]*)"/i
  SCHEME = /\A[a-z][a-z0-9+.-]*:/i

  module_function

  # Relative targets named by the page's href, src and srcset attributes.
  def relative_targets(html)
    candidates = html.scan(ATTRIBUTE).flat_map do |name, value|
      name.casecmp('srcset').zero? ? value.split(',') : [value]
    end
    candidates.map do |candidate|
      target = candidate.strip.split(/\s+/).first.to_s
      next if target.empty? || target.start_with?('#', '/') || target.match?(SCHEME)

      target.sub(/[?#].*\z/, '')
    end.compact.uniq
  end

  # Targets from index.html that do not exist under site_dir.
  def missing_targets(site_dir)
    index = File.join(site_dir, 'index.html')
    relative_targets(File.read(index)).reject do |target|
      File.file?(File.expand_path(target, site_dir))
    end
  end
end

if $PROGRAM_NAME == __FILE__
  site_dir = ARGV.fetch(0) { abort 'usage: ruby scripts/pages_site_links.rb SITE_DIR' }
  index = File.join(site_dir, 'index.html')
  unless File.file?(index)
    warn "#{index} does not exist"
    exit 2
  end

  missing = PagesSiteLinks.missing_targets(site_dir)
  missing.each { |target| warn "#{index}: #{target} is not in #{site_dir}" }
  exit(missing.empty? ? 0 : 1)
end
