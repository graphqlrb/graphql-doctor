# frozen_string_literal: true

require "tmpdir"

RSpec.describe GraphQL::Doctor::Checks do
  def source_index(source)
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), source)
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      return GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false).load
    end
  end

  def runtime(fields, orphans: [])
    {"types" => [{"fields" => fields}], "orphan_members" => orphans}
  end

  def field(owner:, name:, method: name, resolver_method: method, arguments: [], extras: [], resolver: nil)
    {
      "owner" => owner,
      "graphql_name" => GraphQL::Doctor::Source::NameMangler.graphql_name(name),
      "method_sym" => method.to_s,
      "resolver_method" => resolver_method.to_s,
      "resolver_class" => resolver,
      "hash_key" => nil,
      "dig_keys" => nil,
      "arguments" => arguments,
      "extras" => extras.map(&:to_s)
    }
  end

  def argument(name:, keyword: name, required: true, default: false, loads: nil, prepare: nil)
    {
      "graphql_name" => GraphQL::Doctor::Source::NameMangler.graphql_name(name),
      "keyword" => keyword.to_s,
      "non_null" => required,
      "has_default" => default,
      "loads" => loads,
      "prepare" => prepare
    }
  end

  def diagnostics(source, runtime_ir, config = GraphQL::Doctor::Config.new)
    correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime_ir)
    described_class::Engine.new(source, runtime_ir, correlation, config).call
  end

  it "detects loaded names, optionality, extras, and unexpected keywords" do
    source = source_index(<<~RUBY)
      class Mutation
        field :update, String, extras: [:lookahead] do
          argument :post_id, ID, loads: Types::Post
          argument :title, String, required: false
        end
        def update(post_id:, title:, stale: nil); end
      end
    RUBY
    runtime_ir = runtime([field(
      owner: "Mutation", name: :update, extras: [:lookahead],
      arguments: [
        argument(name: :post_id, keyword: :post, loads: "Types::Post"),
        argument(name: :title, required: false)
      ]
    )])
    config = GraphQL::Doctor::Config.new("checks" => {"GQLD305" => {"enabled" => true}})
    result = diagnostics(source, runtime_ir, config)

    expect(result.map(&:code)).to include("GQLD301", "GQLD302", "GQLD303", "GQLD305", "GQLD306")
    expect(result.find { |item| item.code == "GQLD301" }.suggestions.first.message).to include("post:")
    expect(result.find { |item| item.code == "GQLD303" }.location.start_column).to be > 0
  end

  it "lets keyword rest accept unknown keywords but keeps optionality checks" do
    source = source_index(<<~RUBY)
      class Mutation
        field :update, String do
          argument :title, String, required: false
          argument :body, String
        end
        def update(title:, **arguments); end
      end
    RUBY
    runtime_ir = runtime([field(
      owner: "Mutation", name: :update,
      arguments: [argument(name: :title, required: false), argument(name: :body)]
    )])

    expect(diagnostics(source, runtime_ir).map(&:code)).to eq(["GQLD303"])
  end

  it "checks resolver presence and visibility by resolution route" do
    source = source_index(<<~RUBY)
      class Query
        field :normal, String
        field :explicit, String, resolver_method: :missing
        field :mapped, String, method: :absent
        field :hidden, String
        private def hidden; end
      end
    RUBY
    runtime_ir = runtime([
                           field(owner: "Query", name: :normal),
                           field(owner: "Query", name: :explicit, resolver_method: :missing),
                           field(owner: "Query", name: :mapped, method: :absent),
                           field(owner: "Query", name: :hidden)
                         ])

    expect(diagnostics(source, runtime_ir).map(&:code)).to contain_exactly(
      "GQLD201", "GQLD201", "GQLD202", "GQLD204"
    )
  end

  it "trusts a runtime-resolved inherited method missing from the source index" do
    source = source_index("class Query\n field :inherited, String\nend\n")
    runtime_field = field(owner: "Query", name: :inherited).merge(
      "resolver_source_location" => ["base_query.rb", 1]
    )

    expect(diagnostics(source, runtime([runtime_field]))).to be_empty
  end

  it "does not require resolver methods for hash_key and dig fields" do
    source = source_index(<<~RUBY)
      class Query
        field :keyed, String, hash_key: :name
        field :nested, String, dig: [:account, :name]
      end
    RUBY
    runtime_ir = runtime([
                           field(owner: "Query", name: :keyed),
                           field(owner: "Query", name: :nested)
                         ])

    expect(diagnostics(source, runtime_ir)).to be_empty
  end

  it "checks prepare methods, callbacks, and orphan resolvers" do
    source = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        def ready?(other:); end
      end
      class Orphan < GraphQL::Schema::Mutation
      end
    RUBY
    runtime_ir = runtime(
      [field(owner: "Resolver", name: :run, arguments: [argument(name: :value, prepare: "normalize")])],
      orphans: ["Orphan"]
    )

    expect(diagnostics(source, runtime_ir).map(&:code)).to contain_exactly("GQLD205", "GQLD307", "GQLD401")
  end

  it "rejects private prepare methods" do
    source = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        private def normalize(value); end
      end
    RUBY
    runtime_ir = runtime([
                           field(
                             owner: "Resolver", name: :run,
                             arguments: [argument(name: :value, prepare: "normalize")]
                           )
                         ])

    expect(diagnostics(source, runtime_ir).map(&:code)).to eq(["GQLD205"])
  end

  it "validates the opt-in execution API without requiring a legacy resolver" do
    source = source_index(<<~RUBY)
      class Resolver
        field :run, String
        def resolve_static(context:); end
      end
    RUBY
    runtime_ir = runtime([field(owner: "Resolver", name: :run)])
    config = GraphQL::Doctor::Config.new(
      "experimental" => {"new_execution_api" => true}
    )

    expect(diagnostics(source, runtime_ir, config).map(&:code)).to eq(["GQLD307"])
  end

  it "keeps source-only and dynamic diagnostics opt-in" do
    source = source_index(<<~RUBY)
      class Query
        field :normal, String
        field :conditional, String if enabled?
      end
    RUBY
    runtime_ir = runtime([])
    config = GraphQL::Doctor::Config.new(
      "checks" => {
        "GQLD102" => {"enabled" => true},
        "GQLD103" => {"enabled" => true}
      }
    )

    expect(diagnostics(source, runtime_ir, config).map(&:code)).to include("GQLD102", "GQLD103")
  end
end
