#!/usr/bin/env ruby
# frozen_string_literal: true

# Verifies the audience getting-started guides, migration guides, and reference
# guides: registration in metanorma.yml, front matter, include targets, code
# block and example syntax compiled with the real tools, cross-links, and
# claims checked against the grammar and theme evidence.
#
# Usage:
#   ruby scripts/check_docs_guides.rb
#   ruby scripts/check_docs_guides.rb --themes-dir ../themes --grammars-dir ../grammars
#   ruby scripts/check_docs_guides.rb --require-compilers
#
# Options:
#   --root DIR             Repository root (default: parent of scripts/)
#   --themes-dir DIR       Sibling themes repository root
#   --grammars-dir DIR     Sibling grammars repository root
#   --semalume-rs-dir DIR  Sibling semalume-rs repository root
#   --semalume-ruby-dir DIR
#   --semalume-py-dir DIR
#   --semalume-ts-dir DIR
#   --require-compilers    Fail when a compiler for a snippet language is absent
#   -v, --verbose          Print informational notes
#   -h, --help             Show this help

require "fileutils"
require "json"
require "open3"
require "optparse"
require "rexml/document"
require "set"
require "tmpdir"
require "uri"
require "yaml"

module DocsGuides
  DOCS_HOST = "https://semalume.github.io"
  WEBSITE_HOST = "https://www.semalume.org"
  WEBSITE_ROUTES = {
    "/" => [],
    "/why-semalume/" => [],
    "/use-cases/" => %w[
      ai-and-code-intelligence editors-and-ides docs-and-developer-portals
      technical-publishing language-and-tooling-platforms
    ],
    "/playground/" => [],
    "/grammars/" => [],
    "/themes/" => [],
    "/data/" => [],
    "/data/index.json" => [],
    "/data/bundles/1.0.0/semalume.bundle.json" => [],
    "/status/" => [],
    "/about/" => [],
    "/blog/" => []
  }.freeze
  GITHUB_REPOS = %w[
    .github docs grammars themes semalume-rs semalume-ruby semalume-py semalume-ts semalume.github.io
  ].freeze
  REGISTRY_URLS = [
    "https://rubygems.org/gems/semalume",
    "https://pypi.org/project/semalume/",
    "https://www.npmjs.com/package/semalume",
    "https://crates.io/crates/semalume"
  ].freeze
  EXTERNAL_URLS = [
    "https://slsa.dev/provenance/v1"
  ].freeze
  MCP_METHODS = %w[
    initialize ping tools/list tools/call notifications/initialized
    notifications/cancelled notifications/progress
  ].freeze
  MCP_TOOLS = %w[tokenize semantic_tokens diagnostics format cst hover].freeze
  SMP_METHODS = %w[
    smp/initialize smp/model smp/queries smp/invalidate smp/open smp/change smp/close
    smp/tokens smp/semanticTokens smp/cst smp/diagnostics smp/hover smp/symbols
    smp/workspaceSymbols smp/definition smp/references smp/rename smp/format smp/diff
    smp/subscribe smp/unsubscribe smp/cancel smp/batch smp/shutdown
  ].freeze
  LSP_METHODS = %w[
    initialize initialized shutdown exit textDocument/didOpen textDocument/didChange
    textDocument/semanticTokens/full textDocument/semanticTokens/full/delta
    textDocument/semanticTokens/range
  ].freeze
  CAPABILITY_KEYS = %w[
    highlighting parser semantic_overlay semantic_lint diagnostics navigation recovery
    embedded_languages formatting
  ].freeze
  MANIFEST_CAPABILITIES = %w[
    highlighting parser semantic_tokens semantic_overlay semantic_lint diagnostics
    navigation recovery embedded_languages formatting
  ].freeze
  TIER_KEYS = %w[tokenizer parser lint semantic].freeze
  SMLL_KINDS = %w[
    duplicate-declaration unresolved-reference cycle label-pattern duplicate-label
    extended-type relation-reference
  ].freeze
  LANGUAGE_BY_EXT = {
    ".json" => "json", ".jsonl" => "jsonl", ".xml" => "xml", ".slt" => "slt",
    ".smls" => "smls", ".smll" => "smll", ".rb" => "ruby", ".py" => "python",
    ".mjs" => "javascript", ".js" => "javascript", ".sh" => "console",
    ".tmtheme" => "text", ".scm" => "text", ".txt" => "text"
  }.freeze

  module_function

  def main(argv)
    options = { root: File.expand_path("..", __dir__), verbose: false }
    OptionParser.new do |parser|
      parser.banner = "usage: check_docs_guides.rb [options]"
      parser.on("--root DIR", "Repository root (default: parent of scripts/)") { |v| options[:root] = File.expand_path(v) }
      parser.on("--themes-dir DIR", "Sibling themes repository root") { |v| options[:themes_dir] = File.expand_path(v) }
      parser.on("--grammars-dir DIR", "Sibling grammars repository root") { |v| options[:grammars_dir] = File.expand_path(v) }
      parser.on("--semalume-rs-dir DIR", "Sibling semalume-rs repository root") { |v| options[:semalume_rs_dir] = File.expand_path(v) }
      parser.on("--semalume-ruby-dir DIR") { |v| options[:semalume_ruby_dir] = File.expand_path(v) }
      parser.on("--semalume-py-dir DIR") { |v| options[:semalume_py_dir] = File.expand_path(v) }
      parser.on("--semalume-ts-dir DIR") { |v| options[:semalume_ts_dir] = File.expand_path(v) }
      parser.on("--require-compilers", "Fail when a snippet language compiler is missing") { options[:require_compilers] = true }
      parser.on("-v", "--verbose", "Print informational notes") { options[:verbose] = true }
      parser.on("-h", "--help", "Show this help") do
        puts parser
        return 0
      end
    end.parse!(argv)

    checker = Checker.new(options)
    checker.run
  end

  class Checker
    attr_reader :failures, :notes

    def initialize(options)
      @root = options[:root]
      @themes_dir = options[:themes_dir]
      @grammars_dir = options[:grammars_dir]
      @sibling_dirs = {
        "docs" => @root,
        "grammars" => @grammars_dir,
        "themes" => @themes_dir,
        "semalume-rs" => options[:semalume_rs_dir],
        "semalume-ruby" => options[:semalume_ruby_dir],
        "semalume-py" => options[:semalume_py_dir],
        "semalume-ts" => options[:semalume_ts_dir]
      }
      @verbose = options[:verbose]
      @require_compilers = options[:require_compilers]
      @failures = []
      @notes = []
      @guide_files = []
      @included_examples = {}
      @checked_snippets = 0
      @checked_links = 0
      @checked_examples = 0
      @vocabulary_roles = nil
      @vocabulary_modifiers = nil
    end

    def run
      check_guides_registered
      check_front_matter
      check_links_and_includes
      check_snippets
      check_examples
      check_claims
      report
    end

    private

    def check(name)
      yield
      note("#{name}: ok")
    rescue StandardError => e
      failure("#{name}: #{e.class}: #{e.message}")
    end

    def expect(condition, message)
      failure(message) unless condition
    end

    def failure(message)
      @failures << message
    end

    def note(message)
      @notes << message
    end

    def rel(path)
      path.start_with?("#{@root}/") ? path.delete_prefix("#{@root}/") : path
    end

    def read(relative_path)
      File.read(File.join(@root, relative_path))
    end

    def guide_files
      @guide_files
    end

    def guide_rels
      @guide_rels ||= guide_files.map { |path| rel(path) }
    end

    def valid_docs_paths
      @valid_docs_paths ||= begin
        paths = { "/docs/" => true }
        (1..14).each { |n| paths["/docs/documents/#{n}/document.html"] = true }
        guide_rels.each do |relative_path|
          slug = relative_path.delete_prefix("guides/").sub(/\.adoc\z/, ".html")
          paths["/docs/documents/guides/#{slug}"] = true
        end
        paths
      end
    end

    def vocabulary
      return @vocabulary unless @vocabulary.nil?
      return nil if @grammars_dir.nil?

      path = File.join(@grammars_dir, "vocabulary", "semalume-vocabulary.json")
      return nil unless File.file?(path)

      @vocabulary = JSON.parse(File.read(path))
    end

    def vocabulary_roles
      @vocabulary_roles ||= Array(vocabulary && vocabulary["roles"]).map { |role| role["name"] }.to_set
    end

    def vocabulary_modifiers
      @vocabulary_modifiers ||= Array(vocabulary && vocabulary["modifiers"]).map { |modifier| modifier["name"] }.to_set
    end

    def required_vocabulary?
      !@grammars_dir.nil?
    end

    # -- Registration and front matter -------------------------------------

    def check_guides_registered
      check("guide registration") do
        @guide_files = Dir.glob(File.join(@root, "guides", "**", "*.adoc")).sort
        expect(!@guide_files.empty?, "no guide documents found under guides/")
        manifest = YAML.safe_load(read("metanorma.yml"))
        files = Array(manifest.dig("metanorma", "source", "files"))
        expect(files[0, 14] == (1..14).map { |n| "sources/#{n}/document.adoc" },
               "metanorma.yml must list sources/1..14/document.adoc first in order")
        files.select { |f| f.start_with?("guides/") }.each do |entry|
          expect(File.file?(File.join(@root, entry)), "metanorma.yml lists missing guide #{entry}")
        end
        guide_rels.each do |relative_path|
          expect(files.include?(relative_path), "guide #{relative_path} is not listed in metanorma.yml")
        end
      end
    end

    def front_matter(path)
      text = File.read(path)
      attrs = {}
      text.each_line do |line|
        break if line.start_with?("\n") && !attrs.empty?

        if (match = line.match(/\A:([a-z0-9_-]+):\s*(.*?)\s*\z/))
          attrs[match[1]] = match[2]
        end
      end
      [text.lines.first.to_s.chomp, attrs, text]
    end

    def check_front_matter
      check("guide front matter") do
        numbers = {}
        guide_files.each do |path|
          relative_path = rel(path)
          title, attrs, = front_matter(path)
          expect(title.start_with?("= "), "#{relative_path} must start with an AsciiDoc document title")
          %w[title docnumber edition revdate language doctype status mn-document-class mn-output-extensions].each do |key|
            expect(!attrs[key].to_s.empty?, "#{relative_path} is missing :#{key}:")
          end
          expect(attrs["edition"] == "1", "#{relative_path} :edition: must be 1")
          expect(attrs["language"] == "en", "#{relative_path} :language: must be en")
          expect(attrs["doctype"] == "standard", "#{relative_path} :doctype: must be standard")
          expect(attrs["status"] == "published", "#{relative_path} :status: must be published")
          expect(attrs["mn-document-class"] == "ribose", "#{relative_path} :mn-document-class: must be ribose")
          extensions = attrs["mn-output-extensions"].to_s.split(",").map(&:strip)
          expect(extensions.include?("html") && extensions.include?("rxl"),
                 "#{relative_path} :mn-output-extensions: must include html and rxl")
          expect(attrs["revdate"].to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/), "#{relative_path} :revdate: must be an ISO date")
          docnumber = attrs["docnumber"].to_s
          expect(docnumber.match?(/\AGS-\d+\z/), "#{relative_path} :docnumber: must match GS-<n> (got #{docnumber.inspect})")
          expect(!numbers.key?(docnumber), "duplicate guide docnumber #{docnumber} in #{relative_path} and #{numbers[docnumber]}")
          numbers[docnumber] = relative_path
        end
      end
    end

    # -- Blocks, includes, and links ---------------------------------------

    def scan_blocks(text, doc_path)
      lines = text.lines
      blocks = []
      stripped = []
      index = 0
      while index < lines.length
        line = lines[index]
        match = line.match(/\A\[source(?:,([A-Za-z0-9_+-]+))?(?:,[^\]]*)?\]\s*\z/)
        unless match
          stripped << line
          index += 1
          next
        end

        lang = match[1]
        cursor = index + 1
        cursor += 1 while cursor < lines.length && lines[cursor].strip.empty?
        delimiter = lines[cursor]&.strip
        unless delimiter && delimiter.match?(%r{\A([-.*_+/])\1{3,}\z})
          failure("#{rel(doc_path)}:#{index + 1}: source block without a listing delimiter")
          index += 1
          next
        end

        content_lines = []
        cursor += 1
        closed = false
        while cursor < lines.length
          if lines[cursor].strip == delimiter
            closed = true
            break
          end
          content_lines << lines[cursor]
          cursor += 1
        end
        failure("#{rel(doc_path)}:#{index + 1}: unterminated source block") unless closed

        includes = []
        resolved = []
        content_lines.each do |content_line|
          include_match = content_line.match(/\Ainclude::([^\[]+)\[([^\]]*)\]\s*\z/)
          if include_match
            target = include_match[1].strip
            opts = include_match[2].strip
            expect(opts.empty?, "#{rel(doc_path)}:#{index + 1}: include options are not allowed (got #{opts.inspect})")
            target_path = File.expand_path(target, File.dirname(doc_path))
            expect(File.file?(target_path), "#{rel(doc_path)}:#{index + 1}: missing include target #{target}")
            includes << target_path
            resolved << (File.file?(target_path) ? File.read(target_path) : "")
          else
            resolved << content_line
          end
        end
        content = resolved.join
        content += "\n" unless content.empty? || content.end_with?("\n")
        lang ||= includes.length == 1 ? LANGUAGE_BY_EXT[File.extname(includes.first).downcase] : nil
        blocks << { lang: lang, content: content, line: index + 1, includes: includes }
        stripped << "\n"
        index = closed ? cursor + 1 : lines.length
      end
      [blocks, stripped.join]
    end

    def check_links_and_includes
      check("guide includes and links") do
        guide_files.each do |path|
          relative_path = rel(path)
          text = File.read(path)
          blocks, prose = scan_blocks(text, path)
          blocks.each do |block|
            block[:includes].each do |target|
              target_rel = rel(target)
              expect(target_rel.start_with?("examples/"),
                     "#{relative_path}:#{block[:line]}: include target must be under examples/ (got #{target_rel})")
              @included_examples[target_rel] = true
            end
          end
          check_links(relative_path, prose)
        end
      end
    end

    def check_links(relative_path, prose)
      urls = prose.scan(%r{https?://[^\s\[\]<>"'`]+}).map do |url|
        url.sub(/[.,;:]+\z/, "").sub(/\)+\z/, "")
      end.uniq
      urls.each do |url|
        @checked_links += 1
        validate_url(relative_path, url)
      end
      prose.scan(/<<([^>,]+)(?:,[^>]*)?>>/).flatten.each do |target|
        next if target.include?("#") || target.include?("://") || target.include?(".adoc")

        anchors = prose.scan(/\[\[([^\]]+)\]\]/).flatten
        expect(anchors.include?(target), "#{relative_path}: internal xref <<#{target}>> has no [[#{target}]] anchor")
      end
    end

    def validate_url(relative_path, url)
      if url.start_with?("#{DOCS_HOST}/")
        rest = url.delete_prefix(DOCS_HOST)
        path, fragment = rest.split("#", 2)
        expect(valid_docs_paths[path], "#{relative_path}: unknown docs link #{url}")
        expect(fragment.nil?, "#{relative_path}: docs link must not use a fragment (#{url})")
      elsif url.start_with?(WEBSITE_HOST)
        rest = url.delete_prefix(WEBSITE_HOST)
        path, fragment = rest.split("#", 2)
        allowed = WEBSITE_ROUTES[path]
        expect(!allowed.nil?, "#{relative_path}: unknown website link #{url}")
        if allowed && fragment && !fragment.empty?
          expect(allowed.include?(fragment), "#{relative_path}: unknown website anchor #{url}")
        end
      elsif url.start_with?("https://github.com/")
        validate_github_url(relative_path, url)
      elsif REGISTRY_URLS.include?(url) || EXTERNAL_URLS.include?(url)
        nil
      else
        failure("#{relative_path}: unrecognized external link #{url} (add it to the allowlist or fix the link)")
      end
    end

    def validate_github_url(relative_path, url)
      uri = URI.parse(url)
      segments = uri.path.split("/").reject(&:empty?)
      expect(segments[0] == "semalume", "#{relative_path}: GitHub link must target the semalume organization (#{url})")
      repo = segments[1]
      expect(GITHUB_REPOS.include?(repo), "#{relative_path}: unknown semalume repository in #{url}")
      return if segments.length <= 2

      expect(%w[blob tree].include?(segments[2]) && segments[3] == "main",
             "#{relative_path}: GitHub link must target main via blob/tree (#{url})")
      local = segments[4..].to_a.join("/")
      directory = @sibling_dirs[repo]
      return if directory.nil? || local.empty?

      expect(File.exist?(File.join(directory, local)),
             "#{relative_path}: GitHub link path does not exist in the sibling checkout: #{url}")
    end

    # -- Snippet and example validation ------------------------------------

    def check_snippets
      check("guide snippets") do
        guide_files.each do |path|
          relative_path = rel(path)
          text = File.read(path)
          blocks, = scan_blocks(text, path)
          blocks.each do |block|
            next if block[:lang].nil? || block[:lang] == "text"

            validate_content(block[:lang], block[:content], "#{relative_path}:#{block[:line]}")
            @checked_snippets += 1
          end
        end
      end
    end

    def check_examples
      check("examples") do
        example_files = Dir.glob(File.join(@root, "examples", "**", "*")).select { |f| File.file?(f) }.sort
        expect(!example_files.empty?, "no example files found under examples/")
        example_files.each do |path|
          relative_path = rel(path)
          expect(@included_examples[relative_path],
                 "example #{relative_path} is not included by any guide")
          lang = LANGUAGE_BY_EXT[File.extname(path).downcase]
          expect(!lang.nil?, "no snippet validator mapped for #{relative_path}")
          next if lang.nil?

          validate_content(lang, File.read(path), relative_path)
          validate_example(relative_path, File.read(path))
          @checked_examples += 1
        end
      end
    end

    def validate_content(lang, content, label)
      case lang
      when "console", "bash", "sh", "shell"
        compile_with("bash", ".sh", content, label, ["-n"])
      when "ruby"
        compile_with("ruby", ".rb", content, label, ["-c"])
      when "python", "py"
        compile_python(content, label)
      when "javascript", "js", "mjs", "esm"
        extension = content.match?(/^\s*(?:import|export)\b/) ? ".mjs" : ".js"
        compile_with("node", extension, content, label, ["--check"])
      when "json"
        validate_json(content, label)
      when "jsonl"
        validate_jsonl(content, label)
      when "xml"
        validate_xml(content, label)
      when "yaml", "yml"
        YAML.safe_load(content, permitted_classes: [], aliases: false)
      when "slt"
        validate_slt(content, label)
      when "smls"
        validate_smls(content, label)
      when "smll"
        validate_smll(content, label)
      when "text"
        nil
      else
        failure("#{label}: no validator for source language #{lang.inspect}")
      end
    rescue StandardError => e
      failure("#{label}: #{e.class}: #{e.message}")
    end

    def tool_available?(name)
      @tool_availability ||= {}
      return @tool_availability[name] if @tool_availability.key?(name)

      _out, _err, status = Open3.capture3("sh", "-c", "command -v #{name} >/dev/null 2>&1")
      @tool_availability[name] = status.success?
    end

    def compile_with(tool, extension, content, label, args)
      unless tool_available?(tool)
        if @require_compilers
          failure("#{label}: required compiler #{tool} is not available")
        else
          note("#{label}: skipped compilation (#{tool} unavailable)")
        end
        return
      end
      Dir.mktmpdir("semalume-docs-guides") do |dir|
        path = File.join(dir, "snippet#{extension}")
        File.write(path, content)
        stdout, stderr, status = Open3.capture3(tool, *args, path)
        return if status.success?

        detail = [stderr, stdout].map(&:to_s).reject(&:empty?).join("\n").lines.first(4).join(" | ")
        failure("#{label}: #{tool} #{args.join(' ')} failed: #{detail}")
      end
    end

    def compile_python(content, label)
      Dir.mktmpdir("semalume-docs-guides") do |dir|
        path = File.join(dir, "snippet.py")
        File.write(path, content)
        tool = %w[python3 python].find { |candidate| tool_available?(candidate) }
        unless tool
          if @require_compilers
            failure("#{label}: required compiler python3 is not available")
          else
            note("#{label}: skipped compilation (python3 unavailable)")
          end
          return
        end
        stdout, stderr, status = Open3.capture3(tool, "-m", "py_compile", path)
        return if status.success?

        detail = [stderr, stdout].map(&:to_s).reject(&:empty?).join("\n").lines.first(4).join(" | ")
        failure("#{label}: #{tool} -m py_compile failed: #{detail}")
      end
    end

    def validate_json(content, label)
      parsed = JSON.parse(content)
      parsed
    rescue JSON::ParserError => e
      failure("#{label}: invalid JSON: #{e.message}")
      nil
    end

    def validate_jsonl(content, label)
      parsed_lines = []
      content.each_line.with_index(1) do |line, line_no|
        next if line.strip.empty?

        begin
          object = JSON.parse(line)
        rescue JSON::ParserError => e
          failure("#{label}:#{line_no}: invalid JSON: #{e.message}")
          next
        end
        expect(object.is_a?(Hash), "#{label}:#{line_no}: JSONL line must be an object")
        next unless object.is_a?(Hash)

        parsed_lines << [object, line_no]
        validate_jsonrpc(object, label, line_no) if object.key?("jsonrpc")
      end
      parsed_lines
    end

    def validate_jsonrpc(object, label, line_no)
      expect(object["jsonrpc"] == "2.0", "#{label}:#{line_no}: jsonrpc must be 2.0")
      method = object["method"]
      expect(method.is_a?(String) && !method.empty?, "#{label}:#{line_no}: method must be a non-empty string")
      return unless method

      params = object["params"] || {}
      if label.end_with?(".jsonl") && label.include?("mcp")
        validate_mcp_message(object, method, params, label, line_no)
      elsif label.end_with?(".jsonl") && label.include?("smp")
        validate_smp_message(object, method, params, label, line_no)
      elsif label.include?("editors/lsp-")
        validate_lsp_message(object, method, params, label, line_no)
      end
    end

    def validate_mcp_message(object, method, params, label, line_no)
      expect(MCP_METHODS.include?(method), "#{label}:#{line_no}: unknown MCP method #{method}")
      return unless method == "tools/call"

      expect(object.key?("id"), "#{label}:#{line_no}: tools/call must be a request with an id")
      expect(params.is_a?(Hash), "#{label}:#{line_no}: tools/call params must be an object")
      name = params["name"]
      expect(MCP_TOOLS.include?(name), "#{label}:#{line_no}: unknown MCP tool #{name.inspect}")
      arguments = params["arguments"]
      expect(arguments.is_a?(Hash), "#{label}:#{line_no}: tools/call arguments must be an object")
      expect(arguments.is_a?(Hash) && arguments["input"].is_a?(String),
             "#{label}:#{line_no}: tools/call arguments must include string input")
      if name == "cst" && arguments.is_a?(Hash) && arguments["query"] == "nodeAt"
        expect(arguments["offset"].is_a?(Integer), "#{label}:#{line_no}: cst nodeAt requires integer offset")
      end
    end

    def validate_smp_message(object, method, params, label, line_no)
      expect(SMP_METHODS.include?(method), "#{label}:#{line_no}: unknown SMP method #{method}")
      expect(object.key?("id"), "#{label}:#{line_no}: #{method} must be a request with an id")
      expect(params.is_a?(Hash), "#{label}:#{line_no}: params must be an object")
      return unless params.is_a?(Hash)

      case method
      when "smp/open"
        expect(params["uri"].is_a?(String), "#{label}:#{line_no}: smp/open requires uri")
        expect(params["text"].is_a?(String), "#{label}:#{line_no}: smp/open requires text")
        expect(params["version"].is_a?(Integer), "#{label}:#{line_no}: smp/open requires integer version")
      when "smp/change"
        expect(params["uri"].is_a?(String), "#{label}:#{line_no}: smp/change requires uri")
        expect(params["version"].is_a?(Integer), "#{label}:#{line_no}: smp/change requires integer version")
        changes = params["changes"]
        expect(changes.is_a?(Array) && !changes.empty?, "#{label}:#{line_no}: smp/change requires changes")
        Array(changes).each do |change|
          expect(change.is_a?(Hash) && change["start"].is_a?(Integer) && change["end"].is_a?(Integer) &&
                 change["text"].is_a?(String),
                 "#{label}:#{line_no}: each change requires integer start/end and string text")
        end
      when "smp/tokens", "smp/cst", "smp/diagnostics", "smp/diff"
        expect(params["uri"].is_a?(String), "#{label}:#{line_no}: #{method} requires uri")
      end
    end

    def validate_lsp_message(object, method, params, label, line_no)
      expect(LSP_METHODS.include?(method), "#{label}:#{line_no}: unknown LSP method #{method}")
      expect(params.is_a?(Hash), "#{label}:#{line_no}: params must be an object")
      if method == "initialize"
        encodings = params.dig("capabilities", "general", "positionEncodings")
        expect(encodings.is_a?(Array) && !encodings.empty?,
               "#{label}:#{line_no}: initialize must declare positionEncodings")
      elsif method == "textDocument/didOpen"
        document = params["textDocument"]
        expect(document.is_a?(Hash) && document["uri"].is_a?(String) &&
               document["languageId"].is_a?(String) && document["text"].is_a?(String),
               "#{label}:#{line_no}: didOpen requires textDocument uri/languageId/text")
        expect(!object.key?("id"), "#{label}:#{line_no}: didOpen must be a notification")
      end
    end

    def validate_xml(content, label)
      document = REXML::Document.new(content)
      expect(!document.root.nil?, "#{label}: XML has no root element")
      document
    rescue REXML::ParseException => e
      failure("#{label}: invalid XML: #{e.message.lines.first.to_s.strip}")
      nil
    end

    def validate_slt(content, label)
      lines = content.lines
      depth = 0
      root = nil
      lines.each_with_index do |raw, index|
        line = strip_dsl_comment(raw).rstrip
        next if line.strip.empty?

        if line.strip == "}"
          depth -= 1
          expect(depth >= 0, "#{label}:#{index + 1}: unexpected closing brace")
          next
        end
        if line.match?(/\{\s*\z/)
          depth += 1
          expect(!root && depth == 1, "#{label}:#{index + 1}: unexpected block opening") unless root
          root = line[/(?:"[^"]*")/] if root.nil?
          next
        end
        expect(!line.include?("{") && !line.include?("}"), "#{label}:#{index + 1}: inline brace is not allowed")
      end
      expect(depth.zero?, "#{label}: unbalanced braces (depth #{depth})")
      header = lines.map { |l| strip_dsl_comment(l).strip }.reject(&:empty?).first.to_s
      match = header.match(/\Asemalume_theme "([a-z0-9][a-z0-9._-]*)" \{\z/)
      expect(!match.nil?, "#{label}: first statement must be semalume_theme \"<id>\" {")
      validate_dsl_roles(content, label, %r{^\s*(?:selector|fallback)\s+"([^"]+)"})
      validate_dsl_modifiers(content, label)
      if (ext = content[/^\s*extends\s+"([^"]+)"/, 1]) && @themes_dir
        expect(File.file?(File.join(@themes_dir, "themes", "#{ext}.slt")),
               "#{label}: extends base theme #{ext} not found in the themes checkout")
      end
    end

    def validate_smls(content, label)
      lines = content.lines.map { |l| strip_dsl_comment(l).strip }.reject(&:empty?)
      header = lines.first.to_s
      match = header.match(/\Asemalume_semantics "1\.0" language ([a-z][a-z0-9_]*) \{\z/)
      expect(!match.nil?, "#{label}: header must be semalume_semantics \"1.0\" language <id> {")
      expect(lines.last == "}", "#{label}: source must end with a lone closing brace")
      body = lines[1...-1] || []
      body.each_with_index do |line, index|
        expect(!line.include?("{") && line != "}",
               "#{label}: block groups are not allowed in a semantics source (line #{index + 2})")
      end
      grammar_lines = body.select { |line| line.start_with?("grammar ") }
      expect(grammar_lines.length == 1, "#{label}: exactly one grammar declaration is required")
      grammar_lines.each do |line|
        expect(line.match?(/\Agrammar "[^"]+\.parg" entry "[^"]+"\z/),
               "#{label}: grammar declaration must name a .parg source and an entry (#{line.inspect})")
      end
      body.each do |line|
        next if line.start_with?("grammar ", "embed ", "delegate ", "literate ", "default ")
        next if line.start_with?("rule ", "path ")

        failure("#{label}: unrecognized semantics statement #{line.inspect}")
      end
      binding = /\A(?:rule|path) \S+ -> scope ([A-Za-z0-9_.]+)(.*)\z/
      body.each do |line|
        match = line.match(binding)
        next unless match

        role = match[1]
        modifiers = match[2].scan(/modifier\s+([A-Za-z0-9_]+(?:,[A-Za-z0-9_]+)*)/).flatten.flat_map { |m| m.split(",") }
        check_role(role, label, "role")
        modifiers.each { |modifier| check_modifier(modifier, label) }
      end
    end

    def validate_smll(content, label)
      lines = content.lines.map { |l| strip_dsl_comment(l).strip }.reject(&:empty?)
      expect(lines.first.to_s.match?(/\Asemalume_semantic_lint "1\.0" language [a-z][a-z0-9_]* \{\z/),
             "#{label}: header must be semalume_semantic_lint \"1.0\" language <id> {")
      lines.each do |line|
        kind = line[/\Akind\s+(\S+)\z/, 1]
        check_kind(kind, label) if kind
      end
      expect(lenient_parse_ok(content, label), "#{label}: unbalanced braces")
      tool = @grammars_dir && File.join(@grammars_dir, "tools", "compile_semantic_lint.rb")
      return unless tool && File.file?(tool) && tool_available?("ruby")

      Dir.mktmpdir("semalume-docs-guides") do |dir|
        source = File.join(dir, "profile.smll")
        output = File.join(dir, "profile.smll.json")
        File.write(source, content)
        stdout, stderr, status = Open3.capture3("ruby", tool, "--source", source, "--output", output)
        unless status.success?
          detail = [stderr, stdout].map(&:to_s).reject(&:empty?).join("\n").lines.first(4).join(" | ")
          failure("#{label}: compile_semantic_lint.rb failed: #{detail}")
        end
      end
    end

    def check_kind(kind, label)
      expect(SMLL_KINDS.include?(kind), "#{label}: unknown semantic-lint kind #{kind.inspect}")
    end

    def lenient_parse_ok(content, _label)
      depth = 0
      content.lines.each do |line|
        stripped = strip_dsl_comment(line)
        depth += stripped.count("{") - stripped.count("}")
        return false if depth.negative?
      end
      depth.zero?
    end

    def validate_dsl_roles(content, label, pattern)
      return unless required_vocabulary?

      content.scan(pattern).flatten.each { |role| check_role(role, label, "role") }
    end

    def validate_dsl_modifiers(content, label)
      return unless required_vocabulary?

      content.scan(/^\s*modifiers\s+(.+)$/).flatten.each do |rest|
        rest.scan(/"([^"]+)"/).flatten.each { |modifier| check_modifier(modifier, label) }
      end
    end

    def check_role(role, label, what)
      return unless required_vocabulary?
      return if vocabulary_roles.empty?
      return if vocabulary_roles.include?(role)

      failure("#{label}: #{what} #{role.inspect} is not in the vocabulary")
    end

    def check_modifier(modifier, label)
      return unless required_vocabulary?
      return if vocabulary_modifiers.empty?
      return if vocabulary_modifiers.include?(modifier)

      failure("#{label}: modifier #{modifier.inspect} is not in the vocabulary")
    end

    def strip_dsl_comment(line)
      quote = false
      escaped = false
      line.each_char.with_index do |char, index|
        if escaped
          escaped = false
          next
        end
        if quote && char == "\\"
          escaped = true
          next
        end
        quote = !quote if char == '"'
        return line[0...index] if !quote && char == "#"
      end
      line
    end

    def validate_example(relative_path, content)
      case relative_path
      when "examples/editors/workspace-manifest.json"
        validate_workspace_manifest(content, relative_path)
      when %r{\Aexamples/editors/lsp-.*\.json\z}
        parsed = JSON.parse(content)
        validate_jsonrpc(parsed, relative_path, 1) if parsed.is_a?(Hash)
      when "examples/publishing/sourcecode.xml"
        validate_sourcecode_xml(content, relative_path)
      when "examples/publishing/semantic-overlay.xml"
        validate_overlay_xml(content, relative_path)
      when "examples/provenance/provenance.json"
        validate_provenance_example(content, relative_path)
      end
    end

    def validate_workspace_manifest(content, label)
      parsed = JSON.parse(content)
      expect(parsed["kind"] == "semalume.workspace", "#{label}: kind must be semalume.workspace")
      expect(parsed["schema_version"] == "1.0.0", "#{label}: schema_version must be 1.0.0")
      languages = parsed["languages"]
      expect(languages.is_a?(Array) && !languages.empty?, "#{label}: languages must be a non-empty array")
      Array(languages).each do |entry|
        %w[id grammar classification].each do |key|
          expect(entry[key].is_a?(String) && !entry[key].empty?, "#{label}: language entry requires #{key}")
        end
        next unless @grammars_dir && entry["id"]

        manifest_path = File.join(@grammars_dir, "languages", entry["id"], "manifest.json")
        if File.file?(manifest_path)
          manifest = JSON.parse(File.read(manifest_path))
          expect(Array(entry["filenames"]).sort == Array(manifest["filenames"]).sort,
                 "#{label}: filenames for #{entry['id']} do not match the language manifest")
          expected_extensions = Array(manifest["filenames"]).filter_map { |pattern| pattern.start_with?("*.") ? pattern.delete_prefix("*").downcase : nil }.uniq.sort
          expect(Array(entry["extensions"]).sort == expected_extensions,
                 "#{label}: extensions for #{entry['id']} do not match the language manifest")
          expect(entry["entry"] == manifest["default_entry"], "#{label}: entry for #{entry['id']} does not match the default entry")
        else
          failure("#{label}: language #{entry['id']} not found in the grammars checkout")
        end
      end
    end

    def validate_sourcecode_xml(content, label)
      document = validate_xml(content, label)
      return unless document && document.root

      root = document.root
      expect(root.name == "sourcecode", "#{label}: root element must be sourcecode")
      allowed = %w[id lang linenums]
      root.attributes.each_attribute do |attribute|
        expect(allowed.include?(attribute.expanded_name),
               "#{label}: sourcecode attribute #{attribute.expanded_name} is not allowed")
      end
      forbidden = /rouge-|sl-|<span|<table|source-highlighter-css|style\s*=|class\s*=/
      expect(!content.match?(forbidden), "#{label}: sourcecode block contains a forbidden highlighting pattern")
    end

    def validate_overlay_xml(content, label)
      document = validate_xml(content, label)
      return unless document && document.root

      root = document.root
      expect(root.name == "semantic-stream", "#{label}: root element must be semantic-stream")
      expect(root.namespace == "https://semalume.org/ns/semantic-stream/1.0",
             "#{label}: namespace must be https://semalume.org/ns/semantic-stream/1.0")
      expect(!content.match?(/style\s*=|class\s*=|rouge-|sl-|<span|<table|source-highlighter-css/),
             "#{label}: overlay contains a forbidden highlighting pattern")
      root.elements.each("token") do |token|
        allowed = %w[offset length line column role modifiers]
        token.attributes.each_attribute do |attribute|
          expect(allowed.include?(attribute.expanded_name),
                 "#{label}: token attribute #{attribute.expanded_name} is not allowed")
        end
        check_role(token.attributes["role"], label, "role")
        Array(token.attributes["modifiers"].to_s.split).each { |modifier| check_modifier(modifier, label) }
      end
    end

    def validate_provenance_example(content, label)
      parsed = JSON.parse(content)
      %w[upstream upstream_version upstream_checksum upstream_class license attribution pygments_notice].each do |key|
        expect(parsed.key?(key), "#{label}: missing provenance field #{key}")
      end
      expect(parsed["pygments_notice"].is_a?(TrueClass) || parsed["pygments_notice"].is_a?(FalseClass),
             "#{label}: pygments_notice must be a boolean")
      expect(parsed["deviations"].is_a?(Array), "#{label}: deviations must be an array")
      schema_path = @grammars_dir && File.join(@grammars_dir, "schema", "language-manifest.schema.json")
      return unless schema_path && File.file?(schema_path)

      schema = JSON.parse(File.read(schema_path))
      provenance_schema = schema.dig("properties", "provenance")
      return unless provenance_schema.is_a?(Hash)

      properties = provenance_schema["properties"] || {}
      Array(provenance_schema["required"]).each do |key|
        expect(parsed.key?(key), "#{label}: schema-required provenance field #{key} missing")
      end
      parsed.each_key do |key|
        expect(properties.key?(key), "#{label}: provenance field #{key} is not in the manifest schema")
      end
    end

    # -- Claims against receipts and evidence ------------------------------

    def check_claims
      check("guide claims") do
        check_vocabulary_claims
        check_receipt_claims if @grammars_dir
        check_theme_claims if @themes_dir
      end
    end

    def check_vocabulary_claims
      return unless required_vocabulary?
      expect(vocabulary.is_a?(Hash), "vocabulary file not found under --grammars-dir")
      return unless vocabulary.is_a?(Hash)

      roles = vocabulary_roles.length
      modifiers = vocabulary_modifiers.length
      expect(roles.positive? && modifiers.positive?, "vocabulary is empty")
      migration_index = read("guides/migration/index.adoc")
      language_guide = read("guides/getting-started/language-and-tooling-platforms.adoc")
      expect(migration_index.include?("#{roles} roles and #{modifiers} modifiers"),
             "guides/migration/index.adoc must state #{roles} roles and #{modifiers} modifiers")
      expect(language_guide.include?("#{roles} role definitions and #{modifiers} modifier names"),
             "language guide must state #{roles} role definitions and #{modifiers} modifier names")
    end

    def load_grammar_evidence(name)
      path = File.join(@grammars_dir, "receipts", name)
      unless File.file?(path)
        failure("missing grammar evidence #{path}; check out grammars/receipts or omit --grammars-dir")
        return nil
      end
      JSON.parse(File.read(path))
    rescue JSON::ParserError => e
      failure("cannot parse #{path}: #{e.message}")
      nil
    end

    def check_receipt_claims
      lsp = load_grammar_evidence("lsp-conformance.json")
      smp = load_grammar_evidence("smp-conformance.json")
      matrix = load_grammar_evidence("language-capability-matrix.json")
      return unless lsp && smp && matrix

      check_protocol_receipt("LSP", lsp, "semalume.lsp-conformance-receipt")
      check_protocol_receipt("SMP", smp, "semalume.smp-conformance-receipt")
      expect(lsp["lsp_target"] == "3.18", "LSP receipt lsp_target must be 3.18")
      expect(lsp["lsp319_gated"] == true, "LSP receipt must record lsp319_gated true")
      expect(smp["protocol"] == "smp", "SMP receipt protocol must be smp")
      expect(smp["protocol_version"] == "1.0.0", "SMP receipt protocol_version must be 1.0.0")

      sml10 = read("sources/10/document.adoc")
      lsp_phrase = protocol_phrase(lsp)
      smp_phrase = protocol_phrase(smp)
      expect(sml10.include?(lsp_phrase), "SML 10 LSP conformance suite must state: #{lsp_phrase}")
      expect(sml10.include?(smp_phrase), "SML 10 SMP conformance suite must state: #{smp_phrase}")
      expect(sml10.include?("The LSP conformance suite currently contains #{lsp['checks']} checks and the SMP suite #{smp['checks']}"),
             "SML 10 conformance clause must state #{lsp['checks']} LSP checks and #{smp['checks']} SMP checks")
      check_sml10_capability_claims(sml10)
      check_capability_matrix_claims(matrix)

      compatibility = read("guides/reference/lsp-compatibility.adoc")
      [["LSP", lsp], ["SMP", smp]].each do |name, receipt|
        expect(compatibility.include?("#{name} conformance receipt records #{receipt['checks']} checks, #{receipt['passed']} passed"),
               "lsp-compatibility guide must state the #{name} receipt totals (#{receipt['checks']}/#{receipt['passed']})")
        expect(compatibility.include?("baseline #{receipt['baseline']['checks']} checks"),
               "lsp-compatibility guide must state the #{name} baseline check count")
        expect(compatibility.include?("#{receipt['matrix']['languages']} languages with #{receipt['matrix']['checks']} checks"),
               "lsp-compatibility guide must state the #{name} matrix coverage")
      end
    end

    def protocol_phrase(receipt)
      "records #{receipt['checks']} checks, #{receipt['passed']} passed: " \
        "#{receipt['baseline']['checks']} baseline checks and #{receipt['matrix']['checks']} checks " \
        "across #{receipt['matrix']['languages']} matrix languages"
    end

    def check_protocol_receipt(name, receipt, kind)
      expect(receipt["kind"] == kind, "#{name} receipt kind must be #{kind}")
      expect(receipt["failures"] == [], "#{name} receipt must have no failures")
      expect(receipt["checks"] == receipt["passed"], "#{name} receipt checks must equal passed")
      expect(receipt["baseline"]["checks"] == receipt["baseline"]["passed"], "#{name} baseline checks must equal passed")
      expect(receipt["matrix"]["checks"] == receipt["matrix"]["passed"], "#{name} matrix checks must equal passed")
      expect(receipt["baseline"]["checks"] + receipt["matrix"]["checks"] == receipt["checks"],
             "#{name} receipt total must equal baseline plus matrix checks")
    end

    def check_sml10_capability_claims(sml10)
      expect(sml10.include?("callHierarchyProvider: true"), "SML 10 must state callHierarchyProvider true")
      expect(!sml10.include?("callHierarchyProvider: false"), "SML 10 must not claim callHierarchyProvider false")
      %w[inlineCompletionProvider refactor.rewrite.semalume workspace/textDocumentContent semanticLint semanticIndex].each do |token|
        expect(sml10.include?(token), "SML 10 must mention #{token}")
      end
      SMP_METHODS.each do |method|
        expect(sml10.include?("`#{method}`"), "SML 10 method surface must document #{method}")
      end
    end

    def check_capability_matrix_claims(matrix)
      expect(matrix["kind"] == "semalume.capability-matrix", "capability matrix kind mismatch")
      expect(matrix["schema_version"] == "1.0.0", "capability matrix schema_version must be 1.0.0")
      expect(matrix["capability_keys"] == CAPABILITY_KEYS,
             "capability matrix keys drift: #{matrix['capability_keys'].inspect}")
      expect(matrix.dig("tier_definitions")&.keys == TIER_KEYS,
             "capability matrix tier definitions drift: #{matrix.dig('tier_definitions')&.keys.inspect}")
      tier_sum = TIER_KEYS.sum { |key| matrix.dig("counts", "tiers", key).to_i }
      expect(tier_sum == matrix.dig("counts", "languages").to_i,
             "capability matrix tier counts do not sum to language count")

      compatibility = read("guides/reference/lsp-compatibility.adoc")
      language_guide = read("guides/getting-started/language-and-tooling-platforms.adoc")
      TIER_KEYS.each do |tier|
        definition = matrix.dig("tier_definitions", tier).to_s
        expect(compatibility.include?(definition),
               "lsp-compatibility guide must carry the exact #{tier} tier definition")
        expect(compatibility.include?("`#{tier}`"), "lsp-compatibility guide must name the #{tier} tier")
      end
      CAPABILITY_KEYS.each do |key|
        expect(compatibility.include?("`#{key}`"), "lsp-compatibility guide must list capability #{key}")
        expect(language_guide.include?("`#{key}`"), "language guide must list capability #{key}")
      end
      MANIFEST_CAPABILITIES.each do |key|
        expect(language_guide.include?("`#{key}`"), "language guide must list manifest capability #{key}")
      end
      sml9 = read("sources/9/document.adoc")
      sml13 = read("sources/13/document.adoc")
      MANIFEST_CAPABILITIES.each do |key|
        expect(sml9.include?("`#{key}`"), "SML 9 must list manifest capability #{key}")
      end
      CAPABILITY_KEYS.each do |key|
        expect(sml13.include?("`#{key}`"), "SML 13 must list capability-matrix key #{key}")
      end
      expect(sml9.include?("capability_tier"), "SML 9 must document capability_tier")
    end

    def check_theme_claims
      slt_files = Dir.glob(File.join(@themes_dir, "themes", "*.slt")).sort
      expect(!slt_files.empty?, "no theme sources found under #{@themes_dir}/themes")
      contents = slt_files.to_h { |path| [path, File.read(path)] }
      derived = contents.values.count { |text| text.match?(/^\s*extends\s+"/) }
      total = slt_files.length
      base = total - derived
      upstream = Hash.new(0)
      contents.each_value do |text|
        match = text.match(/^\s*upstream\s+"([^"]+)"/)
        upstream[match[1]] += 1 if match
      end

      summary_path = File.join(@themes_dir, "dist", "validation", "summary.json")
      if File.file?(summary_path)
        summary = JSON.parse(File.read(summary_path))
        expect(summary["kind"] == "semalume.theme-validation", "theme validation summary kind mismatch")
        expect(summary["contrast_standard"] == "WCAG 2.1 AA", "theme validation standard must be WCAG 2.1 AA")
        expect(summary["contrast_gate"] == 4.5, "theme validation contrast gate must be 4.5")
        expect(summary.dig("summary", "themes") == total,
               "theme validation summary themes #{summary.dig('summary', 'themes')} != actual #{total}")
        expect(summary.dig("summary", "validation_passed") == true, "theme validation must pass")
        expect(summary.dig("summary", "contrast_gate_passed") == true, "theme contrast gate must pass")
      else
        failure("missing theme evidence #{summary_path}; check out themes/dist/validation or omit --themes-dir")
      end

      themes_guide = read("guides/getting-started/themes-and-accessibility.adoc")
      expect(themes_guide.include?("#{total} theme sources"), "themes guide must state #{total} theme sources")
      expect(themes_guide.include?("#{base} base themes"), "themes guide must state #{base} base themes")
      expect(themes_guide.include?("#{upstream['rouge']} extracted from Rouge 5.1.0"),
             "themes guide must state #{upstream['rouge']} themes extracted from Rouge 5.1.0")
      expect(themes_guide.include?("#{upstream['pygments']} extracted from Pygments 2.20.0"),
             "themes guide must state #{upstream['pygments']} themes extracted from Pygments 2.20.0")
      if upstream["asciichem"].positive?
        expect(themes_guide.include?("#{upstream['asciichem']} extracted from the asciichem brand palette"),
               "themes guide must state #{upstream['asciichem']} themes extracted from the asciichem brand palette")
      end
      if upstream["semalume"].positive?
        expect(themes_guide.include?("#{upstream['semalume']} authored Semalume accessible themes"),
               "themes guide must state #{upstream['semalume']} authored Semalume accessible themes")
      end
      expect(themes_guide.include?("#{derived} derived themes"), "themes guide must state #{derived} derived themes")
      expect(themes_guide.include?("WCAG 2.1 AA"), "themes guide must state WCAG 2.1 AA")
      expect(themes_guide.include?("4.5"), "themes guide must state the 4.5 contrast gate")
      standards_guide = read("guides/reference/standards-alignment.adoc")
      expect(standards_guide.include?("WCAG 2.1 AA"), "standards alignment guide must state WCAG 2.1 AA")
    end

    def report
      if @verbose && !@notes.empty?
        @notes.each { |line| puts line }
      end
      if @failures.empty?
        puts "docs guides check passed (#{guide_rels.length} guides, #{@checked_snippets} snippets, " \
             "#{@checked_examples} examples, #{@checked_links} links)"
        0
      else
        warn "docs guides check failed with #{@failures.length} issue(s):"
        @failures.each { |line| warn "  - #{line}" }
        1
      end
    end
  end
end

exit(DocsGuides.main(ARGV)) if $PROGRAM_NAME == __FILE__
