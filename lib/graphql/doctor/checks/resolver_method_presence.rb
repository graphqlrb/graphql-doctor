# frozen_string_literal: true

require_relative "base"

module GraphQL
  module Doctor
    module Checks
      class ResolverMethodPresence < Base
        def call(field)
          return [] unless field.status == :matched && field.source.confidence != :dynamic
          return [] if field.runtime["hash_key"] || field.runtime["dig_keys"]
          return [] if field.source.options[:hash_key] || field.source.options[:dig]

          owner, name, method = method_target(field)
          return visibility_diagnostic(field, method) if method
          return [] if field.runtime["resolver_source_location"]
          return [] if field.runtime["underlying_method_defined"]
          return [] if experimental_method?(owner)
          return [] if @config["allow_underlying_object"].intersect?([field.source.owner, receiver(field)])

          [missing_diagnostic(field, owner, name)].compact
        end

        private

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
          end
          diagnostic(code, message, field.source.definition_location, fingerprint: fingerprint(field, code))
        end

        def fingerprint(field, code)
          [receiver(field), field.source.graphql_name, code].join(":")
        end

        def experimental_method?(owner)
          return false unless @config["experimental"].fetch("new_execution_api", false)

          %i[resolve_static resolve_batch resolve_each].any? { |name| find_method(owner, name) }
        end
      end
    end
  end
end
