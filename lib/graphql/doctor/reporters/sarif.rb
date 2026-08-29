# frozen_string_literal: true

require "digest"
require "json"

module GraphQL
  module Doctor
    module Reporters
      class Sarif
        SCHEMA = "https://json.schemastore.org/sarif-2.1.0.json"

        def initialize(io:, **)
          @io = io
        end

        def report(diagnostics)
          @io.puts JSON.pretty_generate(
            "version" => "2.1.0",
            "$schema" => SCHEMA,
            "runs" => [{
              "tool" => {"driver" => driver(diagnostics)},
              "columnKind" => "unicodeCodePoints",
              "results" => diagnostics.map { |diagnostic| result(diagnostic) }
            }]
          )
        end

        private

        def driver(diagnostics)
          {
            "name" => "graphql-doctor",
            "version" => VERSION,
            "informationUri" => "https://github.com/ydah/graphql-doctor",
            "rules" => diagnostics.uniq(&:code).map do |diagnostic|
              {
                "id" => diagnostic.code,
                "shortDescription" => {"text" => diagnostic.message.lines.first.chomp},
                "helpUri" => "https://github.com/ydah/graphql-doctor/blob/main/docs/diagnostics/#{diagnostic.code}.md"
              }
            end
          }
        end

        def result(diagnostic)
          location = diagnostic.location
          {
            "ruleId" => diagnostic.code,
            "level" => {"error" => "error", "warning" => "warning", "info" => "note"}.fetch(diagnostic.severity),
            "message" => {"text" => diagnostic.message},
            "locations" => [{
              "physicalLocation" => {
                "artifactLocation" => {"uri" => location.path},
                "region" => {
                  "startLine" => location.start_line,
                  "startColumn" => location.start_code_units_column(Encoding::UTF_32LE) + 1,
                  "endLine" => location.end_line,
                  "endColumn" => location.end_code_units_column(Encoding::UTF_32LE) + 1
                }
              }
            }],
            "partialFingerprints" => {"primaryLocationLineHash" => fingerprint(diagnostic)}
          }
        end

        def fingerprint(diagnostic)
          value = diagnostic.fingerprint || [diagnostic.code, diagnostic.location.path, diagnostic.message].join(":")
          Digest::SHA256.hexdigest(value)
        end
      end
    end
  end
end
