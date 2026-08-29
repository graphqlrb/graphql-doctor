# frozen_string_literal: true

module GraphQL
  module Doctor
    module Source
      module NameMangler
        module_function

        def graphql_name(ruby_name)
          string = ruby_name.to_s
          return string if string == "_" || !string.include?("_")

          camelized = string.split("_").map(&:capitalize).join
          camelized[0] = camelized[0].downcase
          prefix = string[/\A_+/]
          prefix ? "#{prefix}#{camelized}" : camelized
        end

        def keyword(ruby_name, loads: nil, as: nil)
          return as.to_sym if as

          name = ruby_name.to_s
          return name.delete_suffix("_ids").sub(/([^s])\z/, "\\1s").to_sym if loads && name.end_with?("_ids")
          return name.delete_suffix("_id").to_sym if loads && name.end_with?("_id")

          name.to_sym
        end
      end
    end
  end
end
