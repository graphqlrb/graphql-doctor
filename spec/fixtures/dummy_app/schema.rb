# frozen_string_literal: true

require "graphql"

module Types
  class BaseObject < GraphQL::Schema::Object
  end

  class UserType < BaseObject
    field :id, ID, null: false
    field :name, String
  end

  class QueryType < BaseObject
    field :user, UserType, null: false, extras: [:lookahead] do
      argument :id, ID, required: true
    end

    def user(id:, lookahead:)
      {id: id, name: lookahead.selects?("name") ? "Ada" : nil}
    end
  end
end

class DummySchema < GraphQL::Schema
  query Types::QueryType
end
