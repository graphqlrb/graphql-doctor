# frozen_string_literal: true

require_relative "../ir"

module GraphQL
  module Doctor
    module Checks
      SEVERITIES = {
        "GQLD102" => "info", "GQLD103" => "info",
        "GQLD201" => "warning", "GQLD204" => "warning", "GQLD206" => "warning", "GQLD401" => "warning",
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
          method_at(source_location, name: name, singleton: false) || methods_by_name[[owner, name.to_sym, false]]
        end

        def find_singleton_method(owner, name, source_location: nil)
          method_at(source_location, name: name, singleton: true) || methods_by_name[[owner, name.to_sym, true]]
        end

        def methods_by_name
          @methods_by_name ||= @source_index.method_definitions.to_h do |method|
            [[method.owner, method.name, method.singleton ? true : false], method]
          end
        end

        def methods_by_line
          @methods_by_line ||= @source_index.method_definitions.select(&:location).group_by do |method|
            [File.basename(method.location.path.tr("\\", "/")), method.location.start_line]
          end
        end

        def method_target(field)
          runtime = field.runtime
          source = field.source
          owner = runtime["resolver_class"] || receiver(field)
          name = if runtime["resolver_class"] || source.options[:resolver_method] || source.options[:method] ||
                    source.confidence == :dynamic
                   runtime["resolver_method"]
                 else
                   runtime["method_sym"]
                 end
          name = name.to_sym
          method = reflected_method(
            owner,
            name,
            source_location: runtime["resolver_source_location"],
            signature: runtime["resolver_signature"],
            fallback_location: source.definition_location
          )
          [owner, name, method]
        end

        def receiver(field)
          field.runtime["receiver"] || field.source.owner
        end

        def class_method(field)
          item = field.runtime["class_method"]
          return unless item && item["signature"]

          reflected_method(
            item["owner"],
            item["name"].to_sym,
            source_location: item["source_location"],
            signature: item["signature"],
            fallback_location: field.source.definition_location,
            singleton: true
          )
        end

        def reflected_method(owner, name, source_location:, signature:, fallback_location:, singleton: false)
          source_method = method_at(source_location, name: name, singleton: singleton)
          if signature
            return runtime_method(
              owner, name, signature,
              source_method&.location || fallback_location,
              source_method&.parameter_locations || {},
              singleton
            )
          end

          source_method || find_method(owner, name, source_location: source_location)
        end

        def runtime_method(owner, name, signature, location, parameter_locations, singleton)
          IR::MethodDefinition.new(
            owner: owner,
            name: name.to_sym,
            visibility: signature.fetch("visibility").to_sym,
            singleton: singleton,
            required_keywords: signature.fetch("required_keywords").map(&:to_sym),
            optional_keywords: signature.fetch("optional_keywords").map(&:to_sym),
            keyword_defaults: {},
            accepts_keyword_rest: signature.fetch("accepts_keyword_rest"),
            forbids_keywords: signature.fetch("forbids_keywords", false),
            positionals: [],
            location: location,
            parameter_locations: parameter_locations,
            dynamic: false,
            required_positionals: signature.fetch("required_positionals"),
            optional_positionals: signature.fetch("optional_positionals"),
            accepts_positional_rest: signature.fetch("accepts_positional_rest")
          )
        end

        def method_at(source_location, name:, singleton:)
          return unless source_location

          path, line = source_location
          return unless path && line

          path = path.tr("\\", "/")
          methods_by_line[[File.basename(path), line]]&.find do |method|
            method.name == name.to_sym && method.singleton == singleton &&
              path.end_with?(method.location.path.tr("\\", "/"))
          end
        end
      end
    end
  end
end
