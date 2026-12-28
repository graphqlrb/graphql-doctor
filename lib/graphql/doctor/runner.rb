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
        return Result.new(diagnostics: static_diagnostics(source), runtime_error: false) unless runtime

        correlation = Correlation::Correlator.new(source, runtime)
        diagnostics = Checks::Engine.new(source, runtime, correlation, @config).call
        diagnostics = Suppression.filter(
          source.diagnostics + diagnostics,
          source.comments,
          require_reason: @config["require_suppression_reason"]
        )
        Result.new(diagnostics: diagnostics, runtime_error: false)
      rescue Error => e
        location = Runtime::BootLocation.find(e.cause, root: @root) || Location.new(
          path: @config["require"].to_s, start_line: 1, end_line: 1,
          start_column: 0, end_column: 1, start_offset: 0, end_offset: 1
        )
        message = e.message.sub(/\AGQLD101:\s*/, "")
        diagnostic = Diagnostic.new(code: "GQLD101", severity: "error", message: message, location: location)
        diagnostics = defined?(source) && source ? static_diagnostics(source) : []
        Result.new(diagnostics: diagnostics + [diagnostic], runtime_error: true)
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

      def static_diagnostics(source)
        diagnostics = source.diagnostics.dup
        if @config.check_enabled?("GQLD103")
          diagnostics.concat(source.dynamics.map do |definition|
            Diagnostic.new(
              code: "GQLD103",
              severity: @config.severity_for("GQLD103", "info"),
              message: "Dynamic #{definition.kind} definition could not be analyzed",
              location: definition.location
            )
          end)
        end
        Suppression.filter(
          diagnostics, source.comments, require_reason: @config["require_suppression_reason"]
        )
      end
    end
  end
end
