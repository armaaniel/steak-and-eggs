require 'rails_helper'

RSpec.describe('GitHub webhooks', type: :request) do
  let(:sha) { '97113a8c2f4e5b6a7d8e9f0a1b2c3d4e5f6a7b8c' }
  let(:run_id) { 20_051_342_118 }
  let(:secret) { 'test-secret' }

  let(:deploy_steps) do
    [{ name: 'Set up job', number: 1, status: 'completed', conclusion: 'success', started_at: '2026-12-10T22:41:02Z', completed_at: '2026-12-10T22:41:04Z' },
     { name: 'Build and push', number: 6, status: 'completed', conclusion: 'success', started_at: '2026-12-10T22:41:10Z', completed_at: '2026-12-10T22:42:22Z' },
     { name: 'Ask ECS to deploy', number: 7, status: 'completed', conclusion: 'success', started_at: '2026-12-10T22:42:22Z', completed_at: '2026-12-10T22:42:24Z' },
     { name: 'Wait until the new version has replaced the old one', number: 8, status: 'completed', conclusion: 'success',
       started_at: '2026-12-10T22:42:24Z', completed_at: '2026-12-10T22:45:27Z' },
     { name: 'Run the canary against the new version', number: 9, status: 'completed', conclusion: 'success',
       started_at: '2026-12-10T22:45:27Z', completed_at: '2026-12-10T22:45:33Z' }]
  end

  before do
    allow(ENV).to(receive(:[]).and_call_original)
    allow(ENV).to(receive(:[]).with('GITHUB_WEBHOOK_SECRET').and_return(secret))
  end

  def deliver(event, payload, signed_with: secret)
    body = payload.is_a?(String) ? payload : payload.to_json
    headers = { 'CONTENT_TYPE' => 'application/json', 'X-GitHub-Event' => event,
                'X-Hub-Signature-256' => "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', signed_with, body)}" }
    post('/github/webhook', params: body, headers: headers)
  end

  def workflow_run(**overrides)
    { action: 'requested',
      workflow_run: { id: run_id, name: 'CI/CD', path: '.github/workflows/cicd.yml', head_branch: 'main', head_sha: sha, event: 'push',
                      status: 'queued', conclusion: nil, created_at: '2026-12-10T22:40:05Z', run_attempt: 1,
                      head_commit: { id: sha, message: "record each canary run's live price round trip\n\nPOST /canary/price writes a row",
                                     timestamp: '2026-12-10T15:39:58-07:00' } }.merge(overrides) }
  end

  def workflow_job(name, status, conclusion: nil, steps: [], **overrides)
    { action: status,
      workflow_job: { id: 58_712_004_311, run_id: run_id, run_attempt: 1, workflow_name: 'CI/CD', head_branch: 'main', head_sha: sha, name: name,
                      status: status, conclusion: conclusion, created_at: '2026-12-10T22:40:07Z', started_at: '2026-12-10T22:40:12Z',
                      completed_at: (status == 'completed' ? '2026-12-10T22:40:51Z' : nil), steps: steps }.merge(overrides) }
  end

  def deploy
    Deploy.find_by(sha: sha)
  end

  describe('a run starting') do
    it("records the push as soon as GitHub starts its run, with the commit's subject line, and tells the Deploys page") do
      expect { deliver('workflow_run', workflow_run) }.to(have_broadcasted_to('deploys').with('sha' => sha))

      expect(response).to(have_http_status(204))
      expect(deploy).to(have_attributes(run_id: run_id, message: "record each canary run's live price round trip",
                                        committed_at: Time.utc(2026, 12, 10, 22, 39, 58), pushed_at: Time.utc(2026, 12, 10, 22, 40, 5)))
      expect(deploy.status).to(eq('checking'))
    end

    it("leaves the push alone when the final report got there first, since the report's push time is exact") do
      Deploy.report(sha, run_id: run_id, message: 'from the report', pushed_at: Time.utc(2026, 12, 10, 22, 40, 1))

      deliver('workflow_run', workflow_run)

      expect(deploy).to(have_attributes(message: 'from the report', pushed_at: Time.utc(2026, 12, 10, 22, 40, 1)))
    end

    it('ignores runs of other workflows, of other branches, and runs not started by a push') do
      deliver('workflow_run', workflow_run(path: '.github/workflows/backfill.yml'))
      deliver('workflow_run', workflow_run(head_branch: 'canary-receipt'))
      deliver('workflow_run', workflow_run(event: 'workflow_dispatch'))

      expect(response).to(have_http_status(204))
      expect(Deploy.count).to(eq(0))
    end
  end

  describe('a job moving') do
    it('follows a check from queued to running to done, and holds the push back the moment it fails') do
      deliver('workflow_run', workflow_run)

      deliver('workflow_job', workflow_job('scan_ruby', 'queued'))
      expect(deploy.jobs['scan']).to(include('status' => 'queued', 'queued_at' => '2026-12-10T22:40:07Z', 'started_at' => nil))

      deliver('workflow_job', workflow_job('scan_ruby', 'in_progress'))
      expect(deploy.jobs['scan']).to(include('status' => 'in_progress', 'started_at' => '2026-12-10T22:40:12Z'))
      expect(deploy.status).to(eq('checking'))

      expect { deliver('workflow_job', workflow_job('scan_ruby', 'completed', conclusion: 'failure')) }.to(have_broadcasted_to('deploys').with('sha' => sha))
      expect(deploy).to(have_attributes(scan_result: 'failure', status: 'held'))
      expect(deploy.stages['scan']).to(eq('started_at' => '2026-12-10T22:40:12Z', 'finished_at' => '2026-12-10T22:40:51Z'))
    end

    it("takes the rollout, the canary's verdict and the build and canary times from the deploy job's steps when it finishes") do
      Deploy.report(sha, run_id: run_id, pushed_at: Time.utc(2026, 12, 10, 22, 40, 5), scan_result: 'success', test_result: 'success')

      deliver('workflow_job', workflow_job('deploy', 'completed', conclusion: 'success', steps: deploy_steps,
                                                                  created_at: '2026-12-10T22:40:52Z', started_at: '2026-12-10T22:41:01Z', completed_at: '2026-12-10T22:45:35Z'))

      expect(deploy).to(have_attributes(deploy_result: 'success', deploy_started_at: Time.utc(2026, 12, 10, 22, 42, 22),
                                        live_at: Time.utc(2026, 12, 10, 22, 45, 27), canary_result: 'pass', status: 'verified'))
      expect(deploy.stages).to(eq('build' => { 'started_at' => '2026-12-10T22:41:10Z', 'finished_at' => '2026-12-10T22:42:22Z' },
                                  'canary' => { 'started_at' => '2026-12-10T22:45:27Z', 'finished_at' => '2026-12-10T22:45:33Z' }))
      expect(deploy.job_details.first).to(include(stage: 'deploy', status: 'completed', queued_at: Time.utc(2026, 12, 10, 22, 40, 52)))
    end

    it('tells a canary that failed after the rollout from a build that failed before ECS was asked') do
      Deploy.report(sha, run_id: run_id, pushed_at: Time.utc(2026, 12, 10, 22, 40, 5), scan_result: 'success', test_result: 'success')
      failed_canary = deploy_steps.map { |step| step[:number] == 9 ? step.merge(conclusion: 'failure') : step }

      deliver('workflow_job', workflow_job('deploy', 'completed', conclusion: 'failure', steps: failed_canary))
      expect(deploy).to(have_attributes(canary_result: 'fail', status: 'broken'))

      Deploy.delete_all
      Deploy.report(sha, run_id: run_id, pushed_at: Time.utc(2026, 12, 10, 22, 40, 5), scan_result: 'success', test_result: 'success')
      failed_build = deploy_steps.map do |step|
        { 6 => step.merge(conclusion: 'failure'), 7 => step.merge(conclusion: 'skipped'), 8 => step.merge(conclusion: 'skipped'),
          9 => step.merge(conclusion: 'skipped') }.fetch(step[:number], step)
      end

      deliver('workflow_job', workflow_job('deploy', 'completed', conclusion: 'failure', steps: failed_build))
      expect(deploy).to(have_attributes(deploy_started_at: nil, live_at: nil, canary_result: nil, status: 'build_failed'))
    end

    it("only moves a job forward, so a late or repeated delivery can't undo it, and never overwrites the final report's jobs") do
      deliver('workflow_job', workflow_job('test', 'completed', conclusion: 'success'))

      expect { deliver('workflow_job', workflow_job('test', 'in_progress')) }.not_to(have_broadcasted_to('deploys'))
      expect(deploy.jobs['test']['status']).to(eq('completed'))

      Deploy.report(sha, run_id: run_id, pushed_at: Time.utc(2026, 12, 10, 22, 40, 5),
                         jobs: { 'scan' => { 'id' => 1, 'conclusion' => 'success', 'steps' => [] } })
      deliver('workflow_job', workflow_job('scan_ruby', 'in_progress'))

      expect(deploy.jobs['scan']).to(eq('id' => 1, 'conclusion' => 'success', 'steps' => []))
    end

    it('ignores jobs from another run of the same commit, the report job, and jobs of other workflows and branches') do
      deliver('workflow_run', workflow_run)

      deliver('workflow_job', workflow_job('test', 'queued', run_id: run_id + 1))
      deliver('workflow_job', workflow_job('report', 'queued'))
      deliver('workflow_job', workflow_job('test', 'queued', workflow_name: 'Backfill'))
      deliver('workflow_job', workflow_job('test', 'queued', head_branch: 'canary-receipt'))

      expect(response).to(have_http_status(204))
      expect(deploy.jobs).to(eq({}))
    end
  end

  describe('trusting a delivery') do
    it("answers GitHub's ping when the webhook is created") do
      deliver('ping', { zen: 'Design for failure.', hook_id: 512_334_871 })

      expect(response).to(have_http_status(204))
    end

    it('refuses a delivery signed with the wrong secret, one with no signature, and every delivery when no secret is set') do
      deliver('workflow_run', workflow_run, signed_with: 'wrong-secret')
      expect(response).to(have_http_status(401))

      post('/github/webhook', params: workflow_run.to_json, headers: { 'CONTENT_TYPE' => 'application/json', 'X-GitHub-Event' => 'workflow_run' })
      expect(response).to(have_http_status(401))

      allow(ENV).to(receive(:[]).with('GITHUB_WEBHOOK_SECRET').and_return(nil))
      deliver('workflow_run', workflow_run, signed_with: '')
      expect(response).to(have_http_status(401))

      expect(Deploy.count).to(eq(0))
    end

    it("answers 400 to a signed delivery it can't read") do
      deliver('workflow_run', '{not json')
      expect(response).to(have_http_status(400))

      deliver('workflow_run', workflow_run(head_sha: 'main'))
      expect(response).to(have_http_status(400))

      deliver('workflow_job', { action: 'queued' })
      expect(response).to(have_http_status(400))

      expect(Deploy.count).to(eq(0))
    end
  end
end
