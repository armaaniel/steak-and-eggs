class AutoscaleRunsController < ApplicationController
  MAX_ROWS = 2000
  UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  before_action(:validate_request)

  rescue_from(ActiveRecord::StatementInvalid) do |e|
    Sentry.capture_exception(e)
    head(:unprocessable_entity)
  end

  def create
    run = AutoscaleRun.find_or_initialize_by(run_id: @payload['run_id'])

    run.update!(label: @payload['label'],
                started_at: Time.iso8601(@payload['started_at']),
                ended_at: Time.iso8601(@payload['ended_at']),
                stages: @payload['stages'],
                summary: @payload['summary'],
                minutes: @payload['minutes'],
                events: @payload['events'] || [],
                cpu_points: @payload['cpu_points'] || [])

    head(:created)
  end

  private

  def validate_request
    return head(:forbidden) unless synthetic?

    @payload = JSON.parse(request.raw_post)
    return head(:bad_request) unless valid_payload?

    head(:content_too_large) if too_large?
  rescue JSON::ParserError, ArgumentError, TypeError
    head(:bad_request)
  end

  def valid_payload?
    @payload.is_a?(Hash) &&
      @payload['run_id'].to_s.match?(UUID) &&
      @payload['label'].present? &&
      Time.iso8601(@payload['started_at'].to_s) && Time.iso8601(@payload['ended_at'].to_s) &&
      @payload['stages'].is_a?(Hash) &&
      @payload['summary'].is_a?(Hash) &&
      @payload['minutes'].is_a?(Array) && @payload['minutes'].any? &&
      %w[events cpu_points].all? { |key| @payload[key].nil? || @payload[key].is_a?(Array) }
  end

  def too_large?
    %w[minutes events cpu_points].any? { |key| Array(@payload[key]).size > MAX_ROWS }
  end
end
