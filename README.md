<h1 align="center">graphql-doctor</h1>

<p align="center">
  <strong>Catch GraphQL-Ruby resolver contract mismatches before runtime</strong>
</p>

<p align="center">
  <a href="https://rubygems.org/gems/graphql-doctor"><img src="https://img.shields.io/gem/v/graphql-doctor.svg" alt="Gem Version"></a>
  <a href="https://rubygems.org/gems/graphql-doctor"><img src="https://img.shields.io/gem/dt/graphql-doctor.svg" alt="Downloads"></a>
  <a href="https://github.com/graphqlrb/graphql-doctor/actions/workflows/main.yml"><img src="https://github.com/graphqlrb/graphql-doctor/actions/workflows/main.yml/badge.svg" alt="Build Status"></a>
  <img src="https://img.shields.io/badge/ruby-%3E%3D%203.1-ruby.svg" alt="Ruby Version">
  <img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="License">
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#installation">Installation</a> ·
  <a href="#quick-start">Quick Start</a> ·
  <a href="#commands">Commands</a> ·
  <a href="#configuration">Configuration</a> ·
  <a href="#ci">CI</a> ·
  <a href="#diagnostics">Diagnostics</a>
</p>

---

`graphql-doctor` connects GraphQL-Ruby's runtime schema with Prism-parsed Ruby source. It catches missing resolver methods, incompatible keywords, invalid callback signatures, and unregistered members before a query reaches production.

## Features

- Maps runtime fields and arguments back to exact Ruby source locations
- Checks resolver method existence and visibility, for a field of an interface or a base class in each type that has it
- Verifies keywords after `loads:`, `as:`, `extras:`, defaults, and nullability
- Validates `prepare:`, `ready?`, `authorized?`, `subscribe` and `update` of subscriptions, `resolve` and `after_resolve` of field extensions, and the class methods of `resolve_static:`, `resolve_each:` and `resolve_batch:`
- Finds unregistered resolver and mutation classes
- Reports as text, JSON, SARIF, or GitHub Actions annotations
- Supports schema dumps for CI jobs that cannot boot the application
- Parses in parallel and caches source indexes

## Installation

Add the gem to the application that owns the schema:

```ruby
group :development, :test do
  gem "graphql-doctor"
end
```

Then install it:

```sh
bundle install
```

### Requirements

- Ruby 3.1+
- GraphQL-Ruby 2.0+
- Prism is the only runtime dependency

On Ruby 3.4, use GraphQL-Ruby 2.0.32 or newer. GraphQL-Ruby 2.0.x also needs `racc` on Ruby 3.4.

## Quick Start

Create `.graphql-doctor.yml` in the application root:

```yaml
schema: MyAppSchema
require: ./config/environment
```

Run the contract checks:

```sh
bundle exec graphql-doctor check
```

By default, Ruby files under `app/graphql/**/*.rb` are indexed and errors cause exit status `1`.

## Commands

| Command | Description |
| --- | --- |
| `graphql-doctor check [paths]` | Check resolver contracts; this is the default command |
| `graphql-doctor dump-schema` | Write the reflected runtime schema as JSON |
| `graphql-doctor coverage` | Show which fields of the schema have a definition that doctor found in the source |
| `graphql-doctor explain CODE` | Print the reference for a diagnostic code |
| `graphql-doctor version` | Print the installed version |

Common options:

```sh
bundle exec graphql-doctor check app/graphql --format github
bundle exec graphql-doctor check --only GQLD301,GQLD303
bundle exec graphql-doctor check --fail-level warning
bundle exec graphql-doctor check --no-cache --jobs 4
bundle exec graphql-doctor check --format sarif --out tmp/results.sarif
```

Output formats are `text`, `json`, `sarif`, and `github`. Text is colored on a terminal; `--color` colors it elsewhere too, such as in the logs of a CI, and `NO_COLOR` and `--no-color` disable the colors.

