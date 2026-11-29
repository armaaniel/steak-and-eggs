module Types
  class AutoscaleMinuteType < Types::BaseObject
    field(:at, GraphQL::Types::ISO8601DateTime, null: false)
    field(:offered, Float, description: 'requests per second the generator asked for, mid-minute')
    field(:served, Float, description: 'requests per second the load balancer answered')
    field(:per_task, Float)
    field(:healthy, Integer, description: 'fewest healthy tasks in the minute')
    field(:healthy_max, Integer, description: 'most healthy tasks in the minute')
    field(:unhealthy, Integer)
    field(:p50_ms, Float)
    field(:p99_ms, Float)
    field(:elb_5xx, Integer, description: 'errors the load balancer returned itself')
    field(:target_5xx, Integer)
    field(:cpu_max, Float, description: 'ecs cpu, hottest task')
    field(:app_cpu_max, Float, description: 'cpu the app reports itself every 10s, hottest task')
    field(:db_cpu, Float)
  end
end
