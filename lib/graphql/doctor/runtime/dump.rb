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
          raise Error, "Schema dump must be an object" unless value.is_a?(Hash)
          raise Error, "Unsupported schema dump version: #{value['version']}" unless value["version"] == 1
          raise Error, "Schema dump types must be an array" unless value["types"].is_a?(Array)

          validate_types(value["types"])
          orphans = value.fetch("orphan_members", [])
          unless orphans.is_a?(Array) && orphans.all?(String)
            raise Error, "Schema dump orphan_members must be an array of strings"
          end

          value
        rescue JSON::ParserError, SystemCallError => e
          raise Error, "Invalid schema dump: #{e.message}"
        end

        def validate_types(types)
          types.each { |type| validate_type(type) }
        end

        def validate_type(type)
          raise Error, "Schema dump type must be an object" unless type.is_a?(Hash)

          fields = type.fetch("fields", [])
          raise Error, "Schema dump fields must be an array" unless fields.is_a?(Array)

          fields.each { |field| validate_field(field) }
        end

        def validate_field(field)
          keys = %w[owner graphql_name method_sym resolver_method]
          valid = field.is_a?(Hash) && keys.all? { |key| field[key].is_a?(String) }
          raise Error, "Schema dump field is invalid" unless valid

          arguments = field.fetch("arguments", [])
          extras = field.fetch("extras", [])
          unless arguments.is_a?(Array) && extras.is_a?(Array) && extras.all?(String)
            raise Error, "Schema dump field collections must be arrays"
          end
          return if arguments.all? do |argument|
            argument.is_a?(Hash) && %w[graphql_name keyword].all? { |key| argument[key].is_a?(String) }
          end

          raise Error, "Schema dump argument is invalid"
        end
      end
    end
  end
end
