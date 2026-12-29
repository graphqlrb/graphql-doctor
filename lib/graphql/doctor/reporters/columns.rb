# frozen_string_literal: true

module GraphQL
  module Doctor
    module Reporters
      module Columns
        private

        def character_columns(location)
          source = (@sources ||= {})[location.path] ||= Prism.parse(File.binread(location.path)).source
          location.code_units_columns(Encoding::UTF_32LE, source: source).map { |column| column + 1 }
        rescue SystemCallError
          [location.start_column + 1, location.end_column + 1]
        end
      end
    end
  end
end
