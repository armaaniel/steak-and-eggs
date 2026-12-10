Rails.application.routes.draw do
  post "/graphql", to: "graphql#execute"
  post('login', to: 'users#login')
  post('signup', to: 'users#signup')
  post('deposit', to: 'users#deposit')
  post('withdraw', to: 'users#withdraw')
  post('change_password', to: 'users#change_password')
  delete('delete_account', to: 'users#delete_account')
  post('demo', to: 'users#demo')

  get('search', to: 'home#search')
  get('portfoliochart', to: 'home#get_portfolio_chart_data')
  get('portfoliodata', to: 'home#get_portfolio_data')
  get('activitydata', to: 'home#get_activity_data')

  constraints(symbol: /[^\/]+/) do
    get('stocks/:symbol/tickerdata', to: 'stocks#get_ticker_data')
    get('stocks/:symbol/chartdata', to: 'stocks#get_chart_data')
    get('stocks/:symbol/livedata', to: 'stocks#get_live_data')
    get('stocks/:symbol/userdata', to: 'stocks#get_user_data')
    get('stocks/:symbol/companydata', to: 'stocks#get_company_data')
    get('stocks/:symbol/marketdata', to: 'stocks#get_market_data')
    get('stocks/:symbol/stockprice', to: 'stocks#get_stock_price')
    post('stocks/:symbol/buy', to: 'stocks#buy')
    post('stocks/:symbol/sell', to: 'stocks#sell')
  end

  post('load_samples', to: 'samples#load_samples')
  post('cable_samples', to: 'samples#cable_samples')
  post('run_metrics', to: 'samples#run_metrics')
  post('autoscale_runs', to: 'autoscale_runs#create')
  post('concurrency_runs', to: 'concurrency_runs#create')
  post('deploys', to: 'deploys#create')
  post('canary/price', to: 'canary#price')
  post('canary/price/received', to: 'canary#received')
  post('github/webhook', to: 'github_webhooks#create')

  get('/', to: 'system#health')
  mount ActionCable.server => '/cable'
  match '*path', to: 'system#not_found', via: :all
end
