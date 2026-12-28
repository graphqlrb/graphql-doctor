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

  def field(owner:, name:, method: name, resolver_method: nil, arguments: [], extras: [], resolver: nil)
    resolver_method ||= resolver ? :resolve : name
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

  it "accepts arguments and extras that are optional in Ruby" do
    source = source_index(<<~RUBY)
      class Resolver
        field :run, String, extras: [:lookahead] do
          argument :value, String
          argument :title, String, required: false
        end
        def resolve(value: nil, title: nil, lookahead: nil); end
        def ready?(value: nil, title: nil, lookahead: nil); end
      end
    RUBY
    runtime_ir = runtime([field(
      owner: "Resolver", name: :run, resolver: "Resolver", extras: [:lookahead],
      arguments: [argument(name: :value), argument(name: :title, required: false)]
    )])
    config = GraphQL::Doctor::Config.new("checks" => {"GQLD305" => {"enabled" => true}})

    expect(diagnostics(source, runtime_ir, config)).to be_empty
  end

  it "suggests the closest name for a misspelt keyword and none for an unrelated one" do
    source = source_index(<<~RUBY)
      class Query
        field :close, String do
          argument :title, String
          argument :body, String
        end
        def close(titel:, body:); end
        field :far, String do
          argument :title, String
        end
        def far(status:); end
      end
    RUBY
    runtime_ir = runtime([
                           field(owner: "Query", name: :close, arguments: [argument(name: :title), argument(name: :body)]),
                           field(owner: "Query", name: :far, arguments: [argument(name: :title)])
                         ])

    result = diagnostics(source, runtime_ir)
    expect(result.map { |item| [item.code, item.location.start_line, item.suggestions.map(&:message)] }).to eq(
      [
        ["GQLD301", 6, ["Did you mean `title:` instead of `titel:`?"]],
        ["GQLD302", 6, ["Did you mean `title:`?"]],
        ["GQLD301", 8, []],
        ["GQLD302", 10, []]
      ]
    )
  end

  it "reports how many positional parameters a resolver method requires" do
    source = source_index(<<~RUBY)
      class Query
        field :one, String
        def one(object); end
        field :two, String
        def two(object, context); end
      end
    RUBY

    result = diagnostics(source, runtime([field(owner: "Query", name: :one), field(owner: "Query", name: :two)]))
    expect(result.map { |item| [item.code, item.message[/requires .*,/]] }).to eq(
      [["GQLD302", "requires 1 positional argument,"], ["GQLD302", "requires 2 positional arguments,"]]
    )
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
                           field(owner: "Query", name: :mapped, method: :absent).merge(
                             "underlying_object_class" => "Record", "underlying_method_defined" => false
                           ),
                           field(owner: "Query", name: :hidden)
                         ])

    expect(diagnostics(source, runtime_ir).map(&:code)).to contain_exactly(
      "GQLD201", "GQLD202", "GQLD203", "GQLD204"
    )
  end

  it "names the known class that lacks the method" do
    source = source_index("class Query\n  field :title, String\nend\n")
    known = field(owner: "Query", name: :title).merge(
      "underlying_object_class" => "Record", "underlying_method_defined" => false
    )

    expect(diagnostics(source, runtime([known])).map { |item| [item.code, item.severity, item.message] }).to eq(
      [["GQLD201", "warning", "Neither `Query#title` nor `Record#title` was found"]]
    )
  end

  it "accepts methods that receive the keywords as one Hash" do
    source = source_index(<<~RUBY)
      class Query
        field :optional, String
        def optional(args = {}); end
        field :rest, String
        def rest(*args); end
        field :mixed, String
        def mixed(args = {}, other: nil); end
        field :none, String
        def none(args = {}, **nil); end
      end
    RUBY
    fields = %i[optional rest mixed none].map do |name|
      field(owner: "Query", name: name, extras: [:path], arguments: [argument(name: :term, required: false)])
    end

    expect(diagnostics(source, runtime(fields)).map { |item| [item.code, item.message[/#\w+/]] }).to contain_exactly(
      ["GQLD301", "#mixed"], ["GQLD306", "#mixed"], ["GQLD301", "#none"], ["GQLD306", "#none"]
    )
  end

  it "uses runtime visibility while preserving the source method location" do
    source = source_index(<<~RUBY)
      class Resolver
        field :run, String
        def run; end
      end
    RUBY
    signature = {
      "visibility" => "private", "required_keywords" => [], "optional_keywords" => [],
      "accepts_keyword_rest" => false, "required_positionals" => 0,
      "optional_positionals" => 0, "accepts_positional_rest" => false
    }
    runtime_field = field(owner: "Resolver", name: :run).merge(
      "resolver_source_location" => ["/app/schema.rb", 3], "resolver_signature" => signature
    )

    result = diagnostics(source, runtime([runtime_field]))
    expect(result.map(&:code)).to eq(["GQLD204"])
    expect(result.first.location.start_line).to eq(3)
  end

  it "does not mistake a method: target for a type resolver method" do
    source = source_index(<<~RUBY)
      class Query
        field :mapped, String, method: :underlying_name
        def underlying_name; end
      end
    RUBY

    expect(diagnostics(source, runtime([field(owner: "Query", name: :mapped, method: :underlying_name)]))
      .map(&:code)).to eq(["GQLD201"])
  end

  it "trusts a runtime-resolved inherited method missing from the source index" do
    source = source_index("class Query\n field :inherited, String\nend\n")
    runtime_field = field(owner: "Query", name: :inherited).merge(
      "resolver_source_location" => ["base_query.rb", 1]
    )

    expect(diagnostics(source, runtime([runtime_field]))).to be_empty
  end

  it "checks an inherited resolver signature using its runtime source location" do
    source = source_index(<<~RUBY)
      class Resolvers::BaseResolver
        def resolve(wrong:); end
      end
      class Resolvers::ChildResolver < Resolvers::BaseResolver; end
      class Query
        field :run, resolver: Resolvers::ChildResolver
      end
    RUBY
    runtime_field = field(
      owner: "Query", name: :run, resolver: "Resolvers::ChildResolver",
      arguments: [argument(name: :value)]
    ).merge("resolver_source_location" => ["/app/schema.rb", 2])

    expect(diagnostics(source, runtime([runtime_field])).map(&:code)).to contain_exactly("GQLD301", "GQLD302")
  end

  it "uses the runtime source location when a method is redefined" do
    source = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(wrong:); end
        def run(value:); end
      end
    RUBY
    runtime_field = field(
      owner: "Resolver", name: :run, arguments: [argument(name: :value)]
    ).merge("resolver_source_location" => ["/app/schema.rb", 6])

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
        def resolve(value:); end
        def ready?(other:); end
      end
      class Orphan < GraphQL::Schema::Mutation
      end
    RUBY
    runtime_ir = runtime(
      [field(
        owner: "Resolver", name: :run, resolver: "Resolver",
        arguments: [argument(name: :value, prepare: "normalize")]
      )],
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

    result = diagnostics(source, runtime_ir)
    expect(result.map { |item| [item.code, item.location.start_line] }).to eq([["GQLD205", 3]])
  end

  it "models prepare positional arity instead of counting parameter names" do
    runtime_ir = runtime([
                           field(
                             owner: "Resolver", name: :run,
                             arguments: [argument(name: :value, prepare: "normalize")]
                           )
                         ])
    required_context = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        def normalize(value, context); end
      end
    RUBY
    rest = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        def normalize(*values); end
      end
    RUBY

    expect(diagnostics(required_context, runtime_ir).map(&:code)).to eq(["GQLD205"])
    expect(diagnostics(rest, runtime_ir)).to be_empty

    required_keyword = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        def normalize(value, required:); end
      end
    RUBY
    expect(diagnostics(required_keyword, runtime_ir).map(&:code)).to eq(["GQLD205"])
  end

  it "uses the actual field and resolver prepare dispatch routes" do
    source = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        def resolve(value:); end
        def self.normalize(value, context); end
      end
    RUBY
    runtime_ir = runtime([
                           field(
                             owner: "Resolver", name: :run, resolver: "Resolver",
                             arguments: [argument(name: :value, prepare: "normalize")]
                           )
                         ])

    expect(diagnostics(source, runtime_ir)).to be_empty

    shadowed = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        def resolve(value:); end
        def normalize(value, unexpected); end
        def self.normalize(value, context); end
      end
    RUBY
    expect(diagnostics(shadowed, runtime_ir)).to be_empty

    singleton_class = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        def resolve(value:); end
        class << self
          def normalize(value, context); end
        end
      end
    RUBY
    expect(diagnostics(singleton_class, runtime_ir)).to be_empty

    hidden = source_index(<<~RUBY)
      class Resolver
        field :run, String do
          argument :value, String
        end
        def run(value:); end
        def resolve(value:); end
        def self.normalize(value, context); end
        private_class_method :normalize
      end
    RUBY
    expect(diagnostics(hidden, runtime_ir).map(&:code)).to eq(["GQLD205"])

    object_field = runtime([
                             field(
                               owner: "Resolver", name: :run,
                               arguments: [argument(name: :value, prepare: "normalize")]
                             )
                           ])
    expect(diagnostics(source, object_field).map(&:code)).to eq(["GQLD205"])

    inherited = source_index(<<~RUBY)
      class BaseResolver
        def self.normalize(value, context); end
      end
      class Resolver < BaseResolver
        field :run, String do
          argument :value, String
        end
        def resolve(value:); end
      end
    RUBY
    inherited_runtime = runtime([
                                  field(
                                    owner: "Resolver", name: :run, resolver: "Resolver",
                                    arguments: [argument(name: :value, prepare: "normalize").merge(
                                      "prepare_source_location" => ["/app/schema.rb", 2],
                                      "prepare_method_valid" => true
                                    )]
                                  )
                                ])
    expect(diagnostics(inherited, inherited_runtime)).to be_empty

    invalid_external = inherited_runtime.dig("types", 0, "fields", 0, "arguments", 0)
                                        .merge(
                                          "prepare_source_location" => ["/external/base.rb", 1],
                                          "prepare_method_valid" => false
                                        )
    invalid_runtime = runtime([
                                field(
                                  owner: "Resolver", name: :run, resolver: "Resolver",
                                  arguments: [invalid_external]
                                )
                              ])
    expect(diagnostics(inherited, invalid_runtime).map(&:code)).to eq(["GQLD205"])
  end

  it "checks callback extras and unexpected required keywords" do
    source = source_index(<<~RUBY)
      class Resolver
        field :run, String, extras: [:lookahead] do
          argument :value, String
        end
        def resolve(value:, lookahead:); end
        def ready?(object, value:); end
      end
    RUBY
    runtime_ir = runtime([
                           field(
                             owner: "Resolver", name: :run, resolver: "Resolver", extras: [:lookahead],
                             arguments: [argument(name: :value)]
                           )
                         ])
    expect(diagnostics(source, runtime_ir).map(&:code)).to eq(["GQLD307"])

    source = source_index("class Resolver\n field :run, String\n def resolve; end\n def ready?(admin:); end\nend\n")
    resolver_field = field(owner: "Resolver", name: :run, resolver: "Resolver")
    expect(diagnostics(source, runtime([resolver_field])).map(&:code)).to eq(["GQLD307"])

    inherited = source_index(<<~RUBY)
      class BaseResolver
        def ready?(object, value:); end
      end
      class Resolver < BaseResolver
        field :run, String do
          argument :value, String
        end
        def resolve(value:); end
      end
    RUBY
    inherited_field = field(
      owner: "Resolver", name: :run, resolver: "Resolver", arguments: [argument(name: :value)]
    ).merge("callback_source_locations" => {"ready?" => ["/app/schema.rb", 2]})
    expect(diagnostics(inherited, runtime([inherited_field])).map(&:code)).to eq(["GQLD307"])

    object_field = field(owner: "Resolver", name: :run)
    expect(diagnostics(source, runtime([object_field])).map(&:code)).not_to include("GQLD307")
  end

  it "accepts methods that take the arguments as one Hash, unless all may be omitted" do
    [[true, []], [false, ["GQLD301", "GQLD302"]]].each do |required, codes|
      source = source_index(<<~RUBY)
        class Query
          field :run, String do
            argument :value, String, required: #{required}
          end
          def run(options); end
        end
      RUBY
      runtime_ir = runtime([field(owner: "Query", name: :run, arguments: [argument(name: :value, required: required)])])

      expect(diagnostics(source, runtime_ir).map(&:code)).to match_array(codes)
    end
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
