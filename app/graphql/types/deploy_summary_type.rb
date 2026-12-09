module Types
  class DeploySummaryType < Types::BaseObject
    field(:since, GraphQL::Types::ISO8601DateTime, description: 'the first recorded push')
    field(:pushes, Integer, null: false, description: 'pushes to main recorded since then')
    field(:held, Integer, null: false, description: 'pushes CI held back')
  end
end
