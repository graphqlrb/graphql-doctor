# frozen_string_literal: true

module GraphQL
  module Doctor
    SEVERITY_RANK = {"error" => 3, "warning" => 2, "info" => 1}.freeze

    Suggestion = Struct.new(:message, :replacement, :location, keyword_init: true) do
      def initialize(**attributes)
        super
        freeze
      end

      def to_h
        {message: message, replacement: replacement, location: location&.to_h}.compact
      end
    end

    Diagnostic = Struct.new(
      :code, :severity, :message, :location, :suggestions, :notes, :fingerprint,
      keyword_init: true
    ) do
      def initialize(suggestions: [], notes: [], **attributes)
        super(suggestions: suggestions.freeze, notes: notes.freeze, **attributes)
        freeze
      end

      def message_with_advice
        [message, *suggestions.map(&:message), *notes].join("\n")
      end

      def self.from_h(hash)
        values = hash.transform_keys(&:to_sym)
        values[:location] = Location.from_h(values[:location]) if values[:location]
        values[:suggestions] = Array(values[:suggestions]).map do |suggestion|
          suggestion = suggestion.transform_keys(&:to_sym)
          suggestion[:location] = Location.from_h(suggestion[:location]) if suggestion[:location]
          Suggestion.new(**suggestion)
        end
        new(**values)
      end

      def to_h
        {
          code: code,
          severity: severity.to_s,
          message: message,
          location: location&.to_h,
          suggestions: suggestions.map(&:to_h),
          notes: notes,
          fingerprint: fingerprint
        }.compact
      end
    end
  end
end
