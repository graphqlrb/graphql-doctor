# frozen_string_literal: true

require "graphql"
require "tmpdir"

RSpec.describe GraphQL::Doctor::Runtime do
  let(:fixture_root) { File.expand_path("fixtures/dummy_app", __dir__) }
  let(:config) do
    GraphQL::Doctor::Config.new(
      "schema" => "DummySchema", "require" => "schema.rb", "include" => ["*.rb"]
    )
  end

  before do
    require File.join(fixture_root, "schema.rb") unless defined?(DummySchema)
  end

  it "boots and reflects runtime-owned names and argument keywords" do
    schema = GraphQL::Doctor::Runtime::SchemaLoader.load(config, root: fixture_root)
    runtime = GraphQL::Doctor::Runtime::Reflector.new(schema).call
    query = runtime.fetch("types").find { |type| type["ruby_class"] == "Types::QueryType" }
    user = query.fetch("fields").find { |field| field["graphql_name"] == "user" }

    expect(user).to include(
      "owner" => "Types::QueryType", "method_sym" => "user",
      "resolver_method" => "user", "extras" => ["lookahead"]
    )
    expect(user.fetch("arguments").first).to include(
      "graphql_name" => "id", "keyword" => "id", "non_null" => true
    )
  end

  it "round-trips versioned schema dumps" do
    runtime = GraphQL::Doctor::Runtime::Reflector.new(DummySchema).call
    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.json")
      File.open(path, "w") { |io| GraphQL::Doctor::Runtime::Dump.write(runtime, io) }
      expect(GraphQL::Doctor::Runtime::Dump.read(path)).to eq(runtime)
    end
  end

  it "correlates source and runtime fields at full coverage" do
    source = GraphQL::Doctor::Source::Loader.new(root: fixture_root, config: config, cache: false).load
    runtime = GraphQL::Doctor::Runtime::Reflector.new(DummySchema).call
    correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)

    expect(correlation.mapped_field_ratio).to eq(1.0)
    expect(correlation.runtime_only).to be_empty
  end

  it "reports schema constant failures as GQLD101" do
    bad_config = GraphQL::Doctor::Config.new(
      "schema" => "MissingSchema", "require" => "schema.rb", "include" => ["*.rb"]
    )
    expect do
      GraphQL::Doctor::Runtime::SchemaLoader.load(bad_config, root: fixture_root)
    end.to raise_error(GraphQL::Doctor::Error, /GQLD101.*MissingSchema/)
  end
end
