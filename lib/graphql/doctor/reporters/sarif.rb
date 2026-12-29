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
          @sources = {}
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
            "informationUri" => "https://github.com/graphqlrb/graphql-doctor",
            "rules" => diagnostics.map(&:code).uniq.map do |code|
              {
                "id" => code,
                "shortDescription" => {"text" => title(code)},
                "helpUri" => "https://github.com/graphqlrb/graphql-doctor/blob/main/docs/diagnostics/#{code}.md"
              }
            end
          }
        end

        def title(code)
          File.foreach(File.expand_path("../../../../docs/diagnostics/#{code}.md", __dir__), chomp: true).first.delete_prefix("# #{code}: ")
        end

        def result(diagnostic)
          location = diagnostic.location
          start_column, end_column = code_units_columns(location)
          {
            "ruleId" => diagnostic.code,
            "level" => {"error" => "error", "warning" => "warning", "info" => "note"}.fetch(diagnostic.severity),
            "message" => {"text" => diagnostic.message_with_advice},
            "locations" => [{
              "physicalLocation" => {
                "artifactLocation" => {"uri" => location.path},
                "region" => {
                  "startLine" => location.start_line,
                  "startColumn" => start_column + 1,
                  "endLine" => location.end_line,
                  "endColumn" => end_column + 1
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

        def code_units_columns(location)
          source = @sources[location.path] ||= Prism.parse(File.binread(location.path)).source
          location.code_units_columns(Encoding::UTF_32LE, source: source)
        rescue SystemCallError
          [location.start_column, location.end_column]
        end
      end
    end
  end
end
