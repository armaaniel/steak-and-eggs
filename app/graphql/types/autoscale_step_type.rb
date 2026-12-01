module Types
  class AutoscaleStepType < Types::BaseObject
    field(:tasks, Integer, null: false, description: 'task count the scale-out asked for')
    field(:at, GraphQL::Types::ISO8601DateTime, null: false, description: 'when the scale-out was decided')
    field(:scheduling_seconds, Integer, description: 'from the decision until ECS created the new tasks')
    field(:starting_seconds, Integer, description: 'until the slowest new task was running')
    field(:completing_seconds, Integer, description: 'until AWS marked the scale-out complete')
    field(:waiting_seconds, Integer, description: 'until the next scale-out decision, empty for the last step')
    field(:running_from_logs, Boolean, null: false, description: "the tasks' running time is their first log line, because their ECS records were lost")
  end
end
