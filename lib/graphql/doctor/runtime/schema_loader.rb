# frozen_string_literal: true

module GraphQL
  module Doctor
    module Runtime
      class SchemaLoader
        def self.load(config, root: Dir.pwd)
          boot_environment(config["require"], root)

          name = config["schema"]
          raise Error, "Configuration key `schema` is required" unless name && !name.strip.empty?

          schema = resolve_schema(name)
          raise Error, "Configured schema `#{name}` is not a GraphQL::Schema subclass" unless graphql_schema?(schema)

          # GraphQL-Ruby reads definitions lazily, so mistakes in them would surface later without a diagnostic.
          schema.types.each_value { |type| type.fields.each_value(&:type) if type.respond_to?(:fields) }
          schema
        rescue StandardError, LoadError, SyntaxError => e
          raise Error, "GQLD101: Failed to boot schema: #{e.message}"
        end

        def self.boot_environment(require_path, root)
          require File.expand_path(require_path, root) if require_path && !require_path.empty?
          Rails.application.eager_load! if defined?(Rails.application) && Rails.application.respond_to?(:eager_load!)
        end

        def self.resolve_schema(name)
          name.split("::").reject(&:empty?).reduce(Object) do |namespace, constant|
            namespace.const_get(constant, false)
          end
        end

        def self.graphql_schema?(schema)
          defined?(GraphQL::Schema) && schema.is_a?(Class) && schema < GraphQL::Schema
        end

        private_class_method :boot_environment, :resolve_schema, :graphql_schema?
      end
    end
  end
end
