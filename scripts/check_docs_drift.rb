#!/usr/bin/env ruby
# frozen_string_literal: true

# Lightweight documentation drift checker for the Semalume specifications.
#
# It validates the SML 1-14 series index, cross references, canonical
# terminology, documented counts, and referenced tool paths. When checked-out
# sibling registries are supplied (or found next to this repository), it also
# compares the documented vocabulary and theme counts against their actual
# sources, failing closed on drift.
#
# Usage:
#   ruby scripts/check_docs_drift.rb
#   ruby scripts/check_docs_drift.rb --themes-dir ../themes --grammars-dir ../grammars

require "json"
require "optparse"

module DocsDrift
  SERIES = (1..14).freeze
  WORD_NUMBERS = {
    "one" => 1, "two" => 2, "three" => 3, "four" => 4, "five" => 5,
    "six" => 6, "seven" => 7, "eight" => 8, "nine" => 9, "ten" => 10,
    "eleven" => 11, "twelve" => 12, "thirteen" => 13, "fourteen" => 14,
    "fifteen" => 15, "sixteen" => 16, "seventeen" => 17, "eighteen" => 18,
    "nineteen" => 19, "twenty" => 20
  }.freeze

  module_function

  def main(argv)
    options = { root: File.expand_path("..", __dir__) }
    OptionParser.new do |parser|
      parser.banner = "usage: check_docs_drift.rb [options]"
      parser.on("--root DIR", "Repository root (default: parent of scripts/)") { |value| options[:root] = File.expand_path(value) }
      parser.on("--themes-dir DIR", "Sibling themes repository root") { |value| options[:themes_dir] = File.expand_path(value) }
      parser.on("--grammars-dir DIR", "Sibling grammars repository root") { |value| options[:grammars_dir] = File.expand_path(value) }
      parser.on("--semalume-rs-dir DIR", "Sibling semalume-rs repository root") { |value| options[:semalume_rs_dir] = File.expand_path(value) }
      parser.on("-v", "--verbose", "Print informational notes") { options[:verbose] = true }
      parser.on("-h", "--help", "Show this help") do
        puts parser
        return 0
      end
    end.parse!(argv)

    root = options[:root]
    default_themes = File.expand_path("../themes", root)
    default_grammars = File.expand_path("../grammars", root)
    default_rs = File.expand_path("../semalume-rs", root)
    options[:themes_dir] ||= default_themes if File.directory?(File.join(default_themes, "themes"))
    options[:grammars_dir] ||= default_grammars if File.directory?(File.join(default_grammars, "vocabulary"))
    options[:semalume_rs_dir] ||= default_rs if File.directory?(File.join(default_rs, "src"))

    checker = Checker.new(options)
    checker.run
  end

  # Runs every drift check and returns the process exit status.
  class Checker
    attr_reader :failures, :notes

    def initialize(options)
      @root = options[:root]
      @themes_dir = options[:themes_dir]
      @grammars_dir = options[:grammars_dir]
      @semalume_rs_dir = options[:semalume_rs_dir]
      @verbose = options[:verbose]
      @failures = []
      @notes = []
      @sources = {}
    end

    def run
      check_series_layout
      check_readme_index
      check_cross_references
      check_terminology
      check_canonical_destination
      check_package_names
      check_invariants_and_validator
      check_semantic_lint
      check_theme_counts
      check_vocabulary_counts
      check_delegate_literate
      check_tool_references

      puts notes if @verbose && !@notes.empty?
      if @failures.empty?
        puts "docs drift check passed (#{SERIES.size} documents" \
             "#{@themes_dir ? ", themes: #{@themes_dir}" : ""}" \
             "#{@grammars_dir ? ", grammars: #{@grammars_dir}" : ""})"
        0
      else
        warn "docs drift check failed with #{@failures.length} issue(s):"
        @failures.each { |failure| warn "  - #{failure}" }
        1
      end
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

    def read(relative)
      new_read(File.join(@root, relative))
    end

    def new_read(path)
      File.read(path)
    end

    def source(number)
      @sources[number] ||= new_read(File.join(@root, "sources", number.to_s, "document.adoc"))
    end

    def readme
      @readme ||= new_read(File.join(@root, "README.adoc"))
    end

    def all_adoc_files
      @all_adoc_files ||= [
        File.join(@root, "README.adoc"),
        *Dir.glob(File.join(@root, "sources", "*", "document.adoc")),
        *Dir.glob(File.join(@root, "guides", "**", "*.adoc")),
        *Dir.glob(File.join(@root, "drafts", "**", "*.adoc"))
      ].sort
    end

    def all_doc_text
      @all_doc_text ||= all_adoc_files.map { |path| new_read(path) }.join("\n")
    end

    def normalize_title(text)
      text.to_s.delete("`").gsub(/\s+/, " ").strip
    end

    def parse_number(token)
      token = token.to_s.downcase
      return token.to_i if token.match?(/\A\d+\z/)

      WORD_NUMBERS[token]
    end

    def check_series_layout
      check("series layout") do
        SERIES.each do |number|
          relative = "sources/#{number}/document.adoc"
          path = File.join(@root, relative)
          expect(File.file?(path), "missing #{relative}")
          next unless File.file?(path)

          text = new_read(path)
          expect(text.start_with?("= SML #{number}:"), "#{relative} title must start with '= SML #{number}:'")
          expect(text.match?(/^:docnumber: #{number}\s*$/), "#{relative} :docnumber: must be #{number}")
          expect(text.match?(/^:edition: 1\s*$/), "#{relative} :edition: must be 1")
          expect(text.match?(/^:title: \S/), "#{relative} is missing a non-empty :title:")
        end

        metanorma = read("metanorma.yml")
        listed = metanorma.scan(%r{-\s+sources/(\d+)/document\.adoc}).flatten.map(&:to_i)
        expect(listed == SERIES.to_a, "metanorma.yml must list sources/1..14/document.adoc in order (got #{listed.inspect})")
      end
    end

    def check_readme_index
      check("README series index") do
        entries = {}
        readme.scan(/^SML (\d+):: (.+)$/) { |number, title| entries[number.to_i] = title.strip }
        expect(entries.keys.sort == SERIES.to_a, "README Documents list must contain SML 1..14 (found #{entries.keys.sort.inspect})")
        SERIES.each do |number|
          expected = source(number)[/^:title: (.+)$/, 1].to_s
          actual = entries[number]
          expect(normalize_title(actual) == normalize_title(expected),
                 "README SML #{number} title differs from sources/#{number}/document.adoc :title: (#{actual.inspect} != #{expected.inspect})")
        end
      end
    end

    def check_cross_references
      check("cross references") do
        all_adoc_files.each do |path|
          text = new_read(path)
          text.scan(/SML (\d+)/).flatten.each do |number|
            expect(SERIES.include?(number.to_i), "#{rel(path)} references SML #{number}, outside the SML 1..14 series")
          end
          expect(!text.match?(/(?<![A-Za-z])SL\s+\d/),
                 "#{rel(path)} contains an obsolete 'SL N' reference; the series is SML 1..14")
        end
      end
    end

    def check_terminology
      check("terminology") do
        all_adoc_files.each do |path|
          text = new_read(path)
          expect(!text.include?("syntax-highlighting platform"),
                 "#{rel(path)} uses 'syntax-highlighting'; use 'syntax highlighting'")
          expect(!text.include?("theme/appearance"),
                 "#{rel(path)} uses 'theme/appearance'; use 'theme and appearance'")
        end
        expect(!all_doc_text.include?("SMLS bindings"),
               "documentation uses the non-canonical term 'SMLS bindings'; use semantics (classification) bindings")
        expect(readme.include?("Terminology follows SML 1"), "README must state that terminology follows SML 1")
      end
    end

    def check_canonical_destination
      check("canonical destination") do
        expect(readme.include?("https://semalume.github.io/docs/"),
               "README must name the canonical rendered site https://semalume.github.io/docs/")
        expect(readme.include?("single canonical source"),
               "README must declare this repository the single canonical source")
        expect(readme.include?("docs-version.json"),
               "README must describe the docs-version.json commit/version stamp")
        expect(File.file?(File.join(@root, "scripts", "stamp_docs_version.rb")),
               "scripts/stamp_docs_version.rb must exist to produce the commit stamp")
      end
    end

    def check_package_names
      check("package names") do
        commands = {
          "gem install semalume" => "RubyGems",
          "pip install semalume" => "PyPI",
          "npm install semalume" => "npm",
          "cargo add semalume" => "crates.io"
        }
        commands.each do |command, registry|
          expect(readme.include?(command), "README must document `#{command}` (#{registry} package name semalume)")
          expect(source(14).include?(command), "SML 14 must document `#{command}` (#{registry} package name semalume)")
        end
        expect(source(14).include?("runtime_compat"), "SML 14 must reference the runtime_compat compatibility range")
        expect(source(14).include?("vocabulary_version"), "SML 14 must reference vocabulary_version compatibility")
        expect(source(14).include?("schema_version"), "SML 14 must reference schema_version compatibility")
      end
    end

    def check_invariants_and_validator
      check("SML 13 invariants and validator") do
        text = source(13)
        section = text[/^=== Byte-covering invariants\n(.*?)(?=\n=== |\n== )/m, 1].to_s
        items = section.scan(/^\.\s/m).length
        expect(items == 7, "SML 13 byte-covering invariants must list 7 items (found #{items})")
        expect(text.include?("seven invariants"), "SML 13 must account for all seven byte-covering invariants")
        expect(!text.include?("invariants 1 through 6"), "SML 13 still claims only invariants 1 through 6")
        expect(!all_doc_text.include?("validate_language.rb"),
               "documentation references nonexistent validate_language.rb; the validator is semalume validate")
        expect(text.include?("semalume validate"), "SML 13 must reference the semalume validate CLI")
        %w[--language-dir --build-dir --languages-dir].each do |option|
          expect(text.include?(option), "SML 13 must document the semalume validate option #{option}")
        end
        expect(!text.include?("--schema-dir"), "SML 13 must not document nonexistent --schema-dir option")
      end
    end

    def check_semantic_lint
      check("semantic_lint manifest member") do
        text = source(9)
        expect(text.include?("semantic_lint"), "SML 9 must describe the optional artifacts.semantic_lint member")
        expect(text.include?("semalume.semantic-lint"), "SML 9 must document the semalume.semantic-lint package kind")
        expect(text.include?(".smll"), "SML 9 must document the .smll source extension")
        expect(!text.include?("exactly two required members"),
               "SML 9 must not claim artifacts has only two members (semantic_lint is optional)")

        next unless @grammars_dir

        schema_path = File.join(@grammars_dir, "schema", "language-manifest.schema.json")
        expect(File.file?(schema_path), "missing #{schema_path}")
        next unless File.file?(schema_path)

        schema = JSON.parse(new_read(schema_path))
        artifacts = schema.dig("properties", "artifacts")
        expect(artifacts.is_a?(Hash), "language-manifest schema must define properties.artifacts")
        next unless artifacts.is_a?(Hash)

        expect(artifacts["required"] == %w[grammar semantics],
               "language-manifest schema artifacts.required must stay grammar+semantics (got #{artifacts['required'].inspect})")
        expect(artifacts.fetch("properties", {}).key?("semantic_lint"),
               "language-manifest schema must retain the optional artifacts.semantic_lint property")
        expect(artifacts.dig("properties", "semantic_lint").is_a?(Hash),
               "language-manifest schema artifacts.semantic_lint must be a sourceRef")

        manifests = Dir.glob(File.join(@grammars_dir, "languages", "*", "manifest.json"))
        next if manifests.empty?

        with_lint = manifests.count do |path|
          JSON.parse(new_read(path)).dig("artifacts", "semantic_lint").is_a?(Hash)
        end
        note("grammars: #{with_lint} of #{manifests.length} manifests declare artifacts.semantic_lint")
        expect(with_lint.positive?, "grammars has no manifest with artifacts.semantic_lint; the documented member is stale")
      end
    end

    def check_theme_counts
      check("theme counts") do
        text = source(3)
        total = text[/The registry has (\d+) theme sources/, 1]&.to_i
        base = text[/(\d+) base themes/, 1]&.to_i
        rouge = text[/(\d+) extracted from Rouge 5\.1\.0/, 1]&.to_i
        pygments = text[/(\d+) extracted from Pygments 2\.20\.0/, 1]&.to_i
        asciichem = text[/(\d+) extracted from the asciichem/, 1]&.to_i
        accessible = text[/(\d+) authored Semalume accessible themes/, 1]&.to_i
        derived = parse_number(text[/and (\w+) derived themes/, 1])
        classes = text[/(\d+) theme classes/, 1]&.to_i

        expect(total, "SML 3 must state the total theme source count")
        expect(base, "SML 3 must state the base theme count")
        expect(rouge, "SML 3 must state the Rouge base theme count")
        expect(pygments, "SML 3 must state the Pygments base theme count")
        expect(derived, "SML 3 must state the derived theme count")
        expect(classes == 13, "SML 3 must state the 13 Rouge theme classes (got #{classes.inspect})")

        if base && rouge && pygments
          other = asciichem.to_i + accessible.to_i
          expect(base == rouge + pygments + 1 + other,
                 "SML 3 base theme arithmetic drift: #{base} != #{rouge} + #{pygments} + 1 metanorma + #{asciichem.to_i} asciichem + #{accessible.to_i} accessible")
        end
        if total && base && derived
          expect(total == base + derived,
                 "SML 3 theme total arithmetic drift: #{total} != #{base} base + #{derived} derived")
        end

        s13 = source(13)
        match = s13.match(/(\d+) of the (\d+) base themes/)
        if match
          expect(rouge == match[1].to_i && base == match[2].to_i,
                 "SML 13 Rouge theme counts (#{match[1]}/#{match[2]}) disagree with SML 3 (#{rouge}/#{base})")
        else
          failure("SML 13 must state how many of the base themes are Rouge-derived")
        end

        next unless @themes_dir

        themes_glob = File.join(@themes_dir, "themes", "*.slt")
        slt_files = Dir.glob(themes_glob).sort
        expect(!slt_files.empty?, "no .slt theme sources found under #{@themes_dir}")

        contents = slt_files.to_h { |path| [path, new_read(path)] }
        derived_ids = slt_files.filter_map do |path|
          next unless contents[path].match?(/^\s*extends\s+"/)

          id = contents[path][/^semalume_theme\s+"([^"]+)"/, 1]
          expect(id, "missing semalume_theme id in #{rel(path)}")
          id
        end.sort
        base_ids = slt_files.filter_map do |path|
          next if contents[path].match?(/^\s*extends\s+"/)

          contents[path][/^semalume_theme\s+"([^"]+)"/, 1]
        end
        upstream_counts = Hash.new(0)
        slt_files.each do |path|
          match = contents[path].match(/^\s*upstream\s+"([^"]+)"/)
          upstream_counts[match[1]] += 1 if match
        end

        actual = {
          total: slt_files.length,
          base: base_ids.length,
          derived: derived_ids.length,
          rouge: upstream_counts["rouge"],
          pygments: upstream_counts["pygments"],
          metanorma: upstream_counts["metanorma"],
          asciichem: upstream_counts["asciichem"],
          accessible: upstream_counts["semalume"]
        }
        note("themes: #{actual.inspect}; derived=#{derived_ids.inspect}; base=#{base_ids.length}")

        expect(total == actual[:total], "SML 3 total theme count #{total} != actual #{actual[:total]}")
        expect(base == actual[:base], "SML 3 base theme count #{base} != actual #{actual[:base]}")
        expect(rouge == actual[:rouge], "SML 3 Rouge theme count #{rouge} != actual #{actual[:rouge]}")
        expect(pygments == actual[:pygments], "SML 3 Pygments theme count #{pygments} != actual #{actual[:pygments]}")
        expect(derived == actual[:derived], "SML 3 derived theme count #{derived} != actual #{actual[:derived]}")
        expect(actual[:metanorma] == 1, "expected 1 metanorma base theme, found #{actual[:metanorma]}")
        if actual[:asciichem].positive?
          expect(asciichem == actual[:asciichem],
                 "SML 3 asciichem theme count #{asciichem.inspect} != actual #{actual[:asciichem]}")
          expect(text.include?("asciichem"), "SML 3 must mention the asciichem base themes")
        else
          expect(asciichem.nil?, "SML 3 documents asciichem themes that do not exist")
        end
        if actual[:accessible].positive?
          expect(accessible == actual[:accessible],
                 "SML 3 accessible theme count #{accessible.inspect} != actual #{actual[:accessible]}")
          expect(text.include?("accessible"), "SML 3 must mention the accessible base themes")
        else
          expect(accessible.nil?, "SML 3 documents accessible themes that do not exist")
        end

        expected_derived = %w[bold-flavor example-flavor ogc]
        expect(derived_ids == expected_derived,
               "SML 3 derived theme list drift: actual #{derived_ids.inspect}, documented #{expected_derived.inspect}")
        expected_derived.each do |id|
          expect(text.include?(id), "SML 3 must mention derived theme #{id}")
        end
        expect(text.include?("`metanorma`"), "SML 3 must mention the metanorma base theme")
      end
    end

    def check_vocabulary_counts
      check("vocabulary counts") do
        text = source(5)
        expect(text.include?("90 role definitions"), "SML 5 must state 90 role definitions")
        expect(text.include?("11 root roles"), "SML 5 must state 11 root roles")
        expect(text.include?("11 modifier names"), "SML 5 must state 11 modifier names")
        expect(text.include?("14 roles carry a non-null mapping"), "SML 5 must state 14 LSP-mapped roles")
        expect(source(3).include?("90 vocabulary roles"), "SML 3 must state the 90 vocabulary roles")

        next unless @grammars_dir

        vocab_path = File.join(@grammars_dir, "vocabulary", "semalume-vocabulary.json")
        expect(File.file?(vocab_path), "missing #{vocab_path}")
        next unless File.file?(vocab_path)

        vocab = JSON.parse(new_read(vocab_path))
        roles = Array(vocab["roles"])
        modifiers = Array(vocab["modifiers"])
        roots = roles.count { |role| role["parent"].nil? }
        lsp = roles.count { |role| role["lsp_type"] }
        expect(roles.length == 90, "documented 90 vocabulary roles != actual #{roles.length}")
        expect(modifiers.length == 11, "documented 11 vocabulary modifiers != actual #{modifiers.length}")
        expect(roots == 11, "documented 11 root roles != actual #{roots}")
        expect(lsp == 14, "documented 14 LSP-mapped roles != actual #{lsp}")

        segments = roles.group_by { |role| role["name"].to_s.split(".").length }.transform_values(&:length)
        expect(segments[1] == 14, "documented 14 one-segment roles != actual #{segments[1]}")
        expect(segments[2] == 49, "documented 49 two-segment roles != actual #{segments[2]}")
        expect(segments[3] == 21, "documented 21 three-segment roles != actual #{segments[3]}")
        expect(segments[4] == 6, "documented 6 four-segment roles != actual #{segments[4]}")
        expect(vocab["version"] == "1.0.0", "documented vocabulary version 1.0.0 != actual #{vocab['version'].inspect}")
        note("grammars: vocabulary #{vocab['version']}, roles=#{roles.length}, modifiers=#{modifiers.length}, roots=#{roots}, lsp=#{lsp}")
      end
    end

    def check_delegate_literate
      check("delegate/literate documentation") do
        { 2 => "SML 2", 9 => "SML 9", 11 => "SML 11" }.each do |number, label|
          text = source(number)
          %w[delegate literate].each do |term|
            expect(text.include?(term), "#{label} must document `#{term}` composition")
          end
        end

        expect(source(2).include?("delegate root") && source(2).include?("literate base"),
               "SML 2 must give the `delegate root ...` and `literate base ...` statement forms")
        expect(source(2).include?("Delegate object") && source(2).include?("optional `delegate` member"),
               "SML 2 must document the compiled `delegate` object")
        expect(source(11).include?("delegating") && source(11).include?("literate"),
               "SML 11 must document delegating and literate composition semantics")

        next unless @grammars_dir

        smls_files = Dir.glob(File.join(@grammars_dir, "languages", "*", "*.smls"))
        next if smls_files.empty?

        counts = Hash.new(0)
        smls_files.each do |path|
          text = new_read(path)
          counts[:delegate] += 1 if text.match?(/^\s*delegate\b/)
          counts[:literate] += 1 if text.match?(/^\s*literate\b/)
          counts[:embed] += 1 if text.match?(/^\s*embed\b/)
        end
        note("grammars: #{smls_files.length} semantics sources; delegate=#{counts[:delegate]}, literate=#{counts[:literate]}, embed=#{counts[:embed]}")
        expect(counts[:delegate].positive?, "grammars has no `delegate` sources; documented delegate syntax may be stale")
        expect(counts[:literate].positive?, "grammars has no `literate` sources; documented literate syntax may be stale")
      end
    end

    def check_tool_references
      check("tool references") do
        text = all_doc_text
        stale_text = text.gsub(%r{https://github\.com/semalume/grammars/[^\s\[\]]*}, "")
        expect(!stale_text.include?("semalume/grammars/"),
               "documentation references stale path semalume/grammars/; the grammar registry paths are grammars/...")

        tools = text.scan(%r{(?:grammars|themes)/tools/[A-Za-z0-9_]+\.rb}).uniq.sort
        tools.each do |reference|
          name = reference.split("/", 2).first
          dir = name == "grammars" ? @grammars_dir : @themes_dir
          next unless dir

          path = File.join(dir, reference.split("/", 2).last)
          expect(File.file?(path), "referenced tool missing: #{reference} (not found at #{path})")
        end

        rs_tests = text.scan(%r{semalume-rs/tests/[A-Za-z0-9_]+\.rs}).uniq.sort
        next unless @semalume_rs_dir

        rs_tests.each do |reference|
          path = File.join(@semalume_rs_dir, reference.delete_prefix("semalume-rs/"))
          expect(File.file?(path), "referenced semalume-rs test missing: #{reference} (not found at #{path})")
        end
      end
    end
  end
end

exit(DocsDrift.main(ARGV)) if $PROGRAM_NAME == __FILE__
