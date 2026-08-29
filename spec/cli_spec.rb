# frozen_string_literal: true

require "graphql/doctor/cli"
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
end
