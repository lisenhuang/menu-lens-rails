module Places
  extend self
  NZ_BIAS={rectangle:{low:{latitude:-47.4,longitude:166.3},high:{latitude:-34.3,longitude:178.6}}}.freeze
  SUGGEST_FIELDS="suggestions.placePrediction.placeId,suggestions.placePrediction.structuredFormat,suggestions.placePrediction.types"
  # Use the prediction for the business name. Requesting displayName in Details would trigger Pro pricing.
  DETAIL_FIELDS="id,formattedAddress,location,attributions"

  def google(path,fields,params=nil)
    key=ENV["GOOGLE_PLACES_API_KEY"]
    return if key.blank?
    reply=HttpClient.call("https://places.googleapis.com/v1/places#{path}",
      method:params ? :post : :get,timeout:6,body:params&.to_json,
      headers:{"Content-Type"=>"application/json","X-Goog-Api-Key"=>key,"X-Goog-FieldMask"=>fields})
    unless reply.is_a?(Net::HTTPSuccess)
      Rails.logger.warn("Google Places returned HTTP #{reply.code}")
      return
    end
    JSON.parse(reply.body)
  rescue IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, JSON::ParserError => e
    Rails.logger.warn("Google Places unavailable (#{e.class})")
    nil
  end

  def search(query,field,token)
    params={input:query,languageCode:"en",regionCode:"nz",sessionToken:token,locationBias:NZ_BIAS}.compact
    data=google(":autocomplete",SUGGEST_FIELDS,params)
    predictions=Array(data&.dig("suggestions")).filter_map do |row|
      p=row["placePrediction"]
      next unless p && p["placeId"].to_s.match?(/\A[\w-]{5,255}\z/)
      next if field=="name" && (Array(p["types"]) & %w[establishment point_of_interest food restaurant cafe bakery]).empty?
      name=p.dig("structuredFormat","mainText","text")
      next if name.blank?
      id=p["placeId"]
      result={"name"=>name,"address"=>p.dig("structuredFormat","secondaryText","text")}
      if token
        result["ticket"]=Rails.application.message_verifier(:places).generate(id,purpose:token,expires_in:5.minutes)
      else
        next if result["address"].blank?
        result["id"]=id
      end
      result
    end
    {places:predictions,source:data ? "google" : "unavailable"}
  end

  def details(ticket,token)
    id=Rails.application.message_verifier(:places).verified(ticket,purpose:token)
    raise Problem.new(400,"Choose a current suggestion.") unless id
    params=URI.encode_www_form(sessionToken:token,languageCode:"en")
    data=google("/#{id}?#{params}",DETAIL_FIELDS)
    unless data && data["id"]==id && data["formattedAddress"].present?
      raise Problem.new(503,"We couldn’t get this address. Enter it manually or try again.")
    end
    {id:id,address:data["formattedAddress"],lat:data.dig("location","latitude"),lng:data.dig("location","longitude"),
      attributions:data["attributions"] || []}
  end
end
