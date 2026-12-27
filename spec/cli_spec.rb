# frozen_string_literal: true

require "graphql/doctor/cli"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe GraphQL::Doctor::CLI do
  it "prints help" do
    out = StringIO.new
    expect(described_class.start(["--help"], out: out, err: StringIO.new)).to eq(0)
    expect(out.string).to include("Usage: graphql-doctor", "dump-schema", "coverage")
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
