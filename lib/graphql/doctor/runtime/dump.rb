# frozen_string_literal: true

require "json"

module GraphQL
  module Doctor
    module Runtime
      module Dump
        CALLBACKS = %w[ready? authorized? subscribe update].freeze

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

          validate_field_values(field)

          arguments = field.fetch("arguments", [])
          validate_field_collections(arguments, field.fetch("extras", []), field.fetch("extensions", []))
          raise Error, "Schema dump argument is invalid" unless arguments.all? { |argument| valid_argument?(argument) }

          validate_implementations(field)
        end

        def validate_implementations(field)
          implementations = field.fetch("implementations", [])
          unless implementations.is_a?(Array) && implementations.all? { |item| item.is_a?(Hash) && optional_string?(item, "receiver") }
            raise Error, "Schema dump implementations are invalid"
          end

          own = field.except("implementations")
          implementations.each { |item| validate_field(own.merge(item.except("implementations"))) }
        end

        def validate_field_values(field)
          unless %w[resolver_class type hash_key underlying_object_class].all? do |key|
            optional_string?(field, key)
          end
            raise Error, "Schema dump field values are invalid"
          end
          unless source_location?(field["resolver_source_location"]) &&
                 %w[underlying_method_defined ignored_by_next next_calls_object].all? { |key| optional_boolean?(field, key) } &&
                 method_signature?(field["resolver_signature"]) &&
                 callback_locations?(field) && callback_signatures?(field) && class_method?(field["class_method"]) &&
                 per_object_method?(field["per_object_method"]) &&
                 extension_methods?(field.fetch("extension_methods", []))
            raise Error, "Schema dump field values are invalid"
          end
        end

        def validate_field_collections(arguments, extras, extensions)
          unless arguments.is_a?(Array) && [extras, extensions].all? do |items|
            items.is_a?(Array) && items.all?(String)
          end
            raise Error, "Schema dump field collections must be arrays"
          end
        end

        def valid_argument?(argument)
          return false unless argument.is_a?(Hash)
          return false unless %w[graphql_name keyword].all? { |key| argument[key].is_a?(String) }
          return false unless %w[type loads as prepare].all? { |key| optional_string?(argument, key) }
          return false unless source_location?(argument["prepare_source_location"])
          return false unless optional_boolean?(argument, "prepare_method_valid")
          return false unless [nil, "object", "resolver"].include?(argument["prepare_method_dispatch"])

          ignored = argument.fetch("ignored_by_next", [])
          return false unless ignored.is_a?(Array) && ignored.all?(String)

          %w[non_null required has_default].all? do |key|
            !argument.key?(key) || argument[key] == true || argument[key] == false
          end
        end

        def optional_string?(value, key)
          !value.key?(key) || value[key].nil? || value[key].is_a?(String)
        end

        def optional_boolean?(value, key)
          !value.key?(key) || value[key].nil? || value[key] == true || value[key] == false
        end

        def source_location?(value)
          value.nil? || (value.is_a?(Array) && value.length == 2 && value[0].is_a?(String) && value[1].is_a?(Integer))
        end

        def callback_locations?(field)
          callbacks = field.fetch("callback_source_locations", {})
          callbacks.is_a?(Hash) && (callbacks.keys - CALLBACKS).empty? &&
            callbacks.values.all? { |location| source_location?(location) }
        end

        def callback_signatures?(field)
          callbacks = field.fetch("callback_signatures", {})
          callbacks.is_a?(Hash) && (callbacks.keys - CALLBACKS).empty? &&
            callbacks.values.all? { |signature| method_signature?(signature) }
        end

        def class_method?(value) = value.nil? || reflected_method?(value, "positionals")

        def per_object_method?(value)
          value.nil? || (value.is_a?(Hash) && %w[owner name].all? { |key| value[key].is_a?(String) } &&
            value["source_location"] && source_location?(value["source_location"]) && [true, false].include?(value["singleton"]))
        end

        def extension_methods?(values)
          values.is_a?(Array) && values.all? { |value| reflected_method?(value, "keywords") && value["signature"] }
        end

        def reflected_method?(value, passed)
          value.is_a?(Hash) && %w[owner name].all? { |key| value[key].is_a?(String) } &&
            value[passed].is_a?(Array) && value[passed].all?(String) &&
            source_location?(value["source_location"]) && method_signature?(value["signature"])
        end

        def method_signature?(signature)
          return true if signature.nil?
          return false unless signature.is_a?(Hash)
          return false unless %w[public protected private].include?(signature["visibility"])
          return false unless %w[required_keywords optional_keywords].all? do |key|
            signature[key].is_a?(Array) && signature[key].all?(String)
          end
          return false unless %w[accepts_keyword_rest accepts_positional_rest].all? do |key|
            [true, false].include?(signature[key])
          end

          %w[required_positionals optional_positionals].all? do |key|
            signature[key].is_a?(Integer) && signature[key] >= 0
          end
        end
      end
    end
  end
end
