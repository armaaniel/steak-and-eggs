module Types
  class AutoscaleEventType < Types::BaseObject
    field(:at, GraphQL::Types::ISO8601DateTime, null: false)
    field(:kind, String, null: false, description: 'scale or kill')
    field(:desired, Integer, description: 'task count a scale decision set')
    field(:policy, String, description: 'which scaling policy decided')
    field(:task, String, description: 'short id of a task replaced for failing health checks')
  end
end
