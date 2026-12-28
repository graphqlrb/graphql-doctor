# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"

RSpec.describe GraphQL::Doctor do
  it "loads without graphql-ruby and only adds GraphQL::Doctor" do
    script = <<~RUBY
      before = Object.const_defined?(:GraphQL) ? GraphQL.constants : []
      require "graphql/doctor"
      puts((GraphQL.constants - before).inspect)
      puts(defined?(GraphQL::Schema).nil?)
    RUBY
    lib = File.expand_path("../../lib", __dir__)
    prism_paths = Gem.loaded_specs.fetch("prism").full_require_paths.map { |path| "-I#{path}" }
    output, status = Open3.capture2e(
      {}, RbConfig.ruby, "-I#{lib}", *prism_paths, "-e", script, unsetenv_others: true
    )
    expect(status).to be_success, output
    expect(output).to eq("[:Doctor]\ntrue\n")
  end

  it "round-trips diagnostics through JSON" do
    location = described_class::Location.new(
      path: "example.rb", start_line: 1, end_line: 1, start_column: 4, end_column: 8,
      start_offset: 4, end_offset: 8
    )
    diagnostic = described_class::Diagnostic.new(
      code: "GQLD301", severity: "error", message: "missing keyword", location: location,
      suggestions: [described_class::Suggestion.new(message: "Use id:", replacement: "id", location: location)]
    )

    copy = described_class::Diagnostic.from_h(JSON.parse(JSON.generate(diagnostic.to_h)))
    expect(copy.to_h).to eq(diagnostic.to_h)
  end

  it "converts byte columns to UTF-16 code-unit columns" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "unicode.rb")
      File.write(path, "😀 field\n")
      location = described_class::Location.new(
        path: path, start_line: 1, end_line: 1, start_column: 5, end_column: 10,
        start_offset: 5, end_offset: 10
      )

      expect(location.start_code_units_column).to eq(3)
      expect(location.end_code_units_column).to eq(8)
    end
  end

  it "rejects unknown configuration keys" do
    expect { described_class::Config.new("typo" => true) }.to raise_error(described_class::Error, /typo/)
  end

  it "rejects unknown nested settings" do
    expect do
      described_class::Config.new("checks" => {"GQLD301" => {"typo" => true}})
    end.to raise_error(described_class::Error, /Unknown check setting/)
    expect do
      described_class::Config.new("experimental" => {"future" => true})
    end.to raise_error(described_class::Error, /Unknown experimental setting/)
  end

  it "rejects invalid configuration value types" do
    expect { described_class::Config.new([]) }.to raise_error(described_class::Error, /mapping/)
    expect do
      described_class::Config.new("include" => "app/graphql/**/*.rb")
    end.to raise_error(described_class::Error, /array of strings/)
    expect do
      described_class::Config.new("checks" => {"GQLD301" => {"enabled" => "yes"}})
    end.to raise_error(described_class::Error, /Invalid enabled value/)
    expect do
      described_class::Config.new("experimental" => {"new_execution_api" => "yes"})
    end.to raise_error(described_class::Error, /Invalid experimental setting/)
    expect do
      described_class::Config.new("experimental" => {"new_execution_api" => nil})
    end.to raise_error(described_class::Error, /Invalid experimental setting/)
    expect do
      described_class::Config.new("schema" => "  ")
    end.to raise_error(described_class::Error, /must not be empty/)
  end

  it "says which configuration value is wrong" do
    {
      {"checks" => []} => "Configuration key `checks` must be a mapping",
      {"checks" => {"GQLD999" => {}}} => "Unknown diagnostic code in configuration: GQLD999",
      {"checks" => {"GQLD301" => false}} => "Check settings for GQLD301 must be a mapping",
      {"checks" => {"GQLD301" => {"severity" => "fatal"}}} => "Invalid severity for GQLD301: fatal",
      {"experimental" => []} => "Configuration key `experimental` must be a mapping",
      {"schema" => 1} => "Configuration key `schema` must be a string",
      {"require" => ["a.rb"]} => "Configuration key `require` must be a string",
      {"require_suppression_reason" => "yes"} => "Configuration key `require_suppression_reason` must be boolean"
    }.each do |values, message|
      expect { described_class::Config.new(values) }.to raise_error(described_class::Error, message)
    end
  end

  it "has the documented defaults" do
    config = described_class::Config.new

    expect(described_class::Config::CHECK_CODES.reject { |code| config.check_enabled?(code) }).to eq(%w[GQLD102 GQLD103 GQLD305])
    expect(config.values).to include(
      "schema" => nil, "require" => "./config/environment", "include" => ["app/graphql/**/*.rb"], "exclude" => [],
      "require_suppression_reason" => false
    )
  end

  it "accepts symbols as keys, and both values of a switch" do
    [true, false].each do |value|
      config = described_class::Config.new(
        checks: {GQLD301: {enabled: value, severity: :info}}, experimental: {new_execution_api: value},
        require_suppression_reason: value
      )

      expect(config.check_enabled?("GQLD301")).to be(value)
      expect(config.severity_for("GQLD301", "error")).to eq("info")
      expect(config["experimental"]).to eq("new_execution_api" => value)
      expect(config["require_suppression_reason"]).to be(value)
    end
  end

  it "rejects configuration files with aliases or without a mapping" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "graphql-doctor.yml")
      {"include: &paths ['*.rb']\nexclude: *paths\n" => /Invalid configuration: .*alias/i, "- schema\n" => /must be a mapping/}
        .each do |content, message|
        File.write(path, content)
        expect { described_class::Config.load(path) }.to raise_error(described_class::Error, message)
      end
    end
  end

  it "keeps normalized configuration immutable" do
    input = ["app/graphql/**/*.rb"]
    config = described_class::Config.new("include" => input)

    expect(config.values).to be_frozen
    expect(config["include"]).to be_frozen
    expect { config["include"] << "lib/**/*.rb" }.to raise_error(FrozenError)
    input << "changed/**/*.rb"
    expect(config["include"]).to eq(["app/graphql/**/*.rb"])
  end

  it "keeps boot and parse failures as fixed execution errors" do
    expect do
      described_class::Config.new("checks" => {"GQLD101" => {"enabled" => false}})
    end.to raise_error(described_class::Error, /cannot be configured/)
    expect do
      described_class::Config.new("checks" => {"GQLD104" => {"severity" => "warning"}})
    end.to raise_error(described_class::Error, /cannot be configured/)
  end
end
