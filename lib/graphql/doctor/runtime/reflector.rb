# frozen_string_literal: true

module GraphQL
  module Doctor
    module Runtime
      class Reflector
        def initialize(schema, source_index: nil, abstract_classes: [])
          @schema = schema
          @source_index = source_index
          @abstract_classes = abstract_classes
        end

        def call
          {
            "version" => 1,
            "graphql_ruby_version" => GraphQL::VERSION,
            "schema" => @schema.name,
            "types" => reflected_types,
            "orphan_members" => orphan_members
          }
        end

        private

        def reflected_types
          @schema.types.values.filter_map do |type|
            next unless type.respond_to?(:fields) && type.name && !type.graphql_name.start_with?("__")

            fields = type.fields.values.filter_map do |field|
              reflect_field(field) if field.owner == type
            end
            next if fields.empty? && built_in?(type)

            {
              "name" => type.graphql_name,
              "kind" => type_kind(type),
              "ruby_class" => type.name,
              "interfaces" => type.respond_to?(:interfaces) ? type.interfaces.map(&:name) : [],
              "source_location" => Object.const_source_location(type.name),
              "fields" => fields
            }
          end
        end

        def reflect_field(field)
          owner = field.owner
          return if owner.name.nil?

          resolver_owner = field.resolver || owner
          resolver_method = field.resolver ? field.resolver.resolve_method : field.resolver_method
          {
            "graphql_name" => field.graphql_name,
            "owner" => owner.name,
            "method_sym" => field.method_sym.to_s,
            "resolver_method" => resolver_method.to_s,
            "hash_key" => configured_hash_key(field.hash_key),
            "dig_keys" => field.dig_keys,
            "resolver_class" => field.resolver&.name,
            "type" => field.type.to_type_signature,
            "extras" => field.extras.map(&:to_s),
            "extensions" => field.extensions.map { |extension| extension.class.name },
            "resolver_source_location" => method_source_location(resolver_owner, resolver_method),
            "arguments" => field_arguments(field).map { |argument| reflect_argument(argument) }
          }
        end

        def reflect_argument(argument)
          {
            "graphql_name" => argument.graphql_name,
            "keyword" => argument.keyword.to_s,
            "type" => argument.type.to_type_signature,
            "non_null" => argument.type.non_null?,
            "required" => argument.type.non_null?,
            "has_default" => argument.default_value?,
            "default_value" => argument.default_value? ? argument.default_value : nil,
            "loads" => constant_name(argument.loads),
            "as" => nil,
            "prepare" => prepare_value(argument.prepare)
          }
        end

        def field_arguments(field)
          resolver = field.resolver
          if defined?(GraphQL::Schema::RelayClassicMutation) && resolver && resolver < GraphQL::Schema::RelayClassicMutation
            return resolver.all_argument_definitions.reject { |argument| argument.keyword == :client_mutation_id }
          end

          field.arguments.values
        end

        def orphan_members
          return [] unless @source_index

          referenced = reflected_types.flat_map do |type|
            type["fields"].filter_map { |field| field["resolver_class"] }
          end
          candidates = @source_index.types.filter_map do |definition|
            next if @abstract_classes.include?(definition.owner)
            next unless resolver_class?(definition.owner)

            definition.owner
          end
          candidates.uniq - referenced.uniq
        end

        def resolver_class?(name)
          constant = name.split("::").reduce(Object) { |namespace, part| namespace.const_get(part, false) }
          constant < GraphQL::Schema::Resolver || constant < GraphQL::Schema::Mutation
        rescue NameError
          false
        end

        def method_source_location(owner, method_name)
          owner.instance_method(method_name).source_location
        rescue NameError
          nil
        end

        def configured_hash_key(value)
          value if value.is_a?(String) || value.is_a?(Symbol)
        end

        def constant_name(value)
          value.respond_to?(:name) ? value.name : value&.to_s
        end

        def prepare_value(value)
          value.is_a?(Symbol) ? value.to_s : (value if value.is_a?(String))
        end

        def built_in?(type)
          type.name.start_with?("GraphQL::")
        end

        def type_kind(type)
          type.kind.name
        rescue NoMethodError
          type.class.name.split("::").last.upcase
        end
      end
    end
  end
end
