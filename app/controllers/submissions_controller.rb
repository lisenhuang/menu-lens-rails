class SubmissionsController < ApiController
  def verify
    ready!
    rate("verify",12,3600)
    token,result=Submissions.verify(body(6000),client_ip,city)
    response.set_cookie("ml_session",cookie_options("/api",86400).merge(value:token))
    response.set_cookie("ml_job",cookie_options("/api/jobs/#{result[:id]}",2592000).merge(value:token))
    render json:result
  end
  def places
    rate("places",24,600)
    q=Store.clean(body(2500)["query"],220,"Restaurant search")
    raise Problem.new(400,"Type a restaurant name to search.") if q.length<2
    # Older forms can only display the name and address in the Google prediction.
    render json:Places.search(q,"name",nil)
  end
  def autocomplete
    rate("places-autocomplete",90,600)
    request_data=body(2500)
    field=request_data["field"]
    raise Problem.new(400,"Choose a name or address.") unless %w[name address].include?(field)
    q=Store.clean(request_data["query"],field=="name" ? 180 : 400,"Search")
    raise Problem.new(400,"Type at least two characters.") if Store.normalize(q).length<2
    render json:Places.search(q,field,places_token(request_data))
  end
  def place_details
    rate("places-details",24,600)
    request_data=body(2500)
    ticket=Store.clean(request_data["ticket"],1500,"Suggestion")
    render json:Places.details(ticket,places_token(request_data))
  end

  private
  def places_token(data)
    token=data["sessionToken"]
    raise Problem.new(400,"Start a new search.") unless token.is_a?(String) && token.match?(/\A[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}\z/i)
    token
  end
end
