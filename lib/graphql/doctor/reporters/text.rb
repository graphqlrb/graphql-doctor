# frozen_string_literal: true

module GraphQL
  module Doctor
    module Reporters
      class Text
        def initialize(io:, color: true)
          @io = io
          @color = color && !ENV.key?("NO_COLOR")
        end

        def report(diagnostics)
          diagnostics.each { |diagnostic| render(diagnostic) }
        end

        private

        def render(diagnostic)
          location = diagnostic.location
          @io.puts "#{location.path}:#{location.start_line}:#{location.start_column + 1}: " \
                   "#{paint(diagnostic.severity, diagnostic.severity)} #{diagnostic.code}: #{diagnostic.message}"
          render_source(location)
          diagnostic.suggestions.each { |suggestion| @io.puts "  #{suggestion.message}" }
          diagnostic.notes.each { |note| @io.puts "  Note: #{note}" }
        end

        def render_source(location)
          line = File.readlines(location.path, chomp: true)[location.start_line - 1]
          return unless line

          width = [location.end_column - location.start_column, 1].max
          @io.puts "  #{line}"
          @io.puts "  #{' ' * location.start_column}#{'^' * width}"
        rescue Errno::ENOENT
          nil
        end

        def paint(text, severity)
          return text unless @color

          code = {"error" => 31, "warning" => 33, "info" => 36}.fetch(severity.to_s, 0)
          "\e[#{code}m#{text}\e[0m"
        end
      end
    end
  end
end
