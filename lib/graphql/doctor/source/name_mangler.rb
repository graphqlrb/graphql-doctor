# frozen_string_literal: true

module GraphQL
  module Doctor
    module Source
      module NameMangler
        module_function

        def graphql_name(ruby_name)
          parts = ruby_name.to_s.split("_")
          parts.first + parts.drop(1).map(&:capitalize).join
        end

        def keyword(ruby_name, loads: nil, as: nil)
          return as.to_sym if as

          name = ruby_name.to_s
          return name.sub(/_ids\z/, "s").to_sym if loads && name.end_with?("_ids")
          return name.delete_suffix("_id").to_sym if loads && name.end_with?("_id")

          name.to_sym
        end
      end
    end
  end
end
