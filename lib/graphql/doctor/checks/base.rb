# frozen_string_literal: true

module GraphQL
  module Doctor
    module Checks
      SEVERITIES = {
        "GQLD102" => "info", "GQLD103" => "info",
        "GQLD201" => "warning", "GQLD204" => "warning", "GQLD401" => "warning",
        "GQLD202" => "error", "GQLD203" => "error", "GQLD205" => "error",
        "GQLD301" => "error", "GQLD302" => "error", "GQLD303" => "error",
        "GQLD305" => "info", "GQLD306" => "error", "GQLD307" => "error"
      }.freeze

      class Base
        def initialize(source_index, config)
          @source_index = source_index
          @config = config
        end

        private

        def diagnostic(code, message, location, suggestions: [], notes: [], fingerprint: nil)
          return unless @config.check_enabled?(code)

          Diagnostic.new(
            code: code,
            severity: @config.severity_for(code, SEVERITIES.fetch(code)),
            message: message,
            location: location,
            suggestions: suggestions,
            notes: notes,
            fingerprint: fingerprint
          )
        end

        def find_method(owner, name, source_location: nil)
          @source_index.method_definitions.find do |method|
            method.owner == owner && method.name == name.to_sym && !method.singleton
          end || method_at(source_location, name: name, singleton: false)
        end

        def find_singleton_method(owner, name, source_location: nil)
          @source_index.method_definitions.find do |method|
            method.owner == owner && method.name == name.to_sym && method.singleton
          end || method_at(source_location, name: name, singleton: true)
        end

        def method_target(field)
          runtime = field.runtime
          source = field.source
          owner = runtime["resolver_class"] || source.owner
          name = if runtime["resolver_class"] || source.options[:resolver_method] || source.options[:method]
                   runtime["resolver_method"]
                 else
                   runtime["method_sym"]
                 end
          name = name.to_sym
          [owner, name, find_method(owner, name, source_location: runtime["resolver_source_location"])]
        end

        def method_at(source_location, name:, singleton:)
          return unless source_location

          path, line = source_location
          return unless path && line

          @source_index.method_definitions.find do |method|
            location = method.location
            method.name == name.to_sym && method.singleton == singleton && location && location.start_line == line &&
              path.tr("\\", "/").end_with?(location.path.tr("\\", "/"))
          end
        end
      end
    end
  end
end
