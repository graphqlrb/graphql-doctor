# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in graphql-doctor.gemspec
gemspec

gem "graphql", ENV.fetch("GRAPHQL_VERSION", ">= 2.0")
# GraphQL 2.0 needs racc on Ruby 3.4 but declares it as a development dependency.
gem "racc", "~> 1.4"
gem "rake", "~> 13.0"
gem "rspec", "~> 3.0"
