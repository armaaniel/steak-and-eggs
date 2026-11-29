require 'json'
require 'net/http'

class CpuMetric
  INTERVAL = 10
  NAMESPACE = 'Steakneggs'
  SERVICE = 'steakneggs'
  CGROUP_V2_STAT = '/sys/fs/cgroup/cpu.stat'
  CGROUP_V1_USAGE = '/sys/fs/cgroup/cpu/cpuacct.usage'

  def self.start
    Thread.new do
      vcpus = task_vcpus
      new(vcpus: vcpus).run if vcpus && cpu_nanoseconds
    end
  end

  def self.task_vcpus
    metadata = ENV['ECS_CONTAINER_METADATA_URI_V4']
    return nil unless metadata

    JSON.parse(Net::HTTP.get(URI("#{metadata}/task"))).dig('Limits', 'CPU')
  rescue => e
    Sentry.capture_exception(e)
    nil
  end

  def self.cpu_nanoseconds
    if File.exist?(CGROUP_V2_STAT)
      usage = File.foreach(CGROUP_V2_STAT).find { |line| line.start_with?('usage_usec ') }
      Integer(usage.split.last) * 1000
    elsif File.exist?(CGROUP_V1_USAGE)
      Integer(File.read(CGROUP_V1_USAGE))
    end
  end

  def self.monotonic_nanoseconds
    Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
  end

  def initialize(vcpus:, read_cpu: -> { CpuMetric.cpu_nanoseconds }, clock: -> { CpuMetric.monotonic_nanoseconds }, out: $stdout)
    @vcpus = vcpus.to_f
    @read_cpu = read_cpu
    @clock = clock
    @out = out
    @previous_cpu = read_cpu.call
    @previous_at = clock.call
  end

  def run
    @out.write("cpu metric every #{INTERVAL}s of #{@vcpus} vcpu\n")

    loop do
      sleep(INTERVAL)
      emit(Time.now)
    rescue => e
      Sentry.capture_exception(e)
    end
  end

  def emit(now)
    cpu = @read_cpu.call
    at = @clock.call
    percent = (cpu - @previous_cpu).to_f / ((at - @previous_at) * @vcpus) * 100
    @previous_cpu = cpu
    @previous_at = at

    @out.write("#{JSON.generate(metric(percent, now))}\n")
  end

  private

  def metric(percent, now)
    {
      '_aws' => {
        'Timestamp' => (now.to_f * 1000).to_i,
        'CloudWatchMetrics' => [{
          'Namespace' => NAMESPACE,
          'Dimensions' => [['ServiceName']],
          'Metrics' => [{ 'Name' => 'CpuPercent', 'Unit' => 'Percent', 'StorageResolution' => 1 }]
        }]
      },
      'ServiceName' => SERVICE,
      'CpuPercent' => percent.round(1)
    }
  end
end
