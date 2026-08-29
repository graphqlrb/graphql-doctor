# frozen_string_literal: true

require "json"

module GraphQL
  module Doctor
    module Reporters
      class Json
        def initialize(io:, **)
          @io = io
        end

        def report(diagnostics)
          @io.puts JSON.pretty_generate(diagnostics.map(&:to_h))
        end
      end
    end
  end
end
