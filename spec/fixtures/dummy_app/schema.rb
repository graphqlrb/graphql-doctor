# frozen_string_literal: true

require "graphql"

module SharedUserFields
end

module Types
  class BaseObject < GraphQL::Schema::Object
  end

  module Node
    include GraphQL::Schema::Interface
    field :id, ID, null: false
  end

  class UserType < BaseObject
    implements Node
    field :id, ID, null: false
    field :name, String
  end

  class PostType < BaseObject
    field :id, ID, null: false
    field :title, String, null: false
  end
end

module Resolvers
  class UserResolver < GraphQL::Schema::Resolver
    type Types::UserType, null: false
    extras [:lookahead]
    argument :user_id, ID, loads: Types::UserType
    argument :friend_ids, [ID], loads: Types::UserType, required: false
    argument :nickname, String, required: false, default_value: "anonymous"
    argument :tag, String, required: :nullable

    def resolve(user:, friends: nil, nickname:, tag:, lookahead:)
      {id: user[:id], name: lookahead ? "#{nickname}:#{tag}:#{friends&.length}" : nil}
    end

    def ready?(**arguments)
      !arguments.empty?
    end

    def authorized?(**arguments)
      !arguments.empty?
    end
  end

  class SearchResolver < GraphQL::Schema::Resolver
    type [Types::PostType], null: false
    argument :term, String, prepare: :normalize_search

    def resolve(**arguments)
      arguments.fetch(:term)
      []
    end

    def self.normalize_search(value, _context)
      value.strip
    end
  end
end

module Mutations
  class RenameUser < GraphQL::Schema::RelayClassicMutation
    argument :actor_id, ID, loads: Types::UserType, as: :actor
    argument :name, String, required: false
    field :user, Types::UserType

    def resolve(actor:, name: nil)
      {user: actor.merge(name: name)}
    end
  end


  class CreatePost < GraphQL::Schema::Mutation
    argument :title, String
    field :post, Types::PostType

    def resolve(title:)
      {post: {id: "new", title: title}}
    end
  end
end

module Types
  class QueryType < BaseObject
    field :user, resolver: Resolvers::UserResolver
    field :search, resolver: Resolvers::SearchResolver
    field :post, PostType, null: false
    field :echo, String do
      argument :value, String, prepare: :normalize_echo
    end
    include SharedUserFields

    def post
      {id: "1", title: "GraphQL"}
    end

    def echo(value:)
      value
    end

    def normalize_echo(value)
      value.strip
    end

    if Gem::Version.new(GraphQL::VERSION) < Gem::Version.new("2.1.8")
      def normalize_search(value)
        value.strip
      end
    end

    field :conditional, String if false
    [].each { |name| field name, String }
  end

  class MutationType < BaseObject
    field :rename_user, mutation: Mutations::RenameUser
    field :create_post, mutation: Mutations::CreatePost
  end
end

class DummySchema < GraphQL::Schema
  query Types::QueryType
  mutation Types::MutationType

  def self.object_from_id(id, _context)
    {id: id, name: "User #{id}"}
  end

  def self.resolve_type(_abstract_type, _object, _context)
    Types::UserType
  end
end
