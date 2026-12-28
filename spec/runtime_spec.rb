# frozen_string_literal: true

require "graphql"
require "tmpdir"

module ReflectorKindsFixture
  class Record
    def name = "record"
  end

  class Choice < GraphQL::Schema::Enum
    value "YES"
  end

  class Filter < GraphQL::Schema::InputObject
    argument :term, String, required: false
  end

  class Item < GraphQL::Schema::Object
    def self.object_class = Record

    field :name, String
    field :missing, String, method: :absent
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

module InvalidPrepareFixture
  class Resolver < GraphQL::Schema::Resolver
    type String, null: false
    argument :value, String, prepare: :normalize

    def resolve(value:) = value
    def self.normalize(value, _context, _required:) = value
  end

  class Query < GraphQL::Schema::Object
    field :run, resolver: Resolver

    if Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.1.8")
      def normalize(value, _required:) = value
    end
  end

  class Schema < GraphQL::Schema
    query Query
  end
end

module ExternalSignatureFixture
  class BadResolveBase < GraphQL::Schema::Resolver
    type String, null: false
    argument :value, String

    def resolve(wrong:) = wrong
  end

  class BadResolve < BadResolveBase
  end

  class BadReadyBase < GraphQL::Schema::Resolver
    type String, null: false
    argument :value, String

    def resolve(value:) = value
    def ready?(_object, **_arguments) = true
  end

  class BadReady < BadReadyBase
  end

  class BadPositionalBase < GraphQL::Schema::Resolver
    type String, null: false

    def resolve(value) = value
  end

  class BadPositional < BadPositionalBase
  end

  class RequiredNullableBase < GraphQL::Schema::Resolver
    type String, null: true
    argument :tag, String, required: :nullable

    def resolve(tag:) = tag
  end

  class RequiredNullable < RequiredNullableBase
  end

  class Query < GraphQL::Schema::Object
    field :bad_resolve, resolver: BadResolve
    field :bad_ready, resolver: BadReady
    field :bad_positional, resolver: BadPositional
    field :required_nullable, resolver: RequiredNullable
  end

  class Schema < GraphQL::Schema
    query Query
  end
end

