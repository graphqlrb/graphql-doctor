# frozen_string_literal: true

module GraphQL
  module Doctor
    class Runner
      Result = Struct.new(:diagnostics, :runtime_error, keyword_init: true)

      def initialize(config:, root: Dir.pwd, cache: true, jobs: 1, boot: true, schema_dump: nil)
        @config = config
        @root = root
        @cache = cache
        @jobs = jobs
        @boot = boot
        @schema_dump = schema_dump
      end

      def check(paths = [])
        source = Source::Loader.new(root: @root, config: @config, cache: @cache).load(paths, jobs: @jobs)
        runtime = load_runtime(source)
        return Result.new(diagnostics: source.diagnostics, runtime_error: false) unless runtime

        correlation = Correlation::Correlator.new(source, runtime)
        diagnostics = Checks::Engine.new(source, runtime, correlation, @config).call
        Result.new(diagnostics: source.diagnostics + diagnostics, runtime_error: false)
      rescue Error => e
        location = Location.new(
          path: @config["require"].to_s, start_line: 1, end_line: 1,
          start_column: 0, end_column: 1, start_offset: 0, end_offset: 1
        )
        diagnostic = Diagnostic.new(code: "GQLD101", severity: "error", message: e.message, location: location)
        Result.new(diagnostics: [diagnostic], runtime_error: true)
      end

      private

      def load_runtime(source)
        return Runtime::Dump.read(@schema_dump) if @schema_dump
        return unless @boot

        schema = Runtime::SchemaLoader.load(@config, root: @root)
        Runtime::Reflector.new(
          schema, source_index: source, abstract_classes: @config["abstract_classes"]
        ).call
      end
    end
  end
end
