require "zlib"

class AiCallLog
  MAX_BYTES = 100_000_000
  PARTS = %w[request response].freeze

  def initialize(seq)
    @seq = seq
  end

  def self.key(seq, part)
    raise ArgumentError unless PARTS.include?(part)
    "data/ai-logs/#{Integer(seq)}/#{part}.json.gz"
  end

  def request(endpoint, body)
    capture("request", body) do
      Store.sql("INSERT INTO ai_call_logs(call_seq,endpoint) VALUES(?,?) RETURNING call_seq", @seq, endpoint)
    end
  end

  def response(reply)
    request_id = reply["x-request-id"].to_s[/\A[\w.-]{1,128}\z/]
    capture("response", reply.body.to_s) do
      # A slow reply can arrive after newer calls have already displaced this one.
      Store.sql("UPDATE ai_call_logs SET http_status=?,provider_id=? WHERE call_seq=? RETURNING call_seq",
                reply.code.to_i, request_id, @seq)
    end
  end

  def failure(error)
    detail = error.is_a?(Problem) ? error.message : error.class.name
    detail += " (#{error.cause.class.name})" if error.cause
    Store.sql("UPDATE ai_call_logs SET failure=? WHERE call_seq=?", detail, @seq)
  rescue StandardError => e
    warn_storage(e)
  end

  def self.download(run_id, seq, part)
    raise ActiveRecord::RecordNotFound unless PARTS.include?(part)
    row = Store.first(<<~SQL, run_id, seq)
      SELECT l.call_seq FROM ai_call_logs l JOIN generation_calls c ON c.seq=l.call_seq
      WHERE c.run_id=? AND l.call_seq=? AND l.#{part}_bytes>0
    SQL
    raise ActiveRecord::RecordNotFound unless row
    Zlib.gunzip(Objects.request(key(row.fetch("call_seq"), part)))
  end

  # Called inside the transaction that records a completed write. Whole calls
  # are evicted in start order, even if responses arrive in a different order.
  def self.trim!
    stale = Store.sql(<<~SQL, MAX_BYTES)
      SELECT call_seq, request_bytes, response_bytes FROM (
        SELECT *, SUM(request_bytes + response_bytes) OVER (ORDER BY call_seq DESC) AS newest_bytes
        FROM ai_call_logs
      ) WHERE newest_bytes > ?
    SQL
    stale.each do |row|
      seq = row.fetch("call_seq")
      PARTS.each { |part| enqueue_delete(key(seq, part)) if row.fetch("#{part}_bytes").positive? }
      Store.sql("DELETE FROM ai_call_logs WHERE call_seq=?", seq)
    end
  end

  def self.enqueue_delete(key)
    Store.sql("INSERT OR IGNORE INTO object_cleanup(key) VALUES(?)", key)
  end

  # A process can stop between an R2 PUT and committing its byte count.
  def self.recover!
    Store.sql("INSERT OR IGNORE INTO object_cleanup(key) SELECT key FROM ai_log_writes")
    Store.sql("DELETE FROM ai_log_writes")
    trim!
  end

  private

  def capture(part, body)
    key = self.class.key(@seq, part)
    reserved = Store.transaction do
      next false if yield.empty?
      Store.sql("INSERT INTO ai_log_writes(key) VALUES(?)", key)
      true
    end
    return unless reserved
    # Authentication travels in headers. Also mask key-shaped strings in
    # provider error messages, including partially masked invalid-key errors.
    body = body.b.gsub(/\bsk-[A-Za-z0-9_.*-]{8,}/n, "[REDACTED]") if body.include?("sk-")
    compressed = Zlib.gzip(body, level: Zlib::BEST_SPEED)
    size = compressed.bytesize
    Objects.request(key, method: :put, body: compressed, type: "application/gzip") if size <= MAX_BYTES
    Store.transaction do
      kept = Store.first(<<~SQL, size, @seq, size, MAX_BYTES)
        UPDATE ai_call_logs SET #{part}_bytes=? WHERE call_seq=?
        AND request_bytes+response_bytes+? <= ? RETURNING call_seq
      SQL
      unless kept
        self.class.enqueue_delete(key) if size <= MAX_BYTES
        Store.sql("UPDATE ai_call_logs SET capture_issue=? WHERE call_seq=?", "#{part.capitalize} exceeded the archive budget.", @seq)
      end
      Store.sql("DELETE FROM ai_log_writes WHERE key=?", key)
      self.class.trim!
    end
  rescue StandardError => e
    warn_storage(e)
    return unless reserved
    # A failed PUT may still have reached R2.
    begin
      Store.transaction do
        self.class.enqueue_delete(key)
        Store.sql("DELETE FROM ai_log_writes WHERE key=?", key)
        Store.sql("UPDATE ai_call_logs SET capture_issue=? WHERE call_seq=?", "#{part.capitalize} could not be archived.", @seq)
      end
    rescue StandardError => cleanup_error
      warn_storage(cleanup_error)
    end
  end

  def warn_storage(error)
    Rails.logger.warn("AI log #{@seq} storage failure (#{error.class.name})")
  end
end
