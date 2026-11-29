module Types
  class AutoscaleRunType < Types::BaseObject
    field(:run_id, ID, null: false, description: 'identifies the run')
    field(:label, String, null: false, description: 'what changed in this run')
    field(:started_at, GraphQL::Types::ISO8601DateTime, null: false)
    field(:ended_at, GraphQL::Types::ISO8601DateTime, null: false)
    field(:peak, Integer, description: 'highest requests per second the run asked for')
    field(:saturated_at, GraphQL::Types::ISO8601DateTime, description: 'when the offered load passed what one task served')
    field(:first_scale_out_at, GraphQL::Types::ISO8601DateTime)
    field(:full_capacity_at, GraphQL::Types::ISO8601DateTime, description: 'first minute that served 99% of the peak')
    field(:seconds_to_first_scale_out, Integer, description: 'from saturation to the first scale-out decision')
    field(:seconds_to_full_capacity, Integer, description: 'from saturation to the first minute at 99% of the peak')
    field(:kills, Integer, null: false, description: 'tasks replaced for failing health checks')
    field(:max_tasks, Integer)
    field(:total_requests, Integer)
    field(:failed_requests, Integer)
    field(:minutes, [Types::AutoscaleMinuteType], null: false, method: :minute_rows)
    field(:events, [Types::AutoscaleEventType], null: false, method: :event_rows)
    field(:cpu_points, [Types::AutoscalePointType], null: false, method: :cpu_point_rows, description: 'max cpu across tasks every 10s, from runs that emitted it')
  end
end
