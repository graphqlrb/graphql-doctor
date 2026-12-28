# frozen_string_literal: true

require_relative "lib/graphql/doctor/version"

Gem::Specification.new do |spec|
  spec.name = "graphql-doctor"
  spec.version = GraphQL::Doctor::VERSION
  spec.authors = ["Yudai Takada"]
  spec.email = ["t.yudai92@gmail.com"]

  spec.summary = "Check GraphQL-Ruby resolver contracts against Ruby source"
  spec.description = "Maps GraphQL-Ruby runtime fields to Prism source locations and reports resolver contract errors."
  spec.homepage = "https://github.com/graphqlrb/graphql-doctor"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"
  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["rubygems_mfa_required"] = "true"

  gemspec = File.basename(__FILE__)
  spec.files = IO.popen(%w[git ls-files -z], chdir: __dir__, err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).reject do |f|
      (f == gemspec) ||
        f.start_with?(*%w[bin/ Gemfile .gitignore .rspec spec/ .github/ site/])
    end
  end
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]

  spec.add_dependency "prism", ">= 1.0"
end
