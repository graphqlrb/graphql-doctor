# frozen_string_literal: true

module GraphQL
  module Doctor
    module Correlation
      CorrelatedField = Struct.new(:source, :runtime, :status, keyword_init: true)

      class Correlator
        attr_reader :fields

        def initialize(source_index, runtime_ir)
          @source_index = source_index
          @runtime_fields = runtime_ir.fetch("types", []).flat_map { |type| type.fetch("fields", []) }
          @fields = correlate
        end

        def matched
          fields.select { |field| field.status == :matched }
        end

        # Without the fields of GraphQL-Ruby's own types, such as PageInfo, which no application defines.
        def runtime_only
          fields.select { |field| field.status == :runtime_only && !field.runtime["owner"].start_with?("GraphQL::") }
        end

        def source_only
          fields.select { |field| field.status == :source_only }
        end

        def mapped_field_ratio
          denominator = matched.length + runtime_only.length
          denominator.zero? ? 1.0 : matched.length.fdiv(denominator)
        end

        private

        def correlate
          remaining = @source_index.fields.group_by(&:owner)
          correlations = @runtime_fields.map do |runtime|
            sources = remaining.fetch(runtime["owner"], [])
            source = find_source(sources, runtime)
            sources.delete(source) if source
            CorrelatedField.new(source: source, runtime: runtime, status: source ? :matched : :runtime_only)
          end
          unmatched = remaining.values.flatten(1).to_h { |source| [source.object_id, true] }
          correlations + @source_index.fields.select { |source| unmatched.key?(source.object_id) }.map do |source|
            CorrelatedField.new(source: source, runtime: nil, status: :source_only)
          end
        end

        def find_source(sources, runtime)
          sources.find { |source| source.ruby_name.to_s == runtime["method_sym"] } ||
            sources.find { |source| source.graphql_name == runtime["graphql_name"] }
        end
      end
    end
  end
end
