# frozen_string_literal: true

require "json"
require "graphql/doctor/reporters/github"
require "graphql/doctor/reporters/json"
require "graphql/doctor/reporters/sarif"
require "graphql/doctor/reporters/text"
require "stringio"
require "tmpdir"

RSpec.describe GraphQL::Doctor::Reporters do
  let(:location) do
    GraphQL::Doctor::Location.new(
      path: "app/graphql/query.rb", start_line: 3, end_line: 3,
      start_column: 4, end_column: 8, start_offset: 20, end_offset: 24
    )
  end
  let(:diagnostic) do
    GraphQL::Doctor::Diagnostic.new(
      code: "GQLD301", severity: "error", message: "Missing id:",
      location: location, fingerprint: "Query.user:GQLD301"
    )
  end

  it "writes machine-readable JSON" do
    io = StringIO.new
    described_class::Json.new(io: io).report([diagnostic])
    expect(JSON.parse(io.string).first).to include("code" => "GQLD301", "severity" => "error")
  end

  it "writes SARIF 2.1 with rules, locations, and fingerprints" do
    io = StringIO.new
    described_class::Sarif.new(io: io).report([diagnostic])
    sarif = JSON.parse(io.string)
    result = sarif.dig("runs", 0, "results", 0)

    expect(sarif).to include("version" => "2.1.0")
    expect(result).to include("ruleId" => "GQLD301", "level" => "error")
    expect(result.dig("locations", 0, "physicalLocation", "region")).to include("startColumn" => 5, "endColumn" => 9)
    expect(result.fetch("partialFingerprints")).not_to be_empty
  end

  it "describes the tool and each rule once in SARIF" do
    second = GraphQL::Doctor::Diagnostic.new(**diagnostic.to_h, location: location, message: "Missing name:\nmore")
    other = GraphQL::Doctor::Diagnostic.new(**diagnostic.to_h, location: location, code: "GQLD303")
    io = StringIO.new
    described_class::Sarif.new(io: io).report([diagnostic, second, other])

    expect(JSON.parse(io.string).dig("runs", 0, "tool", "driver")).to include(
      "name" => "graphql-doctor", "version" => GraphQL::Doctor::VERSION,
      "rules" => [
        a_hash_including("id" => "GQLD301", "shortDescription" => {"text" => "GraphQL keyword is not accepted"},
                         "helpUri" => a_string_ending_with("/GQLD301.md")),
        a_hash_including("id" => "GQLD303", "shortDescription" => {"text" => "Optional GraphQL argument is required by Ruby"})
      ]
    )
  end

  it "keeps a SARIF fingerprint while only the message changes, if the diagnostic has one" do
    digests = lambda do |fingerprint|
      items = %w[first second].map do |message|
        GraphQL::Doctor::Diagnostic.new(code: "GQLD301", severity: "error", message: message, location: location, fingerprint: fingerprint)
      end
      io = StringIO.new
      described_class::Sarif.new(io: io).report(items)
      JSON.parse(io.string).dig("runs", 0, "results").map { |result| result.dig("partialFingerprints", "primaryLocationLineHash") }
    end

    expect(digests.call("Query.user:GQLD301")).to match([/\A\h{64}\z/] * 2).and(satisfy { |digest| digest.uniq.one? })
    expect(digests.call(nil).uniq.length).to eq(2)
  end

  it "declares and emits Unicode code point columns in SARIF" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "unicode.rb")
      File.write(path, "名前value\n")
      unicode_location = GraphQL::Doctor::Location.new(
        path: path, start_line: 1, end_line: 1,
        start_column: 6, end_column: 11, start_offset: 6, end_offset: 11
      )
      item = GraphQL::Doctor::Diagnostic.new(
        code: diagnostic.code, severity: diagnostic.severity, message: diagnostic.message,
        location: unicode_location, fingerprint: diagnostic.fingerprint
      )
      io = StringIO.new

      described_class::Sarif.new(io: io).report([item])
      sarif = JSON.parse(io.string)
      expect(sarif.dig("runs", 0, "columnKind")).to eq("unicodeCodePoints")
      expect(sarif.dig("runs", 0, "results", 0, "locations", 0, "physicalLocation", "region")).to include(
        "startColumn" => 3, "endColumn" => 8
      )
    end
  end

  it "emits code point columns for non-UTF-8 Ruby source" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "shift_jis.rb")
      header = "# encoding: Shift_JIS\n".b
      line = "名前value\n".encode(Encoding::SHIFT_JIS)
      File.binwrite(path, header + line)
      unicode_location = GraphQL::Doctor::Location.new(
        path: path, start_line: 2, end_line: 2,
        start_column: 4, end_column: 9,
        start_offset: header.bytesize + 4, end_offset: header.bytesize + 9
      )
      item = GraphQL::Doctor::Diagnostic.new(
        code: diagnostic.code, severity: diagnostic.severity, message: diagnostic.message,
        location: unicode_location, fingerprint: diagnostic.fingerprint
      )
      io = StringIO.new

      described_class::Sarif.new(io: io).report([item])
      region = JSON.parse(io.string).dig(
        "runs", 0, "results", 0, "locations", 0, "physicalLocation", "region"
      )
      expect(region).to include("startColumn" => 3, "endColumn" => 8)
    end
  end

  it "writes GitHub Actions annotations" do
    io = StringIO.new
    described_class::Github.new(io: io).report([diagnostic])
    expect(io.string).to eq(
      "::error file=app/graphql/query.rb,line=3,col=5,title=GQLD301::Missing id:\n"
    )
  end

  it "tells how to fix the problem in annotations and SARIF" do
    item = GraphQL::Doctor::Diagnostic.new(
      code: "GQLD301", severity: "error", message: "Missing id:", location: location,
      suggestions: [GraphQL::Doctor::Suggestion.new(message: "Did you mean `id:`?")], notes: ["Since 2.6"]
    )
    annotations = StringIO.new
    sarif = StringIO.new
    described_class::Github.new(io: annotations).report([item])
    described_class::Sarif.new(io: sarif).report([item])

    expect(annotations.string).to end_with("::Missing id:%0ADid you mean `id:`?%0ASince 2.6\n")
    expect(JSON.parse(sarif.string).dig("runs", 0, "results", 0, "message", "text"))
      .to eq("Missing id:\nDid you mean `id:`?\nSince 2.6")
  end

  it "keeps human output stable against a golden file" do
    path = "spec/fixtures/broken_resolver.rb"
    line = File.binread(path).lines.first(3).sum(&:bytesize)
    location = GraphQL::Doctor::Location.new(
      path: path, start_line: 4, end_line: 4,
      start_column: 14, end_column: 19, start_offset: line + 14, end_offset: line + 19
    )
    suggestion = GraphQL::Doctor::Suggestion.new(message: "Use `title: nil` or add a GraphQL default.")
    item = GraphQL::Doctor::Diagnostic.new(
      code: "GQLD303", severity: "error",
      message: "GraphQL keyword `title:` may be omitted but `BrokenResolver#resolve` requires it",
      location: location, suggestions: [suggestion]
    )
    io = StringIO.new

    described_class::Text.new(io: io, color: false).report([item])
    expect(io.string).to eq(File.read("spec/golden/check_text.txt"))
  end

  it "colors each severity and prints notes" do
    output = %w[error warning info].map do |severity|
      item = GraphQL::Doctor::Diagnostic.new(
        code: "GQLD301", severity: severity, message: "Missing id:", location: location, notes: ["Since 2.6"]
      )
      io = StringIO.new
      described_class::Text.new(io: io, color: true).report([item])
      io.string
    end

    expect(output).to eq(
      ["\e[31merror\e[0m", "\e[33mwarning\e[0m", "\e[36minfo\e[0m"].map do |severity|
        "app/graphql/query.rb:3:5: #{severity} GQLD301: Missing id:\n  Note: Since 2.6\n"
      end
    )
  end

  it "counts columns in characters and puts the caret under wide characters and tabs" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "query.rb")
      File.write(path, "\tcall('名前', id)\n")
      show = lambda do |reporter, first, last|
        place = GraphQL::Doctor::Location.new(
          path: path, start_line: 1, end_line: 1, start_column: first, end_column: last, start_offset: first, end_offset: last
        )
        io = StringIO.new
        reporter.new(io: io, color: false).report([GraphQL::Doctor::Diagnostic.new(**diagnostic.to_h, location: place)])
        io.string.lines
      end

      heading, _source, caret = show.call(described_class::Text, 16, 18)
      expect(heading).to start_with("#{path}:1:13: ")
      expect(caret).to eq("  \t#{' ' * 13}^^\n")
      expect(show.call(described_class::Text, 7, 13).last).to eq("  \t#{' ' * 6}^^^^\n")
      expect(show.call(described_class::Github, 16, 18).first).to include("line=1,col=13,")
    end
  end

  it "shows a line as it is in the file, with at least one caret" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "query.rb")
      show = lambda do |content|
        File.binwrite(path, content)
        empty = GraphQL::Doctor::Location.new(
          path: path, start_line: 1, end_line: 1, start_column: 2, end_column: 2, start_offset: 2, end_offset: 2
        )
        io = StringIO.new
        described_class::Text.new(io: io, color: false)
                             .report([GraphQL::Doctor::Diagnostic.new(code: "GQLD104", severity: "error", message: "broken", location: empty)])
        io.string.lines.drop(1)
      end

      expect(show.call("class Query\r\nend\r\n")).to eq(["  class Query\n", "    ^\n"])
      expect(show.call("a\xFFb = 1\n").last).to eq("    ^\n")
      expect(show.call("")).to be_empty
    end
  end
