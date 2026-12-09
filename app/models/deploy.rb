class Deploy < ApplicationRecord
  CI_RESULTS = %w[success failure cancelled skipped].freeze
  CANARY_RESULTS = %w[pass fail].freeze
  LIMIT = 1000

  def self.recent
    order(pushed_at: :desc).limit(LIMIT)
  end

  def self.summary(now: Time.current)
    pushes = where.not(pushed_at: nil).order(:pushed_at).to_a
    deployed = pushes.select(&:deployed?)
    measured = deployed.select { |deploy| deploy.live_at && deploy.committed_at }
    lead_times = measured.map { |deploy| deploy.live_at - deploy.committed_at }.sort
    checked = pushes.select(&:canary_result)
    broken = checked.select { |deploy| deploy.canary_result == 'fail' }
    weeks = pushes.any? ? (now - pushes.first.pushed_at) / 1.week : 0

    { since: pushes.first&.pushed_at,
      pushes: pushes.size,
      deploys: deployed.size,
      per_week: weeks.positive? ? (deployed.size / weeks).round(1) : nil,
      held: pushes.count { |deploy| deploy.status == 'held' },
      lead_time_median: median(lead_times),
      lead_time_p90: lead_times.any? ? lead_times[((lead_times.size - 1) * 0.9).ceil] : nil,
      lead_time_measured: lead_times.size,
      checked: checked.size,
      broken: broken.size,
      change_failure_rate: checked.any? ? (broken.size.to_f / checked.size).round(3) : nil,
      recovery_median: median(recovery_times(checked)) }
  end

  def self.recovery_times(checked)
    checked.each_with_index.filter_map do |deploy, index|
      next unless deploy.canary_result == 'fail'

      recovered = checked.drop(index + 1).find { |later| later.canary_result == 'pass' }
      recovered.live_at - deploy.live_at if recovered&.live_at && deploy.live_at
    end.sort
  end

  def self.median(values)
    return nil if values.empty?

    middle = values.size / 2
    values.size.odd? ? values[middle] : (values[middle - 1] + values[middle]) / 2.0
  end

  private_class_method :recovery_times, :median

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

  def deployed?
    live_at.present? || deploy_result == 'success'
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
