# frozen_string_literal: true

require "graphql"
require "tmpdir"

module ReflectorKindsFixture
  class Choice < GraphQL::Schema::Enum
    value "YES"
  end

  class Filter < GraphQL::Schema::InputObject
    argument :term, String, required: false
  end

  class Item < GraphQL::Schema::Object
    field :name, String
  end

  class Result < GraphQL::Schema::Union
    possible_types Item
  end

  class Query < GraphQL::Schema::Object
    field :choice, Choice
    field :items, Result do
      argument :filter, Filter, required: false
    end

    def choice = "YES"
    def items(filter: nil) = {name: filter}
  end

  class Schema < GraphQL::Schema
    query Query
  end
end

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
      "resolver_method" => "resolve", "extras" => ["lookahead"]
    )
    expect(user.fetch("arguments").first).to include(
      "graphql_name" => "userId", "keyword" => "user", "non_null" => true
    )
  end

  it "reflects every supported non-scalar type kind" do
    types = GraphQL::Doctor::Runtime::Reflector.new(ReflectorKindsFixture::Schema).call.fetch("types")
    kinds = types.to_h { |type| [type["ruby_class"], type["kind"]] }

    expect(kinds).to include(
      "ReflectorKindsFixture::Query" => "OBJECT",
      "ReflectorKindsFixture::Choice" => "ENUM",
      "ReflectorKindsFixture::Filter" => "INPUT_OBJECT",
      "ReflectorKindsFixture::Result" => "UNION"
    )
  end

  it "only suppresses configured abstract resolvers when a subclass exists" do
    base = stub_const("Resolvers::AuditBase", Class.new(GraphQL::Schema::Resolver))
    stub_const("Resolvers::AuditChild", Class.new(base))
    stub_const("AuditOutside", Class.new(GraphQL::Schema::Resolver))
    types = %w[Resolvers::AuditBase Resolvers::AuditChild AuditOutside].map do |name|
      GraphQL::Doctor::IR::TypeDefinition.new(owner: name)
    end
    source = GraphQL::Doctor::Source::Index.new(types: types)

    runtime = GraphQL::Doctor::Runtime::Reflector.new(
      DummySchema, source_index: source, abstract_classes: ["Resolvers::AuditBase"]
    ).call
    expect(runtime["orphan_members"]).to eq(["Resolvers::AuditChild"])

    source = GraphQL::Doctor::Source::Index.new(types: [types.first])
    runtime = GraphQL::Doctor::Runtime::Reflector.new(
      DummySchema, source_index: source, abstract_classes: ["Resolvers::AuditBase"]
    ).call
    expect(runtime["orphan_members"]).to eq(["Resolvers::AuditBase"])
  end

  it "round-trips versioned schema dumps" do
    runtime = GraphQL::Doctor::Runtime::Reflector.new(DummySchema).call
    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.json")
      File.open(path, "w") { |io| GraphQL::Doctor::Runtime::Dump.write(runtime, io) }
      expect(GraphQL::Doctor::Runtime::Dump.read(path)).to eq(runtime)
    end
  end

  it "rejects malformed schema dumps" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.json")
      File.write(path, "[]")
      expect { GraphQL::Doctor::Runtime::Dump.read(path) }.to raise_error(GraphQL::Doctor::Error, /must be an object/)

      File.write(path, JSON.generate("version" => 1, "types" => {}))
      expect do
        GraphQL::Doctor::Runtime::Dump.read(path)
      end.to raise_error(GraphQL::Doctor::Error, /types must be an array/)

      File.write(path, JSON.generate("version" => 1, "types" => [nil]))
      expect { GraphQL::Doctor::Runtime::Dump.read(path) }.to raise_error(GraphQL::Doctor::Error, /type must/)
    end
  end

  it "keeps boot-less keyword mangling aligned with GraphQL-Ruby" do
    source = GraphQL::Doctor::Source::Loader.new(root: fixture_root, config: config, cache: false).load
    runtime = GraphQL::Doctor::Runtime::Reflector.new(DummySchema).call
    runtime.fetch("types").flat_map { |type| type.fetch("fields") }.each do |runtime_field|
      argument_owner = runtime_field["resolver_class"] || runtime_field["owner"]
      runtime_field.fetch("arguments").each do |runtime_argument|
        source_argument = source.arguments.find do |argument|
          argument.owner == argument_owner && argument.graphql_name == runtime_argument["graphql_name"]
        end
        next unless source_argument

        keyword = GraphQL::Doctor::Source::NameMangler.keyword(
          source_argument.ruby_name, loads: source_argument.loads, as: source_argument.as
        )
        expect(keyword.to_s).to eq(runtime_argument["keyword"])
      end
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

  it "reports syntax errors while booting as GQLD101" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "broken.rb"), "class Broken\n")
      bad_config = GraphQL::Doctor::Config.new("schema" => "Broken", "require" => "broken.rb")

      expect do
        GraphQL::Doctor::Runtime::SchemaLoader.load(bad_config, root: directory)
      end.to raise_error(GraphQL::Doctor::Error, /GQLD101.*syntax error/i)
    end
  end
end