Exit statuses are `0` when the configured threshold is clear, `1` when diagnostics meet `--fail-level`, and `2` for configuration, boot, or execution failures.

## Configuration

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `schema` | String | `null` | GraphQL schema constant to inspect |
| `require` | String | `./config/environment` | File loaded before resolving the schema |
| `include` | String[] | `app/graphql/**/*.rb` | Ruby source paths or glob patterns to index |
| `exclude` | String[] | `[]` | Paths or glob patterns to skip |
| `checks` | Mapping | See below | Per-code `enabled` and `severity` overrides |
| `allow_underlying_object` | String[] | `[]` | Types allowed to resolve through their backing objects |
| `abstract_classes` | String[] | `[]` | Base resolvers and mutations with a `resolve` method, excluded from registration checks |
| `require_suppression_reason` | Boolean | `false` | Ignore suppression comments without a reason |

Example configuration:

```yaml
schema: MyAppSchema
require: ./config/environment

include:
  - app/graphql/**/*.rb
exclude:
  - app/graphql/legacy/**/*.rb

checks:
  GQLD201: { severity: warning }
  GQLD305: { enabled: true }

allow_underlying_object:
  - Types::UserType
abstract_classes:
  - Mutations::BaseMutation

require_suppression_reason: true
```

A field without a resolver method reads the object of its type. To check such fields too, tell the types which class their objects have. In a Rails application, the base class can derive it from the name of the type:

```ruby
class Types::BaseObject < GraphQL::Schema::Object
  # Types::PostType shows a Post
  def self.object_class = name.demodulize.delete_suffix("Type").safe_constantize
end
```

A field is then accepted if the class has a public method or an Active Record column of that name. Otherwise it is reported as `GQLD201`, or as the error `GQLD203` if it has the `method:` option. A type can define `object_class` itself, and `nil` means that the class is unknown.

Fields that your own helpers define, such as `money_field :price`, are checked too. A missing method is not reported for them, and a message may point at the type, because the source does not show the field.

`GQLD102`, `GQLD103`, and `GQLD305` are disabled by default. Use `--only` or `checks` to enable them.

## CI

Use GitHub annotations for a single-job check:

```sh
bundle exec graphql-doctor check --format github
```

For split CI, boot the application once and pass the schema dump to the checking job:

```sh
bundle exec graphql-doctor dump-schema --out tmp/schema.json
bundle exec graphql-doctor check --no-boot --schema-dump tmp/schema.json
```

Without a schema dump, `check --no-boot` only reports files that it cannot parse (GQLD104) and definitions that it cannot analyze (GQLD103). It compares no fields with methods, so it passes even if every resolver is wrong. Cache files are stored under `.graphql-doctor/cache`; add `.graphql-doctor/` to the target application's `.gitignore`.

## Diagnostics

See the [diagnostic reference](docs/diagnostics) for every code, its runtime impact, possible false positives, and fixes.

```sh
bundle exec graphql-doctor explain GQLD301
```

Suppress one line or a whole file when the behavior is intentional:

```ruby
def resolve(id:) # graphql-doctor:disable GQLD301 -- handled by an extension
# graphql-doctor:disable-file GQLD201 -- objects provide all fields
```

## How It Works

1. Prism indexes GraphQL DSL calls, Ruby methods, callbacks, and source locations.
2. GraphQL-Ruby provides the booted runtime schema, or `--schema-dump` supplies an earlier snapshot.
3. The correlator joins source definitions to runtime fields and arguments.
4. Contract checks produce diagnostics without executing application queries.

The runtime schema is the source of truth for GraphQL behavior; Prism is the source of truth for Ruby structure and locations.

## Development

```sh
bundle install
bundle exec rake test
```

For the GitHub Pages landing page, see [site development and publishing](site/README.md).

## Contributing

Bug reports and pull requests are welcome at https://github.com/graphqlrb/graphql-doctor.

## License

Released under the [MIT License](LICENSE.txt).