module DumpValueFixture
  class Query < GraphQL::Schema::Object
    field :keyed, String, hash_key: :value
    field :nested, String, dig: %i[value name]
    field :echo, GraphQL::Types::JSON do
      argument :payload, GraphQL::Types::JSON, required: false,
                                               default_value: {mode: :fast, values: [Float::NAN, Float::INFINITY]}
    end

    def echo(payload:) = payload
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

  # The diagnostics for the code, and the fields of its schema as a dump has them.
  def inspect_schema(code, schema)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.rb")
      File.write(path, code)
      load path
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      source = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false).load
      reflected = GraphQL::Doctor::Runtime::Reflector.new(Object.const_get(schema), source_index: source).call
      dump = File.join(directory, "schema.json")
      File.open(dump, "w") { |io| GraphQL::Doctor::Runtime::Dump.write(reflected, io) }
      runtime = GraphQL::Doctor::Runtime::Dump.read(dump)
      correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
      fields = runtime["types"].flat_map { |type| type["fields"] }.to_h { |field| [field["graphql_name"], field] }
      [GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call, fields]
    end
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

    mutation = runtime.fetch("types").find { |type| type["ruby_class"] == "Types::MutationType" }
    rename = mutation.fetch("fields").find { |field| field["graphql_name"] == "renameUser" }
    actor = rename.fetch("arguments").find { |argument| argument["graphql_name"] == "actorId" }
    expect(actor).to include("as" => "actor", "loads" => "Types::UserType")

    search = query.fetch("fields").find { |field| field["graphql_name"] == "search" }
    expect(search.fetch("arguments").first["prepare_source_location"]).to be_an(Array)
    expect(search.fetch("arguments").first["prepare_method_valid"]).to be(true)
    expected_dispatch = Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.1.8") ? "object" : "resolver"
    expect(search.fetch("arguments").first["prepare_method_dispatch"]).to eq(expected_dispatch)
    expect(search.fetch("callback_source_locations")).to include("ready?" => an_instance_of(Array))
    expect(user.fetch("resolver_signature")).to include(
      "required_keywords" => %w[user nickname tag lookahead], "optional_keywords" => ["friends"]
    )
    expect(user.fetch("callback_signatures").fetch("ready?")).to include(
      "accepts_keyword_rest" => true, "required_positionals" => 0
    )

    payload = runtime.fetch("types").find { |type| type["name"] == "RenameUserPayload" }
    expect(payload).to include("ruby_class" => nil)
    expect(payload.fetch("fields").map { |field| [field["owner"], field["graphql_name"]] }).to include(
      ["Mutations::RenameUser", "user"]
    )
  end

  it "executes every resolver style in the valid fixture" do
    queries = [
      '{ post { id title } search(term: " value ") { id } echo(value: " value ") }',
      '{ user(userId: "1", friendIds: ["2"], nickname: "n", tag: "t") { id name } }',
      '{ user(userId: "1", tag: null) { id name } }',
      'mutation { createPost(title: "T") { post { id title } } }',
      'mutation { renameUser(input: { actorId: "1", name: "N" }) { user { id name } } }',
      'mutation { renameUser(input: { actorId: "1", clientMutationId: "c" }) ' \
      "{ clientMutationId user { id name } } }"
    ]

    results = queries.map do |query|
      result = DummySchema.execute(query)
      expect(result["errors"]).to be_nil, result.to_h.inspect
      expect(result["data"]).not_to be_nil
      result
    end
    expect(results[0].dig("data", "echo")).to eq("value")
    expect(results[1].dig("data", "user")).to eq("id" => "1", "name" => "n:t:1")
    expect(results[2].dig("data", "user")).to eq("id" => "1", "name" => "anonymous::")
    expect(results[3].dig("data", "createPost", "post", "title")).to eq("T")
    expect(results[4].dig("data", "renameUser", "user")).to eq("id" => "1", "name" => "N")
    expect(results[5].dig("data", "renameUser", "clientMutationId")).to eq("c")
  end

  it "reflects a prepare signature that fails during execution" do
    expect do
      InvalidPrepareFixture::Schema.execute('{ run(value: "x") }')
    end.to raise_error(ArgumentError, /required/)

    runtime = GraphQL::Doctor::Runtime::Reflector.new(InvalidPrepareFixture::Schema).call
    type = runtime.fetch("types").find { |item| item["ruby_class"] == "InvalidPrepareFixture::Query" }
    field = type.fetch("fields").first
    expect(field.fetch("arguments").first["prepare_method_valid"]).to be(false)
  end

  it "does not expect resolvers to take what extensions consume" do
    source_text = <<~RUBY
      module ExtensionFixture
        class Loud < GraphQL::Schema::FieldExtension
          extras [:path]
          def resolve(object:, arguments:, **) = yield(object, arguments)
        end

        class Limit < GraphQL::Schema::FieldExtension
          def apply = field.argument(:limit, Integer, required: false)

          def resolve(object:, arguments:, **)
            yield(object, arguments.except(:limit), arguments[:limit])
          end
        end

        class Item < GraphQL::Schema::Object
          field :name, String
          def name = "item"
        end

        class Query < GraphQL::Schema::Object
          field :items, Item.connection_type do
            argument :term, String, required: false
          end
          def items(term: "any") = [term]

          field :loud, String, extensions: [Loud]
          def loud = "loud"

          field :broken, Item.connection_type do
            argument :term, String, required: false
          end
          def broken = []

          field :limited, [String], extensions: [Limit] do
            argument :skipped, Integer, required: false
          end
          def limited = %w[a b]
        end

        class Rename < GraphQL::Schema::Mutation
          field :name, String
          def resolve = {name: "new"}
        end

        class Mutation < GraphQL::Schema::Object
          field :rename, mutation: Rename
        end

        class Schema < GraphQL::Schema
          query Query
          mutation Mutation
        end
      end
    RUBY
    source = Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), source_text)
      local_config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      GraphQL::Doctor::Source::Loader.new(root: directory, config: local_config, cache: false).load
    end
    Object.class_eval(source_text)
    runtime = GraphQL::Doctor::Runtime::Reflector.new(ExtensionFixture::Schema).call
    correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
    result = GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call

    expect(result.map(&:message)).to contain_exactly(
      "GraphQL keyword `term:` is not accepted by `ExtensionFixture::Query#broken`",
      "GraphQL keyword `skipped:` is not accepted by `ExtensionFixture::Query#limited`"
    )
    response = ExtensionFixture::Schema.execute("{ loud items(first: 1) { nodes { name } } }").to_h
    expect(response).to eq("data" => {"loud" => "loud", "items" => {"nodes" => [{"name" => "item"}]}})
  end

  it "checks the subscribe and update methods of subscriptions" do
    source_text = <<~RUBY
      module SubscriptionFixture
        class Base < GraphQL::Schema::Subscription
          argument :id, String
          field :name, String
        end

        class BadUpdate < Base
          def subscribe(id:) = {name: id}
          def update(name:) = {name: name}
        end

        class BadSubscribe < Base
          def subscribe = {name: "x"}
        end

        class Good < Base
          def update(**) = {name: "x"}
        end

        class OwnResolve < Base
          def resolve(id:) = {name: id}
          def update(name:) = {name: name}
        end

        class Rename < GraphQL::Schema::Mutation
          argument :id, String
          field :name, String
          def resolve(id:) = update(id)
          def update(name) = {name: name}
        end

        class Subscription < GraphQL::Schema::Object
          field :bad_update, subscription: BadUpdate
          field :bad_subscribe, subscription: BadSubscribe
          field :good, subscription: Good
          field :own_resolve, subscription: OwnResolve
        end

        class Query < GraphQL::Schema::Object
          field :name, String, hash_key: :name
          field :rename, mutation: Rename
        end

        class Schema < GraphQL::Schema
          query Query
          subscription Subscription
        end
      end
    RUBY
    source = Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), source_text)
      local_config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      GraphQL::Doctor::Source::Loader.new(root: directory, config: local_config, cache: false).load
    end
    Object.class_eval(source_text)
    runtime = GraphQL::Doctor::Runtime::Reflector.new(SubscriptionFixture::Schema).call
    correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
    result = GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call

    expect(result.map { |diagnostic| [diagnostic.code, diagnostic.message[/`(.*)`/, 1]] }).to contain_exactly(
      ["GQLD307", "SubscriptionFixture::BadUpdate#update"],
      ["GQLD307", "SubscriptionFixture::BadSubscribe#subscribe"]
    )
  end

  it "checks the method that each type has for an inherited field" do
    source_text = <<~RUBY
      module InheritanceFixture
        module Titled
          include GraphQL::Schema::Interface
          field :title, String do
            argument :size, Integer
          end
          field :slug, String
          def title = raise(NotImplementedError)
        end

        class Base < GraphQL::Schema::Object
          field :name, String do
            argument :short, String, required: :nullable, as: :brief
          end
          def name(brief:) = brief
        end

        class Good < Base
          implements Titled
          def title(size:) = size.to_s
          def slug = "good"
        end

        class Bad < Base
          implements Titled
          def title(length:) = length.to_s
          def name(short:) = short
        end

        class Changed < GraphQL::Schema::Subscription
          field :name, String
          def update = {name: "x"}
        end

        class Subscription < GraphQL::Schema::Object
          field :changed, subscription: Changed
        end

        class Query < GraphQL::Schema::Object
          field :good, Good
          field :bad, Bad
          def good = {}
          def bad = {}
        end

        class Schema < GraphQL::Schema
          query Query
          subscription Subscription
        end
      end
    RUBY
    source = Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), source_text)
      local_config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      GraphQL::Doctor::Source::Loader.new(root: directory, config: local_config, cache: false).load
    end
    Object.class_eval(source_text)
    reflected = GraphQL::Doctor::Runtime::Reflector.new(InheritanceFixture::Schema).call
    dumped = Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.json")
      File.open(path, "w") { |io| GraphQL::Doctor::Runtime::Dump.write(reflected, io) }
      GraphQL::Doctor::Runtime::Dump.read(path)
    end

    [reflected, dumped].each do |runtime|
      correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
      result = GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call

      expect(result.map(&:message)).to contain_exactly(
        "GraphQL keyword `size:` is not accepted by `InheritanceFixture::Bad#title`",
        "Required Ruby keyword `length:` of `InheritanceFixture::Bad#title` has no GraphQL argument",
        "GraphQL keyword `brief:` is not accepted by `InheritanceFixture::Bad#name`",
        "Required Ruby keyword `short:` of `InheritanceFixture::Bad#name` has no GraphQL argument",
        "Resolver method `InheritanceFixture::Bad#slug` was not found; the underlying object may provide it"
      )
      expect(result.map(&:fingerprint).uniq.length).to eq(5)
      expect(correlation.runtime_only).to be_empty
    end
  end

  it "checks each field once where the schema has it" do
    result, = inspect_schema(<<~RUBY, "PlacedContracts::Schema")
      module PlacedContracts
        class Named < GraphQL::Schema::Resolver
          type String, null: true
          argument :size, Integer
          def resolve(length:) = length
        end
        module Unused
          include GraphQL::Schema::Interface
          field :alone, String do
            argument :size, Integer
          end
          def alone = "alone"
        end
        module Shared
          include GraphQL::Schema::Interface
          field :shared, resolver: Named
        end
        class Base < GraphQL::Schema::Object
          field :total, String
          def total(size:) = size
        end
        class Only < Base
          implements Shared
        end
        class Query < GraphQL::Schema::Object
          field :only, Only
          field :unused, Unused
          field :resolve, String
          field :guarded, String
          field :secret, String
          def only = {}
          def unused = {}
          def resolve = "resolve"
          protected def guarded = "guarded"
          private def secret = "secret"
        end
        class Schema < GraphQL::Schema
          query Query
        end
      end
    RUBY

    expect(result.map { |item| [item.fingerprint, item.message[/#.*/]] }).to contain_exactly(
      ["PlacedContracts::Unused:alone:GQLD301:size", "#alone`"],
      ["PlacedContracts::Shared:shared:GQLD301:size", "#resolve`"],
      ["PlacedContracts::Shared:shared:GQLD302:length", "#resolve` has no GraphQL argument"],
      ["PlacedContracts::Base:total:GQLD302:size", "#total` has no GraphQL argument"],
      ["PlacedContracts::Query:guarded:GQLD204", "#guarded` is protected"],
      ["PlacedContracts::Query:secret:GQLD204", "#secret` is private"]
    )
  end

  it "knows which arguments GraphQL-Ruby always passes" do
    _, fields = inspect_schema(<<~RUBY, "RequiredContracts::Schema")
      module RequiredContracts
        class Custom < GraphQL::Schema::Validator
          def initialize(names:, **rest)
            @one_of = names
            super(**rest)
          end

          def validate(_object, _context, _value) = nil
        end
        class Tagged < GraphQL::Schema::Resolver
          type String, null: true
          argument :tag_name, String, required: :nullable
          argument :plain, String, required: false
          argument :size, Integer, required: false
          validates Custom => {names: [:size]}
          def resolve(tag_name:, plain: nil, size: nil) = [tag_name, plain, size].compact.join
        end
        class Query < GraphQL::Schema::Object
          field :tagged, resolver: Tagged
        end
        class Schema < GraphQL::Schema
          query Query
        end
      end
    RUBY

    expect(fields["tagged"]["arguments"].to_h { |argument| argument.values_at("graphql_name", "required") })
      .to eq("tagName" => true, "plain" => false, "size" => false)
    expect(RequiredContracts::Schema.execute("{ tagged(plain: \"x\") }")["errors"]).not_to be_nil
    expect(RequiredContracts::Schema.execute("{ tagged(tagName: null) }")["errors"]).to be_nil
  end

  it "accepts the prepare methods that GraphQL-Ruby can call" do
    methods = {
      type: {
        one: "value", optional: "value, other = nil", rest: "*values", two: "value, other", none: "", keyword: "value, other:"
      },
      resolver: {
        both: "value, context", default: "value, context = nil", more: "value, context, other = nil", all: "*values",
        single: "value", three: "value, context, other", key: "value, context, other:"
      }
    }
    methods.delete(:resolver) if Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.1.8")
    resolvers = methods.fetch(:resolver, {}).map do |name, parameters|
      <<~RUBY
        class #{name.capitalize} < GraphQL::Schema::Resolver
          type String, null: true
          argument :value, String, prepare: :clean_#{name}
          def self.clean_#{name}(#{parameters}) = "clean"
          def resolve(value:) = value
        end
      RUBY
    end
    fields = methods[:type].map do |name, parameters|
      <<~RUBY
        field(:#{name}, String) { argument :value, String, prepare: :clean_#{name} }
        def #{name}(value:) = value
        def clean_#{name}(#{parameters}) = "clean"
      RUBY
    end
    fields += methods.fetch(:resolver, {}).keys.map { |name| "field :#{name}, resolver: #{name.capitalize}" }
    result, = inspect_schema(<<~RUBY, "PrepareContracts::Schema")
      module PrepareContracts
        #{resolvers.join}
        class Query < GraphQL::Schema::Object
          #{fields.join("\n")}
        end
        class Schema < GraphQL::Schema
          query Query
        end
      end
    RUBY
    failing = methods.values.flat_map(&:keys).reject do |name|
      PrepareContracts::Schema.execute("{ #{name}(value: \"raw\") }", root_value: 1)["data"] == {name.to_s => "clean"}
    rescue ArgumentError
      false
    end

    expect(failing).to eq(%i[two none keyword single three key].first(methods.one? ? 3 : 6))
    expect(result.map { |item| [item.code, item.message[/#clean_(\w+)/, 1]] }).to match_array(failing.map { |name| ["GQLD205", name.to_s] })
  end

  it "looks for prepare methods where the version of GraphQL-Ruby calls them" do
    result, = inspect_schema(<<~RUBY, "PrepareVersions::Schema")
      module PrepareVersions
        class Find < GraphQL::Schema::Resolver
          type String, null: true
          argument :value, String, prepare: :clean
          def self.clean(value, context) = value
          def resolve(value:) = value
        end
        class Query < GraphQL::Schema::Object
          field :find, resolver: Find
          field(:plain, String) { argument :value, String, prepare: :to_a }
          def plain(value:) = value
        end
        class Schema < GraphQL::Schema
          query Query
        end
      end
    RUBY
    expect(result.map(&:message)).to include(a_string_starting_with("Prepare method `PrepareVersions::Query#to_a`"))

    dispatches = %w[2.1.7 2.1.8 2.1.9].map do |version|
      stub_const("GraphQL::VERSION", version)
      fields = GraphQL::Doctor::Runtime::Reflector.new(PrepareVersions::Schema).call["types"].flat_map { |type| type["fields"] }
      fields.to_h { |field| [field["graphql_name"], field.dig("arguments", 0, "prepare_method_dispatch")] }
    end
    expect(dispatches).to eq([{"find" => nil, "plain" => nil}] + ([{"find" => "resolver", "plain" => nil}] * 2))
  end

  it "uses only a named class that is no Hash as the class of the underlying object" do
    record = stub_const("UnderlyingRecord", Class.new { def name = "name" })
    classes = {
      "Record" => record, "Hash" => Hash, "Row" => stub_const("UnderlyingRow", Class.new(Hash)), "None" => nil,
      "Text" => "UnderlyingRecord", "Module" => Enumerable, "Anonymous" => Class.new(record)
    }
    types = classes.map do |name, object_class|
      stub_const("Underlying#{name}Type", Class.new(GraphQL::Schema::Object) do
        define_singleton_method(:object_class) { object_class }
        field :name, String
      end)
    end
    interface = stub_const("UnderlyingInterface", Module.new do
      include GraphQL::Schema::Interface
      define_singleton_method(:object_class) { record }
      field :name, String
    end)
    mutation = stub_const("UnderlyingMutation", Class.new(GraphQL::Schema::Mutation))
    # GraphQL-Ruby has `object_class` for mutations too, but there it is the base class of the payload.
    mutation.field(:name, String)
    query = stub_const("UnderlyingQuery", Class.new(GraphQL::Schema::Object) do
      types.each_with_index { |type, index| field "type#{index}", type }
      field :interface, interface
      field :mutation, mutation: mutation
    end)
    schema = stub_const("UnderlyingSchema", Class.new(GraphQL::Schema) { query(query) })

    fields = GraphQL::Doctor::Runtime::Reflector.new(schema).call["types"].flat_map { |type| type["fields"] }
    found = fields.select { |field| field["graphql_name"] == "name" }
                  .to_h { |field| [field["owner"], field.values_at("underlying_object_class", "underlying_method_defined")] }
    expect(found.length).to eq(9)
    expect(found.reject { |_owner, values| values == [nil, nil] }).to eq("UnderlyingRecordType" => ["UnderlyingRecord", true])
  end

  it "dumps only the methods of named extensions of the application" do
    after = stub_const("DumpedAfter", Class.new(GraphQL::Schema::FieldExtension) { def after_resolve(value:, **) = value })
    unnamed = Class.new(GraphQL::Schema::FieldExtension) { def resolve(**) = [] }
    item = stub_const("DumpedItem", Class.new(GraphQL::Schema::Object) { field :name, String, hash_key: :name })
    query = stub_const("DumpedQuery", Class.new(GraphQL::Schema::Object) do
      field :items, item.connection_type, extensions: [after, unnamed]
    end)
    schema = stub_const("DumpedSchema", Class.new(GraphQL::Schema) { query(query) })

    runtime = GraphQL::Doctor::Runtime::Reflector.new(schema).call
    items = runtime["types"].flat_map { |type| type["fields"] }.find { |field| field["graphql_name"] == "items" }
    expect(items["extension_methods"].map { |method| method.values_at("owner", "name") }).to eq([%w[DumpedAfter after_resolve]])
    expect(items["extensions"]).to end_with("DumpedAfter")

    read = Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.json")
      File.open(path, "w") { |io| GraphQL::Doctor::Runtime::Dump.write(runtime, io) }
      GraphQL::Doctor::Runtime::Dump.read(path)
    end
    expect(read).to eq(runtime)
  end

  it "reflects the classes of GraphQL-Ruby itself without the hooks of an application" do
    query = stub_const("BareQuery", Class.new(GraphQL::Schema::Object) do
      field :classic, mutation: GraphQL::Schema::RelayClassicMutation
      field :subscribed, resolver: GraphQL::Schema::Subscription
    end)
    schema = stub_const("BareSchema", Class.new(GraphQL::Schema) { query(query) })

    fields = nil
    expect { fields = GraphQL::Doctor::Runtime::Reflector.new(schema).call["types"].flat_map { |type| type["fields"] } }
      .to output(/SubscriptionPayload|\A\z/).to_stderr
    classic, subscribed = fields.select { |field| field["owner"] == "BareQuery" }
    expect(classic["arguments"].map { |argument| argument["keyword"] }).to eq(["input"])
    expect(classic["resolver_signature"]).to be_nil
    expect(subscribed["callback_signatures"].keys).to eq(%w[ready? authorized?])
  end

  it "checks the methods that Execution::Next calls" do
    skip "needs GraphQL-Ruby 2.6.3" if Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.6.3")

    code = <<~RUBY
      module NextContracts
        module Titled
          include GraphQL::Schema::Interface
          field :title, String, resolve_static: true
        end
        class Query < GraphQL::Schema::Object
          implements Titled
          def self.title(context) = "title"
          field :good, String, resolve_static: true do
            argument :size, Integer
          end
          def self.good(context, size:) = "good"
          field :named, String, resolve_each: :find_named
          def self.find_named(object, context) = "named"
          field :gone, String, resolve_static: true
          field :hidden, String, resolve_static: true
          private_class_method def self.hidden(context) = "hidden"
          field :renamed, String, resolve_batch: true do
            argument :size, Integer
          end
          def self.renamed(objects, context, length:) = objects
          field :short, String, resolve_each: true
          def self.short(object) = "short"
          field :deaf, String, resolve_static: true do
            argument :size, Integer
          end
          def self.deaf(context) = "deaf"
          field :blind, String, resolve_each: true, extras: [:lookahead]
          def self.blind(object, context, other: nil) = "blind"
          field :lenient, String, resolve_static: true, extras: [:lookahead] do
            argument :size, Integer
          end
          def self.lenient(context, options) = options.keys.join(" ")
          field :ignored, String
          def ignored = "ignored"
          field :kept, String, resolve_legacy_instance_method: true
          def kept = "kept"
          field :hash, String, method_conflict_warning: false
        end
        class Save < GraphQL::Schema::Mutation
          field :text, String
          field :keyed, String, hash_key: :keyed
          def resolve = { text: "text", keyed: "keyed" }
        end
        class Mutation < GraphQL::Schema::Object
          field :save, mutation: Save
        end
        class Schema < GraphQL::Schema
          query Query
          mutation Mutation
          use GraphQL::Execution::Next, as_default: true
        end
      end
    RUBY

    Dir.mktmpdir do |directory|
      path = File.join(directory, "next_contracts.rb")
      File.write(path, code)
      load path
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      source = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false).load
      dump = File.join(directory, "schema.json")
      File.open(dump, "w") do |io|
        GraphQL::Doctor::Runtime::Dump.write(GraphQL::Doctor::Runtime::Reflector.new(NextContracts::Schema, source_index: source).call, io)
      end
      runtime = GraphQL::Doctor::Runtime::Dump.read(dump)
      correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
      result = GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call

      expect(result.map { |item| [item.code, item.message[/`([^`]+)`/, 1]] }).to contain_exactly(
        ["GQLD202", "NextContracts::Query.gone"],
        ["GQLD202", "NextContracts::Query.hidden"],
        ["GQLD301", "size:"],
        ["GQLD302", "length:"],
        ["GQLD302", "NextContracts::Query.short"],
        ["GQLD301", "size:"],
        ["GQLD306", "lookahead:"],
        ["GQLD201", "NextContracts::Query#ignored"],
        ["GQLD201", "NextContracts::Save#text"]
      )
      expect(result.map(&:message)).to include("Class method `NextContracts::Query.hidden` is private")
    end

    working = NextContracts::Schema.execute("{ title good(size: 1) named lenient(size: 1) kept }", root_value: Object.new)
    expect(working["data"].values).to eq(["title", "good", "named", "size lookahead", "kept"])
    expect(NextContracts::Schema.execute("mutation { save { keyed } }").to_h).to eq("data" => {"save" => {"keyed" => "keyed"}})
    expect { NextContracts::Schema.execute("mutation { save { text } }") }.to raise_error(NoMethodError)
    %w[gone hidden renamed(size:1) short deaf(size:1) blind ignored].each do |field|
      expect { NextContracts::Schema.execute("{ #{field} }", root_value: Object.new) }.to raise_error(StandardError), field
    end
  end

  it "finds the fields for which Execution::Next loads one object at a time" do
    skip "needs GraphQL-Ruby 2.6.3" if Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.6.3")

    code = <<~RUBY
      module Batching
        CALLS = []
        class Source < GraphQL::Dataloader::Source
          def fetch(keys) = CALLS.push(keys) && keys
        end
        class ResolverField < GraphQL::Schema::Resolver
          type Integer, null: true
          def resolve = dataloader.with(Source).load(object)
        end
        class Item < GraphQL::Schema::Object
          field :each, Integer, resolve_each: true
          def self.each(object, context) = context.dataload(Source, object)
          field :legacy, Integer, resolve_legacy_instance_method: :load_legacy
          def load_legacy = dataloader.with(Source).load(object)
          field :batch, Integer, resolve_batch: true
          def self.batch(objects, context) = context.dataload_all(Source, objects)
          field :resolver, resolver: ResolverField
          field :plain, Integer, resolve_each: true
          def self.plain(object, context) = object # no dataloader
        end
        class Moved < GraphQL::Schema::Object
          field :ignored, Integer
          def ignored = dataload(Source, object)
        end
        class Query < GraphQL::Schema::Object
          field :items, [Item], resolve_static: true
          def self.items(context) = [1, 2, 3]
          field :moved, Moved
          field :once, Integer, resolve_each: true
          def self.once(object, context) = context.dataload(Source, 1)
        end
        class Schema < GraphQL::Schema
          query Query
          use GraphQL::Dataloader
          use GraphQL::Execution::Next, as_default: true
        end
      end
    RUBY
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "batching.rb"), code)
      config = GraphQL::Doctor::Config.new(
        "schema" => "Batching::Schema", "require" => "batching.rb", "include" => ["batching.rb"]
      )
      first, cached = Array.new(2) { GraphQL::Doctor::Runner.new(config: config, root: directory).check.diagnostics }
      expect(cached).to eq(first)
      expect(first.select { |item| item.code == "GQLD206" }.map { |item| item.message[/`([^`]+)`/, 1] })
        .to eq(["Batching::Item.each", "Batching::Item#load_legacy"])
      expect(first.find { |item| item.message.include?("Moved#ignored") }.message).to include("`resolve_batch: true` that loads")
    end

    slow = %w[each legacy batch resolver plain].select do |field|
      Batching::CALLS.clear
      Batching::Schema.execute("{ items { #{field} } }")
      Batching::CALLS.length > 1
    end
    expect(slow).to eq(%w[each legacy])
  end

  it "follows the default execution of the schema" do
    skip "needs GraphQL-Ruby 2.6.3" if Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.6.3")

    code = <<~RUBY
      module Defaults
        class Source < GraphQL::Dataloader::Source
          def fetch(keys) = keys
        end
        class One < GraphQL::Schema::FieldExtension
          def resolve(object:, arguments:, context:) = yield(object, arguments)
        end
        class Many < GraphQL::Schema::FieldExtension
          def resolve(objects:, arguments:, context:) = yield(objects, arguments)
        end
        module Idle
          include GraphQL::Schema::Interface
          field :idle, String, resolve_static: true
        end
        class Item < GraphQL::Schema::Object
          field :shown, Integer, resolve_each: true
          def self.shown(object, context) = context.dataload(Source, object)
          field :hidden, Integer, resolve_each: true
          private_class_method def self.hidden(object, context) = context.dataload(Source, object)
          field :one, Integer, resolve_static: true, extensions: [One]
          field :many, Integer, resolve_static: true, extensions: [Many]
          def self.one(context) = 1
          def self.many(context) = 1
        end
        class Query < GraphQL::Schema::Object
          field :item, Item, resolve_static: true
          def self.item(context) = 1
          field :idle, Idle, resolve_static: true
          def self.idle(context) = nil
        end
        class Schema < GraphQL::Schema
          query Query
          use GraphQL::Dataloader
          use GraphQL::Execution::Next
        end
        class NextSchema < Schema
          use GraphQL::Execution::Next, as_default: true
        end
      end
    RUBY

    legacy, following = %w[Schema NextSchema].map do |name|
      Object.send(:remove_const, :Defaults) if defined?(Defaults)
      inspect_schema(code, "Defaults::#{name}").first.select { |item| item.code != "GQLD201" }
                                               .map { |item| [item.code, item.message[/`([^`]+)`/, 1]] }
    end
    hidden = ["GQLD202", "Defaults::Item.hidden"]
    expect(legacy).to contain_exactly(hidden, ["GQLD307", "Defaults::Many#resolve"])
    expect(following).to contain_exactly(
      hidden, ["GQLD307", "Defaults::One#resolve"], ["GQLD206", "Defaults::Item.shown"], ["GQLD206", "Defaults::Item.hidden"]
    )
  end

  it "finds the prepare and load methods that Execution::Next skips" do
    skip "needs GraphQL-Ruby 2.6.3" if Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.6.3")

    code = <<~RUBY
      module NextArguments
        class Post < GraphQL::Schema::Object
          field :id, String, hash_key: :id
        end
        class Clean < GraphQL::Schema::InputObject
          argument :word, String, prepare: :clean
          def clean(value) = "prepared"
        end
        class Save < GraphQL::Schema::Mutation
          argument :name, String, prepare: :clean, required: false
          argument :post_id, ID, loads: Post, required: false
          argument :other_id, ID, loads: Post, required: false
          field :seen, String, hash_key: :seen
          def self.clean(value, context) = "prepared"
          def load_post(id) = {id: "custom"}
          def resolve(name: nil, post: nil, other: nil) = {seen: [name, post, other].compact.join(" ")}
        end
        class SaveClassic < GraphQL::Schema::RelayClassicMutation
          argument :name, String, prepare: :clean, required: false
          argument :word, String, required: false
          field :seen, String, hash_key: :seen
          def self.clean(value, context) = "prepared"
          def load_word(word) = "loaded"
          def resolve(name: nil, word: nil) = {seen: [name, word].compact.join(" ")}
        end
        class Mutation < GraphQL::Schema::Object
          field :save, mutation: Save
          field :classic, mutation: SaveClassic
        end
        class Query < GraphQL::Schema::Object
          field :named, String, resolve_static: true do
            argument :word, String, prepare: :clean
          end
          field :proc, String, resolve_static: true do
            argument :word, String, prepare: ->(value, _context) { "prepared" }
          end
          field :input, String, resolve_static: true do
            argument :word, Clean
          end
          def clean(value) = "prepared"
          def self.named(context, word:) = word
          def self.proc(context, word:) = word
          def self.input(context, word:) = word[:word]
          def named(word:) = word
          def input(word:) = word[:word]
        end
        class Schema < GraphQL::Schema
          query Query
          mutation Mutation
          use GraphQL::Execution::Next
          def self.object_from_id(id, context) = {id: "global"}
          def self.resolve_type(type, object, context) = Post
        end
        class NextSchema < Schema
          use GraphQL::Execution::Next, as_default: true
        end
      end
    RUBY

    found = Dir.mktmpdir do |directory|
      path = File.join(directory, "next_arguments.rb")
      File.write(path, code)
      load path
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      source = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false).load
      [NextArguments::Schema, NextArguments::NextSchema].map do |schema|
        runtime = GraphQL::Doctor::Runtime::Reflector.new(schema, source_index: source).call
        correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
        GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call
                                       .select { |item| item.code == "GQLD205" }.map { |item| item.message.scan(/`([^`]+)`/).flatten.first(2) }
      end
    end

    expect(found.first).to be_empty
    expect(found.last).to contain_exactly(%w[clean word], %w[clean name], %w[load_post postId], %w[load_word word])

    legacy, following = %i[execute execute_next].map do |execute|
      [%(query { named(word: "raw") }), %(mutation { save(name: "raw") { seen } }), "mutation { save(postId: 1) { seen } }",
       %(mutation { classic(input: {word: "raw"}) { seen } }), %(mutation { classic(input: {name: "raw"}) { seen } }),
       %(query { input(word: {word: "raw"}) })].map do |query|
        NextArguments::Schema.public_send(execute, query, root_value: Object.new).to_h["data"].to_s[/raw|prepared|loaded|custom|global/]
      end
    end
    expect(legacy).to eq(%w[prepared prepared custom loaded prepared prepared])
    expect(following).to eq(%w[raw raw global raw prepared prepared])
  end

  it "checks the keywords that field extensions accept" do
    code = <<~RUBY
      module ExtensionContracts
        class Rest < GraphQL::Schema::FieldExtension
          def resolve(object:, arguments:, **) = yield(object, arguments)
          def after_resolve(value:, **) = value
        end
        class Renamed < GraphQL::Schema::FieldExtension
          def resolve(object:, args:, context:) = yield(object, args)
        end
        class Short < GraphQL::Schema::FieldExtension
          def after_resolve(value:) = value
        end
        class Query < GraphQL::Schema::Object
          field :rest, String, extensions: [Rest]
          field :renamed, String, extensions: [Renamed]
          field :again, String, extensions: [Renamed]
          field :short, String, extensions: [Short]
          def rest = "rest"
          def renamed = "renamed"
          def again = "again"
          def short = "short"
        end
        class Schema < GraphQL::Schema
          query Query
        end
      end
    RUBY

    result = Dir.mktmpdir do |directory|
      path = File.join(directory, "extension_contracts.rb")
      File.write(path, code)
      load path
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      source = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false).load
      dump = File.join(directory, "schema.json")
      File.open(dump, "w") do |io|
        GraphQL::Doctor::Runtime::Dump.write(
          GraphQL::Doctor::Runtime::Reflector.new(ExtensionContracts::Schema, source_index: source).call, io
        )
      end
      runtime = GraphQL::Doctor::Runtime::Dump.read(dump)
      correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
      GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call
    end

    expect(result.map { |item| [item.code, item.message[/`([^`]+)`/, 1], item.location.start_line] }).to contain_exactly(
      ["GQLD307", "ExtensionContracts::Renamed#resolve", 7], ["GQLD307", "ExtensionContracts::Short#after_resolve", 10]
    )
    expect(ExtensionContracts::Schema.execute("{ rest }", root_value: 1).to_h).to eq("data" => {"rest" => "rest"})
    %w[renamed short].each do |field|
      expect { ExtensionContracts::Schema.execute("{ #{field} }", root_value: 1) }.to raise_error(ArgumentError), field
    end
  end

  it "reports an extension of a gem once and not for every field" do
    stub_const("GemExtension", Class.new(GraphQL::Schema::FieldExtension) { def resolve(object:, other:) = yield(object, other) })
    code = <<~RUBY
      class SharedExtensionQuery < GraphQL::Schema::Object
        field(:a, String, hash_key: :a, extensions: [GemExtension])
        field(:b, String, hash_key: :b, extensions: [GemExtension])
      end
    RUBY
    result = Dir.mktmpdir do |directory|
      path = File.join(directory, "shared_extension.rb")
      File.write(path, code)
      load path
      schema = stub_const("SharedExtensionSchema", Class.new(GraphQL::Schema) { query SharedExtensionQuery })
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      source = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false).load
      runtime = GraphQL::Doctor::Runtime::Reflector.new(schema, source_index: source).call
      correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
      GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call
    end

    expect(result.map { |item| [item.code, item.location.start_line] }).to eq([["GQLD307", 2]])
  end

  it "checks fields that helpers, loops and conditions define" do
    code = <<~RUBY
      module HelperContracts
        class Base < GraphQL::Schema::Object
          def self.money_field(name, **options, &block) = field(name, String, **options, &block)
        end
        class Query < Base
          money_field(:total) { argument :currency, String }
          money_field(:tax) { argument :currency, String }
          money_field(:fee, resolver_method: :compute_fee) { argument :currency, String }
          money_field :unknown
          %w[first second].each { |name| field(name, String) { argument :size, Integer, required: false } }
          if true
            field(:sometimes, String) { argument :size, Integer }
          end
          def total(curency:) = curency
          def tax(currency:) = currency
          def compute_fee(curency:) = curency
          define_method(:first) { |size: nil| size.to_s }
          define_method(:second) { |size:| size.to_s }
          def sometimes = "never"
        end
        class Schema < GraphQL::Schema
          query Query
        end
      end
    RUBY

    result = Dir.mktmpdir do |directory|
      path = File.join(directory, "helper_contracts.rb")
      File.write(path, code)
      load path
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      source = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false).load
      runtime = GraphQL::Doctor::Runtime::Reflector.new(HelperContracts::Schema, source_index: source).call
      correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
      GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call
    end

    expect(result.map { |item| [item.code, item.message[/`([^`]+#[^`]+)`/, 1], item.location.start_line] }).to contain_exactly(
      ["GQLD301", "HelperContracts::Query#total", 14], ["GQLD302", "HelperContracts::Query#total", 14],
      ["GQLD301", "HelperContracts::Query#compute_fee", 16], ["GQLD302", "HelperContracts::Query#compute_fee", 16],
      ["GQLD303", "HelperContracts::Query#second", 5], ["GQLD301", "HelperContracts::Query#sometimes", 12]
    )
    {"total(currency: \"a\")" => false, "fee(currency: \"a\")" => false, "tax(currency: \"a\")" => true, "first" => true, "second" => false,
     "sometimes(size: 1)" => false}.each do |field, works|
      run = -> { HelperContracts::Schema.execute("{ #{field} }", root_value: 1) }
      works ? expect(run.call.to_h).not_to(have_key("errors")) : expect(&run).to(raise_error(StandardError))
    end
  end

  it "leaves the types of GraphQL-Ruby out of the coverage" do
    runtime = {"types" => [{"fields" => [
      {"owner" => "GraphQL::Types::Relay::PageInfo", "graphql_name" => "endCursor", "method_sym" => "end_cursor"},
      {"owner" => "PostType", "graphql_name" => "title", "method_sym" => "title"}
    ]}]}
    correlation = GraphQL::Doctor::Correlation::Correlator.new(GraphQL::Doctor::Source::Index.new, runtime)

    expect(correlation.runtime_only.map { |field| field.runtime["owner"] }).to eq(["PostType"])
  end

  it "counts a payload field that mutations inherit once" do
    source_text = <<~RUBY
      module InheritedPayload
        class Base < GraphQL::Schema::Mutation
          field :errors, [String], null: false
        end
        class Create < Base
          field :id, GraphQL::Types::ID
          def resolve = {id: 1, errors: []}
        end
        class Update < Base
          field :id, GraphQL::Types::ID
          def resolve = {id: 1, errors: []}
        end
        class Mutation < GraphQL::Schema::Object
          field :create, mutation: Create
          field :update, mutation: Update
        end
        class Query < GraphQL::Schema::Object
          field :a, String
        end
        class Schema < GraphQL::Schema
          query Query
          mutation Mutation
        end
      end
    RUBY
    source = Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.rb")
      File.write(path, source_text)
      load path
      GraphQL::Doctor::Source::Loader.new(root: directory, cache: false).load(["schema.rb"])
    end
    runtime = GraphQL::Doctor::Runtime::Reflector.new(InheritedPayload::Schema, source_index: source).call
    correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)

    expect(correlation.runtime_only).to be_empty
    expect(correlation.matched.map { |field| [field.runtime["owner"], field.runtime["graphql_name"]].join(".") }.sort)
      .to eq(%w[Base.errors Create.id Mutation.create Mutation.update Query.a Update.id].map { |name| "InheritedPayload::#{name}" })
  end

  it "checks inherited runtime signatures when their source is excluded" do
    source_text = <<~RUBY
      module ExternalSignatureFixture
        class BadResolve < BadResolveBase; end
        class BadReady < BadReadyBase; end
        class BadPositional < BadPositionalBase; end
        class RequiredNullable < RequiredNullableBase; end
        class Query
          field :bad_resolve, resolver: BadResolve
          field :bad_ready, resolver: BadReady
          field :bad_positional, resolver: BadPositional
          field :required_nullable, resolver: RequiredNullable
        end
      end
    RUBY
    source = Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), source_text)
      local_config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      GraphQL::Doctor::Source::Loader.new(root: directory, config: local_config, cache: false).load
    end
    runtime = GraphQL::Doctor::Runtime::Reflector.new(ExternalSignatureFixture::Schema).call
    correlation = GraphQL::Doctor::Correlation::Correlator.new(source, runtime)
    result = GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, config).call

    expect(result.map(&:code)).to contain_exactly("GQLD301", "GQLD302", "GQLD302", "GQLD307")
    expect(result.map(&:message)).to include(a_string_matching(/requires 1 positional argument/))
    expect do
      ExternalSignatureFixture::Schema.execute('{ badResolve(value: "x") }')
    end.to raise_error(ArgumentError, /wrong/)
    expect do
      ExternalSignatureFixture::Schema.execute('{ badReady(value: "x") }')
    end.to raise_error(ArgumentError, /wrong number of arguments/)
    expect do
      ExternalSignatureFixture::Schema.execute("{ badPositional }")
    end.to raise_error(ArgumentError, /wrong number of arguments/)
    query_type = runtime.fetch("types").find do |type|
      type["ruby_class"] == "ExternalSignatureFixture::Query"
    end
    required_nullable = query_type.fetch("fields").find { |field| field["graphql_name"] == "requiredNullable" }
    expect(required_nullable.dig("arguments", 0, "required")).to be(true)
    expect(ExternalSignatureFixture::Schema.execute("{ requiredNullable }")["errors"]).not_to be_empty
    expect(ExternalSignatureFixture::Schema.execute("{ requiredNullable(tag: null) }")["errors"]).to be_nil
  end

  it "reflects every supported non-scalar type kind" do
    types = GraphQL::Doctor::Runtime::Reflector.new(ReflectorKindsFixture::Schema).call.fetch("types")
    kinds = types.to_h { |type| [type["ruby_class"], type["kind"]] }

    expect(kinds).to eq(
      "ReflectorKindsFixture::Query" => "OBJECT",
      "ReflectorKindsFixture::Choice" => "ENUM",
      "ReflectorKindsFixture::Filter" => "INPUT_OBJECT",
      "ReflectorKindsFixture::Item" => "OBJECT",
      "ReflectorKindsFixture::Result" => "UNION"
    )

    item = types.find { |type| type["ruby_class"] == "ReflectorKindsFixture::Item" }
    fields = item.fetch("fields").to_h { |field| [field["graphql_name"], field] }
    expect(fields.fetch("name")).to include(
      "underlying_object_class" => "ReflectorKindsFixture::Record", "underlying_method_defined" => true
    )
    expect(fields.fetch("missing")["underlying_method_defined"]).to be(false)
  end

  it "leaves out the types of GraphQL gems that have no field of the application" do
    order = stub_const("GraphQL::DoctorFixture::Order", Class.new(GraphQL::Schema::Enum) { value "ASC" })
    query = stub_const("OrderedQuery", Class.new(GraphQL::Schema::Object) { field :order, order })
    schema = stub_const("OrderedSchema", Class.new(GraphQL::Schema) { query(query) })

    expect(GraphQL::Doctor::Runtime::Reflector.new(schema).call["types"].map { |type| type["ruby_class"] }).to eq(["OrderedQuery"])
  end

  it "finds the methods that Active Record defines for columns when they are first used" do
    record = stub_const("LazyRecord", Class.new { def self.define_attribute_methods = attr_reader(:title) })
    type = stub_const("LazyRecordType", Class.new(GraphQL::Schema::Object) do
      define_singleton_method(:object_class) { record }
      field :title, String
      field :missing, String
    end)
    query = stub_const("LazyRecordQuery", Class.new(GraphQL::Schema::Object) { field :record, type })
    schema = stub_const("LazyRecordSchema", Class.new(GraphQL::Schema) { query(query) })

    types = GraphQL::Doctor::Runtime::Reflector.new(schema).call.fetch("types")
    fields = types.find { |item| item["ruby_class"] == "LazyRecordType" }.fetch("fields")
    expect(fields.to_h { |field| field.values_at("graphql_name", "underlying_method_defined") })
      .to eq("title" => true, "missing" => false)
  end

  it "only suppresses configured abstract resolvers when a subclass exists" do
    base = stub_const("Resolvers::AuditBase", Class.new(GraphQL::Schema::Resolver) { def resolve = nil })
    stub_const("Resolvers::AuditChild", Class.new(base))
    stub_const("Resolvers::AuditDynamic", Class.new(GraphQL::Schema::Resolver))
    stub_const("AuditOutside", Class.new(GraphQL::Schema::Resolver))
    types = %w[Resolvers::AuditBase Resolvers::AuditChild AuditOutside].map do |name|
      GraphQL::Doctor::IR::TypeDefinition.new(owner: name)
    end
    types << GraphQL::Doctor::IR::TypeDefinition.new(owner: "Resolvers::AuditDynamic", confidence: :dynamic)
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

  it "lists only the loaded and unused resolvers of the application, each of them once" do
    resolver = Class.new(GraphQL::Schema::Resolver) { def resolve = nil }
    stub_const("Resolvers::ListedBase", Class.new(resolver))
    stub_const("Resolvers::ListedAlias", Resolvers::ListedBase)
    stub_const("Resolvers::ListedChild", Class.new(Resolvers::ListedBase))
    stub_const("Resolvers::ListedDynamic", Class.new(resolver))
    stub_const("Resolvers::ListedHelper", Class.new { def resolve = nil })
    stub_const("ListedOutside", Class.new(resolver))
    stub_const("ListedTop", Class.new(resolver))
    orphans = lambda do |*names, abstract: []|
      types = names.map do |name|
        GraphQL::Doctor::IR::TypeDefinition.new(owner: "Resolvers::#{name}", confidence: name == "ListedDynamic" ? :dynamic : :certain)
      end
      types << GraphQL::Doctor::IR::TypeDefinition.new(owner: "ListedOutside")
      GraphQL::Doctor::Runtime::Reflector.new(
        DummySchema, source_index: GraphQL::Doctor::Source::Index.new(types: types), abstract_classes: abstract
      ).call["orphan_members"].map { |name| name.delete_prefix("Resolvers::Listed") }
    end

    expect(orphans.call("ListedBase", "ListedChild", "ListedBase")).to eq(%w[Base Child])
    expect(orphans.call("ListedDynamic", "ListedHelper", "ListedTop", "ListedMissing")).to be_empty
    abstract = ["Resolvers::ListedBase"]
    expect(orphans.call("ListedBase", "ListedChild", abstract: abstract)).to eq(%w[Child])
    stub_const("Resolvers::ListedOther", Class.new(resolver))
    expect(orphans.call("ListedBase", "ListedOther", abstract: abstract)).to eq(%w[Base Other])
    expect(orphans.call("ListedBase", "ListedAlias", abstract: abstract)).to eq(%w[Base Alias])
  end

  it "accepts base classes that cannot resolve anything themselves" do
    stub_const("Mutations::BaseMutation", Class.new(GraphQL::Schema::RelayClassicMutation))
    stub_const("Mutations::Forgotten", Class.new(Mutations::BaseMutation) { def resolve = nil })
    types = %w[Mutations::BaseMutation Mutations::Forgotten].map do |name|
      GraphQL::Doctor::IR::TypeDefinition.new(owner: name)
    end

    runtime = GraphQL::Doctor::Runtime::Reflector.new(
      DummySchema, source_index: GraphQL::Doctor::Source::Index.new(types: types)
    ).call
    expect(runtime["orphan_members"]).to eq(["Mutations::Forgotten"])
  end

  it "reports fields whose resolver or mutation has no resolve method" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), <<~RUBY)
        module Unresolved
          class Base < GraphQL::Schema::Mutation
            field :ok, Boolean
          end
          class Forgotten < Base; end
          class Inherited < Class.new(Base) { def resolve = { ok: true } }; end
          class Supported < Base
            def resolve_with_support(**) = { ok: true }
          end
          class Named < GraphQL::Schema::Resolver
            type String, null: true
            resolve_method :fetch
            def fetch = "x"
          end
          class Added < GraphQL::Schema::Subscription
            field :ok, Boolean
          end
          class Query < GraphQL::Schema::Object
            field :named, resolver: Named
          end
          class Mutation < GraphQL::Schema::Object
            field :forgotten, mutation: Forgotten
            field :inherited, mutation: Inherited
            field :supported, mutation: Supported
          end
          class Subscription < GraphQL::Schema::Object
            field :added, subscription: Added
          end
          class Schema < GraphQL::Schema
            query Query
            mutation Mutation
            subscription Subscription
          end
        end
      RUBY
      config = GraphQL::Doctor::Config.new(
        "schema" => "Unresolved::Schema", "require" => "schema.rb", "include" => ["schema.rb"]
      )

      errors = GraphQL::Doctor::Runner.new(config: config, root: directory, cache: false).check.diagnostics
                                      .select { |diagnostic| diagnostic.severity == "error" }
      expect(errors.map { |diagnostic| [diagnostic.code, diagnostic.message] })
        .to eq([["GQLD202", "Resolver method `Unresolved::Forgotten#resolve` does not exist"]])
    end
  end

  it "round-trips versioned schema dumps" do
    runtime = GraphQL::Doctor::Runtime::Reflector.new(DummySchema).call
    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.json")
      File.open(path, "w") { |io| GraphQL::Doctor::Runtime::Dump.write(runtime, io) }
      expect(GraphQL::Doctor::Runtime::Dump.read(path)).to eq(runtime)

      runtime.fetch("types").each do |type|
        type.fetch("fields").each do |field|
          field.delete("resolver_signature")
          field.delete("callback_signatures")
        end
      end
      File.open(path, "w") { |io| GraphQL::Doctor::Runtime::Dump.write(runtime, io) }
      expect(GraphQL::Doctor::Runtime::Dump.read(path)).to eq(runtime)
    end
  end

  it "normalizes runtime values to standard JSON before dumping" do
    source = GraphQL::Doctor::Source::Index.new(
      fields: [GraphQL::Doctor::IR::FieldDefinition.new(
        owner: "DumpValueFixture::Query", graphql_name: "keyed", options: {hash_key: :value}
      )]
    )
    runtime = GraphQL::Doctor::Runtime::Reflector.new(DumpValueFixture::Schema, source_index: source).call
    fields = runtime.fetch("types").find { |type| type["ruby_class"] == "DumpValueFixture::Query" }.fetch("fields")
    values = fields.to_h { |field| [field["graphql_name"], field] }

    expect(values.fetch("keyed")["hash_key"]).to eq("value")
    expect(values.fetch("nested")["dig_keys"]).to eq(%w[value name])
    without_source = GraphQL::Doctor::Runtime::Reflector.new(DumpValueFixture::Schema).call["types"].flat_map { |type| type["fields"] }
    # The fields of GraphQL-Ruby 2.0.0 do not keep their hash key.
    keyed = GraphQL::Schema::Field.method_defined?(:hash_key) ? "value" : nil
    expect(without_source.to_h { |field| field.values_at("graphql_name", "hash_key") }).to include("keyed" => keyed, "echo" => nil)
    expect(values.fetch("echo").dig("arguments", 0, "default_value")).to eq(
      "mode" => "fast", "values" => %w[NaN Infinity]
    )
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

      field = {
        "owner" => "Query", "graphql_name" => "run", "method_sym" => "run", "resolver_method" => "run",
        "resolver_source_location" => [1, "bad"],
        "arguments" => [{"graphql_name" => "value", "keyword" => "value", "prepare" => 1}]
      }
      File.write(path, JSON.generate("version" => 1, "types" => [{"fields" => [field]}]))
      expect do
        GraphQL::Doctor::Runtime::Dump.read(path)
      end.to raise_error(GraphQL::Doctor::Error, /field values are invalid/)

      field["resolver_source_location"] = nil
      field["arguments"].first["prepare_method_valid"] = "yes"
      File.write(path, JSON.generate("version" => 1, "types" => [{"fields" => [field]}]))
      expect do
        GraphQL::Doctor::Runtime::Dump.read(path)
      end.to raise_error(GraphQL::Doctor::Error, /argument is invalid/)

      field["arguments"].first["prepare"] = "normalize"
      File.write(path, JSON.generate("version" => 1, "types" => [{"fields" => [field]}]))
      expect do
        GraphQL::Doctor::Runtime::Dump.read(path)
      end.to raise_error(GraphQL::Doctor::Error, /argument is invalid/)

      field["arguments"] = []
      field["callback_source_locations"] = {"ready?" => ["resolver.rb", "bad"]}
      File.write(path, JSON.generate("version" => 1, "types" => [{"fields" => [field]}]))
      expect do
        GraphQL::Doctor::Runtime::Dump.read(path)
      end.to raise_error(GraphQL::Doctor::Error, /field values are invalid/)

      field["callback_source_locations"] = {}
      field["resolver_signature"] = {"visibility" => "public"}
      File.write(path, JSON.generate("version" => 1, "types" => [{"fields" => [field]}]))
      expect do
        GraphQL::Doctor::Runtime::Dump.read(path)
      end.to raise_error(GraphQL::Doctor::Error, /field values are invalid/)
    end
  end

  it "names the part of a schema dump that is malformed" do
    signature = {
      "visibility" => "public", "required_keywords" => ["id"], "optional_keywords" => ["size"], "accepts_keyword_rest" => false,
      "accepts_positional_rest" => true, "required_positionals" => 0, "optional_positionals" => 1
    }
    location = ["query.rb", 3]
    argument = {
      "graphql_name" => "id", "keyword" => "id", "type" => "ID!", "loads" => nil, "as" => "id", "prepare" => "clean",
      "prepare_source_location" => location, "prepare_method_valid" => true, "prepare_method_dispatch" => "object",
      "ignored_by_next" => ["clean"], "non_null" => true, "required" => true, "has_default" => false
    }
    per_object = {"owner" => "Query", "name" => "run", "source_location" => location, "singleton" => true}
    extension = {"owner" => "Loud", "name" => "resolve", "keywords" => ["object"], "source_location" => location, "signature" => signature}
    field = {
      "owner" => "Query", "graphql_name" => "run", "method_sym" => "run", "resolver_method" => "run", "resolver_class" => nil,
      "resolver_source_location" => location, "resolver_signature" => signature, "arguments" => [argument], "extras" => ["path"],
      "extensions" => ["Loud"], "implementations" => [{"receiver" => "Heir"}], "extension_methods" => [extension],
      "callback_source_locations" => {"ready?" => location}, "callback_signatures" => {"ready?" => signature},
      "per_object_method" => per_object, "class_method" => extension.except("keywords").merge("positionals" => ["context"])
    }
    valid = {"version" => 1, "types" => [{"fields" => [field]}, {}], "orphan_members" => ["Orphan"]}

    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.json")
      read = lambda do |value|
        File.write(path, JSON.generate(value))
        GraphQL::Doctor::Runtime::Dump.read(path)
      end
      with_field = ->(changes) { valid.merge("types" => [{"fields" => [field.merge(changes)]}]) }

      expect(read.call(valid)).to eq(valid)
      expect(read.call(with_field.call("per_object_method" => per_object.merge("singleton" => false)))).to be_a(Hash)

      {
        "Unsupported schema dump version: 2" => [valid.merge("version" => 2)],
        "Schema dump orphan_members must be an array of strings" => ["Orphan", [1]].map { |names| valid.merge("orphan_members" => names) },
        "Schema dump fields must be an array" => [{}, "run"].map { |fields| valid.merge("types" => [{"fields" => fields}]) },
        "Schema dump field is invalid" => ["run", [], field.except("owner"), field.merge("method_sym" => nil)].map do |item|
          valid.merge("types" => [{"fields" => [item]}])
        end,
        "Schema dump field collections must be arrays" => [
          {"arguments" => {}}, {"extras" => "path"}, {"extras" => [1]}, {"extensions" => [nil]}
        ].map(&with_field),
        "Schema dump implementations are invalid" => ["Heir", ["Heir"], [{"receiver" => 1}]].map { |items| with_field.call("implementations" => items) },
        "Schema dump argument is invalid" => [
          argument.except("keyword"), *{
            "type" => 1, "loads" => 1, "as" => 1, "prepare" => 1, "prepare_method_valid" => 1, "prepare_method_dispatch" => "class",
            "non_null" => nil, "required" => 1, "has_default" => 1
          }.map { |key, value| argument.merge(key => value) },
          *["query.rb", ["query.rb"], [1, 3], ["query.rb", "3"], ["query.rb", 3, 4], [3, 3]].map { |value| argument.merge("prepare_source_location" => value) },
          *["clean", [1]].map { |value| argument.merge("ignored_by_next" => value) }, "id", []
        ].map { |item| with_field.call("arguments" => [item]) },
        "Schema dump field values are invalid" => [
          *%w[resolver_class type hash_key underlying_object_class].map { |key| {key => 1} },
          *%w[underlying_method_defined ignored_by_next next_calls_object].map { |key| {key => 1} },
          {"resolver_source_location" => ["query.rb"]},
          *[[], {"other" => location}, {"ready?" => 1}].map { |value| {"callback_source_locations" => value} },
          *[[], {"other" => signature}, {"ready?" => 1}].map { |value| {"callback_signatures" => value} },
          *[1, *%w[owner name source_location singleton].map { |key| per_object.except(key) }].map { |value| {"per_object_method" => value} },
          *["Loud", [1], [extension.except("keywords")], [extension.except("signature")]].map { |value| {"extension_methods" => value} },
          {"class_method" => extension},
          *["public", *{
            "visibility" => "open", "required_keywords" => "id", "optional_keywords" => [1], "accepts_keyword_rest" => nil,
            "accepts_positional_rest" => 1, "required_positionals" => -1, "optional_positionals" => "1"
          }.map { |key, value| signature.merge(key => value) }].map { |value| {"resolver_signature" => value} }
        ].map(&with_field)
      }.each do |message, dumps|
        dumps.each do |dump|
          expect { read.call(dump) }.to raise_error(GraphQL::Doctor::Error, message), JSON.generate(dump)
        end
      end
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
    expect(correlation.source_only.map { |field| field.source.graphql_name }).to eq(["conditional"])

    values = config.values.merge(
      "checks" => config.values["checks"].merge("GQLD102" => {"enabled" => true})
    )
    enabled = GraphQL::Doctor::Config.new(values)
    diagnostics = GraphQL::Doctor::Checks::Engine.new(source, runtime, correlation, enabled).call
    expect(diagnostics.map(&:code)).not_to include("GQLD102")
  end

  it "reports schema constant failures as GQLD101" do
    bad_config = GraphQL::Doctor::Config.new(
      "schema" => "MissingSchema", "require" => "schema.rb", "include" => ["*.rb"]
    )
    expect do
      GraphQL::Doctor::Runtime::SchemaLoader.load(bad_config, root: fixture_root)
    end.to raise_error(GraphQL::Doctor::Error, /GQLD101.*MissingSchema/)
  end

  it "rejects constants that are not GraphQL schemas" do
    bad_config = GraphQL::Doctor::Config.new("schema" => "String", "require" => nil)

    expect do
      GraphQL::Doctor::Runtime::SchemaLoader.load(bad_config)
    end.to raise_error(GraphQL::Doctor::Error, /GQLD101.*not a GraphQL::Schema subclass/)
  end

  it "says why the configured schema cannot be used" do
    {
      nil => "Configuration key `schema` is required",
      "RUBY_VERSION" => "Configured schema `RUBY_VERSION` is not a GraphQL::Schema subclass",
      "GraphQL::Schema" => "Configured schema `GraphQL::Schema` is not a GraphQL::Schema subclass",
      "Types::DummySchema" => /\Auninitialized constant Types::DummySchema/
    }.each do |name, reason|
      result = GraphQL::Doctor::Runner.new(config: GraphQL::Doctor::Config.new("schema" => name, "require" => nil), cache: false).check
      message = result.diagnostics.last.message.delete_prefix("Failed to boot schema: ")

      expect(message).to(reason.is_a?(String) ? eq(reason) : match(reason))
    end
  end

  it "reports definitions that GraphQL-Ruby rejects as GQLD101" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "rejected.rb"), <<~RUBY)
        class RejectedQuery < GraphQL::Schema::Object
          field :item, String
        end
        class RejectedQuery
          field :item, Integer
        end
        class RejectedSchema < GraphQL::Schema
          query RejectedQuery
        end
      RUBY
      bad_config = GraphQL::Doctor::Config.new("schema" => "RejectedSchema", "require" => "rejected.rb")

      result = GraphQL::Doctor::Runner.new(config: bad_config, root: directory, cache: false).check
      expect(result.runtime_error).to be(true)
      expect(result.diagnostics.map(&:message)).to contain_exactly(a_string_including("two visible definitions for `RejectedQuery.item`"))
    end
  end

  it "points at the line of the application that failed to boot" do
    Dir.mktmpdir do |directory|
      check = lambda do |name, source|
        File.write(File.join(directory, "boot_#{name}.rb"), "require_relative \"#{name}\"\n")
        File.write(File.join(directory, "#{name}.rb"), source)
        config = GraphQL::Doctor::Config.new("schema" => "NeverDefined", "require" => "boot_#{name}.rb")
        location = GraphQL::Doctor::Runner.new(config: config, root: directory, cache: false).check.diagnostics.last.location
        [location.path, location.start_line, source.byteslice(location.start_offset...location.end_offset)]
      end

      expect(check.call("unknown_type", "class Unbootable < GraphQL::Schema\n  # é\n  query MissingQuery\nend\n"))
        .to eq(["unknown_type.rb", 3, "query MissingQuery"])
      expect(check.call("refused", "class Refused < GraphQL::Schema::Object\n  field :a\nend\n"))
        .to eq(["refused.rb", 2, "field :a"])
      expect(check.call("unclosed", "class Unclosed\n  )\nend\n").first(2)).to eq(["unclosed.rb", 2])
      expect(check.call("no_schema", "").first(2)).to eq(["boot_no_schema.rb", 1])
    end
  end

  it "does not blame code outside the application, or the script that runs the check" do
    Dir.mktmpdir do |outside|
      Dir.mktmpdir do |directory|
        File.write(File.join(outside, "library.rb"), "raise 'library'\n")
        File.write(File.join(directory, "boot.rb"), "\nrequire \"#{outside}/library\"\n")
        File.write(File.join(directory, "empty.rb"), "")
        File.write(File.join(directory, "script.rb"), <<~RUBY)
          DOCTOR_SCRIPT = lambda do |config|
            GraphQL::Doctor::Runner.new(config: config, root: __dir__, cache: false).check.diagnostics.last.location
          end
        RUBY
        load File.join(directory, "script.rb")

        locations = %w[boot.rb empty.rb].map do |file|
          location = DOCTOR_SCRIPT.call(GraphQL::Doctor::Config.new("schema" => "NeverDefined", "require" => "./#{file}"))
          [location.path, location.start_line]
        end
        expect(locations).to eq([["boot.rb", 2], ["./empty.rb", 1]])
      ensure
        Object.send(:remove_const, :DOCTOR_SCRIPT) if defined?(DOCTOR_SCRIPT)
      end
    end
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
