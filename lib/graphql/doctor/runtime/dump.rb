# frozen_string_literal: true

require "json"

module GraphQL
  module Doctor
    module Runtime
      module Dump
        module_function

        def write(runtime_ir, io)
          io.write(JSON.pretty_generate(runtime_ir))
          io.write("\n")
        end

        def read(path)
          value = JSON.parse(File.read(path))
          raise Error, "Unsupported schema dump version: #{value['version']}" unless value["version"] == 1

          value
        rescue JSON::ParserError, Errno::ENOENT => e
          raise Error, "Invalid schema dump: #{e.message}"
        end
      end
    end
  end
end
