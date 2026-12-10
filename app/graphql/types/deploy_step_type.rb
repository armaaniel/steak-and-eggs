module Types
  class DeployStepType < Types::BaseObject
    field(:number, Integer, null: false, description: "the step's place in its job, which GitHub's log links to as #step:<number>:1")
    field(:name, String, null: false)
    field(:conclusion, String, description: 'success, failure, skipped or cancelled, as GitHub reported it')
    field(:started_at, GraphQL::Types::ISO8601DateTime)
    field(:completed_at, GraphQL::Types::ISO8601DateTime)
    field(:seconds, Float, description: 'how long the step took')

    def seconds
      object[:completed_at] - object[:started_at] if object[:started_at] && object[:completed_at]
    end
  end
end
