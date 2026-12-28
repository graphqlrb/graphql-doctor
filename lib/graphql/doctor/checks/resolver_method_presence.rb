# frozen_string_literal: true

require_relative "base"

module GraphQL
  module Doctor
    module Checks
      class ResolverMethodPresence < Base
        def call(field)
          return [] unless field.status == :matched
          return class_method_diagnostics(field) if field.runtime["class_method"]
          return [] if field.runtime["hash_key"] || field.runtime["dig_keys"]
          return [] if field.source.options[:hash_key] || field.source.options[:dig]

          owner, name, method = method_target(field)
          return [ignored_diagnostic(field, owner, name)].compact if field.runtime["ignored_by_next"]
          return visibility_diagnostic(field, method) if method
          return [] if field.source.confidence == :dynamic
          return [] if field.runtime["resolver_source_location"]
          return [] if field.runtime["underlying_method_defined"]
          return [] if @config["allow_underlying_object"].intersect?([field.source.owner, receiver(field)])

          [missing_diagnostic(field, owner, name)].compact
        end

        private

        def class_method_diagnostics(field)
          method = class_method(field)
          return [] if method&.visibility == :public

          target = field.runtime["class_method"].values_at("owner", "name").join(".")
          [diagnostic(
            "GQLD202",
            "Class method `#{target}` #{method ? "is #{method.visibility}" : 'does not exist'}",
            method&.location || field.source.definition_location,
            fingerprint: fingerprint(field, "GQLD202")
          )].compact
        end

        def ignored_diagnostic(field, owner, name)
          source = method_at(field.runtime["resolver_source_location"], name: name, singleton: false)
          advice = if source&.dataloads
                     "move it to a class method with `resolve_batch: true` that loads for all objects at once"
                   else
                     "move it to a class method with `resolve_each: true`, or add `resolve_legacy_instance_method: true` for now"
                   end
          diagnostic(
            "GQLD201",
            "`#{owner}##{name}` is not called, because `Execution::Next` is the default of the schema; #{advice}",
            field.source.definition_location,
            fingerprint: fingerprint(field, "GQLD201")
          )
        end

        def visibility_diagnostic(field, method)
          return [] if method.visibility == :public

          [diagnostic(
            "GQLD204",
            "Resolver method `#{method.owner}##{method.name}` is #{method.visibility}",
            method.location,
            fingerprint: fingerprint(field, "GQLD204")
          )].compact
        end

        def missing_diagnostic(field, owner, name)
          options = field.source.options
          if options[:resolver_method]
            code = "GQLD202"
            message = "Explicit resolver method `#{owner}##{name}` does not exist"
          elsif field.runtime["resolver_class"]
            code = "GQLD202"
            message = "Resolver method `#{owner}##{name}` does not exist"
          elsif options[:method] && field.runtime["underlying_object_class"]
            code = "GQLD203"
            target = field.runtime["underlying_object_class"]
            message = "Explicit field method `#{target}##{field.runtime['method_sym']}` does not exist"
          else
            code = "GQLD201"
            target = field.runtime["underlying_object_class"]
            message = if target
                        "Neither `#{owner}##{name}` nor `#{target}##{field.runtime['method_sym']}` was found"
                      else
                        "Resolver method `#{owner}##{name}` was not found; the underlying object may provide it"
                      end
            message += ", but `Execution::Next` reads a Hash only with `hash_key:`" if field.runtime["next_calls_object"]
          end
          diagnostic(code, message, field.source.definition_location, fingerprint: fingerprint(field, code))
        end

        def fingerprint(field, code)
          [receiver(field), field.source.graphql_name, code].join(":")
        end
      end
    end
  end
end
