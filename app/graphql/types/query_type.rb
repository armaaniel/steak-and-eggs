module Types
  class QueryType < Types::BaseObject
    INGESTER_MAX_WINDOW = 30.days

    field(:trace_summary, [Types::TraceSummaryType]) do
      argument(:range, String, required: false)
      description('fetch trace data by routes, over the range when one is given')
    end

    field(:service_timeseries, [Types::ServiceBucketType], null: false) do
      argument(:range, String, required: false, default_value: '24h')
      argument(:endpoint, String, required: false)
      argument(:include_partial, Boolean, required: false, default_value: false)
      argument(:status, Integer, required: false)
      argument(:cache, Types::TraceCacheFilterType, required: false)
      description('requests, errors and latency percentiles per bucket, without DataCat or load test traffic, for one route when an endpoint is given, with the bucket still in progress appended when asked for')
    end

    field(:trace_scatter, [Types::TraceScatterPointType], null: false) do
      argument(:endpoint, String)
      argument(:range, String, required: false)
      argument(:status, Integer, required: false)
      argument(:cache, Types::TraceCacheFilterType, required: false)
      description("one point per occupied cell of a #{Trace::SCATTER_COLUMNS} column, #{Trace::SCATTER_ROWS_PER_DECADE} rows per decade latency grid up to now, errors never sharing a point with successes")
    end

    field(:trace, Types::TraceType) do
      argument(:id, ID)
      description('one trace by id')
    end

    field(:trace_list, [Types::TraceType]) do
      argument(:endpoint, String, required: false)
      argument(:range, String, required: false)
      argument(:bucket, GraphQL::Types::ISO8601DateTime, required: false)
      argument(:bucket_end, GraphQL::Types::ISO8601DateTime, required: false)
      argument(:status, Integer, required: false)
      argument(:cache, Types::TraceCacheFilterType, required: false)
      argument(:sort, Types::TraceSortType, required: false)
      argument(:direction, Types::SortDirectionType, required: false)
      argument(:limit, Integer, required: false)
      description("up to limit (default and max #{Trace::LIST_LIMIT}) user and canary traces in the given order (newest first by default), for one route or every route but POST /graphql, inside the bucket when one is given, otherwise over the range")
    end

    field(:connections, [Types::ConnectionsType], null:false) do
      description('fetch active connections')
    end

    field(:trace_stats, Types::TraceStatsType) do
      argument(:endpoint, String)
      argument(:range, String, required: false)
      argument(:status, Integer, required: false)
      argument(:cache, Types::TraceCacheFilterType, required: false)
      description('fetch trace statistics')
    end
    
    field(:synthetic_buckets, [Types::SyntheticBucketType]) do
      argument(:range, String, required: false, default_value: '1h')
      description('probe runs per time bucket')
    end
    
    field(:dependency_health, [Types::DependencyHealthType], null: false) do
      argument(:range, String, required: false, default_value: '1h')
      description('cloudwatch health for the alb, ecs services, rds and redis: status and now from the last ten minutes, down only when metrics stop, peaks, totals and points over the range, cached for a minute per range')
    end

    field(:polygon_calls, Types::PolygonCallsType, null: false) do
      argument(:range, String, required: false, default_value: '1h')
      description('polygon rest calls from rails, read from the http spans to api.polygon.io in user and canary traces')
    end

    field(:canary_slo, Types::CanarySloType, null: false) do
      argument(:range, String, required: false, default_value: '1h')
      description('canary availability against the SLO: the SLI over the range, the error budget over 30 days')
    end

    field(:synthetic_runs, [Types::SyntheticRunType]) do
      argument(:bucket, GraphQL::Types::ISO8601DateTime)
      argument(:bucket_end, GraphQL::Types::ISO8601DateTime)
      description('get individual runs by time bucket')
    end
    
    field(:synthetic_run_traces, [Types::TraceType]) do
      argument(:run_id, ID)
      description('every request made by one run, in the order it made them')
    end

    field(:job_buckets, [Types::JobBucketType], null: false) do
      description('each nightly job by utc day over the last 30 days: runs started, completed and failed, and whether one was due')
    end

    field(:job_runs, [Types::JobRunType], null: false) do
      argument(:name, String)
      argument(:bucket, GraphQL::Types::ISO8601DateTime)
      argument(:bucket_end, GraphQL::Types::ISO8601DateTime)
      description('runs of one nightly job in a day bucket')
    end
    
    field(:ingester_spans, [Types::IngesterSpanType], null: false) do
      argument(:from, GraphQL::Types::ISO8601DateTime)
      argument(:to, GraphQL::Types::ISO8601DateTime)
      description('ingester state timeline')
    end

    field(:ingester_boots, [Types::IngesterBootType], null: false) do
      argument(:from, GraphQL::Types::ISO8601DateTime)
      argument(:to, GraphQL::Types::ISO8601DateTime)
      description('one row per process lifetime')
    end

    field(:ingester_connections, [Types::IngesterConnectionType], null: false, connection: false) do
      argument(:from, GraphQL::Types::ISO8601DateTime)
      argument(:to, GraphQL::Types::ISO8601DateTime)
      description('one row per websocket connection')
    end

    field(:ingester_rate, [Types::IngesterRatePointType], null: false) do
      argument(:from, GraphQL::Types::ISO8601DateTime)
      argument(:to, GraphQL::Types::ISO8601DateTime)
      description('events and frames per second between consecutive samples')
    end

    field(:ingester_uptime, Types::IngesterUptimeType, null: false) do
      argument(:from, GraphQL::Types::ISO8601DateTime)
      argument(:to, GraphQL::Types::ISO8601DateTime)
      description('streaming / idle / down totals for the window')
    end

    field :ingester_lag, [Types::IngesterLagPointType], null: false do
      argument :from, GraphQL::Types::ISO8601DateTime
      argument :to, GraphQL::Types::ISO8601DateTime
    end

    field(:ingester_resources, [Types::ResourcePointType], null: false) do
      argument(:from, GraphQL::Types::ISO8601DateTime)
      argument(:to, GraphQL::Types::ISO8601DateTime)
      description('the ingester task cpu and memory from cloudwatch, highest per bucket, with buckets sized to the window')
    end
    
    field :ingester_transitions, [Types::IngesterTransitionType], null: false do
      argument :from, GraphQL::Types::ISO8601DateTime
      argument :to, GraphQL::Types::ISO8601DateTime
      description('boot, spawn and teardown events, with their detail payload')
    end

    field(:load_runs, [Types::LoadRunType], null: false) do
      description('load generator runs, newest first, one row per run and route')
    end

    field(:load_compare, [Types::LoadCompareRowType], null: false) do
      argument(:run_id, ID)
      argument(:route, String)
      argument(:step, Integer, required: false, default_value: 15)
      description('what the generator sent against what the app traced, per bucket')
    end
    
    field(:cable_runs, [Types::CableRunType], null: false) do
      description('websocket load runs, newest first')
    end

    field(:cable_compare, [Types::CableCompareRowType], null: false) do
      argument(:run_id, ID)
      argument(:step, Integer, required: false, default_value: 5)
      description('published against received frames, per bucket')
    end

    field(:run_metrics, [Types::RunMetricType], null: false) do
      argument(:run_id, ID)
      argument(:kind, String)
      argument(:metric, String, required: false, default_value: 'cpu')
      argument(:step, Integer, required: false)
      description('infrastructure metric over the window of one run, per second metrics averaged into step second buckets when a step is given')
    end

    field(:autoscale_runs, [Types::AutoscaleRunType], null: false) do
      description('autoscaling load runs, oldest first, with how fast each one scaled')
    end

    field(:autoscale_run, Types::AutoscaleRunType) do
      argument(:run_id, ID)
      description('one autoscaling run with its minutes, scaling events and 10s cpu')
    end

    field(:concurrency_runs, [Types::ConcurrencyRunType], null: false) do
      description('concurrency runs, oldest first: simultaneous orders against one account and what it held after')
    end

    field(:deploys, [Types::DeployType], null: false) do
      description('pushes to main, newest first, up to 1,000: what CI decided, when the rollout finished, the canary right after it, and when the new task booted')
    end

    field(:deploy_summary, Types::DeploySummaryType, null: false) do
      description('how many pushes were recorded since the first, and how many of them CI held back')
    end
    
    def connections
      ActionCable.server.connections.map do |connection|
        {
          started_at: connection.instance_variable_get(:@started_at),
          connection_state: connection.instance_variable_get(:@websocket)&.alive?,
          subscriptions: connection.subscriptions.identifiers.filter_map do |identifier|
            parsed = JSON.parse(identifier, symbolize_names: true)
            next unless parsed[:channel] && parsed[:symbol]
            parsed
          rescue JSON::ParserError
            nil
          end
        }
      end
    end

    def trace_list(endpoint: nil, range: nil, bucket: nil, bucket_end: nil, status: nil, cache: nil, sort: nil, direction: nil, limit: nil)
      Trace.list(endpoint: endpoint, range: range, bucket: bucket, bucket_end: bucket_end, status: status, cache: cache, sort: sort, direction: direction, limit: limit)
    end

    def trace_stats(endpoint:, range: nil, status: nil, cache: nil)
      Trace.stats(endpoint: endpoint, range: range, status: status, cache: cache)
    end

    def trace_summary(range: nil)
      Trace.summary(range: range)
    end

    def service_timeseries(range: '24h', endpoint: nil, include_partial: false, status: nil, cache: nil)
      Trace.service_timeseries(range: range, endpoint: endpoint, include_partial: include_partial, status: status, cache: cache)
    end

    def trace_scatter(endpoint:, range: nil, status: nil, cache: nil)
      Trace.scatter(endpoint: endpoint, range: range, status: status, cache: cache)
    end

    def trace(id:)
      Trace.find_by(id: id)
    end

    def synthetic_buckets(range: '1h')
      Trace.synthetic_buckets(range: range)
    end

    def dependency_health(range: '1h')
      DependencyHealthService.current(range: range)
    end

    def polygon_calls(range: '1h')
      Trace.polygon_calls(range: range)
    end

    def canary_slo(range: '1h')
      Trace.canary_slo(range: range)
    end

    def synthetic_runs(bucket:, bucket_end:)
      Trace.synthetic_runs(bucket: bucket, bucket_end: bucket_end)
    end

    def synthetic_run_traces(run_id:)
      Trace.synthetic_run_traces(run_id: run_id)
    end

    def job_buckets
      JobRun.buckets
    end

    def job_runs(name:, bucket:, bucket_end:)
      JobRun.runs(name: name, bucket: bucket, bucket_end: bucket_end)
    end

    def ingester_spans(from:, to:)
      from, to = ingester_window(from, to)
      IngesterSample.spans(from: from, to: to)
    end

    def ingester_boots(from:, to:)
      from, to = ingester_window(from, to)
      IngesterSample.boots(from: from, to: to)
    end

    def ingester_connections(from:, to:)
      from, to = ingester_window(from, to)
      IngesterSample.connections(from: from, to: to)
    end

    def ingester_rate(from:, to:)
      from, to = ingester_window(from, to)
      IngesterSample.rate(from: from, to: to)
    end

    def ingester_uptime(from:, to:)
      from, to = ingester_window(from, to)
      IngesterSample.uptime(from: from, to: to)
    end

    def ingester_lag(from:, to:)
      from, to = ingester_window(from, to)
      IngesterSample.lag(from: from, to: to)
    end

    def ingester_resources(from:, to:)
      from, to = ingester_window(from, to)
      DependencyHealthService.resources(dependency: 'ingester', from: from, to: to)
    end

    def ingester_transitions(from:, to:)
      from, to = ingester_window(from, to)
      IngesterSample.transitions(from: from, to: to)
    end

    def load_runs
      LoadSample.runs
    end

    def load_compare(run_id:, route:, step:)
      LoadSample.compare(run_id: run_id, route: route, step: step.clamp(1, 300))
    end
    
    def cable_runs
      CableSample.runs
    end

    def cable_compare(run_id:, step:)
      CableSample.compare(run_id: run_id, step: step.clamp(5, 300))
    end

    def run_metrics(run_id:, kind:, metric:, step: nil)
      MetricService.for_run(run_id: run_id, kind: kind, metric: metric, step: step&.clamp(1, 300))
    end

    def autoscale_runs
      AutoscaleRun.ordered
    end

    def autoscale_run(run_id:)
      AutoscaleRun.find_by(run_id: run_id)
    end

    def concurrency_runs
      ConcurrencyRun.ordered
    end

    def deploys
      Deploy.recent
    end

    def deploy_summary
      Deploy.summary
    end

    private
    
    def ingester_window(from, to)
      raise(GraphQL::ExecutionError, 'from must be earlier than to') if from >= to

      [[from, to - INGESTER_MAX_WINDOW].max, to]
    end
  end
end