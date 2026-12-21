class AltTextJob < ApplicationJob
  def perform(photo_id)
    photo = Photo.find(photo_id)
    return if ENV['ANTHROPIC_API_KEY'].blank?
    raise UnprocessedPhotoError unless photo.has_dimensions?

    body = {
      model: ENV.fetch('ANTHROPIC_MODEL', 'claude-sonnet-5-6'),
      # Thinking counts toward this limit, so it needs more room than the alt text itself.
      max_tokens: 4096,
      system: instructions,
      messages: [
        {
          role: 'user',
          content: [
            {
              type: "image",
              source: {
                type: "url",
                url: photo.claude_url
              }
            },
            {
              type: "text",
              text: "Write an alt text for this image."
            }
          ]
        }
      ]
    }

    response = Claude.new.create_message(body)
    raise "Claude declined to write alt text for photo #{photo_id}" if response['stop_reason'] == 'refusal'

    # The response can begin with thinking blocks, so find the text by type rather than by position.
    alt_text = response['content']&.find { |block| block['type'] == 'text' }&.dig('text')&.strip
    raise "Claude returned no alt text for photo #{photo_id}" if alt_text.blank?
    photo.auto_generated_alt_text = alt_text
    photo.alt_text_needs_review = true
    photo.save!
  end

  private

  def instructions
    <<~PROMPT
      You are an expert at writing alt text for images for accessibility purposes. Your job is to receive an image and write a short alt text that describes its contents objectively.

      <instructions>
        - Keep the description factual and objective. Omit subjective details such as the mood of the image.
        - Use present participles (verbs ending in -ing) without auxiliary verbs rather than present tense verbs when describing actions (for example, "a dog running on the beach," not "a dog runs on the beach" or "a dog is running on the beach").
        - Do not specify if the image is in color or black and white.
        - Follow Chicago Manual of Style 18 conventions.
        - The alt text must be less than 1,000 characters.
        - Output ONLY the alt text itself with no preamble, explanation, or additional text. The user should be able to copy and paste your entire response directly as the alt text.
      </instructions>
    PROMPT
  end
end
