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

        command = @argv.first&.start_with?("-") ? "check" : (@argv.shift || "check")
        case command
        when "version", "--version", "-v" then @out.puts(VERSION)
        when "help", "--help", "-h" then @out.puts(HELP)
        when "check" then check
        when "dump-schema" then dump_schema
        when "coverage" then coverage
        when "explain" then explain
        else
          @err.puts("Command #{command.inspect} is not implemented yet")
          return 2
        end
        0
      rescue Error, OptionParser::ParseError, SystemCallError => e
        @err.puts(e.message)
        2
      end

      private

      def check
        values = options
        return 0 unless values

        config = Config.load(values[:config])
        result = Runner.new(
          config: config,
          cache: values[:cache],
          jobs: values[:jobs],
          boot: values[:boot],
          schema_dump: values[:schema_dump]
        ).check(@argv)
        diagnostics = result.diagnostics
        diagnostics = diagnostics.select { |diagnostic| values[:only].include?(diagnostic.code) } if values[:only]
        diagnostics.sort_by! do |diagnostic|
          [diagnostic.location.path, diagnostic.location.start_line, diagnostic.location.start_column, diagnostic.code]
        end
        reporter(values[:format], output_io(values[:out]), values[:color]).report(diagnostics)
        @err.puts("Runtime checks skipped: --no-boot") unless values[:boot] || values[:schema_dump]
        return 2 if result.runtime_error

        threshold = SEVERITY_RANK.fetch(values[:fail_level]) { raise Error, "Invalid fail level" }
        diagnostics.any? { |diagnostic| SEVERITY_RANK.fetch(diagnostic.severity) >= threshold } ? 1 : 0
      ensure
        @output_file&.close
        @output_file = nil
      end

      def options
        values = {
          config: ".graphql-doctor.yml", out: nil, schema_dump: nil, boot: true,
          cache: true, jobs: Etc.nprocessors, format: "text", only: nil,
          fail_level: "error", color: true
        }
        parser = OptionParser.new do |opts|
          opts.banner = HELP.lines.first.chomp
          opts.on("--config PATH") { |value| values[:config] = value }
          opts.on("--out PATH") { |value| values[:out] = value }
          opts.on("--schema-dump PATH") { |value| values[:schema_dump] = value }
          opts.on("--no-boot") { values[:boot] = false }
          opts.on("--[no-]cache") { |value| values[:cache] = value }
          opts.on("--jobs N", Integer) { |value| values[:jobs] = value }
          opts.on("--format FORMAT") { |value| values[:format] = value }
          opts.on("--only CODES") { |value| values[:only] = value.split(",") }
          opts.on("--fail-level LEVEL") { |value| values[:fail_level] = value }
          opts.on("--[no-]color") { |value| values[:color] = value }
          opts.on("--help") do
            @out.puts(opts)
            throw :help
          end
        end
        catch(:help) { parser.parse!(@argv) } || (return nil)
        unknown = Array(values[:only]) - Config::CHECK_CODES
        raise Error, "Unknown diagnostic code(s): #{unknown.join(', ')}" unless unknown.empty?

        values
      end

      def dump_schema
        values = options
        return 0 unless values

        config = Config.load(values[:config])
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

        config = Config.load(values[:config])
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
        type = {
          "text" => Reporters::Text,
          "json" => Reporters::Json,
          "sarif" => Reporters::Sarif,
          "github" => Reporters::Github
        }.fetch(format) { raise Error, "Unknown output format: #{format}" }
        type.new(io: io, color: color)
      end
    end
  end
end
