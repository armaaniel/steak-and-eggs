module Types
  class DeployType < Types::BaseObject
    field(:sha, String, null: false)
    field(:message, String, description: 'the subject line of the pushed commit')
    field(:committed_at, GraphQL::Types::ISO8601DateTime)
    field(:pushed_at, GraphQL::Types::ISO8601DateTime, description: 'empty while the new task has booted but CI has not reported yet')
    field(:run_id, ID, description: 'the GitHub Actions run, an ID because it is too large for a GraphQL Int')
    field(:scan_result, String, description: 'success, failure, cancelled or skipped')
    field(:test_result, String, description: 'success, failure, cancelled or skipped')
    field(:deploy_result, String, description: 'success, failure, cancelled or skipped')
    field(:deploy_started_at, GraphQL::Types::ISO8601DateTime, description: 'when ECS was asked to deploy')
    field(:live_at, GraphQL::Types::ISO8601DateTime, description: 'when the rollout finished and the old task was gone')
    field(:booted_at, GraphQL::Types::ISO8601DateTime, description: 'when the first task running this commit booted')
    field(:canary_run_id, ID)
    field(:canary_result, String, description: 'pass or fail, from the canary run right after the rollout')
    field(:status, String, null: false,
                           description: 'held, build_failed, stuck, not_deployed, deployed, live, verified, broken or deploying, worked out from the columns')
  end
end
