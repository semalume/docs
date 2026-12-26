#!/usr/bin/env ruby
# frozen_string_literal: true

# Writes the documentation build stamp (series edition, document count, source
# commit, canonical URL, and build time) so a published site or consumer can
# trace exactly which source commit produced it.
#
# Usage:
#   ruby scripts/stamp_docs_version.rb --output docs-version.json

require "json"
require "open3"
require "optparse"
require "time"

module StampDocsVersion
  CANONICAL_URL = "https://semalume.github.io/docs/"
  SOURCE_URL = "https://github.com/semalume/docs"

  module_function

  def git_commit(root)
    env = ENV["GITHUB_SHA"].to_s
    return env unless env.empty?

    stdout, _stderr, status = Open3.capture3("git", "-C", root, "rev-parse", "HEAD")
    return stdout.strip if status.success? && !stdout.strip.empty?

    raise "cannot determine source commit: not a git checkout and GITHUB_SHA is unset"
  end

  def read_sources(root)
    sources = Dir.glob(File.join(root, "sources", "*", "document.adoc")).sort
    docnumbers = []
    editions = []
    revision_dates = []
    sources.each do |path|
      text = File.read(path)
      docnumbers << text[/^:docnumber:\s*(\d+)/, 1].to_i
      edition = text[/^:edition:\s*(\d+)/, 1]
      editions << edition.to_i if edition
      revdate = text[/^:revdate:\s*(\S+)/, 1]
      revision_dates << revdate if revdate
    end
    docnumbers = docnumbers.sort
    raise "no source documents found under #{root}" if docnumbers.empty?

    {
      "series" => "SML #{docnumbers.min}-#{docnumbers.max}",
      "edition" => editions.uniq.length == 1 ? editions.first : editions.uniq.sort,
      "documents" => docnumbers,
      "revision_dates" => revision_dates.uniq.sort
    }
  end

  def main(argv)
    root = File.expand_path("..", __dir__)
    output = nil
    commit = nil
    built_at = nil
    OptionParser.new do |parser|
      parser.banner = "usage: stamp_docs_version.rb [options]"
      parser.on("--root DIR", "Repository root (default: parent of scripts/)") { |value| root = File.expand_path(value) }
      parser.on("--output PATH", "Output JSON file (default: <root>/docs-version.json)") { |value| output = File.expand_path(value) }
      parser.on("--commit SHA", "Override the source commit (default: GITHUB_SHA or git HEAD)") { |value| commit = value }
      parser.on("--built-at TIME", "Override the UTC build time (ISO 8601)") { |value| built_at = value }
      parser.on("-h", "--help", "Show this help") do
        puts parser
        return 0
      end
    end.parse!(argv)

    output ||= File.join(root, "docs-version.json")
    commit ||= git_commit(root)
    built_at ||= Time.now.utc.iso8601
    stamp = {
      "series" => nil,
      "edition" => nil,
      "documents" => nil,
      "revision_dates" => nil,
      "commit" => commit,
      "canonical_url" => CANONICAL_URL,
      "source_url" => SOURCE_URL,
      "built_at" => built_at
    }.merge(read_sources(root))
    File.write(output, "#{JSON.pretty_generate(stamp)}\n")
    puts "wrote #{output} (#{stamp['series']} edition #{stamp['edition']} at #{commit})"
    0
  end
end

exit(StampDocsVersion.main(ARGV)) if $PROGRAM_NAME == __FILE__
