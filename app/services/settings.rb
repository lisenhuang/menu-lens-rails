module Settings
  MODELS = JSON.parse(Rails.root.join("config/models.json").read)
  IMAGES = MODELS.fetch("imageModels")
  READERS = MODELS.fetch("readingModels")
  IMAGE_CONCURRENCY = (1..8)
  module_function
  def current
    default = ENV["OPENAI_VISION_MODEL"].presence || "gpt-6.1-terra"
    base = {"model"=>ENV["OPENAI_IMAGE_MODEL"].presence || "gpt-image-2.6-sunburst", "quality"=>"high", "readingModel"=>default, "reasoning"=>"medium"}
    base["maxDishes"] = 200
    concurrency = ENV["MENU_IMAGE_CONCURRENCY"].to_i
    base["imageConcurrency"] = IMAGE_CONCURRENCY.cover?(concurrency) ? concurrency : 4
    saved = Store.first("SELECT value FROM generation_settings WHERE id=1")
    result = base.merge(saved ? JSON.parse(saved["value"]) : {})
    result["readingModel"] = default unless READERS.key?(result["readingModel"])
    result["reasoning"] = "medium" unless READERS.dig(result["readingModel"],"efforts")&.include?(result["reasoning"])
    result
  end
  def save(body)
    value = body.slice("model","quality","reasoning","readingModel","imageConcurrency","maxDishes")
    raise Problem.new(400,"Choose a supported image model and rendering quality.") unless IMAGES.dig(value["model"],value["quality"])
    if value.key?("maxDishes")
      limit = value["maxDishes"]
      raise Problem.new(400,"Enter a positive whole number for the dish limit.") unless limit.is_a?(Integer) && limit.positive?
    end
    if value.key?("imageConcurrency")
      count = value["imageConcurrency"]
      raise Problem.new(400,"Choose a whole number of images from #{IMAGE_CONCURRENCY.min} to #{IMAGE_CONCURRENCY.max}.") unless count.is_a?(Integer) && IMAGE_CONCURRENCY.cover?(count)
    end
    Store.transaction do
      value["readingModel"] = current.fetch("readingModel") unless value.key?("readingModel")
      raise Problem.new(400,"Choose a supported reading model and thinking level.") unless READERS.dig(value["readingModel"],"efforts")&.include?(value["reasoning"])
      Store.sql(<<~SQL, value.to_json)
        INSERT INTO generation_settings (id,value) VALUES (1,?)
        ON CONFLICT(id) DO UPDATE SET value=json_patch(generation_settings.value, excluded.value)
      SQL
      current
    end
  end
end
