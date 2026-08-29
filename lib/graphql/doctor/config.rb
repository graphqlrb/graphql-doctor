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
      CHECK_CODES = %w[
        GQLD102 GQLD103 GQLD201 GQLD202 GQLD203 GQLD204 GQLD205
        GQLD301 GQLD302 GQLD303 GQLD305 GQLD306 GQLD307 GQLD401
      ].freeze

      attr_reader :values

      def initialize(values = {})
        unknown = values.keys.map(&:to_s) - DEFAULTS.keys
        raise Error, "Unknown configuration key(s): #{unknown.join(', ')}" unless unknown.empty?

        normalized = values.to_h { |key, value| [key.to_s, value] }
        normalized["checks"] = normalize_checks(normalized.fetch("checks", {}))
        validate_experimental(normalized.fetch("experimental", {}))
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

      private

      def normalize_checks(checks)
        checks.to_h do |code, settings|
          code = code.to_s
          raise Error, "Unknown diagnostic code in configuration: #{code}" unless CHECK_CODES.include?(code)

          settings = settings.to_h { |key, value| [key.to_s, value] }
          unknown = settings.keys - %w[enabled severity]
          raise Error, "Unknown check setting(s) for #{code}: #{unknown.join(', ')}" unless unknown.empty?
          if settings["severity"] && !SEVERITY_RANK.key?(settings["severity"].to_s)
            raise Error, "Invalid severity for #{code}: #{settings['severity']}"
          end

          [code, settings]
        end
      end

      def validate_experimental(settings)
        unknown = settings.keys.map(&:to_s) - ["new_execution_api"]
        raise Error, "Unknown experimental setting(s): #{unknown.join(', ')}" unless unknown.empty?
      end
    end
  end
end
