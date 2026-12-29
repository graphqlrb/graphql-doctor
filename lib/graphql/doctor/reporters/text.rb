# frozen_string_literal: true

require_relative "columns"

module GraphQL
  module Doctor
    module Reporters
      class Text
        include Columns

        WIDE = /[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\u3000-\u303F\uFF01-\uFF60]/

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
          @io.puts "#{location.path}:#{location.start_line}:#{character_columns(location).first}: " \
                   "#{paint(diagnostic.severity, diagnostic.severity)} #{diagnostic.code}: #{diagnostic.message}"
          render_source(location)
          diagnostic.suggestions.each { |suggestion| @io.puts "  #{suggestion.message}" }
          diagnostic.notes.each { |note| @io.puts "  Note: #{note}" }
        end

        def render_source(location)
          line = File.readlines(location.path, chomp: true)[location.start_line - 1]
          return unless line

          before = cells(line.byteslice(0, location.start_column))
          marked = cells(line.byteslice(location.start_column...location.end_column))
          @io.puts "  #{line}"
          @io.puts "  #{before.gsub(/[^\t]/, ' ')}#{'^' * [marked.length, 1].max}"
        rescue Errno::ENOENT
          nil
        end

        def cells(text)
          text = text.to_s.scrub
          text.encoding == Encoding::UTF_8 ? text.gsub(WIDE, "  ") : text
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
