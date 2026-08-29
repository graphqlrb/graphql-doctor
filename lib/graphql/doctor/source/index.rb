# frozen_string_literal: true

require_relative "../ir"

module GraphQL
  module Doctor
    module Source
      INDEX_COLLECTIONS = %i[
        types fields arguments method_definitions interfaces dynamics comments diagnostics
      ].freeze
      SYMBOL_TAG = "__graphql_doctor_symbol__"

      Index = Struct.new(
        *INDEX_COLLECTIONS,
        keyword_init: true
      ) do
        def initialize(**attributes)
          super(**INDEX_COLLECTIONS.to_h { |name| [name, Array(attributes[name])] })
        end

        def merge(other)
          self.class.new(**INDEX_COLLECTIONS.to_h { |name| [name, public_send(name) + other.public_send(name)] })
        end

        def to_h
          INDEX_COLLECTIONS.to_h { |name| [name, public_send(name).map { |value| serialize(value) }] }
        end

        def freeze!
          INDEX_COLLECTIONS.each do |name|
            public_send(name).each { |value| deep_freeze(value) }
            public_send(name).freeze
          end
          freeze
        end

        def self.from_h(hash)
          raise ArgumentError, "Invalid source index" unless serialized_index?(hash)

          values = hash.transform_keys(&:to_sym)
          new(
            types: Array(values[:types]).map { |value| record(IR::TypeDefinition, value, :location) },
            fields: Array(values[:fields]).map { |value| field(value) },
            arguments: Array(values[:arguments]).map { |value| argument(value) },
            method_definitions: Array(values[:method_definitions]).map { |value| method_definition(value) },
            interfaces: Array(values[:interfaces]).map do |value|
              record(IR::InterfaceImplementation, value, :location)
            end,
            dynamics: Array(values[:dynamics]).map { |value| record(IR::DynamicDefinition, value, :location) },
            comments: Array(values[:comments]).map { |value| record(IR::SourceComment, value, :location) },
            diagnostics: Array(values[:diagnostics]).map { |value| Diagnostic.from_h(value) }
          )
        end

        class << self
          private

          def serialized_index?(hash)
            hash.is_a?(Hash) && INDEX_COLLECTIONS.all? do |name|
              key = hash.key?(name) ? name : name.to_s
              hash.key?(key) && hash[key].is_a?(Array)
            end
          end

          def field(value)
            values = symbolize(value)
            values[:ruby_name] = values[:ruby_name]&.to_sym
            values[:confidence] = values[:confidence]&.to_sym
            values[:options] = symbolize(values[:options] || {})
            values[:arguments] = Array(values[:arguments]).map { |argument_value| argument(argument_value) }
            %i[block_location definition_location].each { |key| values[key] = location(values[key]) }
            IR::FieldDefinition.new(**values)
          end

          def argument(value)
            values = symbolize(value)
            %i[ruby_name required as confidence].each do |key|
              values[key] = values[key]&.to_sym if values[key].is_a?(String)
            end
            values[:field_name] = values[:field_name]&.to_sym
            values[:definition_location] = location(values[:definition_location])
            IR::ArgumentDefinition.new(**values)
          end

          def method_definition(value)
            values = symbolize(value)
            %i[name visibility].each { |key| values[key] = values[key]&.to_sym }
            %i[required_keywords optional_keywords].each do |key|
              values[key] = Array(values[key]).map(&:to_sym)
            end
            values[:keyword_defaults] = symbolize(values[:keyword_defaults] || {})
            locations = symbolize(values[:parameter_locations] || {})
            values[:parameter_locations] = locations.transform_values do |location_value|
              location(location_value)
            end
            values[:location] = location(values[:location])
            IR::MethodDefinition.new(**values)
          end

          def record(type, value, *location_keys)
            values = symbolize(value)
            values[:kind] = values[:kind]&.to_sym if values.key?(:kind)
            values[:confidence] = values[:confidence]&.to_sym if values.key?(:confidence)
            values[:reason] = values[:reason]&.to_sym if values.key?(:reason)
            location_keys.each { |key| values[key] = location(values[key]) }
            type.new(**values)
          end

          def location(value)
            value && Location.from_h(value)
          end

          def symbolize(value)
            deserialize(value).transform_keys(&:to_sym)
          end

          def deserialize(value)
            case value
            when Array then value.map { |item| deserialize(item) }
            when Hash
              return value.fetch(SYMBOL_TAG).to_sym if value.keys == [SYMBOL_TAG]

              value.transform_values { |item| deserialize(item) }
            else value
            end
          end
        end

        private

        def serialize(value)
          hash = value.to_h
          hash.transform_values { |item| serialize_value(item) }
        end

        def serialize_value(value)
          case value
          when Location then value.to_h
          when Symbol then {SYMBOL_TAG => value.to_s}
          when Struct then serialize(value)
          when Array then value.map { |item| serialize_value(item) }
          when Hash then value.transform_values { |item| serialize_value(item) }
          else value
          end
        end

        def deep_freeze(value)
          case value
          when Array
            value.each { |item| deep_freeze(item) }
          when Hash
            value.each do |key, item|
              deep_freeze(key)
              deep_freeze(item)
            end
          when Struct
            value.each_pair { |_name, item| deep_freeze(item) }
          end
          value.freeze
        end
      end
    end
  end
end
