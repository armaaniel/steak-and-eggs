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
                           description: 'checking, held, build_failed, stuck, not_deployed, deployed, deploying, live, verified or broken, worked out from the columns')
    field(:scan_seconds, Float, description: 'how long the security scan job took')
    field(:test_seconds, Float, description: 'how long the test job took, starting Postgres and Redis included')
    field(:build_seconds, Float, description: 'how long building and pushing the image took')
    field(:canary_seconds, Float, description: 'how long the canary run after the rollout took')
    field(:scan_failure, String, description: 'the end of the scan job log, when the scan failed')
    field(:test_failure, String, description: "rspec's failures, or the end of the test job log when rspec never ran")
    field(:deploy_failure, String, description: 'the end of the step that failed while building or rolling out')
    field(:canary_failure, String, description: "k6's output from the canary run that failed after the rollout")

    def scan_seconds
      object.stage_seconds('scan')
    end

    def test_seconds
      object.stage_seconds('test')
    end

    def build_seconds
      object.stage_seconds('build')
    end

    def canary_seconds
      object.stage_seconds('canary')
    end

    def scan_failure
      object.failures['scan']
    end

    def test_failure
      object.failures['test']
    end

    def deploy_failure
      object.failures['deploy']
    end

    def canary_failure
      object.failures['canary']
    end
  end
end
