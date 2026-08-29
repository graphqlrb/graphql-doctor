# frozen_string_literal: true

require "fileutils"
require "tmpdir"

RSpec.describe GraphQL::Doctor::Source do
  def parse(source, cache: false)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.rb")
      File.write(path, source)
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      return GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: cache).load
    end
  end

  it "extracts nested DSL definitions and exact method keywords" do
    index = parse(<<~RUBY)
      module Types
        class QueryType < BaseObject
          field :post, Types::PostType, null: false, extras: [:lookahead] do
            argument :post_id, ID, loads: Types::PostType
            argument :title, String, required: false, default_value: "draft"
          end

          private
          def post(post:, title: nil, lookahead:, **arguments); end
        end
      end
    RUBY

    expect(index.types.map(&:owner)).to eq(%w[Types Types::QueryType])
    field = index.fields.fetch(0)
    expect(field.to_h).to include(owner: "Types::QueryType", ruby_name: :post, confidence: :certain)
    expect(field.options).to include(null: false, extras: [:lookahead])
    expect(field.arguments.map(&:ruby_name)).to eq(%i[post_id title])
    expect(field.arguments.last.default_value).to eq("draft")

    method = index.method_definitions.fetch(0)
    expect(method.to_h).to include(
      owner: "Types::QueryType", visibility: :private,
      required_keywords: %i[post lookahead], optional_keywords: [:title], accepts_keyword_rest: true
    )
    expect(method.parameter_locations[:post].start_column).to eq(13)
    expect(method.parameter_locations[:post].end_column).to eq(17)
  end

  it "marks conditional and loop definitions as dynamic" do
    index = parse(<<~RUBY)
      class Types::QueryType
        field :normal, String
        field :conditional, String if enabled?
        FIELDS.each { |name| field name, String }
        include SharedFields
      end
    RUBY

    expect(index.fields.map { |field| [field.ruby_name, field.confidence] }).to include(
      %i[normal certain], %i[conditional dynamic]
    )
    expect(index.dynamics.map(&:reason)).to include(:conditional, :loop, :metaprogramming)
  end

  it "reports parse errors without raising" do
    index = parse("class Broken\n")
    expect(index.diagnostics).not_to be_empty
    expect(index.diagnostics.map(&:code).uniq).to eq(["GQLD104"])
  end

  it "round-trips source indexes through the JSON cache" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), "class Query\n field :hello, String\nend\n")
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      loader = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: true)
      expect(loader.load.to_h).to eq(loader.load.to_h)
      expect(Dir.glob(File.join(directory, ".graphql-doctor/cache/*.json")).length).to eq(1)
    end
  end

  describe GraphQL::Doctor::Source::NameMangler do
    it "implements boot-less GraphQL names and loaded keywords" do
      expect(described_class.graphql_name(:post_author_id)).to eq("postAuthorId")
      expect(described_class.keyword(:post_id, loads: "Types::Post")).to eq(:post)
      expect(described_class.keyword(:post_ids, loads: "Types::Post")).to eq(:posts)
      expect(described_class.keyword(:post_id, loads: "Types::Post", as: :article)).to eq(:article)
    end
  end
end
