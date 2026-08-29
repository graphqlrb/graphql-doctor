# frozen_string_literal: true

require "prism"

module GraphQL
  module Doctor
    Location = Struct.new(
      :path, :start_line, :end_line, :start_column, :end_column, :start_offset, :end_offset,
      keyword_init: true
    ) do
      def initialize(**attributes)
        super
        freeze
      end

      def self.from_prism(path, location)
        new(
          path: path,
          start_line: location.start_line,
          end_line: location.end_line,
          start_column: location.start_column,
          end_column: location.end_column,
          start_offset: location.start_offset,
          end_offset: location.end_offset
        )
      end

      def self.from_h(hash)
        new(**hash.transform_keys(&:to_sym))
      end

      def to_h
        members.to_h { |name| [name, public_send(name)] }
      end

      def start_code_units_column(encoding = Encoding::UTF_16LE)
        code_units_columns(encoding).first
      end

      def end_code_units_column(encoding = Encoding::UTF_16LE)
        code_units_columns(encoding).last
      end

      def code_units_columns(encoding = Encoding::UTF_16LE, source: nil)
        source ||= Prism.parse(File.binread(path)).source
        [source.code_units_column(start_offset, encoding), source.code_units_column(end_offset, encoding)]
      rescue SystemCallError, EncodingError, RuntimeError
        [start_column, end_column]
      end
    end
  end
end
