class Deploy < ApplicationRecord
  CI_RESULTS = %w[success failure cancelled skipped].freeze
  CANARY_RESULTS = %w[pass fail].freeze
  STAGES = %w[scan test build canary].freeze
  FAILURE_STAGES = %w[scan test deploy canary].freeze
  OUTPUT_LIMIT = 16_000
  JOB_STAGES = %w[scan test deploy].freeze
  SUMMARY_STAGES = %w[scan test].freeze
  DETAIL_COLUMNS = %w[jobs summaries].freeze
  LIMIT = 1000

  def self.recent
    without_details.order(pushed_at: :desc).limit(LIMIT)
  end

  def self.without_details
    select(column_names - DETAIL_COLUMNS)
  end

  def self.summary
    pushes = without_details.where.not(pushed_at: nil).order(:pushed_at).to_a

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

  def job_details
    JOB_STAGES.filter_map do |stage|
      job = jobs[stage]
      next unless job

      { stage: stage, id: job['id'], conclusion: job['conclusion'],
        queued_at: parse_time(job['queued_at']), started_at: parse_time(job['started_at']), completed_at: parse_time(job['completed_at']),
        steps: job['steps'].map do |step|
          { number: step['number'], name: step['name'], conclusion: step['conclusion'],
            started_at: parse_time(step['started_at']), completed_at: parse_time(step['completed_at']) }
        end }
    end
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

  private

  def parse_time(value)
    value && Time.iso8601(value)
  end
end
