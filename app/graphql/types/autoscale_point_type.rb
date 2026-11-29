module Types
  class AutoscalePointType < Types::BaseObject
    field(:at, GraphQL::Types::ISO8601DateTime, null: false)
    field(:max, Float)
  end
end
