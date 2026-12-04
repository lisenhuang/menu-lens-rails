class AdminController < ApiController
  before_action :authenticate, except: :login
  def login
    verifier=ENV["ADMIN_PIN_VERIFIER"].presence || raise(Problem.new(503,"Admin sign-in is unavailable."))
    rate("admin-login",10,900)
    pin,token=body(4096).values_at("pin","token")
    Providers.verify_person(token,client_ip,"admin_login")
    Store.capacity!("admin-pin-attempts",30,900_000)
    salt,digest=verifier.split(":",2)
    valid=pin.is_a?(String) && pin.match?(/\A\d{6}\z/) && salt&.match?(/\A[a-f0-9]{32}\z/) && digest&.match?(/\A[a-f0-9]{64}\z/)
    valid &&= ActiveSupport::SecurityUtils.secure_compare(OpenSSL::KDF.scrypt(pin,salt:[salt].pack("H*"),N:32768,r:8,p:1,length:32).unpack1("H*"),digest)
    raise Problem.new(401,"Sign-in failed. Check your PIN and try again.") unless valid
    value=SecureRandom.hex(32)
    Store.sql("INSERT INTO admin_sessions VALUES(?,?)",Store.sha(verifier+value),Store.now+14400000)
    response.set_cookie("ml_admin",cookie_options("/api/admin",14400).merge(value:value))
    render json:{ok:true}
  end
  def logout
    Store.sql("DELETE FROM admin_sessions WHERE id=?",@admin_id)
    response.set_cookie("ml_admin",cookie_options("/api/admin",0).merge(value:""))
    render json:{ok:true}
  end
  def settings
    credit = BillingBalance.snapshot
    current=Settings.current
    render json:{settings:current,imageModels:Settings::IMAGES,imageConcurrencyOptions:Settings::IMAGE_CONCURRENCY.to_a,readingModels:Settings::READERS,outputUsdPerMillion:30,
      logArchive:{bytes:Store.first("SELECT COALESCE(SUM(request_bytes+response_bytes),0) AS bytes FROM ai_call_logs").fetch("bytes"),maxBytes:AiCallLog::MAX_BYTES},
      readingModel:current["readingModel"],readingEfforts:Settings::READERS.dig(current["readingModel"],"efforts"),
      estimatedBalanceUsd: credit&.fetch("remaining"), minimumBalanceUsd: BillingBalance::MINIMUM_USD,
      balanceFeedStatus: credit&.fetch("feed_status") || (CreditBalanceFeed.configured? ? "waiting" : "manual"),
      providerBillingBlocked: credit&.fetch("provider_blocked") == 1, balance: credit&.slice("cents","organization","checked")}
  end
  def save = render(json:{settings:Settings.save(body(2048))})
  def history
    before=Integer(params.fetch(:before,"9007199254740991"),exception:false)
    raise Problem.new(400,"Invalid history page.") unless before && before.between?(1,9007199254740991)
    render json:GenerationHistory.list(before)
  end
  def calls
    rows = Store.sql(<<~SQL, params[:id])
      SELECT c.seq,c.started,c.kind,c.label,c.model,c.level,c.ip,c.state,c.usd,c.basis,
             l.endpoint,l.request_bytes,l.response_bytes,l.http_status,l.provider_id,l.failure,l.capture_issue
      FROM generation_calls c LEFT JOIN ai_call_logs l ON l.call_seq=c.seq
      WHERE c.run_id=? ORDER BY c.seq
    SQL
    render json:{calls:rows}
  end

  def payload
    bytes = AiCallLog.download(params[:id], params[:seq], params[:part])
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data bytes, type:"application/octet-stream", disposition:"attachment",
      filename:"menu-lens-#{params[:seq]}-#{params[:part]}.json"
    response.headers["Cache-Control"] = "private, no-store"
  end
  private
  def authenticate
    value=cookie_token("ml_admin")
    @admin_id=Store.sha(ENV["ADMIN_PIN_VERIFIER"]+value) if value && ENV["ADMIN_PIN_VERIFIER"].present?
    raise Problem.new(401,"Sign in to manage generation settings.") unless @admin_id && Store.first("SELECT 1 FROM admin_sessions WHERE id=? AND expires>?",@admin_id,Store.now)
  end
end
