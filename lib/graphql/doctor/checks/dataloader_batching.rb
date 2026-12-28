# frozen_string_literal: true

require_relative "base"

module GraphQL
  module Doctor
    module Checks
      class DataloaderBatching < Base
        def call(field)
          return [] unless field.status == :matched && (item = field.runtime["per_object_method"])

          method = method_at(item["source_location"], name: item["name"], singleton: item["singleton"])
          return [] unless method&.dataloads

          target = item.values_at("owner", "name").join(item["singleton"] ? "." : "#")
          [diagnostic(
            "GQLD206",
            "`#{target}` loads for one object at a time, because `Execution::Next` waits for each call; " \
            "use `resolve_batch: true` and load for all objects at once",
            field.source.definition_location,
            fingerprint: [item["owner"], field.source.graphql_name, "GQLD206"].join(":")
          )].compact
        end
      end
    end
  end
end
