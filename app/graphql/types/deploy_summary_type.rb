module Types
  class DeploySummaryType < Types::BaseObject
    field(:since, GraphQL::Types::ISO8601DateTime, description: 'the first recorded push')
    field(:pushes, Integer, null: false, description: 'pushes to main recorded since then')
    field(:deploys, Integer, null: false, description: 'pushes that reached production')
    field(:per_week, Float, description: 'deploys a week since the first push')
    field(:held, Integer, null: false, description: 'pushes CI held back')
    field(:lead_time_median, Float, description: 'median seconds from commit to the rollout finishing')
    field(:lead_time_p90, Float, description: 'the 90th percentile of the same')
    field(:lead_time_measured, Integer, null: false, description: 'deploys with a recorded rollout, which the lead times come from')
    field(:checked, Integer, null: false, description: 'deploys the canary ran against right after the rollout')
    field(:broken, Integer, null: false, description: 'of those, deploys the canary failed')
    field(:change_failure_rate, Float, description: 'broken divided by checked')
    field(:recovery_median, Float, description: 'median seconds from a broken deploy going live to the next one that passed')
  end
end
