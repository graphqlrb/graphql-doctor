# frozen_string_literal: true

require "rubygems/version"

module GraphQL
  module Doctor
    module Runtime
      class Reflector
        OWNER_PREPARE_VERSION = Gem::Version.new("2.1.8")
        RESOLVE_CALLERS = %i[resolve_with_support call_resolve call].freeze
        CONNECTION_KEYWORDS = %i[first last before after].freeze
        # What `Execution::Next` passes to the class methods of a field before its arguments.
        CLASS_METHOD_POSITIONALS = {
          resolve_static: %w[context], resolve_each: %w[object context], resolve_batch: %w[objects context]
        }.freeze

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
          @reflected_types ||= schema_types.keys.filter_map do |type|
            next unless reflectable_type?(type)

            fields = (type.respond_to?(:fields) ? type.fields.values : []).filter_map do |field|
              reflect_field(field) if owned_field?(field, type) || first_heir?(field, type)
            end
            next if fields.empty? && built_in?(type)

            {
              "name" => type.graphql_name,
              "kind" => type_kind(type),
              "ruby_class" => type.name,
              "interfaces" => type.respond_to?(:interfaces) ? type.interfaces.map(&:name) : [],
              "source_location" => constant_source_location(type.name),
              "fields" => fields
            }
          end
        end

        def schema_types
          @schema_types ||= @schema.types.values.to_h { |type| [type, true] }.compare_by_identity
        end

        def reflect_field(field)
          return if field.owner.name.nil?

          own = reflect_field_for(field, field.owner)
          return own if field.resolver

          heirs = heirs(field).uniq do |type|
            [instance_method(type, field.resolver_method)&.owner, underlying_object_class(type), class_method(field, type)]
          end
          return own if heirs.empty? || heirs == [field.owner]

          own.merge("implementations" => heirs.map { |type| reflect_implementation(field, type) })
        end

        # What differs between the types that have the field, because each may define its method.
        def reflect_implementation(field, type)
          method_owner = instance_method(type, field.resolver_method)&.owner || type
          reflect_field_for(field, type).slice(
            "resolver_source_location", "resolver_signature", "underlying_object_class", "underlying_method_defined", "arguments",
            "class_method", "per_object_method", "ignored_by_next"
          ).merge("receiver" => (method_owner.name unless method_owner == field.owner))
        end

        # The object types that have the field, whether they define or inherit it.
        def heirs(field)
          @heirs ||= schema_types.keys.each_with_object({}.compare_by_identity) do |type, heirs|
            next unless type_kind(type) == "OBJECT"

            type.fields.each_value { |inherited| (heirs[inherited] ||= []) << type }
          end
          @heirs.fetch(field, [])
        end

        # Abstract classes are not in the schema, so the first type that inherits their field reports it.
        def first_heir?(field, type)
          return false if schema_types.key?(field.owner) || built_in?(field.owner)

          heirs(field).first == type
        end

        def reflect_field_for(field, receiver)
          owner = field.owner
          resolver_owner = field.resolver || receiver
          resolver_method = field.resolver ? field.resolver.resolve_method : field.resolver_method
          source_options = source_field_options(owner.name, field.graphql_name)
          # A mutation or a subscription returns a Hash, from which its payload fields are read.
          payload_key = field.method_sym if owner < GraphQL::Schema::Resolver && !next_calls_object?(field)
          object_class = underlying_object_class(receiver)
          {
            "graphql_name" => field.graphql_name,
            "owner" => owner.name,
            "method_sym" => field.method_sym.to_s,
            "resolver_method" => resolver_method.to_s,
            "hash_key" => json_value(configured_hash_key(member_value(field, :hash_key)) || source_options[:hash_key] || payload_key),
            "dig_keys" => json_value(member_value(field, :dig_keys) || source_options[:dig]),
            "resolver_class" => field.resolver&.name,
            "type" => field.type.to_type_signature,
            "extras" => (field.extras - field.extensions.flat_map { |extension| extension.added_extras.to_a }).map(&:to_s),
            "extensions" => field.extensions.map { |extension| extension.class.name },
            "extension_resolves" => field.extensions.any? { |extension| custom_resolve?(extension) },
            "extension_methods" => extension_methods(field),
            **method_metadata(resolver_owner, resolver_method, field.resolver),
            "underlying_object_class" => object_class&.name,
            "underlying_method_defined" => object_class&.public_method_defined?(field.method_sym),
            "arguments" => field_arguments(field).map { |argument| reflect_argument(argument, field, receiver) },
            "class_method" => class_method(field, receiver),
            "per_object_method" => per_object_method(field, receiver),
            "ignored_by_next" => ignored_by_next?(field, receiver),
            "next_calls_object" => next_calls_object?(field)
          }
        end

        # `Execution::Next` calls a method of the underlying object. It neither calls that of the type nor reads a Hash.
        def next_calls_object?(field)
          field.respond_to?(:execution_mode) && field.execution_mode == :direct_send && next_by_default?
        end

        def next_by_default?
          @schema.respond_to?(:default_execution_next) && @schema.default_execution_next
        end

        def ignored_by_next?(field, receiver)
          return false unless next_calls_object?(field) && receiver.is_a?(Class)

          method = public_instance_method(receiver, field.resolver_method)
          !method.nil? && !Object.ancestors.include?(method.owner) && !built_in?(method.owner)
        end

        # The method that `Execution::Next` calls for one object after the other, unlike the legacy runtime.
        def per_object_method(field, receiver)
          return unless next_by_default? && field.respond_to?(:execution_mode) && receiver.is_a?(Class)
          return if [@schema.query, @schema.mutation, @schema.subscription].include?(receiver)

          name = field.execution_mode_key
          method = case field.execution_mode
                   when :resolve_each then receiver.method(name) if receiver.respond_to?(name, true)
                   when :resolve_legacy_instance_method then instance_method(receiver, name)
                   end
          method&.source_location && {
            "owner" => receiver.name, "name" => name.to_s, "source_location" => method.source_location,
            "singleton" => field.execution_mode == :resolve_each
          }
        end

        # The method of the type itself that `resolve_static:`, `resolve_each:` or `resolve_batch:` names.
        def class_method(field, receiver)
          return unless receiver.is_a?(Class) && field.respond_to?(:execution_mode)
          return unless (positionals = CLASS_METHOD_POSITIONALS[field.execution_mode])

          name = field.execution_mode_key
          method = receiver.method(name) if receiver.respond_to?(name, true)
          {
            "owner" => receiver.name,
            "name" => name.to_s,
            "positionals" => positionals,
            "source_location" => method&.source_location,
            "signature" => method_signature(receiver.singleton_class, name, method)
          }
        end

        def reflect_argument(argument, field, receiver)
          prepare = prepare_value(argument.prepare)
          method, dispatch = prepare_method(prepare, field, receiver)
          {
            "graphql_name" => argument.graphql_name,
            "keyword" => argument.keyword.to_s,
            "type" => argument.type.to_type_signature,
            "non_null" => argument.type.non_null?,
            "required" => argument.type.non_null? || required_nullable?(argument),
            "has_default" => argument.default_value?,
            "default_value" => argument.default_value? ? json_value(argument.default_value) : nil,
            "loads" => constant_name(argument.loads),
            "as" => member_value(argument, :as)&.to_s,
            "prepare" => prepare,
            "prepare_source_location" => method&.source_location,
            "prepare_method_valid" => method && prepare_method_valid?(method, dispatch == "resolver" ? 2 : 1),
            "prepare_method_dispatch" => dispatch,
            "ignored_by_next" => next_by_default? ? methods_ignored_by_next(argument, field) : []
          }
        end

        # `Execution::Next` prepares and loads arguments before there is an object or a resolver to call.
        def methods_ignored_by_next(argument, field)
          prepare = prepare_value(argument.prepare) unless relay_classic?(field.resolver)
          load = instance_method(field.resolver, "load_#{argument.keyword}") if field.resolver
          [prepare, (load.name.to_s if load && !built_in?(load.owner))].compact
        end

        def prepare_method(prepare, field, receiver)
          return [nil, nil] unless prepare

          object_method = public_instance_method(receiver, prepare)
          return [object_method, "object"] if object_method
          return [nil, nil] unless field.resolver && Gem::Version.new(GraphQL::VERSION) >= OWNER_PREPARE_VERSION

          [field.resolver.public_method(prepare), "resolver"]
        rescue NameError
          [nil, nil]
        end

        def required_nullable?(argument)
          owner = argument.owner
          return false unless owner.respond_to?(:validators)

          owner.validators.any? do |validator|
            next false unless validator.is_a?(GraphQL::Schema::Validator::RequiredValidator)

            names = Array(validator.instance_variable_get(:@one_of))
            # GraphQL-Ruby 2.6.3 and later name the keyword, which `as:` changes.
            names.one? && (names.first == argument.keyword ||
              GraphQL::Schema::Member::BuildType.camelize(names.first.to_s) == argument.graphql_name)
          end
        end

        def public_instance_method(owner, name)
          owner.public_instance_method(name)
        rescue NameError
          nil
        end

        def prepare_method_valid?(method, positional_count)
          parameters = method.parameters
          required = parameters.count { |kind, _name| kind == :req }
          optional = parameters.count { |kind, _name| kind == :opt }
          accepts_rest = parameters.any? { |kind, _name| kind == :rest }
          required_keywords = parameters.any? { |kind, _name| kind == :keyreq }
          maximum_valid = accepts_rest || positional_count <= required + optional
          !required_keywords && required <= positional_count && maximum_valid
        end

        def callback_methods(resolver)
          return {} unless resolver

          names = %i[ready? authorized?]
          names += %i[subscribe update] if calls_subscription_hooks?(resolver)
          names.to_h { |name| [name.to_s, instance_method(resolver, name)] }.compact
        end

        def calls_subscription_hooks?(resolver)
          resolver < GraphQL::Schema::Subscription &&
            resolver.instance_method(:resolve).owner == GraphQL::Schema::Subscription
        end

        def method_metadata(owner, name, resolver_class)
          resolver = instance_method(owner, name) unless resolver_class && name == :resolve && !resolves?(resolver_class)
          callbacks = callback_methods(resolver_class)
          {
            "resolver_source_location" => resolver&.source_location,
            "resolver_signature" => method_signature(owner, name, resolver),
            "callback_source_locations" => callbacks.transform_values(&:source_location),
            "callback_signatures" => callbacks.transform_values do |method|
              method_signature(resolver_class, method.name, method)
            end
          }
        end

        def method_signature(owner, name, method)
          return unless method

          parameters = method.parameters
          {
            "visibility" => method_visibility(owner, name).to_s,
            "required_keywords" => parameters.filter_map { |kind, key| key.to_s if kind == :keyreq },
            "optional_keywords" => parameters.filter_map { |kind, key| key.to_s if kind == :key },
            "accepts_keyword_rest" => parameters.any? { |kind, _key| kind == :keyrest },
            "forbids_keywords" => parameters.any? { |kind, _key| kind == :nokey },
            "required_positionals" => parameters.count { |kind, _key| kind == :req },
            "optional_positionals" => parameters.count { |kind, _key| kind == :opt },
            "accepts_positional_rest" => parameters.any? { |kind, _key| kind == :rest }
          }
        end

        def method_visibility(owner, name)
          return :public if owner.public_method_defined?(name)
          return :protected if owner.protected_method_defined?(name)

          :private
        end

        def field_arguments(field)
          resolver = field.resolver
          if relay_classic?(resolver)
            return resolver.all_argument_definitions.reject { |argument| argument.keyword == :client_mutation_id }
          end

          # GraphQL-Ruby removes them, like the extras that an extension adds, before it calls the resolver.
          connection = field.extensions.any?(GraphQL::Schema::Field::ConnectionExtension)
          field.arguments.values.reject { |argument| connection && CONNECTION_KEYWORDS.include?(argument.keyword) }
        end

        def relay_classic?(resolver)
          defined?(GraphQL::Schema::RelayClassicMutation) && resolver && resolver < GraphQL::Schema::RelayClassicMutation
        end

        # The methods of the application's extensions, with the keywords that GraphQL-Ruby passes to them.
        def extension_methods(field)
          many = "s" if next_by_default?
          resolve = ["object#{many}", "arguments", "context"]
          keywords = {resolve: resolve, after_resolve: [*resolve, "value#{many}", "memo"]}
          field.extensions.map(&:class).uniq.product(keywords.keys).filter_map do |extension, name|
            method = extension.instance_method(name)
            next if extension.name.nil? || method.owner.name.to_s.start_with?("GraphQL::Schema::")

            {
              "owner" => extension.name, "name" => name.to_s, "keywords" => keywords.fetch(name),
              "source_location" => method.source_location, "signature" => method_signature(extension, name, method)
            }
          end
        end

        def custom_resolve?(extension)
          !extension.method(:resolve).owner.name.to_s.start_with?("GraphQL::Schema::")
        end

        def orphan_members
          return [] unless @source_index

          referenced = reflected_types.flat_map do |type|
            type["fields"].filter_map { |field| field["resolver_class"] }
          end
          candidates = @source_index.types.filter_map do |definition|
            next if definition.confidence == :dynamic
            next unless resolver_namespace?(definition.owner)
            next unless resolver_class?(definition.owner)
            next unless resolves?(constantize(definition.owner))

            definition.owner
          end
          candidates = candidates.uniq
          candidates.reject! { |name| abstract_with_subclass?(name, candidates) }
          candidates - referenced.uniq
        end

        def resolver_class?(name)
          constant = constantize(name)
          constant < GraphQL::Schema::Resolver || constant < GraphQL::Schema::Mutation
        rescue NameError
          false
        end

        # GraphQL-Ruby's own `resolve` only raises. A class may instead override one of the methods that call it.
        def resolves?(resolver)
          resolver.instance_method(:resolve).owner != GraphQL::Schema::Resolver ||
            RESOLVE_CALLERS.any? { |name| (method = instance_method(resolver, name)) && !built_in?(method.owner) }
        end

        def resolver_namespace?(name)
          name.match?(/(?:\A|::)(?:Mutations|Resolvers)::/)
        end

        def abstract_with_subclass?(name, candidates)
          return false unless @abstract_classes.include?(name)

          parent = constantize(name)
          candidates.any? { |candidate| candidate != name && constantize(candidate) < parent }
        rescue NameError
          false
        end

        def constantize(name)
          name.split("::").reduce(Object) { |namespace, part| namespace.const_get(part, false) }
        end

        def instance_method(owner, method_name)
          owner.instance_method(method_name)
        rescue NameError
          nil
        end

        def configured_hash_key(value)
          value if value.is_a?(String) || value.is_a?(Symbol)
        end

        def json_value(value)
          case value
          when Hash then value.to_h { |key, item| [key.to_s, json_value(item)] }
          when Array then value.map { |item| json_value(item) }
          when Float then value.finite? ? value : value.to_s
          when String, Integer, TrueClass, FalseClass, NilClass then value
          else value.to_s
          end
        end

        def source_field_options(owner, graphql_name)
          return {} unless @source_index

          @source_fields ||= @source_index.fields.reverse.to_h { |field| [[field.owner, field.graphql_name], field] }
          @source_fields[[owner, graphql_name]]&.options || {}
        end

        def member_value(member, name)
          return member.public_send(name) if member.respond_to?(name)

          member.instance_variable_get("@#{name}")
        end

        def constant_source_location(name)
          return unless name

          Object.const_source_location(name)
        rescue NameError
          nil
        end

        def constant_name(value)
          value.respond_to?(:name) ? value.name : value&.to_s
        end

        def underlying_object_class(owner)
          return unless owner.is_a?(Class) && owner < GraphQL::Schema::Object && owner.respond_to?(:object_class)

          object_class = owner.object_class
          return unless object_class.is_a?(Class) && object_class.name && !(object_class <= Hash)

          # Active Record defines the methods of the columns when the first record is made.
          object_class.define_attribute_methods if object_class.respond_to?(:define_attribute_methods)
          object_class
        rescue StandardError
          nil
        end

        def prepare_value(value)
          value.is_a?(Symbol) ? value.to_s : (value if value.is_a?(String))
        end

        def built_in?(type)
          type.name&.start_with?("GraphQL::")
        end

        def type_kind(type)
          type.kind.name
        rescue NoMethodError
          type.class.name.split("::").last.upcase
        end

        def supported_type?(type)
          %w[OBJECT INTERFACE INPUT_OBJECT UNION ENUM].include?(type_kind(type))
        end

        def reflectable_type?(type)
          supported_type?(type) && !type.graphql_name.start_with?("__")
        end

        def owned_field?(field, type)
          return true if field.owner == type

          field.owner < GraphQL::Schema::Mutation && !built_in?(field.owner)
        end
      end
    end
  end
end
