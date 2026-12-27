# frozen_string_literal: true

require "optparse"
require "etc"
require_relative "../doctor"
require_relative "reporters/text"
require_relative "reporters/json"
require_relative "reporters/sarif"
require_relative "reporters/github"

module GraphQL
  module Doctor
    class CLI
      REPORTERS = {
        "text" => Reporters::Text,
        "json" => Reporters::Json,
        "sarif" => Reporters::Sarif,
        "github" => Reporters::Github
      }.freeze
      HELP = <<~TEXT
        Usage: graphql-doctor COMMAND [options] [paths]

        Commands:
          check [paths]       Check resolver contracts (default)
          dump-schema        Dump runtime schema as JSON
          coverage           Show source/runtime mapping coverage
          explain CODE       Explain a diagnostic
          version            Print the version
      TEXT

      def self.start(argv = ARGV, out: $stdout, err: $stderr)
        new(argv, out: out, err: err).run
      end

      def initialize(argv, out:, err:)
        @argv = argv.dup
        @out = out
        @err = err
      end

      def run
        if %w[help --help -h].include?(@argv.first)
          @out.puts(HELP)
          return 0
        end

        @argv[0] = {"--version" => "version", "-v" => "version"}.fetch(@argv.first, @argv.first)
        command = @argv.first&.start_with?("-") ? "check" : (@argv.shift || "check")
        case command
        when "version"
          @out.puts(VERSION)
          0
        when "help", "--help", "-h"
          @out.puts(HELP)
          0
        when "check" then check
        when "dump-schema"
          dump_schema
          0
        when "coverage"
          coverage
          0
        when "explain" then explain
        else
          @err.puts("Command #{command.inspect} is not implemented yet")
          2
        end
      rescue Error, OptionParser::ParseError, SystemCallError => e
        @err.puts(e.message)
        2
      end

      private

      def check
        values = options
        return 0 unless values

        config = Config.load(values[:config], required: values[:config_given])
        config = config.with_only(values[:only]) if values[:only]
        result = Runner.new(
          config: config,
          cache: values[:cache],
          jobs: values[:jobs],
          boot: values[:boot],
          schema_dump: values[:schema_dump]
        ).check(@argv)
        diagnostics = select_diagnostics(result.diagnostics, values[:only])
        sort_diagnostics(diagnostics)
        reporter(values[:format], output_io(values[:out]), values[:color]).report(diagnostics)
        unless values[:boot] || values[:schema_dump]
          @err.puts("Checked only that the files can be read: --no-boot needs --schema-dump to compare fields with methods")
        end
        return 2 if result.runtime_error

        threshold = SEVERITY_RANK.fetch(values[:fail_level]) { raise Error, "Invalid fail level" }
        diagnostics.any? { |diagnostic| SEVERITY_RANK.fetch(diagnostic.severity) >= threshold } ? 1 : 0
      ensure
        @output_file&.close
        @output_file = nil
      end

      def options
        values = {
          config: ".graphql-doctor.yml", config_given: false, out: nil, schema_dump: nil, boot: true,
          cache: true, jobs: Etc.nprocessors, format: "text", only: nil,
          fail_level: "error", color: nil
        }
        parser = OptionParser.new
        configure_options(parser, values)
        catch(:help) { parser.parse!(@argv) } || (return nil)
        validate_options(values)
        values
      end

      def configure_options(parser, values)
        parser.banner = HELP.lines.first.chomp
        parser.on("--config PATH") do |value|
          values[:config] = value
          values[:config_given] = true
        end
        parser.on("--out PATH") { |value| values[:out] = value }
        parser.on("--schema-dump PATH") { |value| values[:schema_dump] = value }
        parser.on("--no-boot") { values[:boot] = false }
        parser.on("--[no-]cache") { |value| values[:cache] = value }
        parser.on("--jobs N", Integer) { |value| values[:jobs] = value }
        parser.on("--format FORMAT") { |value| values[:format] = value }
        parser.on("--only CODES") { |value| values[:only] = value.split(",") }
        parser.on("--fail-level LEVEL") { |value| values[:fail_level] = value }
        parser.on("--[no-]color") { |value| values[:color] = value }
        parser.on("--help") do
          @out.puts(parser)
          throw :help
        end
      end

      def validate_options(values)
        raise Error, "Unknown output format: #{values[:format]}" unless REPORTERS.key?(values[:format])
        raise Error, "Invalid fail level: #{values[:fail_level]}" unless SEVERITY_RANK.key?(values[:fail_level])
        raise Error, "Jobs must be greater than zero" unless values[:jobs].positive?

        unknown = Array(values[:only]) - Config::CHECK_CODES
        raise Error, "Unknown diagnostic code(s): #{unknown.join(', ')}" unless unknown.empty?
      end

      def select_diagnostics(diagnostics, only)
        return diagnostics unless only

        selected = only + Config::FIXED_ERROR_CODES
        diagnostics.select { |diagnostic| selected.include?(diagnostic.code) }
      end

      def sort_diagnostics(diagnostics)
        diagnostics.sort_by! do |diagnostic|
          [diagnostic.location.path, diagnostic.location.start_line, diagnostic.location.start_column, diagnostic.code]
        end
      end

      def dump_schema
        values = options
        return 0 unless values

        config = Config.load(values[:config], required: values[:config_given])
        source = Source::Loader.new(config: config, cache: values[:cache]).load([], jobs: values[:jobs])
        schema = Runtime::SchemaLoader.load(config)
        runtime = Runtime::Reflector.new(
          schema, source_index: source, abstract_classes: config["abstract_classes"]
        ).call
        write_output(values[:out]) { |io| Runtime::Dump.write(runtime, io) }
      end

      def explain
        code = @argv.shift.to_s.upcase
        raise Error, "A diagnostic code is required" unless code.match?(/\AGQLD\d+\z/)

        path = File.expand_path("../../../docs/diagnostics/#{code}.md", __dir__)
        raise Error, "Unknown diagnostic code: #{code}" unless File.file?(path)

        @out.write(File.read(path))
        0
      end

      def coverage
        values = options
        return 0 unless values

        config = Config.load(values[:config], required: values[:config_given])
        source = Source::Loader.new(config: config, cache: values[:cache]).load(@argv, jobs: values[:jobs])
        runtime = runtime_ir(values, config, source)
        correlation = Correlation::Correlator.new(source, runtime)
        write_output(values[:out]) do |io|
          total = correlation.matched.length + correlation.runtime_only.length
          io.puts format("Mapped fields: %<matched>d/%<total>d (%<ratio>.1f%%)",
                         matched: correlation.matched.length, total: total, ratio: correlation.mapped_field_ratio * 100)
          correlation.runtime_only.each do |field|
            io.puts "Unmapped runtime field: #{field.runtime['owner']}.#{field.runtime['graphql_name']}"
          end
          source.dynamics.each do |definition|
            io.puts "Dynamic definition: #{definition.location.path}:#{definition.location.start_line}"
          end
        end
      end

      def runtime_ir(values, config, source)
        return Runtime::Dump.read(values[:schema_dump]) if values[:schema_dump]
        raise Error, "--no-boot requires --schema-dump" unless values[:boot]

        schema = Runtime::SchemaLoader.load(config)
        Runtime::Reflector.new(schema, source_index: source, abstract_classes: config["abstract_classes"]).call
      end

      def write_output(path, &)
        return yield(@out) unless path

        File.open(path, "w", &)
      end

      def output_io(path)
        return @out unless path

        @output_file = File.open(path, "w")
      end

      def reporter(format, io, color)
        REPORTERS.fetch(format).new(io: io, color: color.nil? ? io.tty? : color)
      end
    end
  end
end
