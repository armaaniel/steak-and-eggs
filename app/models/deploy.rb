class Deploy < ApplicationRecord
  CI_RESULTS = %w[success failure cancelled skipped].freeze
  CANARY_RESULTS = %w[pass fail].freeze
  STAGES = %w[scan test build canary].freeze
  FAILURE_STAGES = %w[scan test deploy canary].freeze
  FAILURE_LIMIT = 16_000
  LIMIT = 1000

  def self.recent
    order(pushed_at: :desc).limit(LIMIT)
  end

  def self.summary
    pushes = where.not(pushed_at: nil).order(:pushed_at).to_a

    { since: pushes.first&.pushed_at,
      pushes: pushes.size,
      held: pushes.count { |deploy| deploy.status == 'held' } }
  end

  def self.report(sha, attributes)
    upsert(attributes.merge(sha: sha), unique_by: :sha)
  end

  def self.booted(sha, at: Time.current)
    return if sha.blank?

    upsert({ sha: sha, booted_at: at }, unique_by: :sha,
           on_duplicate: Arel.sql('booted_at = COALESCE(deploys.booted_at, EXCLUDED.booted_at)'))
  rescue => e
    Sentry.capture_exception(e)
  end

  def stage_seconds(name)
    stage = stages[name]
    return nil unless stage

    Time.iso8601(stage['finished_at']) - Time.iso8601(stage['started_at'])
  end

  def status
    return 'held' if [scan_result, test_result].any? { |result| result && result != 'success' }
    return 'broken' if canary_result == 'fail'
    return 'verified' if canary_result == 'pass'
    return 'live' if live_at
    return (deploy_started_at ? 'stuck' : 'build_failed') if deploy_result == 'failure'
    return 'not_deployed' if %w[cancelled skipped].include?(deploy_result)
    return 'deployed' if deploy_result == 'success'

    'deploying'
  end
end
