require 'json'
require 'net/http'
require 'openssl'
require 'time'
require_relative 'job_output'

module Report
  DATACAT_URL = 'https://www.steakneggs.art/deploys'
  FIELDS = %w[message committed_at pushed_at scan_result test_result deploy_result deploy_started_at live_at canary_run_id canary_result].freeze
  JOB_STAGES = { 'scan_ruby' => 'scan', 'test' => 'test', 'deploy' => 'deploy' }.freeze
  SUMMARY_STAGES = %w[scan test].freeze
  STEP_FIELDS = %w[number name conclusion started_at completed_at].freeze
  BUILD_STEP = 'Build and push'
  CANARY_STEP = 'Run the canary against the new version'
  RETRY_CODES = [408, 429, 500, 502, 503, 504].freeze
  NETWORK_ERRORS = [IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Net::HTTPBadResponse].freeze
  REDIRECTS = 5

  Answer = Struct.new(:code, :body, :location)

  def self.run(env)
    jobs = fetch_jobs(env)
    failures, summaries = outputs(env, jobs)
    post(env, payload(env, jobs, failures, summaries))
  end

  def self.payload(env, jobs, failures, summaries)
    fields = FIELDS.to_h { |field| [field, text(env, field.upcase)] }
    fields['pushed_at'] = pushed_at(fields['pushed_at'])

    { 'sha' => text(env, 'GITHUB_SHA'), 'run_id' => Integer(env['GITHUB_RUN_ID'], 10), **fields,
      'stages' => stages(jobs), 'failures' => failures, 'summaries' => summaries, 'jobs' => job_details(jobs) }
  end

  def self.stages(jobs)
    deploy = job(jobs, 'deploy')

    { 'scan' => span(job(jobs, 'scan_ruby')), 'test' => span(job(jobs, 'test')),
      'build' => span(step(deploy, BUILD_STEP)), 'canary' => span(step(deploy, CANARY_STEP)) }.compact
  end

  def self.job_details(jobs)
    jobs.each_with_object({}) do |job, details|
      stage = JOB_STAGES[job['name']]
      next unless stage

      details[stage] = { 'id' => job['id'], 'conclusion' => job['conclusion'], 'queued_at' => job['created_at'],
                         'started_at' => job['started_at'], 'completed_at' => job['completed_at'],
                         'steps' => steps(job).map { |step| STEP_FIELDS.to_h { |field| [field, step[field]] } } }
    end
  end

  def self.outputs(env, jobs)
    failures = {}
    summaries = {}

    jobs.each do |job|
      stage = stage_of(job)
      kind = output_kind(job, stage)
      next unless kind

      output = excerpt(env, job)
      next if output.empty?

      (kind == :failure ? failures : summaries)[stage] = output
    end

    [failures, summaries]
  end

  def self.stage_of(job)
    return 'scan' if job['name'] == 'scan_ruby'
    return 'test' if job['name'] == 'test'

    steps(job).any? { |step| step['name'] == CANARY_STEP && step['conclusion'] == 'failure' } ? 'canary' : 'deploy'
  end

  def self.output_kind(job, stage)
    return :failure if job['conclusion'] == 'failure'

    :summary if job['conclusion'] == 'success' && SUMMARY_STAGES.include?(stage)
  end

  def self.excerpt(env, job)
    log = fetch_log(env, job['id'])
    log ? JobOutput.cut(log) : ''
  rescue StandardError
    ''
  end

  def self.fetch_jobs(env)
    url = "#{repository_url(env)}/actions/runs/#{env['GITHUB_RUN_ID']}/attempts/#{env['GITHUB_RUN_ATTEMPT']}/jobs?per_page=100"
    answer = with_retries(3, 2) { get(url, github_headers(env).merge('Accept' => 'application/vnd.github+json')) }
    return [] unless success?(answer)

    listing = JSON.parse(answer.body)
    listing.is_a?(Hash) ? Array(listing['jobs']) : []
  rescue JSON::ParserError
    []
  end

  def self.fetch_log(env, job_id)
    url = "#{repository_url(env)}/actions/jobs/#{job_id}/logs"
    answer = with_retries(5, 3, every_failure: true) { follow(url, github_headers(env)) }
    answer.body if success?(answer)
  end

  def self.post(env, payload)
    headers = { 'Content-Type' => 'application/json', 'Synthetic-Key' => env['SYNTHETIC_KEY'].to_s }
    answer = with_retries(3, 5) { deliver(DATACAT_URL, payload.to_json, headers) }

    if answer.nil?
      warn("DataCat didn't answer")
      return false
    end

    puts("DataCat answered #{answer.code}")
    warn(answer.body) unless success?(answer)
    success?(answer)
  end

  def self.follow(url, headers, redirects = REDIRECTS)
    answer = get(url, headers)
    return answer unless answer.location && redirects.positive? && (300..399).cover?(answer.code)

    follow(URI.join(url, answer.location).to_s, {}, redirects - 1)
  end

  def self.with_retries(retries, delay, every_failure: false)
    answer = nil

    (retries + 1).times do |attempt|
      sleep(delay) if attempt.positive?
      answer = begin
        yield
      rescue *NETWORK_ERRORS
        nil
      end
      break unless retry?(answer, every_failure)
    end

    answer
  end

  def self.retry?(answer, every_failure)
    answer.nil? || RETRY_CODES.include?(answer.code) || (every_failure && !success?(answer))
  end

  def self.success?(answer)
    !answer.nil? && (200..299).cover?(answer.code)
  end

  def self.get(url, headers)
    uri = URI(url)
    perform(uri, Net::HTTP::Get.new(uri, headers))
  end

  def self.deliver(url, body, headers)
    uri = URI(url)
    request = Net::HTTP::Post.new(uri, headers)
    request.body = body
    perform(uri, request)
  end

  def self.perform(uri, request)
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 10, read_timeout: 60) do |http|
      http.request(request)
    end

    Answer.new(response.code.to_i, response.body.to_s, response['location'])
  end

  def self.repository_url(env)
    "#{env['GITHUB_API_URL']}/repos/#{env['GITHUB_REPOSITORY']}"
  end

  def self.github_headers(env)
    { 'Authorization' => "Bearer #{env['GH_TOKEN']}" }
  end

  def self.job(jobs, name)
    jobs.find { |candidate| candidate['name'] == name }
  end

  def self.steps(job)
    job ? Array(job['steps']) : []
  end

  def self.step(job, name)
    steps(job).find { |candidate| candidate['name'] == name }
  end

  def self.span(run)
    return nil unless run && run['started_at'] && run['completed_at']

    { 'started_at' => run['started_at'], 'finished_at' => run['completed_at'] }
  end

  def self.text(env, key)
    env[key].to_s.dup.force_encoding(Encoding::UTF_8).scrub
  end

  def self.pushed_at(value)
    value.match?(/\A[0-9]+\z/) ? Time.at(Integer(value, 10)).utc.iso8601 : value
  end
end

exit(Report.run(ENV)) if $PROGRAM_NAME == __FILE__
