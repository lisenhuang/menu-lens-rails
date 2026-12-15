module ApplicationHelper
  # Each R2 release has a content hash. Relative imports stay in the same release directory.
  def site_asset(file)
    prefix=ENV["R2_SITE_PREFIX"]
    prefix.present? ? "/#{prefix}/#{file}" : "/#{file}"
  end

  def menu_date(date) = Date.iso8601(date.to_s.first(10)).strftime("%-d %b %Y")
  def restaurant_address(place)
    address=place["address"].to_s.strip
    address unless address.match?(/\A-?\d+(?:\.\d+)?\s*,\s*-?\d+(?:\.\d+)?\z/)
  end
  def maps_url(place)
    loc=[place["name"],restaurant_address(place)].compact_blank.join(", ")
    q={api:1,query:loc}
    q[:query_place_id]=place["placeId"] if place["placeId"].present? && !place["placeId"].start_with?("osm-","venue-")
    "https://www.google.com/maps/search/?"+URI.encode_www_form(q)
  end
end
