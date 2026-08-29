# frozen_string_literal: true

require "yaml"

module GraphQL
  module Doctor
    class Config
      DEFAULTS = {
        "schema" => nil,
        "require" => "./config/environment",
        "include" => ["app/graphql/**/*.rb"],
        "exclude" => [],
        "checks" => {
          "GQLD102" => {"enabled" => false},
          "GQLD103" => {"enabled" => false},
          "GQLD201" => {"severity" => "warning"},
          "GQLD305" => {"enabled" => false}
        },
        "allow_underlying_object" => [],
        "abstract_classes" => [],
        "experimental" => {"new_execution_api" => false},
        "require_suppression_reason" => false
      }.freeze

      attr_reader :values

      def initialize(values = {})
        unknown = values.keys.map(&:to_s) - DEFAULTS.keys
        raise Error, "Unknown configuration key(s): #{unknown.join(', ')}" unless unknown.empty?

        normalized = values.to_h { |key, value| [key.to_s, value] }
        @values = DEFAULTS.merge(normalized)
        @values["checks"] = DEFAULTS["checks"].merge(normalized.fetch("checks", {}))
      end

      def self.load(path = ".graphql-doctor.yml")
        return new unless File.file?(path)

        content = YAML.safe_load_file(path, permitted_classes: [Symbol], aliases: false) || {}
        raise Error, "Configuration must be a mapping" unless content.is_a?(Hash)

        new(content)
      rescue Psych::Exception => e
        raise Error, "Invalid configuration: #{e.message}"
      end

      def [](key)
        values.fetch(key.to_s)
      end

      def check_enabled?(code)
        values["checks"].fetch(code, {}).fetch("enabled", true)
      end

      def severity_for(code, default)
        values["checks"].fetch(code, {}).fetch("severity", default).to_s
      end
    end
  end
end