end

RSpec.describe GraphQL::Doctor::Suppression do
  let(:location) do
    GraphQL::Doctor::Location.new(
      path: "query.rb", start_line: 2, end_line: 2,
      start_column: 0, end_column: 1, start_offset: 10, end_offset: 11
    )
  end
  let(:diagnostic) do
    GraphQL::Doctor::Diagnostic.new(
      code: "GQLD301", severity: "error", message: "missing", location: location
    )
  end

  it "supports line and file suppressions" do
    line = GraphQL::Doctor::IR::SourceComment.new(
      text: "# graphql-doctor:disable GQLD301", location: location
    )
    file = GraphQL::Doctor::IR::SourceComment.new(
      text: "# graphql-doctor:disable-file GQLD301", location: location.dup.tap { |item| item.start_line = 1 }
    )

    expect(described_class.filter([diagnostic], [line])).to be_empty
    expect(described_class.filter([diagnostic], [file])).to be_empty
  end

  it "requires a reason when configured" do
    comment = GraphQL::Doctor::IR::SourceComment.new(
      text: "# graphql-doctor:disable GQLD301", location: location
    )
    reasoned = GraphQL::Doctor::IR::SourceComment.new(
      text: "# graphql-doctor:disable GQLD301 -- delegated dynamically", location: location
    )

    expect(described_class.filter([diagnostic], [comment], require_reason: true)).to eq([diagnostic])
    expect(described_class.filter([diagnostic], [reasoned], require_reason: true)).to be_empty
  end

  it "ignores malformed and misplaced suppression directives" do
    comments = [
      "# prefix graphql-doctor:disable GQLD301",
      "# graphql-doctor:disable GQLD301suffix",
      "# graphql-doctor:disable-file GQLD301"
    ].map do |text|
      GraphQL::Doctor::IR::SourceComment.new(text: text, location: location)
    end

    expect(described_class.filter([diagnostic], comments)).to eq([diagnostic])
  end
end
