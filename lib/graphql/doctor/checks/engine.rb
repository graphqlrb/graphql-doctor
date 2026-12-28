# frozen_string_literal: true

require_relative "argument_keyword_match"
require_relative "dataloader_batching"
require_relative "resolver_method_presence"

module GraphQL
  module Doctor
    module Checks
      class Engine
        def initialize(source_index, runtime_ir, correlation, config)
          @source_index = source_index
          @runtime_ir = runtime_ir
          @correlation = correlation
          @config = config
        end

        def call
          checks = [
            ResolverMethodPresence.new(@source_index, @config),
            ArgumentKeywordMatch.new(@source_index, @config),
            DataloaderBatching.new(@source_index, @config)
          ]
          fields = @correlation.matched + @correlation.runtime_only.filter_map { |field| locate(field) }
          diagnostics = fields.flat_map { |field| implementations(field) }.flat_map do |field|
            checks.flat_map { |check| check.call(field) }
          end
          diagnostics.concat(source_only_diagnostics)
          diagnostics.concat(dynamic_diagnostics)
          diagnostics.concat(orphan_diagnostics)
          diagnostics.compact.uniq
        end

        private

        # A field that a method of the application defines, such as `money_field :price`. The runtime knows the rest.
        def locate(field)
          @type_locations ||= @source_index.types.reverse.to_h { |type| [type.owner, type.location] }
          owner, graphql_name, method = field.runtime.values_at("owner", "graphql_name", "method_sym")
          return unless (location = @type_locations[owner])

          source = IR::FieldDefinition.new(
            owner: owner, graphql_name: graphql_name, ruby_name: method.to_sym, options: {}, arguments: [],
            definition_location: location, confidence: :dynamic
          )
          Correlation::CorrelatedField.new(source: source, runtime: field.runtime, status: :matched)
        end

        def implementations(field)
          items = field.runtime["implementations"]
          return [field] unless items

          items.map do |item|
            Correlation::CorrelatedField.new(source: field.source, runtime: field.runtime.merge(item), status: field.status)
          end
        end

        def source_only_diagnostics
          return [] unless @config.check_enabled?("GQLD102")

          @correlation.source_only.filter_map do |field|
            next if field.source.confidence == :dynamic

            diagnostic("GQLD102", "Source field is absent from the runtime schema", field.source.definition_location)
          end
        end

        def dynamic_diagnostics
          return [] unless @config.check_enabled?("GQLD103")

          @source_index.dynamics.filter_map do |definition|
            diagnostic("GQLD103", "Dynamic #{definition.kind} definition could not be analyzed", definition.location)
          end
        end

        def orphan_diagnostics
          @runtime_ir.fetch("orphan_members", []).filter_map do |name|
            type = @source_index.types.find { |definition| definition.owner == name }
            next unless type

            diagnostic("GQLD401", "Resolver or mutation `#{name}` is not registered in the schema", type.location)
          end
        end

        def diagnostic(code, message, location)
          return unless @config.check_enabled?(code)

          Diagnostic.new(
            code: code,
            severity: @config.severity_for(code, SEVERITIES.fetch(code)),
            message: message,
            location: location,
            fingerprint: [location.path, location.start_line, code].join(":")
          )
        end
      end
    end
  end
end
