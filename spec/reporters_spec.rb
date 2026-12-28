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
    expect(result.fetch("partialFingerprints")).not_to be_empty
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

  it "keeps human output stable against a golden file" do
    path = "spec/fixtures/broken_resolver.rb"
    location = GraphQL::Doctor::Location.new(
      path: path, start_line: 4, end_line: 4,
      start_column: 14, end_column: 19, start_offset: 0, end_offset: 0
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
