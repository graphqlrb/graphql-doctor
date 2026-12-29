# frozen_string_literal: true

require "set"
require_relative "base"

module GraphQL
  module Doctor
    module Checks
      class ArgumentKeywordMatch < Base
        def call(field)
          return [] unless field.status == :matched

          owner, _name, method = method_target(field)
          expected = expected_keywords(field)
          diagnostics = class_method_diagnostics(field, expected) + ignored_diagnostics(field) + extension_diagnostics(field)
          return diagnostics.compact unless method && !method.dynamic

          diagnostics.concat(argument_diagnostics(field, method, expected))
          diagnostics.concat(extra_diagnostics(field, method, expected))
          diagnostics.concat(prepare_diagnostics(field))
          diagnostics.concat(callback_diagnostics(field, owner, expected))
          diagnostics.compact
        end

        private

        def class_method_diagnostics(field, expected)
          method = class_method(field)
          return [] unless method&.visibility == :public

          names = field.runtime["class_method"]["positionals"]
          accepted = method.required_positionals + method.optional_positionals
          keywords_only = method.dup.tap do |copy|
            copy.required_positionals = [method.required_positionals - names.length, 0].max
            copy.optional_positionals = [accepted - names.length, 0].max - copy.required_positionals
          end
          diagnostics = argument_diagnostics(field, keywords_only, expected)
          diagnostics.concat(extra_diagnostics(field, keywords_only, expected))
          if accepted < names.length && !method.accepts_positional_rest
            diagnostics << class_method_positionals(field, method)
          end
          diagnostics
        end

        def extension_diagnostics(field)
          field.runtime.fetch("extension_methods", []).filter_map do |item|
            next unless extensions_checked.add?(item.values_at("owner", "name"))

            method = reflected_method(
              item["owner"],
              item["name"].to_sym,
              source_location: item["source_location"],
              signature: item["signature"],
              fallback_location: field.source.definition_location
            )
            keywords = item["keywords"].map(&:to_sym)
            next if compatible_callback?(method, always: keywords, maybe: [], added: [], extras: [])

            diagnostic(
              "GQLD307",
              "Extension method `#{item['owner']}##{item['name']}` must accept #{item['keywords'].map { |name| "`#{name}:`" }.join(', ')}",
              method.location,
              fingerprint: [item["owner"], "GQLD307", item["name"]].join(":")
            )
          end
        end

        # Every field can have the same extension, for example one that a gem adds to all mutations.
        def extensions_checked = @extensions_checked ||= Set.new

        def ignored_diagnostics(field)
          field.runtime.fetch("arguments", []).flat_map do |argument|
            argument.fetch("ignored_by_next", []).map do |name|
              advice = name == argument["prepare"] ? "pass a proc to `prepare:`" : "load it in `object_from_id` or `resolve`"
              diagnostic(
                "GQLD205",
                "`#{name}` is not called for `#{argument['graphql_name']}`, because `Execution::Next` is the default " \
                "of the schema; #{advice}",
                source_argument(field, argument)&.definition_location || field.source.definition_location,
                fingerprint: [field.source.owner, field.source.graphql_name, "GQLD205", argument["keyword"], name].join(":")
              )
            end
          end
        end

        def class_method_positionals(field, method)
          names = field.runtime["class_method"]["positionals"]
          diagnostic(
            "GQLD302",
            "Class method `#{method_label(method)}` must accept #{names.length} positional " \
            "#{names.one? ? 'argument' : 'arguments'}: #{names.join(' and ')}",
            method.location,
            fingerprint: fingerprint(field, "GQLD302", "class positional")
          )
        end

        def expected_keywords(field)
          always = []
          maybe = []
          added = []
          field.runtime.fetch("arguments", []).each do |argument|
            source = source_argument(field, argument)
            present = argument.fetch("required", argument["non_null"]) || argument["has_default"] ||
                      source&.required == :nullable
            (present ? always : maybe) << argument["keyword"].to_sym
            added << argument["keyword"].to_sym if field.runtime["extension_resolves"] && !source
          end
          {always: always, maybe: maybe, added: added, extras: field.runtime.fetch("extras", []).map(&:to_sym)}
        end

        def argument_diagnostics(field, method, expected)
          return [] if takes_keywords_as_hash?(method, expected)

          accepted = method.required_keywords + method.optional_keywords
          expected_arguments = expected[:always] + expected[:maybe]
          diagnostics = []
          unless accepts_any_keyword?(method)
            (expected_arguments - expected[:added] - accepted).each do |keyword|
              diagnostics << missing_keyword(field, method, keyword)
            end
            if @config.check_enabled?("GQLD305")
              (method.optional_keywords - expected_arguments - expected[:extras]).each do |keyword|
                diagnostics << unexpected_optional(field, method, keyword)
              end
            end
          end
          # An extension can add the keyword, which a method shows with `**`.
          unless accepts_any_keyword?(method) && field.runtime["extension_resolves"]
            (method.required_keywords - expected_arguments - expected[:extras]).each do |keyword|
              diagnostics << unexpected_required(field, method, keyword, expected_arguments)
            end
          end
          (expected[:maybe] & method.required_keywords).each do |keyword|
            diagnostics << required_optional(field, method, keyword)
          end
          diagnostics << required_positional(field, method) if method.required_positionals.to_i.positive?
          diagnostics
        end

        def extra_diagnostics(field, method, expected)
          return [] if accepts_any_keyword?(method) || takes_keywords_as_hash?(method, expected)

          extras = expected[:extras]
          accepted = method.required_keywords + method.optional_keywords
          (extras - accepted).filter_map do |extra|
            diagnostic(
              "GQLD306",
              "GraphQL extra `#{extra}:` is not accepted by `#{method_label(method)}`",
              field.source.definition_location,
              fingerprint: fingerprint(field, "GQLD306", extra)
            )
          end
        end

        def prepare_diagnostics(field)
          field.runtime.fetch("arguments", []).filter_map do |argument|
            name = argument["prepare"]
            next if name.nil? || argument.fetch("ignored_by_next", []).include?(name)

            owner, method, positional_count = prepare_target(field, argument, name)
            next if valid_prepare?(method, positional_count, argument)

            source = source_argument(field, argument)
            diagnostic(
              "GQLD205",
              "Prepare method `#{owner}##{name}` must exist and accept one value plus optional context",
              source&.definition_location || field.source.definition_location,
              fingerprint: fingerprint(field, "GQLD205", name)
            )
          end
        end

        def prepare_target(field, argument, name)
          source_location = argument["prepare_source_location"]
          case argument["prepare_method_dispatch"]
          when "object"
            owner = field.runtime["receiver"] || field.runtime["owner"]
            [owner, find_method(owner, name, source_location: source_location), 1]
          when "resolver"
            owner = field.runtime["resolver_class"]
            [owner, find_singleton_method(owner, name, source_location: source_location), 2]
          when nil
            if argument.key?("prepare_method_dispatch")
              return [field.runtime["resolver_class"] || field.runtime["owner"], nil, 0]
            end

            legacy_prepare_target(field, name, source_location)
          end
        end

        def legacy_prepare_target(field, name, source_location)
          owner = field.runtime["resolver_class"] || field.runtime["owner"]
          method = if field.runtime["resolver_class"]
                     find_singleton_method(owner, name, source_location: source_location)
                   else
                     find_method(owner, name, source_location: source_location)
                   end
          [owner, method, field.runtime["resolver_class"] ? 2 : 1]
        end

        def callback_diagnostics(field, owner, expected)
          return [] unless field.runtime["resolver_class"]

          locations = field.runtime.fetch("callback_source_locations", {})
          signatures = field.runtime.fetch("callback_signatures", {})
          (%i[ready? authorized?] | locations.keys.map(&:to_sym)).filter_map do |name|
            method = reflected_method(
              owner,
              name,
              source_location: locations[name.to_s],
              signature: signatures[name.to_s],
              fallback_location: field.source.definition_location
            )
            next unless method && !method.dynamic
            next if compatible_callback?(method, expected)

            diagnostic(
              "GQLD307",
              "Callback `#{owner}##{name}` has an incompatible GraphQL argument signature",
              method.location,
              fingerprint: fingerprint(field, "GQLD307", name)
            )
          end
        end

        def compatible_callback?(method, expected)
          return true if takes_keywords_as_hash?(method, expected)

          accepted = method.required_keywords + method.optional_keywords
          expected_keywords = expected[:always] + expected[:maybe] + expected[:extras]
          missing = accepts_any_keyword?(method) ? [] : expected_keywords - accepted
          unexpected = method.required_keywords - expected_keywords
          missing.empty? && unexpected.empty? && !expected[:maybe].intersect?(method.required_keywords) &&
            method.required_positionals.to_i.zero?
        end

        # Ruby passes keywords as one Hash to a method that declares none, if there is at least one.
        def takes_keywords_as_hash?(method, expected)
          method.required_positionals.to_i == 1 && !method.forbids_keywords && !method.accepts_keyword_rest &&
            (method.required_keywords + method.optional_keywords).empty? &&
            (expected[:always] + expected[:extras] - expected[:added]).any?
        end

        # Ruby passes keywords as one Hash to a method that declares none.
        def accepts_any_keyword?(method)
          method.accepts_keyword_rest || (
            !method.forbids_keywords && (method.required_keywords + method.optional_keywords).empty? &&
            method.required_positionals.to_i.zero? &&
            (method.optional_positionals.to_i.positive? || method.accepts_positional_rest)
          )
        end

        def accepts_positionals?(method, count)
          required = method.required_positionals || method.positionals.length
          required <= count && (method.accepts_positional_rest || count <= required + method.optional_positionals.to_i)
        end

        def valid_prepare_method?(method, positional_count)
          method && method.visibility == :public && method.required_keywords.empty? &&
            accepts_positionals?(method, positional_count)
        end

        def valid_prepare?(method, positional_count, argument)
          runtime_valid = argument["prepare_method_valid"]
          return runtime_valid unless runtime_valid.nil?
          return method.visibility == :public if method&.dynamic
          return valid_prepare_method?(method, positional_count) if method
          return argument["prepare_method_valid"] if argument.key?("prepare_method_valid")

          argument["prepare_source_location"]
        end

        def missing_keyword(field, method, keyword)
          source = runtime_argument_source(field, keyword)
          accepted = method.required_keywords + method.optional_keywords
          suggestion = if source&.loads && accepted.include?(source.ruby_name)
                         source.ruby_name
                       else
                         nearest(accepted, keyword)
                       end
          message = "GraphQL keyword `#{keyword}:` is not accepted by `#{method_label(method)}`"
          if source&.loads
            message = "GraphQL argument `#{source.graphql_name}` is passed to Ruby as `#{keyword}:` after `loads:`"
          end
          suggestion_message = "Did you mean `#{keyword}:` instead of `#{suggestion}:`?" if suggestion
          diagnostic(
            "GQLD301",
            message,
            method.parameter_locations[suggestion] || source&.definition_location || field.source.definition_location,
            suggestions: suggestion_message ? [Suggestion.new(message: suggestion_message)] : [],
            fingerprint: fingerprint(field, "GQLD301", keyword)
          )
        end

        def unexpected_required(field, method, keyword, expected)
          suggestion = nearest(expected, keyword)
          source_argument = field.source.arguments.find { |argument| argument.ruby_name == keyword }
          loads_note = source_argument&.loads ? " (after `loads:` conversion)" : ""
          diagnostic(
            "GQLD302",
            "Required Ruby keyword `#{keyword}:` of `#{method_label(method)}` has no GraphQL argument#{loads_note}",
            method.parameter_locations.fetch(keyword, method.location),
            suggestions: suggestion ? [Suggestion.new(message: "Did you mean `#{suggestion}:`?")] : [],
            fingerprint: fingerprint(field, "GQLD302", keyword)
          )
        end

        def required_optional(field, method, keyword)
          suggestion = "Use `#{keyword}: nil`, add a GraphQL default, or accept `**arguments`."
          diagnostic(
            "GQLD303",
            "GraphQL keyword `#{keyword}:` may be omitted but `#{method_label(method)}` requires it",
            method.parameter_locations.fetch(keyword, method.location),
            suggestions: [Suggestion.new(message: suggestion)],
            fingerprint: fingerprint(field, "GQLD303", keyword)
          )
        end

        def unexpected_optional(field, method, keyword)
          diagnostic(
            "GQLD305",
            "Optional Ruby keyword `#{keyword}:` has no known GraphQL argument",
            method.parameter_locations.fetch(keyword, method.location),
            fingerprint: fingerprint(field, "GQLD305", keyword)
          )
        end

        def required_positional(field, method)
          return class_method_positionals(field, method) if method.singleton

          count = method.required_positionals
          noun = count == 1 ? "argument" : "arguments"
          diagnostic(
            "GQLD302",
            "Resolver method `#{method_label(method)}` requires #{count} positional #{noun}, but GraphQL passes keywords only",
            method.location || field.source.definition_location,
            fingerprint: fingerprint(field, "GQLD302", "positional")
          )
        end

        def method_label(method) = "#{method.owner}#{method.singleton ? '.' : '#'}#{method.name}"

        def source_argument(field, runtime_argument)
          candidates = field.source.arguments
          if field.runtime["resolver_class"]
            candidates += resolver_arguments.fetch(field.runtime["resolver_class"], [])
          end
          candidates.find do |argument|
            argument.graphql_name == runtime_argument["graphql_name"] ||
              argument.ruby_name.to_s == runtime_argument["keyword"]
          end
        end

        def resolver_arguments
          @resolver_arguments ||= @source_index.arguments.select { |argument| argument.field_name.nil? }.group_by(&:owner)
        end

        def runtime_argument_source(field, keyword)
          runtime = field.runtime.fetch("arguments", []).find { |argument| argument["keyword"] == keyword.to_s }
          runtime && source_argument(field, runtime)
        end

        def nearest(candidates, keyword)
          candidates.min_by { |candidate| levenshtein(candidate.to_s, keyword.to_s) }.then do |candidate|
            candidate if candidate && levenshtein(candidate.to_s, keyword.to_s) <= 2
          end
        end

        def levenshtein(left, right)
          row = (0..right.length).to_a
          left.each_char.with_index(1) do |left_char, index|
            previous = row
            row = [index]
            right.each_char.with_index(1) do |right_char, other_index|
              row << [row[-1] + 1, previous[other_index] + 1,
                      previous[other_index - 1] + (left_char == right_char ? 0 : 1)].min
            end
          end
          row.last
        end

        def fingerprint(field, code, detail)
          [receiver(field), field.source.graphql_name, code, detail].join(":")
        end
      end
    end
  end
end
