# frozen_string_literal: true

require "graphql/doctor/cli"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe GraphQL::Doctor::CLI do
  def in_directory(files)
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        files.each { |name, content| File.write(name, content) }
        yield
      end
    end
  end

  def run(*arguments)
    out = StringIO.new
    error = StringIO.new
    [described_class.start(arguments, out: out, err: error), out.string, error.string]
  end

  it "prints help" do
    out = StringIO.new
    expect(described_class.start(["--help"], out: out, err: StringIO.new)).to eq(0)
    expect(out.string).to include("Usage: graphql-doctor", "dump-schema", "coverage")
  end

  it "prints the options of a command instead of running it" do
    %w[check dump-schema coverage].each do |command|
      status, output, error = run(command, "--help", "--config", "/missing/graphql-doctor.yml")

      expect([status, error]).to eq([0, ""]), command
      expect(output).to start_with("Usage: graphql-doctor COMMAND [options] [paths]\n")
      expect(output).to include("--schema-dump PATH", "--fail-level LEVEL")
    end
  end

  it "says what is wrong with a command line" do
    {
      %w[lint] => "Command \"lint\" is not implemented yet",
      %w[explain] => "A diagnostic code is required",
      %w[explain ../README] => "A diagnostic code is required",
      %w[explain GQLD999] => "Unknown diagnostic code: GQLD999",
      %w[check --fail-level loud] => "Invalid fail level: loud",
      %w[coverage --no-boot] => "--no-boot requires --schema-dump"
    }.each do |arguments, message|
      expect(run(*arguments)).to eq([2, "", "#{message}\n"])
    end
  end

  it "prints the version" do
    %w[version --version -v].each do |argument|
      out = StringIO.new
      expect(described_class.start([argument], out: out, err: StringIO.new)).to eq(0)
      expect(out.string).to eq("#{GraphQL::Doctor::VERSION}\n")
    end
  end

  it "colors text only on a terminal unless told to" do
    Dir.mktmpdir do |directory|
      file = File.join(directory, "broken.rb")
      File.write(file, "class A")
      colored = lambda do |tty, *options|
        out = StringIO.new
        out.define_singleton_method(:tty?) { tty }
        described_class.start(["check", "--no-boot", "--no-cache", *options, file], out: out, err: StringIO.new)
        expect(out.string).to include("GQLD104")
        out.string.include?("\e[")
      end

      expect([colored.call(false), colored.call(true)]).to eq([false, true])
      expect([colored.call(false, "--color"), colored.call(true, "--no-color")]).to eq([true, false])
    end
  end

  it "says that --no-boot alone compares no fields with methods" do
    path = File.expand_path("fixtures/dummy_app/schema.rb", __dir__)
    error = StringIO.new
    described_class.start(["check", "--no-boot", "--no-cache", path], out: StringIO.new, err: error)

    expect(error.string).to include("--no-boot needs --schema-dump")
  end

  it "dumps schemas and reports full source coverage" do
    root = File.expand_path("fixtures/dummy_app", __dir__)
    out = StringIO.new
    error = StringIO.new
    status = nil

    Dir.chdir(root) do
      status = described_class.start(["dump-schema", "--config", "graphql-doctor.yml"], out: out, err: error)
    end
    expect(status).to eq(0)
    expect(JSON.parse(out.string)).to include("version" => 1, "schema" => "DummySchema")

    out = StringIO.new
    Dir.chdir(root) do
      status = described_class.start(["coverage", "--config", "graphql-doctor.yml"], out: out, err: error)
    end
    expect(status).to eq(0)
    expect(out.string).to include("(100.0%)")
  end

  it "checks a valid schema without diagnostics" do
    root = File.expand_path("fixtures/dummy_app", __dir__)
    out = StringIO.new
    status = nil
    Dir.chdir(root) do
      status = described_class.start(["check", "--config", "graphql-doctor.yml"], out: out, err: StringIO.new)
    end

    expect(status).to eq(0)
    expect(out.string).to eq("")
  end

  it "checks, dumps and measures an application with mistakes" do
    source = <<~RUBY
      require "graphql"
      module CliContracts
        module Mutations
          class Forgotten < GraphQL::Schema::Mutation
            field :ok, Boolean
            def resolve = {ok: true}
          end
        end
        class Query < GraphQL::Schema::Object
          field :missing, String, resolver_method: :absent
          field :narrow, String do
            argument :size, Integer
          end
          def narrow = "narrow"
          %w[looped].each { |name| field(name, String) }
          def looped = "looped"
        end
        class Schema < GraphQL::Schema
          query Query
        end
      end
    RUBY
    config = "schema: CliContracts::Schema\nrequire: ./app.rb\ninclude: [app.rb]\n"

    in_directory("app.rb" => source, ".graphql-doctor.yml" => config) do
      status, report, error = run("check", "--no-cache", "--format", "json")
      expect([status, error]).to eq([1, ""])
      expect(JSON.parse(report).map { |item| [item["code"], item.dig("location", "start_line")] })
        .to eq([["GQLD401", 4], ["GQLD202", 10], ["GQLD301", 12]])
      expect(Dir.exist?(".graphql-doctor")).to be(false)

      expect(run("check", "--format", "json", "--out", "report.json")).to eq([1, "", ""])
      expect(File.read("report.json")).to eq(report)
      expect(Dir.glob(".graphql-doctor/cache/*.json").length).to eq(1)

      expect(run("dump-schema", "--out", "schema.json")).to eq([0, "", ""])
      expect(JSON.parse(File.read("schema.json"))["orphan_members"]).to eq(["CliContracts::Mutations::Forgotten"])
      expect(run("check", "--no-boot", "--schema-dump", "schema.json", "--format", "json")).to eq([1, report, ""])

      coverage = "Mapped fields: 2/3 (66.7%)\nUnmapped runtime field: CliContracts::Query.looped\nDynamic definition: app.rb:15\n"
      expect(run("coverage")).to eq([0, coverage, ""])
      expect(run("coverage", "--no-boot", "--schema-dump", "schema.json")).to eq([0, coverage, ""])
    end
  end

  it "reports a failed boot next to what is wrong with the source" do
    config = "schema: MissingSchema\nrequire: ./boot.rb\ninclude: ['*.rb']\n"
    in_directory("boot.rb" => "", "broken.rb" => "class Broken", ".graphql-doctor.yml" => config) do
      status, report, = run("check", "--no-cache", "--format", "json")
      boot, *parse = JSON.parse(report)

      expect(status).to eq(2)
      expect(boot).to include(
        "code" => "GQLD101", "severity" => "error",
        "message" => a_string_matching(/\AFailed to boot schema: uninitialized constant MissingSchema/),
        "location" => {
          "path" => "./boot.rb", "start_line" => 1, "end_line" => 1,
          "start_column" => 0, "end_column" => 1, "start_offset" => 0, "end_offset" => 1
        }
      )
      expect(parse.map { |item| [item["code"], item.dig("location", "path")] }.uniq).to eq([["GQLD104", "broken.rb"]])
    end
  end

  it "reports a parser that fails in one of its processes" do
    allow(Prism).to receive(:parse).and_raise("no parser")
    in_directory("a.rb" => "", "b.rb" => "") do
      status, report, = run("check", "--no-boot", "--no-cache", "--jobs", "2", "--format", "json", "a.rb", "b.rb")

      expect(status).to eq(2)
      expect(JSON.parse(report).map { |item| item.values_at("code", "message") }).to eq([["GQLD101", "no parser"]])
    end
  end

  it "applies suppressions and reports unreadable files together with the checks" do
    source = <<~RUBY
      require "graphql"
      module CliSuppressed
        class Query < GraphQL::Schema::Object
          field :quiet, String, resolver_method: :absent # graphql-doctor:disable GQLD202
          field :loud, String, resolver_method: :absent
        end
        class Schema < GraphQL::Schema
          query Query
        end
      end
    RUBY
    config = "schema: CliSuppressed::Schema\nrequire: ./app.rb\ninclude: ['*.rb']\n"
    in_directory("app.rb" => source, "broken.rb" => "class Broken", ".graphql-doctor.yml" => config) do
      status, report, = run("check", "--no-cache", "--format", "github")

      expect(status).to eq(1)
      expect(report.scan(/file=([^,]+),line=(\d+),.*title=(\w+)/).uniq)
        .to eq([["app.rb", "5", "GQLD202"], ["broken.rb", "1", "GQLD104"]])
    end
  end

  it "sorts what the parser and the analysis find by file" do
    in_directory("a.rb" => "class A\n  field name, String\nend\n", "b.rb" => "class B") do
      _, report, = run("check", "--no-boot", "--no-cache", "--only", "GQLD103", "--format", "json", "b.rb", "a.rb")

      expect(JSON.parse(report).map { |item| [item.dig("location", "path"), item["code"]] }.uniq)
        .to eq([["a.rb", "GQLD103"], ["b.rb", "GQLD104"]])
    end
  end

  it "fails for diagnostics of at least the severity of --fail-level" do
    statuses = %w[info warning error].to_h do |severity|
      config = "checks:\n  GQLD103: {enabled: true, severity: #{severity}}\n"
      in_directory("a.rb" => "class A\n  field name, String\nend\n", ".graphql-doctor.yml" => config) do
        [severity, %w[info warning error].map { |level| run("check", "--no-boot", "--no-cache", "--fail-level", level, "a.rb").first }]
      end
    end

    expect(statuses).to eq("info" => [1, 0, 0], "warning" => [1, 1, 0], "error" => [1, 1, 1])
  end

  it "parses with as many processes as --jobs says" do
    allow(Process).to receive(:fork).and_call_original
    in_directory("a.rb" => "class A; end", "b.rb" => "class B; end", "c.rb" => "class C; end") do
      expect(run("check", "--no-boot", "--no-cache", "--jobs", "1", ".").first(2)).to eq([0, ""])
      expect(Process).not_to have_received(:fork)

      expect(run("check", "--no-boot", "--no-cache", "--jobs", "2", ".").first(2)).to eq([0, ""])
      expect(Process).to have_received(:fork).twice
    end
  end

  it "explains diagnostic codes" do
    out = StringIO.new
    expect(described_class.start(%w[explain GQLD301], out: out, err: StringIO.new)).to eq(0)
    expect(out.string).to include("GQLD301")
  end

  it "checks from a schema dump without booting" do
    root = File.expand_path("fixtures/dummy_app", __dir__)
    Dir.mktmpdir do |directory|
      dump = File.join(directory, "schema.json")
      Dir.chdir(root) do
        expect(described_class.start(
                 ["dump-schema", "--config", "graphql-doctor.yml", "--out", dump],
                 out: StringIO.new, err: StringIO.new
               )).to eq(0)
      end

      out = StringIO.new
      Dir.chdir(root) do
        expect(described_class.start(
                 ["check", "--config", "graphql-doctor.yml", "--no-boot", "--schema-dump", dump, "--format", "json"],
                 out: out, err: StringIO.new
               )).to eq(0)
      end
      expect(JSON.parse(out.string)).to eq([])
    end
  end

  it "returns exit code 2 for invalid configuration" do
    Dir.mktmpdir do |directory|
      config = File.join(directory, "invalid.yml")
      File.write(config, "unknown: true\n")
      error = StringIO.new

      expect(described_class.start(["check", "--config", config], out: StringIO.new, err: error)).to eq(2)
      expect(error.string).to include("Unknown configuration key")
    end
  end

  it "rejects unknown diagnostic codes in --only" do
    error = StringIO.new
    status = described_class.start(["check", "--only", "GQLD999"], out: StringIO.new, err: error)

    expect(status).to eq(2)
    expect(error.string).to include("Unknown diagnostic code")
  end

  it "uses --only to enable default-off checks" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "dynamic.rb")
      File.write(path, "class Query\n field :conditional, String if enabled?\nend\n")
      out = StringIO.new
      status = described_class.start(
        ["check", "--no-boot", "--only", "GQLD103", "--format", "json", path],
        out: out, err: StringIO.new
      )

      expect(status).to eq(0)
      expect(JSON.parse(out.string).map { |item| item["code"] }).to eq(["GQLD103"])

      status = described_class.start(
        ["check", "--no-boot", "--only", "GQLD103", "--fail-level", "info", path],
        out: StringIO.new, err: StringIO.new
      )
      expect(status).to eq(1)
    end
  end

  it "does not hide execution errors behind --only" do
    Dir.mktmpdir do |directory|
      config = File.join(directory, "graphql-doctor.yml")
      File.write(config, "schema: MissingSchema\nrequire:\ninclude: []\n")
      out = StringIO.new
      status = described_class.start(
        ["check", "--config", config, "--only", "GQLD301"], out: out, err: StringIO.new
      )

      expect(status).to eq(2)
      expect(out.string.scan("GQLD101").length).to eq(1)
    end
  end

  it "rejects missing explicit configuration and invalid options before boot" do
    error = StringIO.new
    status = described_class.start(
      ["check", "--config", "/missing/graphql-doctor.yml"], out: StringIO.new, err: error
    )
    expect(status).to eq(2)
    expect(error.string).to include("Configuration file does not exist")

    error = StringIO.new
    status = described_class.start(
      ["check", "--format", "xml", "--config", "/missing/graphql-doctor.yml"],
      out: StringIO.new, err: error
    )
    expect(status).to eq(2)
    expect(error.string).to include("Unknown output format: xml")

    error = StringIO.new
    expect(described_class.start(["check", "--jobs", "0"], out: StringIO.new, err: error)).to eq(2)
    expect(error.string).to include("Jobs must be greater than zero")
  end

  it "returns exit code 2 when an output path cannot be opened" do
    error = StringIO.new
    status = described_class.start(
      ["check", "--no-boot", "--out", "/missing/graphql-doctor/output.txt"],
      out: StringIO.new, err: error
    )

    expect(status).to eq(2)
    expect(error.string).not_to be_empty
  end
end
