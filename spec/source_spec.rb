# frozen_string_literal: true

require "fileutils"
require "io/wait"
require "json"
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
    expect(field.type_expression).to eq("Types::PostType")
    expect(field.arguments.map { |argument| [argument.type_expression, argument.required, argument.confidence] })
      .to eq([["ID", true, :certain], ["String", false, :certain]])
    expect(field.arguments.last.default_value).to eq("draft")

    method = index.method_definitions.fetch(0)
    expect(method.to_h).to include(
      owner: "Types::QueryType", visibility: :private,
      required_keywords: %i[post lookahead], optional_keywords: [:title], accepts_keyword_rest: true
    )
    expect(method.parameter_locations[:post].start_column).to eq(13)
    expect(method.parameter_locations[:post].end_column).to eq(17)
    expect(method.parameter_locations[:post].then { |range| range.end_offset - range.start_offset }).to eq(4)
    expect(index).to be_frozen
    expect(field).to be_frozen
  end

  it "resolves qualified class names without duplicating their lexical owner" do
    index = parse(<<~RUBY)
      module Outer
        module Types
          class Types::Query
            field :query, String
          end
          class Outer::Types::Mutation
            field :mutation, String
          end
        end
      end
    RUBY

    expect(index.types.map(&:owner)).to eq(
      %w[Outer Outer::Types Outer::Types::Query Outer::Types::Mutation]
    )
    expect(index.fields.map(&:owner)).to eq(%w[Outer::Types::Query Outer::Types::Mutation])
  end

  it "ignores field-looking calls inside methods and on unrelated receivers" do
    index = parse(<<~RUBY)
      class Query
        self.field :real, String
        builder.field :not_graphql
        builder.argument :not_graphql
        builder.implements SomeInterface

        def render(form)
          form.field :email
          argument :also_not_graphql
        end
      end
      field :top_level
    RUBY

    expect(index.fields.map(&:ruby_name)).to eq([:real])
    expect(index.arguments).to be_empty
    expect(index.interfaces).to be_empty
    expect(index.method_definitions.map(&:name)).to eq([:render])
  end

  it "marks conditional and loop definitions as dynamic" do
    index = parse(<<~RUBY)
      class Types::QueryType
        field :normal, String
        field :conditional, String if enabled?
        field :excluded, String unless enabled?
        case kind
        when :admin then field :chosen, String
        end
        field :last, String
        field NAME, String
        FIELDS.each { |name| field name, String }
        while enabled?
          field :while_field, String
        end
        until enabled?
          field :until_field, String
        end
        for name in FIELDS
          field name, String
        end
        implements Node if enabled?
        include SharedFields
      end
    RUBY

    expect(index.fields.map { |field| [field.ruby_name, field.confidence] }).to eq(
      [%i[normal certain], %i[conditional dynamic], %i[excluded dynamic], %i[chosen dynamic], %i[last certain],
       %i[while_field dynamic], %i[until_field dynamic]]
    )
    expect(index.dynamics.map { |definition| [definition.kind, definition.reason, definition.location.start_line] }).to eq(
      [[:field, :conditional, 3], [:field, :conditional, 4], [:field, :conditional, 6], [:field, :non_literal_name, 9],
       [:field, :loop, 10], [:field, :loop, 12], [:field, :loop, 15], [:field, :loop, 18], [:implements, :conditional, 20],
       [:include, :metaprogramming, 21]]
    )
    expect(index.interfaces.map { |item| [item.owner, item.interface, item.location.start_line] }).to eq([["Types::QueryType", "Node", 20]])
  end

  it "marks classes, arguments and what follows a nested loop as dynamic" do
    index = parse(<<~RUBY)
      class Always; end
      if enabled?
        class Query
          NAMES.each { |name| record(name) }
          field :after_loop, String
        end
      end
      class Filter
        argument :term, String
        argument :limit, Integer if limited?
        argument NAME, String
        NAMES.each { |name| argument name, String }
      end
    RUBY

    expect(index.types.map { |type| [type.owner, type.confidence] })
      .to eq([["Always", :certain], ["Query", :dynamic], ["Filter", :certain]])
    expect(index.fields.map(&:confidence)).to eq([:dynamic])
    expect(index.arguments.map { |argument| [argument.ruby_name, argument.confidence] }).to eq([%i[term certain], %i[limit dynamic]])
    expect(index.dynamics.map { |definition| [definition.kind, definition.reason] })
      .to eq([%i[field conditional], %i[argument conditional], %i[argument non_literal_name], %i[argument loop]])
  end

  it "reads the literal options next to a double splat" do
    index = parse("class Query\n  field :post, Post, null: true, **OPTIONS, method: :article\nend\n")

    expect(index.fields.first.options).to eq(null: true, method: :article)
  end

  it "assigns arguments to their field after a type that is defined inside it" do
    index = parse(<<~RUBY)
      class Query
        field :point, Class.new(BaseObject) { field :x, Integer } do
          argument :unit, String
        end
      end
    RUBY

    expect(index.fields.to_h { |field| [field.ruby_name, field.arguments.map(&:ruby_name)] }).to eq(point: [:unit], x: [])
  end

  it "treats arbitrary blocks and custom field macros as dynamic" do
    index = parse(<<~RUBY)
      class Types::QueryType
        configure do
          field :generated, String
        end
        money_field :price
      end
    RUBY

    expect(index.fields.first.confidence).to eq(:dynamic)
    expect(index.dynamics.map { |definition| [definition.kind, definition.reason, definition.location.start_line] })
      .to eq([[:field, :metaprogramming, 3], [:field, :metaprogramming, 5]])
  end

  it "reports parse errors without raising" do
    index = parse("class Broken\n")
    expect(index.diagnostics).not_to be_empty
    expect(index.diagnostics.map(&:code).uniq).to eq(["GQLD104"])

    range = parse("class Broken\n  )\nend\n").diagnostics.first.location
    expect([range.start_line, range.start_column, range.end_line, range.end_column]).to eq([2, 2, 2, 3])
    expect([range.start_offset, range.end_offset]).to eq([15, 16])
  end

  it "reports files that it cannot read" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.rb")
      File.write(path, "class Query; end")
      allow(File).to receive(:binread).and_call_original
      allow(File).to receive(:binread).with(path).and_raise(Errno::EACCES)

      [true, false].each do |cache|
        result = GraphQL::Doctor::Source::Loader.new(root: directory, cache: cache).load([path]).diagnostics
        expect(result.map { |item| [item.code, item.severity, *item.location.to_h.values] })
          .to eq([["GQLD104", "error", "schema.rb", 1, 1, 0, 1, 0, 1]])
      end
    end
  end

  it "loads the Ruby files that the paths name and the configuration does not exclude" do
    Dir.mktmpdir do |directory|
      %w[app/a.rb app/deep/b.rb app/deep/[id].rb app/legacy/c.rb app/notes.txt].each do |path|
        FileUtils.mkdir_p(File.join(directory, File.dirname(path)))
        File.write(File.join(directory, path), "class #{File.basename(path, ".*").delete("[]").capitalize}; end")
      end
      config = GraphQL::Doctor::Config.new("include" => ["app/**/*"], "exclude" => ["app/legacy"])
      loader = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false)
      loaded = ->(paths) { loader.load(paths, jobs: 0).types.map(&:owner) }

      expect(loaded.call([])).to eq(%w[A Id B])
      expect(loaded.call(["app"])).to eq(%w[A Id B])
      expect(loaded.call(["app/deep/[id].rb", "app/notes.txt"])).to eq(["Id"])
      expect(loaded.call(["app/legacy/c.rb"])).to be_empty
    end
  end

  it "round-trips source indexes through the JSON cache" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), <<~RUBY)
        class Query < Base
          implements Node
          field :hello, String, hash_key: :name, extras: [:lookahead] do
            argument :post_id, ID, loads: Post, as: :article, required: :nullable, prepare: :normalize
            argument :title, String, required: false, default_value: "draft"
          end
          def normalize(value, context = nil); end
          def hello(article:, title: nil); end
          private def hidden; end
          def self.build(...); end
          field :admin, String if admin?
        end # é
      RUBY
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      loader = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: true)
      cold = loader.load
      allow(Prism).to receive(:parse).and_raise("parsed again")
      warm = loader.load
      expect(warm).to eq(cold)
      expect(warm.fields.first.options).to include(hash_key: :name, extras: [:lookahead])
      expect(warm.method_definitions.first.positionals).to eq(%i[value context])
      expect(Dir.glob(File.join(directory, ".graphql-doctor/cache/*.json")).length).to eq(1)
    end
  end

  it "reads bytes that are not text in comments and strings" do
    Dir.mktmpdir do |directory|
      %w[a b].each do |name|
        File.binwrite(File.join(directory, "#{name}.rb"), <<~RUBY.b)
          class #{name.upcase}
            field :a, String do # caf\xE9
              argument :b, String, default_value: "\\xFF"
            end
          end
        RUBY
      end
      [[1, true], [2, true], [1, false], [2, false]].each do |jobs, cache|
        2.times do
          index = GraphQL::Doctor::Source::Loader.new(root: directory, cache: cache).load(["a.rb", "b.rb"], jobs: jobs)
          expect(index.comments.map(&:text)).to eq(["# caf\uFFFD"] * 2)
          expect(index.fields.map { |field| field.arguments.first.default_value }).to eq(["\uFFFD"] * 2)
          expect(GraphQL::Doctor::Suppression.filter(index.diagnostics, index.comments)).to be_empty
        end
      end
      expect(Dir.glob(File.join(directory, ".graphql-doctor/cache/*.json")).length).to eq(2)
    end
  end

  it "does not use the cache entry of an earlier content" do
    Dir.mktmpdir do |directory|
      names = %w[First Second].map do |name|
        File.write(File.join(directory, "schema.rb"), "class #{name}; end")
        GraphQL::Doctor::Source::Loader.new(root: directory, cache: true).load(["schema.rb"]).types.map(&:owner)
      end

      expect(names).to eq([["First"], ["Second"]])
    end
  end

  it "rebuilds a corrupt cache entry" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), "class Query\n field :hello, String\nend\n")
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      loader = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: true)
      expected = loader.load.to_h
      File.write(Dir.glob(File.join(directory, ".graphql-doctor/cache/*.json")).first, "not json")

      expect(loader.load.to_h).to eq(expected)

      ["{}", JSON.generate(expected.transform_values { nil })].each do |content|
        File.write(Dir.glob(File.join(directory, ".graphql-doctor/cache/*.json")).first, content)
        expect(loader.load.to_h).to eq(expected)
      end
    end
  end

  it "still parses when the cache directory cannot be created" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "schema.rb"), "class Query\n field :hello, String\nend\n")
      File.write(File.join(directory, ".graphql-doctor"), "not a directory")
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])

      index = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: true).load

      expect(index.fields.map(&:ruby_name)).to eq([:hello])
    end
  end

  it "keeps paths distinct when cached files have identical content" do
    Dir.mktmpdir do |directory|
      source = "class Shared\n field :value, String\nend\n"
      File.write(File.join(directory, "one.rb"), source)
      File.write(File.join(directory, "two.rb"), source)
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      index = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: true).load

      expect(index.fields.map { |field| field.definition_location.path }).to contain_exactly("one.rb", "two.rb")
    end
  end

  it "distinguishes rejected keywords and forwarded arguments" do
    index = parse(<<~RUBY)
      class Query
        def reject_keywords(value, **nil); end
        def forward(...); end
      end
    RUBY

    rejected, forwarded = index.method_definitions
    expect(rejected.to_h).to include(positionals: [:value], forbids_keywords: true, accepts_keyword_rest: false)
    expect(forwarded.to_h).to include(dynamic: true, forbids_keywords: false, accepts_keyword_rest: false)
  end

  it "records every positional parameter form needed for arity checks" do
    index = parse("class Query\n def all(a, b = 1, *rest, c, key:, other: nil, **keywords, &block); end\nend\n")
    method = index.method_definitions.first

    expect(method.to_h).to include(
      positionals: %i[a b c], required_positionals: 2, optional_positionals: 1,
      accepts_positional_rest: true, required_keywords: [:key], optional_keywords: [:other],
      accepts_keyword_rest: true
    )
    expect(parse("def helper; end").method_definitions.first.to_h)
      .to include(owner: nil, singleton: false, positionals: [], required_positionals: 0, optional_positionals: 0)
  end

  it "knows the methods that call the dataloader" do
    index = parse(<<~RUBY)
      class Post
        def author = dataload_association(:author)
        def tags = [context].map { |item| item.dataloader.with(Tags).load(1) }
        def help = "uses dataload"
        def name = object.name
      end
    RUBY

    expect(index.method_definitions.map { |method| [method.name, method.dataloads] })
      .to eq([[:author, true], [:tags, true], [:help, false], [:name, false]])
  end

  it "tracks singleton-class methods and their visibility" do
    index = parse(<<~RUBY)
      class Resolver
        class << self
          private
          def hidden(value, context); end

          public
          def normalize(value, context); end
        end

        def self.other(value, context); end
        def other; end
        private_class_method :other
      end
    RUBY

    expect(index.method_definitions.map { |method| [method.name, method.singleton, method.visibility] }).to eq(
      [[:hidden, true, :private], [:normalize, true, :public], [:other, true, :private], [:other, false, :public]]
    )

    scoped = parse(<<~RUBY)
      class Resolver
        def self.normalize(value, context); end
        def normalize(value); end
        private :normalize

        class << self
          def other(value, context); end
          private :other
        end
        def other(value); end
      end
    RUBY
    expect(scoped.method_definitions.map { |method| [method.name, method.singleton, method.visibility] }).to eq(
      [[:normalize, true, :public], [:normalize, false, :private], [:other, true, :private], [:other, false, :public]]
    )
  end

  it "ends the effect of a visibility with its definition or scope" do
    index = parse(<<~RUBY)
      class Resolver
        private def hidden; end
        def shown; end
        private_class_method def self.secret; end
        def self.open; end
        class << self
          private
          def inside; end
          class Nested
            def nested; end
          end
          def still_inside; end
        end
        def after; end
        protected
        def guarded; end
        public
        def visible; end
      end
    RUBY

    expect(index.method_definitions.map { |method| [method.name, method.singleton, method.visibility] }).to eq(
      [[:hidden, false, :private], [:shown, false, :public], [:secret, true, :private], [:open, true, :public],
       [:inside, true, :private], [:nested, false, :public], [:still_inside, true, :private], [:after, false, :public],
       [:guarded, false, :protected], [:visible, false, :public]]
    )
  end

  it "separates the scopes of singleton classes" do
    index = parse(<<~RUBY)
      class Resolver
        private
        class << self
          def first; end
        end
        class << self
          def second; end
        end
        class << Helper
          def elsewhere; end
        end
        def hidden; end
      end
    RUBY

    expect(index.method_definitions.map { |method| [method.name, method.singleton, method.visibility] })
      .to eq([[:first, true, :public], [:second, true, :public], [:hidden, false, :private]])
  end

  it "locates names that are strings" do
    index = parse(<<~RUBY)
      class Query
        field "full_name", String do
          argument "id", ID
        end
      end
    RUBY

    definitions = index.fields + index.arguments
    expect(definitions.map { |item| [item.graphql_name, item.definition_location.start_column, item.definition_location.end_column] })
      .to eq([["fullName", 9, 18], ["id", 14, 16]])
  end

  it "limits visibility to the scope and the receiver of the call" do
    index = parse(<<~RUBY)
      private
      settings.configure { private }
      module Types::Named
        included do
          private
          def inside; end
        end
        Settings.private
        def name; end
      end
    RUBY

    expect(index.method_definitions.to_h { |method| [method.name, method.visibility] })
      .to eq(inside: :private, name: :public)
  end

  it "parses independent files in parallel" do
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "one.rb"), "class One\n field :one, String\nend\n")
      File.write(File.join(directory, "two.rb"), "class Two\n field :two, String\nend\n")
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      loader = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false)
      index = loader.load([], jobs: 2)

      expect(index.types.map(&:owner)).to contain_exactly("One", "Two")
      expect(index.to_h).to eq(loader.load([], jobs: 1).to_h)
    end
  end

  it "parses in processes where Ruby can fork, and leaves none of them behind" do
    pids = []
    pipes = []
    allow(Process).to receive(:fork).and_wrap_original { |fork, &block| fork.call(&block).tap { |pid| pids << pid } }
    allow(IO).to receive(:pipe).and_wrap_original { |pipe| pipe.call.tap { |ends| pipes.concat(ends) } }

    Dir.mktmpdir do |directory|
      %w[one two three].each { |name| File.write(File.join(directory, "#{name}.rb"), "class #{name.capitalize}; end") }
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      loader = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false)

      {1 => 0, 2 => 2, 8 => 3}.each do |jobs, processes|
        pids.clear
        expect(loader.load([], jobs: jobs).types.map(&:owner)).to eq(%w[One Three Two])
        expect(pids.length).to eq(processes)
        pids.each { |pid| expect { Process.wait(pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD) }
      end
      expect(pipes).to all(be_closed)

      allow(Prism).to receive(:parse).and_raise("no parser")
      expect { loader.load([], jobs: 2) }.to raise_error(GraphQL::Doctor::Error, "no parser")
    end
  end

  it "ends its processes when nobody reads their results" do
    Dir.mktmpdir do |directory|
      # More than a pipe holds, so that the workers have to wait for the reader.
      2.times { |index| File.write(File.join(directory, "#{index}.rb"), Array.new(5000) { |line| "def m#{line}; end\n" }.join) }
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      loader = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false)
      ended, alive = IO.pipe
      parent = Process.fork do
        Process.setpgid(0, 0)
        ended.close
        $stderr.reopen(File::NULL)
        IO.define_method(:read) { |*| Process.exit!(0) }
        loader.load([], jobs: 2)
      ensure
        Process.exit!(1)
      end
      alive.close
      expect(Process.wait2(parent).last).to be_success

      # The write end is open for as long as one of the workers runs.
      open_end = ended.wait_readable(30)
      Process.kill(:KILL, -parent) unless open_end
      expect(open_end).to be(ended)
    end
  end

  it "parses in threads where Ruby cannot fork" do
    stub_const("RUBY_ENGINE", "jruby")
    # Another thread can take the last file after a thread has seen that there is one.
    stub_const("Queue", Class.new(Queue) { def empty? = false })
    expect(Process).not_to receive(:fork)

    Dir.mktmpdir do |directory|
      %w[one two three].each { |name| File.write(File.join(directory, "#{name}.rb"), "class #{name.capitalize}; end") }
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      loader = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false)

      expect(loader.load([], jobs: 2).types.map(&:owner)).to eq(%w[One Three Two])
    end
  end

  it "indexes 3,000 files and 20,000 fields within the performance budget" do
    Dir.mktmpdir do |directory|
      fields = (1..7).map { |index| " field :value#{index}, String" }.join("\n")
      3000.times do |index|
        File.write(
          File.join(directory, "type_#{index}.rb"),
          "class Type#{index}\n#{fields}\nend\n"
        )
      end
      config = GraphQL::Doctor::Config.new("include" => ["*.rb"])
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      index = GraphQL::Doctor::Source::Loader.new(root: directory, config: config, cache: false).load([], jobs: 4)

      expect(index.fields.length).to eq(21_000)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 10
    end
  end

  describe GraphQL::Doctor::Source::NameMangler do
    it "implements boot-less GraphQL names and loaded keywords" do
      expect(described_class.graphql_name(:post_author_id)).to eq("postAuthorId")
      expect(described_class.keyword(:post_id)).to eq(:post_id)
      expect(described_class.keyword(:post_id, loads: "Types::Post")).to eq(:post)
      expect(described_class.keyword(:post_ids, loads: "Types::Post")).to eq(:posts)
      expect(described_class.keyword(:status_ids, loads: "Types::Status")).to eq(:status)
      expect(described_class.keyword(:post_id, loads: "Types::Post", as: :article)).to eq(:article)
      expect(described_class.graphql_name(:_private_field)).to eq("_privateField")
      expect(described_class.graphql_name(:__internal_value)).to eq("__internalValue")
      expect(described_class.graphql_name(:_)).to eq("_")
    end
  end
end
