# frozen_string_literal: true

module GraphQL
  module Doctor
    module Suppression
      PATTERN = Regexp.new(
        "\\A#\\s*graphql-doctor:disable(?<file>-file)?\\s+(?<codes>GQLD\\d+(?:[\\s,]+GQLD\\d+)*)" \
        "(?:\\s*(?:--|:)\\s*(?<reason>\\S.*))?\\s*\\z"
      )

      module_function

      def filter(diagnostics, comments, require_reason: false)
        rules = comments.filter_map { |comment| rule(comment, require_reason) }
        diagnostics.reject do |diagnostic|
          rules.any? do |candidate|
            candidate[:path] == diagnostic.location.path &&
              candidate[:codes].include?(diagnostic.code) &&
              (candidate[:file] || candidate[:line] == diagnostic.location.start_line)
          end
        end
      end

      def rule(comment, require_reason)
        match = PATTERN.match(comment.text)
        return unless match
        return if match[:file] && comment.location.start_line != 1
        return if require_reason && match[:reason].to_s.empty?

        {
          file: !match[:file].nil?,
          codes: match[:codes].scan(/GQLD\d+/),
          path: comment.location.path,
          line: comment.location.start_line
        }
      end
    end
  end
end
