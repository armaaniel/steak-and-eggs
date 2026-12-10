require 'rails_helper'

RSpec.describe('Deploys', type: :request) do
  let(:sha) { '97113a8c2f4e5b6a7d8e9f0a1b2c3d4e5f6a7b8c' }
  let(:headers) { { 'Synthetic-Key' => 'test-key', 'CONTENT_TYPE' => 'application/json' } }
  let(:payload) do
    { sha: sha, run_id: 19_976_014_235, message: "test if marketservice.buy allows you to spend all of your money\n\nbalance 1000, buy 10 at 100",
      committed_at: '2026-12-07T12:18:40-06:00', pushed_at: '2026-12-07T18:19:02Z',
      scan_result: 'success', test_result: 'success', deploy_result: 'success',
      deploy_started_at: '2026-12-07T18:21:30Z', live_at: '2026-12-07T18:23:10Z',
      canary_run_id: 'b2f6c1d4-3e5a-4f7b-9c8d-0e1f2a3b4c5d', canary_result: 'pass' }
  end

  let(:stages) do
    { 'scan' => { 'started_at' => '2026-12-09T02:56:56Z', 'finished_at' => '2026-12-09T02:57:09Z' },
      'test' => { 'started_at' => '2026-12-09T02:56:57Z', 'finished_at' => '2026-12-09T02:57:38Z' },
      'build' => { 'started_at' => '2026-12-09T02:57:54Z', 'finished_at' => '2026-12-09T02:59:13Z' },
      'canary' => { 'started_at' => '2026-12-09T03:02:04Z', 'finished_at' => '2026-12-09T03:02:08Z' } }
  end

  before do
    allow(ENV).to(receive(:[]).and_call_original)
    allow(ENV).to(receive(:[]).with('SYNTHETIC_KEY').and_return('test-key'))
  end

  def post_deploy(body = payload, request_headers = headers)
    post('/deploys', params: body.to_json, headers: request_headers)
  end

  it('records a push and everything CI learned about it') do
    post_deploy

    expect(response).to(have_http_status(201))
    deploy = Deploy.find_by(sha: sha)
    expect(deploy).to(have_attributes(run_id: 19_976_014_235, scan_result: 'success', test_result: 'success', deploy_result: 'success',
                                      committed_at: Time.utc(2026, 12, 7, 18, 18, 40), pushed_at: Time.utc(2026, 12, 7, 18, 19, 2),
                                      deploy_started_at: Time.utc(2026, 12, 7, 18, 21, 30), live_at: Time.utc(2026, 12, 7, 18, 23, 10),
                                      canary_run_id: 'b2f6c1d4-3e5a-4f7b-9c8d-0e1f2a3b4c5d', canary_result: 'pass'))
    expect(deploy.status).to(eq('verified'))
  end

  it('keeps only the subject line of the commit message') do
    post_deploy

    expect(Deploy.find_by(sha: sha).message).to(eq('test if marketservice.buy allows you to spend all of your money'))
  end

  it('records a push CI held back, leaving the steps that never ran empty') do
    post_deploy(payload.merge(test_result: 'failure', deploy_result: 'skipped', deploy_started_at: '', live_at: '', canary_run_id: '', canary_result: ''))

    expect(response).to(have_http_status(201))
    deploy = Deploy.find_by(sha: sha)
    expect(deploy).to(have_attributes(deploy_started_at: nil, live_at: nil, canary_run_id: nil, canary_result: nil))
    expect(deploy.status).to(eq('held'))
  end

  it('updates the same push when its run is re-run, instead of adding a row') do
    post_deploy(payload.merge(test_result: 'failure', deploy_result: 'skipped', deploy_started_at: '', live_at: '', canary_result: ''))
    post_deploy

    expect(Deploy.where(sha: sha).count).to(eq(1))
    expect(Deploy.find_by(sha: sha).status).to(eq('verified'))
  end

  it('keeps the boot time when the new task booted before CI reported') do
    Deploy.booted(sha, at: Time.utc(2026, 12, 7, 18, 22, 5))

    post_deploy

    expect(Deploy.count).to(eq(1))
    expect(Deploy.find_by(sha: sha)).to(have_attributes(booted_at: Time.utc(2026, 12, 7, 18, 22, 5), test_result: 'success'))
  end

  it('stores when each stage started and finished, so the pipeline can time every box') do
    post_deploy(payload.merge(stages: stages))

    deploy = Deploy.find_by(sha: sha)
    expect(Deploy::STAGES.to_h { |name| [name, deploy.stage_seconds(name)] }).to(eq('scan' => 13.0, 'test' => 41.0, 'build' => 79.0, 'canary' => 4.0))
  end

  it('keeps the stage times when the backfill posts the same push without them') do
    post_deploy(payload.merge(stages: stages))
    post_deploy

    expect(Deploy.find_by(sha: sha).stage_seconds('test')).to(eq(41.0))
  end

  it('rejects stage times it cannot trust') do
    [{ 'deploy' => stages['test'] }, { 'test' => 'fast' }, { 'test' => { 'started_at' => 'soon', 'finished_at' => '2026-12-09T02:57:38Z' } },
     { 'test' => { 'started_at' => '2026-12-09T02:57:38Z', 'finished_at' => '2026-12-09T02:56:57Z' } }].each do |change|
      post_deploy(payload.merge(stages: stages.merge(change)))

      expect(response).to(have_http_status(400), "expected 400 for #{change}")
    end

    post_deploy(payload.merge(stages: 'fast'))
    expect(response).to(have_http_status(400))
    expect(Deploy.count).to(eq(0))
  end

  let(:failures) do
    { 'test' => "Failures:\n\n  1) MarketService .buy averages the price of a position it adds to\n" \
                "     Failure/Error: expect(position.average_price).to(eq(95.0))\n\n573 examples, 1 failure" }
  end

  it('stores why each failed job failed, so the page can show it') do
    post_deploy(payload.merge(test_result: 'failure', deploy_result: 'skipped', failures: failures))

    expect(response).to(have_http_status(201))
    expect(Deploy.find_by(sha: sha).failures).to(eq(failures))
  end

  it('clears the failures when a re-run of the same push passes') do
    post_deploy(payload.merge(test_result: 'failure', deploy_result: 'skipped', failures: failures))
    post_deploy(payload.merge(failures: {}))

    expect(Deploy.find_by(sha: sha).failures).to(eq({}))
  end

  it('keeps the failures when the backfill posts the same push without them') do
    post_deploy(payload.merge(test_result: 'failure', deploy_result: 'skipped', failures: failures))
    post_deploy(payload.merge(test_result: 'failure', deploy_result: 'skipped'))

    expect(Deploy.find_by(sha: sha).failures).to(eq(failures))
  end

  it('rejects failures it cannot trust') do
    [{ 'build' => 'boom' }, { 'test' => ['boom'] }, { 'test' => nil }, { 'test' => 'x' * (Deploy::FAILURE_LIMIT + 1) }, 'boom'].each do |given|
      post_deploy(payload.merge(failures: given))

      expect(response).to(have_http_status(400), "expected 400 for #{given.to_s[0, 40]}")
    end
    expect(Deploy.count).to(eq(0))
  end

  it('refuses a request without the synthetic key') do
    post_deploy(payload, { 'CONTENT_TYPE' => 'application/json' })

    expect(response).to(have_http_status(403))
    expect(Deploy.count).to(eq(0))
  end

  it('rejects a payload it cannot trust') do
    [{ sha: 'abc1234' }, { sha: sha.upcase }, { run_id: 'nope' }, { run_id: nil }, { test_result: 'passed' }, { deploy_result: nil },
     { pushed_at: '' }, { live_at: 'yesterday' }, { canary_result: 'ok' }, { canary_run_id: 'nope' }].each do |change|
      post_deploy(payload.merge(change))

      expect(response).to(have_http_status(400), "expected 400 for #{change}")
    end
    expect(Deploy.count).to(eq(0))
  end

  it('rejects a body that is not JSON') do
    post('/deploys', params: 'not json', headers: headers)

    expect(response).to(have_http_status(400))
  end
end
