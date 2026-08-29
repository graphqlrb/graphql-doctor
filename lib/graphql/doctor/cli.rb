# frozen_string_literal: true

require "optparse"
require "etc"
require_relative "../doctor"
require_relative "reporters/text"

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
        when "dump-schema" then dump_schema
        when "coverage" then coverage
        else
          @err.puts("Command #{command.inspect} is not implemented yet")
          return 2
        end
        0
      rescue Error, OptionParser::ParseError => e
        @err.puts(e.message)
        2
      end

      private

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
    end
  end
end
