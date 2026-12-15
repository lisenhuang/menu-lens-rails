module Places
  extend self
  def map_bytes
    @map_bytes ||= if ENV["R2_MAP_KEY"].present?
      Objects.request(ENV["R2_MAP_KEY"])
    elsif ENV["NZ_RESTAURANT_INDEX"].present?
      File.binread(ENV.fetch("NZ_RESTAURANT_INDEX"))
    end
  end
  def text(value) = Store.search(value).gsub(/\bmt\b/, "mount")
  def directory
    @directory ||= JSON.parse(Rails.root.join("config/restaurant-branches.json").read).flat_map do |g|
      g["branches"].map { |b| b.merge("name"=>g["name"],"aliases"=>g["aliases"],"fullAddress"=>true,"attributions"=>[{"provider"=>g["name"]+" locations","providerUri"=>g["source"]}]) }
    end
  end
  def entries
    @entries ||= begin
      @ids=directory.pluck("id").to_set
      other=map_bytes ? JSON.parse(map_bytes)["places"].reject { |p| @ids.include?(p["id"]) } : []
      (directory+other).map { |p| [p.except("aliases"), text([p["name"],*p["aliases"],p["branch"],p["address"]].join(" ")),text(p["name"])] }
    end
  end
  def lookup(query)
    key=text(query)
    terms=key.split
    return {places:[],source:"directory"} if terms.empty?
    local=entries.select { |_,search,_| terms.all? { |term| search.include?(term) } }
      .sort_by { |p,_,n| [n==key ? 0 : n.start_with?(key) ? 1 : n.include?(key) ? 2 : 3,p["fullAddress"] ? 0 : 1,p["name"]] }
      .first(20).map(&:first)
    {places:local,source:local.any? { |p| !@ids.include?(p["id"]) } ? "osm" : "directory"}
  end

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

  def autocomplete(query,field,token)
    data=google(":autocomplete",SUGGEST_FIELDS,{input:query,languageCode:"en",regionCode:"nz",sessionToken:token,locationBias:NZ_BIAS})
    predictions=Array(data&.dig("suggestions")).filter_map do |row|
      p=row["placePrediction"]
      next unless p && p["placeId"].to_s.match?(/\A[\w-]{5,255}\z/)
      next if field=="name" && (Array(p["types"]) & %w[establishment point_of_interest food restaurant cafe bakery]).empty?
      name=p.dig("structuredFormat","mainText","text")
      next if name.blank?
      id=p["placeId"]
      ticket=Rails.application.message_verifier(:places).generate(id,purpose:token,expires_in:5.minutes)
      {"name"=>name,"address"=>p.dig("structuredFormat","secondaryText","text"),"ticket"=>ticket}
    end
    if predictions.empty?
      return lookup(query) if field=="name"
      return {places:[],source:data ? "google" : "unavailable"}
    end

    # Keep known branches available if Google returns only part of a chain.
    if field=="name"
      directory.each do |place|
        next unless [place["name"],*place["aliases"]].any? { |n| text(n)==text(query) }
        street=text(place["address"].split(",").first).sub(/\A(?:\w+ )?\d+ /,"")
        same=predictions.find { |p| text(p["address"]).include?(street) }
        same ? same["branch"]=place["branch"] : predictions.push(place.except("aliases"))
      end
    end
    {places:predictions,source:"google"}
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
