# frozen_string_literal: true

require "graphql/doctor/cli"
require "json"
require "stringio"

RSpec.describe GraphQL::Doctor::CLI do
  it "prints help" do
    out = StringIO.new
    expect(described_class.start(["--help"], out: out, err: StringIO.new)).to eq(0)
    expect(out.string).to include("Usage: graphql-doctor", "dump-schema", "coverage")
  end

  it "prints the version" do
    out = StringIO.new
    expect(described_class.start(["version"], out: out, err: StringIO.new)).to eq(0)
    expect(out.string).to eq("#{GraphQL::Doctor::VERSION}\n")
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
    expect(out.string).to include("Mapped fields: 3/3 (100.0%)")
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
end
