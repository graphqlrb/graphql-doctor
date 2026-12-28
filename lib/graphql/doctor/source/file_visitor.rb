# frozen_string_literal: true

require_relative "index"
require_relative "name_mangler"

module GraphQL
  module Doctor
    module Source
      class FileVisitor < Prism::Visitor
        LOOP_METHODS = %i[each map collect filter select reject times upto downto].freeze

        attr_reader :index

        def initialize(path:, source:, comments: [])
          super()
          @path = path
          @source = source
          @owners = []
          @visibilities = [:public]
          @dynamic_reason = nil
          @current_field = nil
          @forced_visibility = nil
          @singleton_depth = 0
          @index = Index.new(comments: comments.map { |comment| source_comment(comment) })
        end

        def visit_class_node(node)
          visit_namespace(node, :class)
        end

        def visit_module_node(node)
          visit_namespace(node, :module)
        end

        def visit_if_node(node)
          with_dynamic(:conditional) { super }
        end

        def visit_unless_node(node)
          with_dynamic(:conditional) { super }
        end

        def visit_case_node(node)
          with_dynamic(:conditional) { super }
        end

        def visit_while_node(node)
          with_dynamic(:loop) { super }
        end

        def visit_until_node(node)
          with_dynamic(:loop) { super }
        end

        def visit_for_node(node)
          with_dynamic(:loop) { super }
        end

        def visit_singleton_class_node(node)
          return unless owner && node.expression.is_a?(Prism::SelfNode)

          @singleton_depth += 1
          @visibilities << :public
          begin
            visit(node.body) if node.body
          ensure
            @visibilities.pop
            @singleton_depth -= 1
          end
        end

        # `private` in a block, such as `included do`, does not apply to the methods after the block.
        def visit_block_node(node)
          @visibilities << visibility
          super
        ensure
          @visibilities.pop
        end

        def visit_call_node(node)
          if field_receiver?(node.receiver)
            return visit_visibility(node) if %i[private protected public].include?(node.name)
            return visit_class_visibility(node) if %i[private_class_method public_class_method].include?(node.name)
          end
          return with_dynamic(:loop) { super } if LOOP_METHODS.include?(node.name) && node.block
          return visit_schema_dsl(node) if %i[field argument implements].include?(node.name)

          case node.name
          when :include, :extend then record_dynamic(node, node.name)
          else
            record_dynamic(node, :field) if node.name.to_s.end_with?("_field")
            node.block ? with_dynamic(:metaprogramming) { super } : super
          end
        end

        def visit_def_node(node)
          parameters = node.parameters
          required = []
          optional = []
          defaults = {}
          parameter_locations = {}

          Array(parameters&.keywords).each do |parameter|
            name = parameter.name
            parameter_locations[name] = parameter_location(parameter.name_loc)
            if parameter.is_a?(Prism::RequiredKeywordParameterNode)
              required << name
            else
              optional << name
              defaults[name] = parameter.value.slice
            end
          end

          rest = parameters&.keyword_rest
          @index.method_definitions << IR::MethodDefinition.new(
            owner: owner,
            name: node.name,
            visibility: @forced_visibility || visibility,
            singleton: !node.receiver.nil? || @singleton_depth.positive?,
            required_keywords: required,
            optional_keywords: optional,
            keyword_defaults: defaults,
            accepts_keyword_rest: rest.is_a?(Prism::KeywordRestParameterNode),
            forbids_keywords: rest.is_a?(Prism::NoKeywordsParameterNode),
            positionals: positional_parameters(parameters),
            required_positionals: positional_count(parameters, :requireds) + positional_count(parameters, :posts),
            optional_positionals: positional_count(parameters, :optionals),
            accepts_positional_rest: parameters&.rest.is_a?(Prism::RestParameterNode),
            location: location(node.name_loc),
            parameter_locations: parameter_locations,
            dynamic: !!@dynamic_reason || rest.is_a?(Prism::ForwardingParameterNode),
            dataloads: node.slice.include?("dataload") && dataloads?(node)
          )
        end

        private

        # `dataloader` and the helpers of GraphQL-Ruby such as `dataload_association`.
        def dataloads?(node)
          (node.is_a?(Prism::CallNode) && node.name.start_with?("dataload")) ||
            node.compact_child_nodes.any? { |child| dataloads?(child) }
        end

        def visit_schema_dsl(node)
          return visit_children(node) unless dsl_call?(node)

          case node.name
          when :field then visit_field(node)
          when :argument then visit_argument(node)
          when :implements then visit_implements(node)
          end
        end

        def visit_namespace(node, kind)
          path = constant_path(node.constant_path)
          previous_singleton_depth = @singleton_depth
          @singleton_depth = 0
          @owners << path
          @visibilities << :public
          @index.types << IR::TypeDefinition.new(
            owner: owner,
            superclass: node.respond_to?(:superclass) ? node.superclass&.slice : nil,
            kind: kind,
            location: location(node.constant_path.location),
            confidence: @dynamic_reason ? :dynamic : :certain
          )
          visit(node.body) if node.body
        ensure
          @visibilities.pop
          @owners.pop
          @singleton_depth = previous_singleton_depth
        end

        def visit_field(node)
          arguments = Array(node.arguments&.arguments)
          name_node = arguments[0]
          return record_dynamic(node, :field, @dynamic_reason || :non_literal_name) unless literal_name(name_node)

          field = IR::FieldDefinition.new(
            owner: owner,
            graphql_name: NameMangler.graphql_name(literal_name(name_node)),
            ruby_name: literal_name(name_node).to_sym,
            type_expression: arguments[1]&.slice,
            options: keyword_options(arguments),
            arguments: [],
            block_location: node.block && location(node.block.location),
            definition_location: name_location(name_node),
            confidence: @dynamic_reason ? :dynamic : :certain
          )
          @index.fields << field
          record_dynamic(node, :field) if @dynamic_reason

          previous = @current_field
          @current_field = field
          visit_children(node)
          field.arguments.concat(@index.arguments.select do |argument|
            argument.owner == field.owner && argument.field_name == field.ruby_name
          end)
        ensure
          @current_field = previous
        end

        def visit_argument(node)
          arguments = Array(node.arguments&.arguments)
          name_node = arguments[0]
          return record_dynamic(node, :argument, @dynamic_reason || :non_literal_name) unless literal_name(name_node)

          options = keyword_options(arguments)
          required = options.fetch(:required, true)
          definition = IR::ArgumentDefinition.new(
            owner: owner,
            field_name: @current_field&.ruby_name,
            graphql_name: NameMangler.graphql_name(literal_name(name_node)),
            ruby_name: literal_name(name_node).to_sym,
            type_expression: arguments[1]&.slice,
            required: required,
            default_value: options.fetch(:default_value, :no_default),
            loads: options[:loads],
            as: options[:as],
            prepare: options[:prepare],
            extras: options.fetch(:extras, []),
            definition_location: name_location(name_node),
            confidence: @dynamic_reason ? :dynamic : :certain
          )
          @index.arguments << definition
          record_dynamic(node, :argument) if @dynamic_reason
          visit_children(node)
        end

        def visit_implements(node)
          Array(node.arguments&.arguments).each do |argument|
            @index.interfaces << IR::InterfaceImplementation.new(
              owner: owner, interface: argument.slice, location: location(argument.location)
            )
          end
          record_dynamic(node, :implements) if @dynamic_reason
          visit_children(node)
        end

        def visit_visibility(node)
          definitions = Array(node.arguments&.arguments).grep(Prism::DefNode)
          if definitions.any?
            previous = @forced_visibility
            @forced_visibility = node.name
            definitions.each { |definition| visit(definition) }
            @forced_visibility = previous
            return
          end

          names = Array(node.arguments&.arguments).filter_map { |argument| literal_name(argument)&.to_sym }
          if names.empty?
            @visibilities[-1] = node.name
          else
            @index.method_definitions.each do |method|
              next unless method.owner == owner && method.singleton == @singleton_depth.positive?

              method.visibility = node.name if names.include?(method.name)
            end
          end
        end

        def visit_class_visibility(node)
          visibility = node.name == :private_class_method ? :private : :public
          definitions = Array(node.arguments&.arguments).grep(Prism::DefNode)
          if definitions.any?
            previous = @forced_visibility
            @forced_visibility = visibility
            definitions.each { |definition| visit(definition) }
            @forced_visibility = previous
          end

          names = Array(node.arguments&.arguments).filter_map { |argument| literal_name(argument)&.to_sym }
          @index.method_definitions.each do |method|
            method.visibility = visibility if method.owner == owner && method.singleton && names.include?(method.name)
          end
        end

        def keyword_options(arguments)
          hash = arguments.find { |argument| argument.is_a?(Prism::KeywordHashNode) }
          return {} unless hash

          hash.elements.each_with_object({}) do |element, values|
            next unless element.is_a?(Prism::AssocNode)

            key = literal_name(element.key)&.to_sym
            values[key] = literal_value(element.value) if key
          end
        end

        def literal_value(node)
          case node
          when Prism::SymbolNode then node.unescaped.to_sym
          when Prism::StringNode then node.unescaped.scrub
          when Prism::TrueNode then true
          when Prism::FalseNode then false
          when Prism::NilNode then nil
          when Prism::IntegerNode, Prism::FloatNode then node.value
          when Prism::ArrayNode then node.elements.map { |element| literal_value(element) }
          else node.slice
          end
        end

        def literal_name(node)
          node.unescaped if node.is_a?(Prism::SymbolNode) || node.is_a?(Prism::StringNode)
        end

        def name_location(node)
          location(node.is_a?(Prism::SymbolNode) ? node.value_loc : node.content_loc)
        end

        def field_receiver?(receiver)
          receiver.nil? || receiver.is_a?(Prism::SelfNode)
        end

        def dsl_call?(node)
          owner && field_receiver?(node.receiver)
        end

        def positional_parameters(parameters)
          return [] unless parameters

          (parameters.requireds + parameters.optionals + parameters.posts).map do |parameter|
            parameter.respond_to?(:name) ? parameter.name : parameter.slice
          end
        end

        def positional_count(parameters, name)
          parameters ? parameters.public_send(name).length : 0
        end

        def constant_path(node)
          path = node.slice.delete_prefix("::")
          return path if @owners.empty? || node.slice.start_with?("::")
          return path if path == owner || path.start_with?("#{owner}::")

          owner_parts = owner.split("::")
          if path.split("::").first == owner_parts.last
            return (owner_parts[0...-1] + [path]).reject(&:empty?).join("::")
          end

          "#{owner}::#{path}"
        end

        def owner
          @owners.last
        end

        def visibility
          @visibilities.last
        end

        def with_dynamic(reason)
          previous = @dynamic_reason
          @dynamic_reason = reason
          yield
        ensure
          @dynamic_reason = previous
        end

        def record_dynamic(node, kind, reason = @dynamic_reason || :metaprogramming)
          @index.dynamics << IR::DynamicDefinition.new(
            owner: owner, kind: kind, reason: reason, location: location(node.location)
          )
        end

        def source_comment(comment)
          IR::SourceComment.new(text: comment.slice.scrub, location: location(comment.location))
        end

        def visit_children(node)
          node.each_child_node { |child| visit(child) }
        end

        def parameter_location(prism_location)
          value = location(prism_location)
          return value unless @source.byteslice(prism_location.end_offset - 1, 1) == ":"

          Location.new(**value.to_h, end_column: value.end_column - 1, end_offset: value.end_offset - 1)
        end

        def location(prism_location)
          Location.from_prism(@path, prism_location)
        end
      end
    end
  end
end
