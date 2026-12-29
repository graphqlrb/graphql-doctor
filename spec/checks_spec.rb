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
    expect(result.map(&:message)).to include(
      "GraphQL argument `postId` is passed to Ruby as `post:` after `loads:`",
      "Required Ruby keyword `post_id:` of `Mutation#update` has no GraphQL argument (after `loads:` conversion)"
    )
    suggestions = result.to_h { |item| [item.code, item.suggestions.map(&:message)] }
    expect(suggestions).to include(
      "GQLD301" => ["Did you mean `post:` instead of `post_id:`?"],
      "GQLD303" => ["Use `title: nil`, add a GraphQL default, or accept `**arguments`."]
    )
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
    expect(result.map { |item| [item.code, item.message[/requires .*,/], item.location.start_line] }).to eq(
      [["GQLD302", "requires 1 positional argument,", 3], ["GQLD302", "requires 2 positional arguments,", 5]]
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

  it "reports a required keyword without an argument next to keyword rest, unless an extension can add it" do
    source = source_index("class Query\n  field :a, String\n  def a(viewer:, **rest); end\nend\n")
    codes = [false, true].map do |extension|
      runtime_field = field(owner: "Query", name: :a).merge("extension_resolves" => extension)
      diagnostics(source, runtime([runtime_field])).map(&:code)
    end
    expect(codes).to eq([["GQLD302"], []])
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

    expect(diagnostics(source, runtime_ir).map { |item| [item.code, item.message, item.fingerprint] }).to contain_exactly(
      ["GQLD201", a_string_starting_with("Resolver method `Query#normal` was not found"), "Query:normal:GQLD201"],
      ["GQLD202", "Explicit resolver method `Query#missing` does not exist", "Query:explicit:GQLD202"],
      ["GQLD203", "Explicit field method `Record#absent` does not exist", "Query:mapped:GQLD203"],
      ["GQLD204", "Resolver method `Query#hidden` is private", "Query:hidden:GQLD204"]
    )
  end

  it "accepts a field that the class of the underlying object has" do
    source = source_index("class Query\n  field :title, String\nend\n")
    known = field(owner: "Query", name: :title).merge(
      "underlying_object_class" => "Record", "underlying_method_defined" => true
    )

    expect(diagnostics(source, runtime([known]))).to be_empty
  end

  it "reports nothing for a check that is disabled" do
    source = source_index("class Query\n  field :missing, String, resolver_method: :absent\nend\nclass Orphan; end\n")
    runtime_ir = runtime([field(owner: "Query", name: :missing, resolver_method: :absent)], orphans: ["Orphan"])
    config = GraphQL::Doctor::Config.new("checks" => {"GQLD202" => {"enabled" => false}, "GQLD401" => {"enabled" => false}})

    expect(diagnostics(source, runtime_ir).map(&:code)).to eq(%w[GQLD202 GQLD401])
    expect(diagnostics(source, runtime_ir, config)).to be_empty
  end

  it "locates an unregistered class, unless its source is not checked" do
    source = source_index("class First; end\nclass Orphan; end\n")

    expect(diagnostics(source, runtime([], orphans: %w[Elsewhere Orphan])).map { |item| [item.message[/`(.*)`/, 1], item.location.start_line] })
      .to eq([["Orphan", 2]])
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

    object = source_index("class Query\n field :run, String\n def run; end\n def ready?(admin:); end\nend\n")
    expect(diagnostics(object, runtime([field(owner: "Query", name: :run)]))).to be_empty
  end

  it "requires callbacks to accept each argument and extra" do
    {
      "value:, title: nil, lookahead:" => [],
      "**arguments" => [],
      "arguments" => [],
      "value:, lookahead:" => ["GQLD307"],
      "value:, title: nil" => ["GQLD307"],
      "value:, title:, lookahead:" => ["GQLD307"]
    }.each do |parameters, codes|
      source = source_index(<<~RUBY)
        class Resolver
          field :run, String, extras: [:lookahead] do
            argument :value, String
            argument :title, String, required: false
          end
          def resolve(**arguments); end
          def ready?(#{parameters}); end
        end
      RUBY
      resolver_field = field(
        owner: "Resolver", name: :run, resolver: "Resolver", extras: [:lookahead],
        arguments: [argument(name: :value), argument(name: :title, required: false)]
      )

      expect(diagnostics(source, runtime([resolver_field])).map(&:code)).to eq(codes), parameters
    end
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

  it "tells arguments passed as one Hash from a missing keyword" do
    source = source_index(<<~RUBY)
      class Query
        field :extra, String, extras: [:lookahead]
        def extra(options); end
        field :added, String
        def added(options); end
        field :mixed, String do
          argument :size, Integer
        end
        def mixed(options, size: nil); end
      end
    RUBY
    fields = [
      field(owner: "Query", name: :extra, extras: [:lookahead]),
      field(owner: "Query", name: :added, arguments: [argument(name: :limit)]).merge("extension_resolves" => true),
      field(owner: "Query", name: :mixed, arguments: [argument(name: :size)])
    ]

    expect(diagnostics(source, runtime(fields)).map { |item| [item.code, item.message[/#\w+/]] })
      .to eq([["GQLD302", "#added"], ["GQLD302", "#mixed"]])
  end

  it "suggests names that differ in up to two letters" do
    {
      tatla: true, totho: false, mytitle: true, titleab: true, mytitles: false, tle: true, tit: true, le: false, titel: true, atitle: true, itle: true
    }.each do |parameter, close|
      source = source_index("class Query\n field :run, String do\n  argument :title, String\n end\n def run(#{parameter}: nil); end\nend\n")
      result = diagnostics(source, runtime([field(owner: "Query", name: :run, arguments: [argument(name: :title)])]))

      expect(result.map { |item| [item.code, item.suggestions.map(&:message)] })
        .to eq([["GQLD301", close ? ["Did you mean `title:` instead of `#{parameter}:`?"] : []]]), parameter.to_s
    end
  end

  it "reads the arguments that a resolver class defines" do
    source = source_index(<<~RUBY)
      class FindPost < GraphQL::Schema::Resolver
        argument :post_id, ID, loads: Types::Post
        argument :tag, String, prepare: :clean
        def resolve(post_id:, tag:); end
      end
      class Query
        argument :post_id, ID
        field :post, resolver: FindPost
      end
    RUBY
    runtime_field = field(
      owner: "Query", name: :post, resolver: "FindPost",
      arguments: [argument(name: :post_id, keyword: :post, loads: "Types::Post"), argument(name: :tag, prepare: "clean")]
    )

    expect(diagnostics(source, runtime([runtime_field])).map { |item| [item.code, item.message[/`([^`]+)`/, 1], item.location.start_line] })
      .to eq([["GQLD301", "postId", 4], ["GQLD302", "post_id:", 4], ["GQLD205", "FindPost#clean", 3]])
  end

  it "checks class methods with the positional arguments that GraphQL-Ruby passes" do
    {
      "object, context, size:" => [],
      "object, context = nil, size:" => [],
      "*rest, size:" => [],
      "object = nil, context = nil, options = {}" => [],
      "object, context, options" => [],
      "object, size:" => ["Class method `Query.run` must accept 2 positional arguments: object and context"],
      "object, context, other, size:" => ["Class method `Query.run` must accept 2 positional arguments: object and context"],
      "object, context" => ["GraphQL keyword `size:` is not accepted by `Query.run`"]
    }.each do |parameters, messages|
      source = source_index("class Query\n field :run, String do\n  argument :size, Integer\n end\n def self.run(#{parameters}); end\nend\n")
      kinds = Class.new { class_eval("def self.run(#{parameters}); end", __FILE__, __LINE__) }.method(:run).parameters.map(&:first)
      signature = {
        "visibility" => "public", "required_keywords" => kinds.include?(:keyreq) ? ["size"] : [], "optional_keywords" => [],
        "accepts_keyword_rest" => false, "accepts_positional_rest" => kinds.include?(:rest),
        "required_positionals" => kinds.count(:req), "optional_positionals" => kinds.count(:opt)
      }
      runtime_field = field(owner: "Query", name: :run, arguments: [argument(name: :size)]).merge(
        "class_method" => {
          "owner" => "Query", "name" => "run", "positionals" => %w[object context],
          "source_location" => ["/app/schema.rb", 5], "signature" => signature
        }
      )

      expect(diagnostics(source, runtime([runtime_field])).map(&:message)).to eq(messages), parameters
    end
  end

  it "points at a private class method, and at the field if there is none" do
    source = source_index(<<~RUBY)
      class Query
        field :hidden, String, resolve_static: true
        field :gone, String, resolve_static: true
        private_class_method def self.hidden(context); end
      end
    RUBY
    signature = {
      "visibility" => "private", "required_keywords" => [], "optional_keywords" => [], "accepts_keyword_rest" => false,
      "accepts_positional_rest" => false, "required_positionals" => 1, "optional_positionals" => 0
    }
    methods = {"hidden" => {"source_location" => ["/app/schema.rb", 4], "signature" => signature}, "gone" => {}}
    fields = methods.map do |name, method|
      field(owner: "Query", name: name).merge(
        "class_method" => {"owner" => "Query", "name" => name, "positionals" => %w[context], **method}
      )
    end

    expect(diagnostics(source, runtime(fields)).map { |item| [item.message, item.location.start_line] }).to eq(
      [["Class method `Query.hidden` is private", 4], ["Class method `Query.gone` does not exist", 3]]
    )
  end

  it "advises how to replace what Execution::Next does not call" do
    source = source_index("class Query\n field :run, String do\n  argument :word, String\n end\nend\n")
    ignored = [
      argument(name: :word, prepare: "clean").merge("ignored_by_next" => ["clean"]),
      argument(name: :post_id, keyword: :post).merge("ignored_by_next" => ["load_post"])
    ]
    runtime_field = field(owner: "Query", name: :run, arguments: ignored).merge("underlying_method_defined" => true)

    expect(diagnostics(source, runtime([runtime_field])).map { |item| [item.message[/\A`\w+`/], item.message[/; (.*)/, 1], item.location.start_line] })
      .to eq([["`clean`", "pass a proc to `prepare:`", 3], ["`load_post`", "load it in `object_from_id` or `resolve`", 2]])
  end

  it "finds methods by the path of a dump from another system, and by name on a line with several" do
    source = source_index("class Base\n def other(a:); end; def run(b:); end; def self.run(c:); end\nend\nclass Query < Base\n field :run, String\nend\n")
    runtime_field = field(owner: "Query", name: :run).merge("resolver_source_location" => ["C:\\app\\schema.rb", 2])

    expect(diagnostics(source, runtime([runtime_field])).map(&:message))
      .to eq(["Required Ruby keyword `b:` of `Base#run` has no GraphQL argument"])
  end

  it "accepts keywords as one Hash with a signature from before forbids_keywords" do
    source = source_index("class Query\n field :run, String do\n  argument :size, Integer\n end\nend\n")
    signature = {
      "visibility" => "public", "required_keywords" => [], "optional_keywords" => [], "accepts_keyword_rest" => false,
      "required_positionals" => 0, "optional_positionals" => 1, "accepts_positional_rest" => false
    }
    runtime_field = field(owner: "Query", name: :run, arguments: [argument(name: :size)]).merge("resolver_signature" => signature)

    expect(diagnostics(source, runtime([runtime_field]))).to be_empty
    signature["forbids_keywords"] = true
    expect(diagnostics(source, runtime([runtime_field])).map(&:code)).to eq(["GQLD301"])
  end

  describe "prepare methods" do
    def prepare_diagnostics(definition, resolver: nil, receiver: nil, **values)
      source = source_index(<<~RUBY)
        class Base
          #{definition}
        end
        class Query
          field :run, String do
            argument :value, String
          end
          def run(value:); end
          def resolve(value:); end
        end
      RUBY
      prepared = argument(name: :value, prepare: "clean").merge(values.transform_keys(&:to_s))
      runtime_field = field(owner: "Query", name: :run, resolver: resolver, arguments: [prepared])
                      .merge("receiver" => receiver, "resolver_source_location" => ["/app/schema.rb", resolver ? 9 : 8])
      diagnostics(source, runtime([runtime_field])).map { |item| item.message[/\APrepare method `([^`]+)`/, 1] }
    end

    it "counts the parameters of the method that the dump locates" do
      location = ["/app/schema.rb", 2]
      {
        "value" => [true, false], "value, context" => [false, true], "value, context = nil" => [true, true],
        "value, context, other" => [false, false], "*values" => [true, true]
      }.each do |parameters, (object, resolver)|
        expect(prepare_diagnostics("def clean(#{parameters}); end", prepare_method_dispatch: "object", prepare_source_location: location))
          .to eq(object ? [] : ["Query#clean"]), parameters
        expect(prepare_diagnostics("def self.clean(#{parameters}); end", resolver: "Query", prepare_method_dispatch: "resolver", prepare_source_location: location))
          .to eq(resolver ? [] : ["Query#clean"]), parameters
        expect(prepare_diagnostics("def clean(#{parameters}); end", prepare_source_location: location))
          .to eq(object ? [] : ["Query#clean"]), parameters
        expect(prepare_diagnostics("def self.clean(#{parameters}); end", resolver: "Query", prepare_source_location: location))
          .to eq(resolver ? [] : ["Query#clean"]), parameters
      end
    end

    it "believes what the dump says about the method" do
      location = ["/app/schema.rb", 2]
      expect(prepare_diagnostics("def clean(value); end", prepare_source_location: location, prepare_method_valid: false)).to eq(["Query#clean"])
      expect(prepare_diagnostics("def clean; end", prepare_source_location: location, prepare_method_valid: true)).to be_empty
      expect(prepare_diagnostics("", prepare_source_location: ["/gem/base.rb", 9])).to be_empty
      expect(prepare_diagnostics("end; class Query; def clean(value); end", prepare_method_dispatch: nil)).to eq(["Query#clean"])
    end

    it "names the class that lacks the method" do
      expect(prepare_diagnostics("", receiver: "Heir", prepare_method_dispatch: "object")).to eq(["Heir#clean"])
      expect(prepare_diagnostics("", prepare_method_dispatch: "object")).to eq(["Query#clean"])
      expect(prepare_diagnostics("", resolver: "FindPost", prepare_method_dispatch: "resolver")).to eq(["FindPost#clean"])
      expect(prepare_diagnostics("", resolver: "FindPost", prepare_method_dispatch: nil)).to eq(["FindPost#clean"])
    end

    it "checks only the visibility of a method that is defined under a condition" do
      location = ["/app/schema.rb", 2]
      expect(prepare_diagnostics("(def clean; end) if ENV", prepare_source_location: location)).to be_empty
      expect(prepare_diagnostics("(private def clean; end) if ENV", prepare_source_location: location)).to eq(["Query#clean"])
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
