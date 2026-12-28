# frozen_string_literal: true

module GraphQL
  module Doctor
    module IR
      TypeDefinition = Struct.new(:owner, :superclass, :kind, :location, :confidence, keyword_init: true)
      FieldDefinition = Struct.new(
        :owner, :graphql_name, :ruby_name, :type_expression, :options, :arguments,
        :block_location, :definition_location, :confidence,
        keyword_init: true
      )
      ArgumentDefinition = Struct.new(
        :owner, :field_name, :graphql_name, :ruby_name, :type_expression, :required,
        :default_value, :loads, :as, :prepare, :extras, :definition_location, :confidence,
        keyword_init: true
      )
      MethodDefinition = Struct.new(
        :owner, :name, :visibility, :singleton, :required_keywords, :optional_keywords,
        :keyword_defaults, :accepts_keyword_rest, :forbids_keywords, :positionals,
        :location, :parameter_locations, :dynamic, :required_positionals, :optional_positionals,
        :accepts_positional_rest, :dataloads,
        keyword_init: true
      )
      InterfaceImplementation = Struct.new(:owner, :interface, :location, keyword_init: true)
      MutationRegistration = Struct.new(:owner, :mutation, :location, keyword_init: true)
      DynamicDefinition = Struct.new(:owner, :kind, :reason, :location, keyword_init: true)
      SourceComment = Struct.new(:text, :location, keyword_init: true)
    end
  end
end
