class UsersController < ApplicationController
  before_action(:verify_token, except: [:login, :signup, :demo])
  before_action(:read_idempotency_key, only: [:deposit, :withdraw])

  def login
    user = UserService.authenticate(username: params[:username], password: params[:password])

    if user
      token = JWT.encode({user_id: user.id}, Rails.application.secret_key_base, 'HS256')
      @current_user = user #for traces
      render(json: {token: token, username: user.username })
    else
      render(json: {error: 'Your email or password was incorrect. Please try again' }, status: 401)
    end

  rescue => e
    report_error(e)
    render(json: {error: 'Something went wrong, please try again' }, status: 503)
  end

  def signup
    user = UserService.signup(username:params[:username], password:params[:password])
    
    @current_user = user #for traces

    token = JWT.encode({user_id: user.id}, Rails.application.secret_key_base, 'HS256')
    render(json: {token: token, username: user.username})

  rescue ActiveRecord::RecordInvalid => e
    record_error(e)
    render(json: {error: "Username has been taken, please choose another"}, status: 422)
  rescue => e
    report_error(e)
    render(json: {error: "Something went wrong, please try again"}, status: 503)
  end

  def deposit
    amount = BigDecimal(params[:amount].to_s, exception: false)
    return render(json: {error: "Invalid amount"}, status: 422) unless amount&.finite? && amount > 0
    return render(json: {error: "Amount can have at most 2 decimal places"}, status: 422) if amount.round(2) != amount

    UserService.deposit(amount:amount, user_id:@current_user.id, idempotency_key:@idempotency_key)
    head(:ok)

  rescue Transaction::IdempotencyKeyReusedError => e
    record_error(e)
    render(json: {error: "This idempotency key was already used for a different request"}, status: 422)
  rescue => e
    report_error(e)
    render(json: {error: 'Deposit failed, please try again'}, status: 422)
  end
  
  def withdraw
    amount = BigDecimal(params[:amount].to_s, exception: false)
    return render(json: {error: "Invalid amount"}, status: 422) unless amount&.finite? && amount > 0
    return render(json: {error: "Amount can have at most 2 decimal places"}, status: 422) if amount.round(2) != amount

    UserService.withdraw(amount:amount, user_id:@current_user.id, idempotency_key:@idempotency_key)
    head(:ok)

  rescue Transaction::IdempotencyKeyReusedError => e
    record_error(e)
    render(json: {error: "This idempotency key was already used for a different request"}, status: 422)
  rescue => e
    report_error(e)
    render(json: {error: 'Withdraw failed, please retry'}, status: 422)
  end
  
  def change_password
    return render(json: {error: "new password is required"}, status: 422) if params[:new_password].nil?

    UserService.change_password(user_id: @current_user.id, new_password: params[:new_password])
    head(:ok)

  rescue => e
    report_error(e)
    render(json: {error: 'Something went wrong, please try again'}, status: 503)
  end

  def delete_account
    UserService.delete_account(user_id: @current_user.id)
    head(:ok)

  rescue => e
    report_error(e)
    render(json: {error: 'Something went wrong, please try again'}, status: 503)
  end
  
  def demo
    
    username = "demo_#{SecureRandom.hex(4)}"
    password = SecureRandom.hex(10)
    
    user = UserService.signup(username:username, password: password)
    @current_user = user #for traces
    
    UserService.deposit(amount:100_000, user_id:user.id)
    
    token = JWT.encode({user_id: user.id}, Rails.application.secret_key_base, 'HS256')
    render(json: {token: token, username: user.username})
    
  rescue => e
    report_error(e)
    render(json: {error: "Something went wrong, please try again"}, status: 503)
  end  
end
