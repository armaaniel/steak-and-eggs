class Deploy < ApplicationRecord
  CI_RESULTS = %w[success failure cancelled skipped].freeze
  CANARY_RESULTS = %w[pass fail].freeze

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
