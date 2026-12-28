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
        GQLD101 GQLD102 GQLD103 GQLD104 GQLD201 GQLD202 GQLD203 GQLD204 GQLD205 GQLD206
        GQLD301 GQLD302 GQLD303 GQLD305 GQLD306 GQLD307 GQLD401
      ].freeze
      FIXED_ERROR_CODES = %w[GQLD101 GQLD104].freeze
      CONFIGURABLE_CHECK_CODES = (CHECK_CODES - FIXED_ERROR_CODES).freeze

      attr_reader :values

      def initialize(values = {})
        raise Error, "Configuration must be a mapping" unless values.is_a?(Hash)

        unknown = values.keys.map(&:to_s) - DEFAULTS.keys
        raise Error, "Unknown configuration key(s): #{unknown.join(', ')}" unless unknown.empty?

        normalized = values.to_h { |key, value| [key.to_s, value] }
        normalized["checks"] = normalize_checks(normalized.fetch("checks", {}))
        normalized["experimental"] = normalize_experimental(normalized.fetch("experimental", {}))
        validate_values(normalized)
        merged = DEFAULTS.merge(normalized)
        merged["checks"] = DEFAULTS["checks"].merge(normalized.fetch("checks", {}))
        @values = immutable(merged)
      end

      def self.load(path = ".graphql-doctor.yml", required: false)
        unless File.file?(path)
          raise Error, "Configuration file does not exist: #{path}" if required

          return new
        end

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

      def with_only(codes)
        checks = CONFIGURABLE_CHECK_CODES.to_h do |code|
          settings = values["checks"].fetch(code, {}).merge("enabled" => codes.include?(code))
          [code, settings]
        end
        self.class.new(values.merge("checks" => checks))
      end

      private

      def normalize_checks(checks)
        raise Error, "Configuration key `checks` must be a mapping" unless checks.is_a?(Hash)

        checks.to_h do |code, settings|
          code = code.to_s
          raise Error, "Unknown diagnostic code in configuration: #{code}" unless CHECK_CODES.include?(code)
          raise Error, "Check settings for #{code} must be a mapping" unless settings.is_a?(Hash)

          settings = settings.to_h { |key, value| [key.to_s, value] }
          validate_check_settings(code, settings)
          [code, settings]
        end
      end

      def validate_check_settings(code, settings)
        if FIXED_ERROR_CODES.include?(code) && !settings.empty?
          raise Error, "#{code} is an execution error and cannot be configured"
        end

        unknown = settings.keys - %w[enabled severity]
        raise Error, "Unknown check setting(s) for #{code}: #{unknown.join(', ')}" unless unknown.empty?
        if settings.key?("severity") && !SEVERITY_RANK.key?(settings["severity"].to_s)
          raise Error, "Invalid severity for #{code}: #{settings['severity']}"
        end
        return if !settings.key?("enabled") || [true, false].include?(settings["enabled"])

        raise Error, "Invalid enabled value for #{code}: #{settings['enabled'].inspect}"
      end

      def normalize_experimental(settings)
        raise Error, "Configuration key `experimental` must be a mapping" unless settings.is_a?(Hash)

        normalized = settings.to_h { |key, value| [key.to_s, value] }
        unknown = normalized.keys - ["new_execution_api"]
        raise Error, "Unknown experimental setting(s): #{unknown.join(', ')}" unless unknown.empty?

        value = normalized["new_execution_api"]
        return normalized unless normalized.key?("new_execution_api")
        return normalized if [true, false].include?(value)

        raise Error, "Invalid experimental setting `new_execution_api`: #{value.inspect}"
      end

      def validate_values(values)
        validate_string_values(values)
        validate_array_values(values)
        return unless values.key?("require_suppression_reason")
        return if [true, false].include?(values["require_suppression_reason"])

        raise Error, "Configuration key `require_suppression_reason` must be boolean"
      end

      def validate_string_values(values)
        %w[schema require].each do |key|
          next unless values.key?(key)
          next if values[key].nil? || values[key].is_a?(String)

          raise Error, "Configuration key `#{key}` must be a string"
        end
        return unless values["schema"].is_a?(String) && values["schema"].strip.empty?

        raise Error, "Configuration key `schema` must not be empty"
      end

      def validate_array_values(values)
        %w[include exclude allow_underlying_object abstract_classes].each do |key|
          next unless values.key?(key)
          next if values[key].is_a?(Array) && values[key].all?(String)

          raise Error, "Configuration key `#{key}` must be an array of strings"
        end
      end

      def immutable(value)
        case value
        when Hash then value.transform_values { |item| immutable(item) }.freeze
        when Array then value.map { |item| immutable(item) }.freeze
        when String then value.dup.freeze
        else value.freeze
        end
      end
    end
  end
end
