# frozen_string_literal: true

module GraphQL
  module Doctor
    module Runtime
      class SchemaLoader
        def self.load(config, root: Dir.pwd)
          require_path = config["require"]
          require File.expand_path(require_path, root) if require_path && !require_path.empty?
          Rails.application.eager_load! if defined?(Rails.application) && Rails.application.respond_to?(:eager_load!)

          name = config["schema"]
          raise Error, "Configuration key `schema` is required" unless name

          name.split("::").reject(&:empty?).reduce(Object) do |namespace, constant|
            namespace.const_get(constant, false)
          end
        rescue StandardError, LoadError, SyntaxError => e
          raise Error, "GQLD101: Failed to boot schema: #{e.message}"
        end
      end
    end
  end
end
