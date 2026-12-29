# frozen_string_literal: true

require_relative "columns"

module GraphQL
  module Doctor
    module Reporters
      class Github
        include Columns

        LEVELS = {"error" => "error", "warning" => "warning", "info" => "notice"}.freeze

        def initialize(io:, **)
          @io = io
        end

        def report(diagnostics)
          diagnostics.each do |diagnostic|
            location = diagnostic.location
            properties = "file=#{escape_property(location.path)},line=#{location.start_line}," \
                         "col=#{character_columns(location).first},title=#{diagnostic.code}"
            @io.puts "::#{LEVELS.fetch(diagnostic.severity)} #{properties}::#{escape_message(diagnostic.message_with_advice)}"
          end
        end

        private

        def escape_property(value)
          escape_message(value).gsub(":", "%3A").gsub(",", "%2C")
        end

        def escape_message(value)
          value.to_s.gsub("%", "%25").gsub("\r", "%0D").gsub("\n", "%0A")
        end
      end
    end
  end
end
