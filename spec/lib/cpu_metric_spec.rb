require 'rails_helper'

RSpec.describe(CpuMetric) do
  let(:cpu) { [0] }
  let(:clock) { [0] }
  let(:out) { StringIO.new }
  let(:metric) { CpuMetric.new(vcpus: 0.25, read_cpu: -> { cpu.first }, clock: -> { clock.first }, out: out) }
  let(:now) { Time.utc(2026, 11, 29, 22, 30, 0) }

  def emitted
    JSON.parse(out.string.lines.last)
  end

  describe("#emit") do
    it("reports cpu used as a percent of the task's vcpus over the interval") do
      metric
      cpu[0] += 2_500_000_000
      clock[0] += 10_000_000_000
      metric.emit(now)

      expect(emitted['CpuPercent']).to(eq(100.0))
    end

    it("measures each interval from the end of the last one") do
      metric
      cpu[0] += 2_500_000_000
      clock[0] += 10_000_000_000
      metric.emit(now)

      cpu[0] += 500_000_000
      clock[0] += 10_000_000_000
      metric.emit(now)

      expect(emitted['CpuPercent']).to(eq(20.0))
    end

    it("writes one line in cloudwatch's embedded metric format at one-second resolution") do
      metric
      cpu[0] += 1_000_000_000
      clock[0] += 10_000_000_000
      metric.emit(now)

      expect(out.string.lines.size).to(eq(1))
      expect(emitted['ServiceName']).to(eq('steakneggs'))
      expect(emitted['_aws']['Timestamp']).to(eq(now.to_i * 1000))
      expect(emitted['_aws']['CloudWatchMetrics']).to(eq([{
        'Namespace' => 'Steakneggs',
        'Dimensions' => [['ServiceName']],
        'Metrics' => [{ 'Name' => 'CpuPercent', 'Unit' => 'Percent', 'StorageResolution' => 1 }]
      }]))
    end
  end

  describe(".task_vcpus") do
    it("is nil outside ecs, so nothing starts locally") do
      allow(ENV).to(receive(:[]).and_call_original)
      allow(ENV).to(receive(:[]).with('ECS_CONTAINER_METADATA_URI_V4').and_return(nil))

      expect(CpuMetric.task_vcpus).to(be_nil)
    end
  end
end
