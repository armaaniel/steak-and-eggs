require 'json'
require_relative '../../.github/scripts/report'

RSpec.describe(Report) do
  let(:api) { 'https://api.github.com/repos/armaaniel/steak-and-eggs' }
  let(:storage) { 'https://results-receiver.blob.core.windows.net/logs' }
  let(:datacat) { 'https://www.steakneggs.art/deploys' }

  let(:env) do
    { 'GITHUB_API_URL' => 'https://api.github.com', 'GITHUB_REPOSITORY' => 'armaaniel/steak-and-eggs', 'GITHUB_RUN_ID' => '48682207074',
      'GITHUB_RUN_ATTEMPT' => '1', 'GITHUB_SHA' => 'ec0460db78f6f3926388ee08ade48c7ff11f7de7', 'GH_TOKEN' => 'run-token', 'SYNTHETIC_KEY' => 'synthetic-key',
      'MESSAGE' => "watch a push go through the live Deploys page\n\nwith a body", 'COMMITTED_AT' => '2026-12-10T17:30:38-07:00', 'PUSHED_AT' => '1796949041',
      'SCAN_RESULT' => 'success', 'TEST_RESULT' => 'success', 'DEPLOY_RESULT' => 'success', 'DEPLOY_STARTED_AT' => '2026-12-11T00:33:40Z',
      'LIVE_AT' => '2026-12-11T00:36:47Z', 'CANARY_RUN_ID' => '6f9619ff-8b86-4d01-b42d-00cf4fc964ff', 'CANARY_RESULT' => 'pass' }
  end

  def github_log(text)
    "﻿" + text.lines.map { |line| "2026-12-11T00:31:10.1234567Z #{line}" }.join
  end

  def run_step(number, name, started_at, completed_at, conclusion = 'success')
    { 'number' => number, 'name' => name, 'status' => 'completed', 'conclusion' => conclusion, 'started_at' => started_at, 'completed_at' => completed_at }
  end

  def run_job(id, name, conclusion, steps, started_at, completed_at)
    { 'id' => id, 'name' => name, 'status' => 'completed', 'conclusion' => conclusion, 'created_at' => '2026-12-11T00:30:44Z',
      'started_at' => started_at, 'completed_at' => completed_at, 'labels' => ['ubuntu-24.04'], 'steps' => steps }
  end

  def answer(code, body = '', location = nil)
    Report::Answer.new(code, body, location)
  end

  def log_answers(id, log)
    { "GET #{api}/actions/jobs/#{id}/logs" => [answer(302, '', "#{storage}/#{id}?sig=signed")], "GET #{storage}/#{id}?sig=signed" => [answer(200, log)] }
  end

  let(:scan_job) do
    run_job(1, 'scan_ruby', 'success', [run_step(1, 'Set up job', '2026-12-11T00:30:47Z', '2026-12-11T00:30:48Z'),
                                        run_step(2, 'Scan for security vulnerabilities', '2026-12-11T00:30:55Z', '2026-12-11T00:30:58Z')],
            '2026-12-11T00:30:47Z', '2026-12-11T00:31:01Z')
  end

  let(:test_job) do
    run_job(2, 'test', 'success', [run_step(1, 'Initialize containers', '2026-12-11T00:30:48Z', '2026-12-11T00:31:11Z'),
                                   run_step(2, 'Run tests', '2026-12-11T00:31:18Z', '2026-12-11T00:31:32Z')],
            '2026-12-11T00:30:47Z', '2026-12-11T00:31:35Z')
  end

  let(:deploy_steps) do
    [run_step(6, 'Build and push', '2026-12-11T00:31:50Z', '2026-12-11T00:33:39Z'),
     run_step(7, 'Ask ECS to deploy', '2026-12-11T00:33:40Z', '2026-12-11T00:33:42Z'),
     run_step(8, 'Wait until the new version has replaced the old one', '2026-12-11T00:33:42Z', '2026-12-11T00:36:47Z'),
     run_step(9, 'Run the canary against the new version', '2026-12-11T00:36:49Z', '2026-12-11T00:36:54Z')]
  end

  let(:deploy_job) { run_job(3, 'deploy', 'success', deploy_steps, '2026-12-11T00:31:40Z', '2026-12-11T00:37:00Z') }
  let(:report_job) { run_job(4, 'report', nil, [], '2026-12-11T00:37:03Z', nil).merge('status' => 'in_progress') }
  let(:jobs) { [scan_job, test_job, deploy_job, report_job] }

  let(:scan_log) do
    github_log(<<~LOG)
      ##[group]Run bundle exec brakeman --no-pager
      ##[endgroup]
      Running 79 checks in parallel...
      Generating report...

      == Overview ==

      Security Warnings: 0
      Post job cleanup.
    LOG
  end

  let(:test_log) do
    github_log(<<~LOG)
      ##[group]Run bin/rails db:test:prepare && bundle exec rspec
      ##[endgroup]
      .......
      Finished in 5.51 seconds (files took 1.74 seconds to load)
      597 examples, 0 failures
    LOG
  end

  let(:answers) do
    { "GET #{api}/actions/runs/48682207074/attempts/1/jobs?per_page=100" => [answer(200, { 'total_count' => jobs.size, 'jobs' => jobs }.to_json)],
      **log_answers(1, scan_log), **log_answers(2, test_log),
      "POST #{datacat}" => [answer(201)] }
  end

  let(:sent) { [] }

  before do
    allow(Report).to(receive(:sleep))
    allow(Report).to(receive(:puts))
    allow(Report).to(receive(:warn))
    allow(Report).to(receive(:perform)) do |uri, request|
      sent << [uri.to_s, request]
      replies = answers.fetch("#{request.method} #{uri}")
      replies.size > 1 ? replies.shift : replies.first
    end
  end

  def posted
    JSON.parse(sent.find { |_, request| request.method == 'POST' }.last.body)
  end

  it("sends DataCat each job's results, timings and summaries for a push that deployed") do
    expect(Report.run(env)).to(be(true))

    expect(posted.except('jobs')).to(eq(
      'sha' => 'ec0460db78f6f3926388ee08ade48c7ff11f7de7', 'run_id' => 48_682_207_074,
      'message' => "watch a push go through the live Deploys page\n\nwith a body",
      'committed_at' => '2026-12-10T17:30:38-07:00', 'pushed_at' => '2026-12-11T00:30:41Z',
      'scan_result' => 'success', 'test_result' => 'success', 'deploy_result' => 'success',
      'deploy_started_at' => '2026-12-11T00:33:40Z', 'live_at' => '2026-12-11T00:36:47Z',
      'canary_run_id' => '6f9619ff-8b86-4d01-b42d-00cf4fc964ff', 'canary_result' => 'pass',
      'stages' => { 'scan' => { 'started_at' => '2026-12-11T00:30:47Z', 'finished_at' => '2026-12-11T00:31:01Z' },
                    'test' => { 'started_at' => '2026-12-11T00:30:47Z', 'finished_at' => '2026-12-11T00:31:35Z' },
                    'build' => { 'started_at' => '2026-12-11T00:31:50Z', 'finished_at' => '2026-12-11T00:33:39Z' },
                    'canary' => { 'started_at' => '2026-12-11T00:36:49Z', 'finished_at' => '2026-12-11T00:36:54Z' } },
      'failures' => {},
      'summaries' => { 'scan' => "Running 79 checks in parallel...\n\n== Overview ==\n\nSecurity Warnings: 0",
                       'test' => "Finished in 5.51 seconds (files took 1.74 seconds to load)\n597 examples, 0 failures" }
    ))
    expect(Report).to(have_received(:puts).with('DataCat answered 201'))
  end

  it('lists the scan, test and deploy jobs with their steps, and leaves the report job out') do
    Report.run(env)

    expect(posted['jobs'].keys).to(eq(%w[scan test deploy]))
    expect(posted['jobs']['deploy']).to(eq(
      'id' => 3, 'conclusion' => 'success', 'queued_at' => '2026-12-11T00:30:44Z',
      'started_at' => '2026-12-11T00:31:40Z', 'completed_at' => '2026-12-11T00:37:00Z',
      'steps' => deploy_steps.map { |step| step.except('status') }
    ))
  end

  it('signs the report with the synthetic key') do
    Report.run(env)

    _, request = sent.find { |_, candidate| candidate.method == 'POST' }
    expect(request['Synthetic-Key']).to(eq('synthetic-key'))
    expect(request['Content-Type']).to(eq('application/json'))
  end

  it("files a failed test's excerpt under failures and leaves the deploy that never ran out of the timings") do
    failing_log = github_log(<<~LOG)
      ##[group]Run bin/rails db:test:prepare && bundle exec rspec
      ##[endgroup]
      Failures:

        1) Types::QueryType polygon_calls counts user and canary calls and failures
           Failure/Error: expect(calls["failures"]).to(eq(1))

      Finished in 41.2 seconds (files took 3.1 seconds to load)
      514 examples, 1 failure
      ##[error]Process completed with exit code 1.
    LOG
    jobs.replace([scan_job, test_job.merge('conclusion' => 'failure'), run_job(3, 'deploy', 'skipped', [], nil, nil)])
    answers.merge!(log_answers(2, failing_log))

    Report.run(env.merge('TEST_RESULT' => 'failure', 'DEPLOY_RESULT' => 'skipped', 'DEPLOY_STARTED_AT' => '', 'LIVE_AT' => '', 'CANARY_RUN_ID' => '', 'CANARY_RESULT' => ''))

    expect(posted['failures']).to(eq('test' => <<~EXCERPT.chomp))
      Failures:

        1) Types::QueryType polygon_calls counts user and canary calls and failures
           Failure/Error: expect(calls["failures"]).to(eq(1))

      514 examples, 1 failure
    EXCERPT
    expect(posted['summaries'].keys).to(eq(['scan']))
    expect(posted['stages'].keys).to(eq(%w[scan test]))
    expect(posted['jobs']['deploy']).to(include('conclusion' => 'skipped', 'steps' => []))
    expect(posted['canary_run_id']).to(eq(''))
  end

  it('files a failed canary under canary, not deploy') do
    canary_failed = deploy_steps.map { |step| step['name'] == 'Run the canary against the new version' ? step.merge('conclusion' => 'failure') : step }
    jobs.replace([scan_job, test_job, deploy_job.merge('conclusion' => 'failure', 'steps' => canary_failed)])
    answers.merge!(log_answers(3, github_log("GET /search expected 200, got 500\n##[error]Process completed with exit code 1.\n")))

    Report.run(env.merge('DEPLOY_RESULT' => 'failure', 'CANARY_RESULT' => 'fail'))

    expect(posted['failures']).to(eq('canary' => "GET /search expected 200, got 500\nProcess completed with exit code 1."))
  end

  it('files any other failed deploy step under deploy') do
    build_failed = deploy_steps.map { |step| step['name'] == 'Build and push' ? step.merge('conclusion' => 'failure') : step }
    jobs.replace([scan_job, test_job, deploy_job.merge('conclusion' => 'failure', 'steps' => build_failed)])
    answers.merge!(log_answers(3, github_log("ERROR: failed to solve: bundle install exited 5\n##[error]Process completed with exit code 1.\n")))

    Report.run(env.merge('DEPLOY_RESULT' => 'failure'))

    expect(posted['failures']).to(eq('deploy' => "ERROR: failed to solve: bundle install exited 5\nProcess completed with exit code 1."))
  end

  it("follows GitHub's redirect to a log without sending the run's token to the storage host") do
    Report.run(env)

    to_github = sent.select { |url, _| url.start_with?(api) }
    to_storage = sent.select { |url, _| url.start_with?(storage) }
    expect(to_github.map { |_, request| request['Authorization'] }.uniq).to(eq(['Bearer run-token']))
    expect(to_storage.size).to(eq(2))
    expect(to_storage.map { |_, request| request['Authorization'] }).to(all(be_nil))
  end

  it("asks again for a log GitHub isn't ready to serve yet") do
    answers["GET #{api}/actions/jobs/2/logs"] = [answer(404), answer(302, '', "#{storage}/2?sig=signed")]

    Report.run(env)

    expect(posted['summaries'].keys).to(eq(%w[scan test]))
    expect(Report).to(have_received(:sleep).with(3).once)
  end

  it('leaves out a job whose log never arrives') do
    answers["GET #{api}/actions/jobs/2/logs"] = [answer(404)]

    Report.run(env)

    expect(posted['summaries'].keys).to(eq(['scan']))
    expect(sent.count { |url, _| url == "#{api}/actions/jobs/2/logs" }).to(eq(6))
  end

  it("still reports every result when GitHub won't list the run's jobs") do
    answers["GET #{api}/actions/runs/48682207074/attempts/1/jobs?per_page=100"] = [answer(500)]

    expect(Report.run(env)).to(be(true))

    expect(posted.slice('stages', 'jobs', 'failures', 'summaries')).to(eq('stages' => {}, 'jobs' => {}, 'failures' => {}, 'summaries' => {}))
    expect(posted.slice('scan_result', 'test_result', 'deploy_result', 'canary_result')).to(eq('scan_result' => 'success', 'test_result' => 'success', 'deploy_result' => 'success', 'canary_result' => 'pass'))
    expect(sent.count { |url, _| url.include?('/attempts/1/jobs') }).to(eq(4))
  end

  it('keeps a push time that is already a timestamp') do
    Report.run(env.merge('PUSHED_AT' => '2026-12-11T00:30:41Z'))

    expect(posted['pushed_at']).to(eq('2026-12-11T00:30:41Z'))
  end

  it("tries DataCat again when it's briefly unavailable") do
    answers["POST #{datacat}"] = [answer(503), answer(201)]

    expect(Report.run(env)).to(be(true))
    expect(Report).to(have_received(:sleep).with(5).once)
  end

  it("fails the step and shows DataCat's answer when it turns the report down") do
    answers["POST #{datacat}"] = [answer(403, 'Forbidden')]

    expect(Report.run(env)).to(be(false))
    expect(sent.count { |_, request| request.method == 'POST' }).to(eq(1))
    expect(Report).to(have_received(:puts).with('DataCat answered 403'))
    expect(Report).to(have_received(:warn).with('Forbidden'))
  end

  it("fails the step when DataCat can't be reached") do
    allow(Report).to(receive(:deliver).and_raise(Errno::ECONNREFUSED))

    expect(Report.run(env)).to(be(false))
    expect(Report).to(have_received(:deliver).exactly(4).times)
    expect(Report).to(have_received(:warn).with("DataCat didn't answer"))
  end
end
