# frozen_string_literal: true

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
        code_units_column(start_offset, start_column, encoding)
      end

      def end_code_units_column(encoding = Encoding::UTF_16LE)
        code_units_column(end_offset, end_column, encoding)
      end

      private

      def code_units_column(offset, fallback, encoding)
        prefix = File.binread(path, offset).split("\n", -1).last
        prefix.force_encoding(Encoding::UTF_8).encode(encoding).bytesize / "a".encode(encoding).bytesize
      rescue SystemCallError, EncodingError
        fallback
      end
    end
  end
end
