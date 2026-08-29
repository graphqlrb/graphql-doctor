# frozen_string_literal: true

require "prism"
require_relative "doctor/version"
require_relative "doctor/location"
require_relative "doctor/diagnostic"
require_relative "doctor/config"

module GraphQL
  module Doctor
    class Error < StandardError; end
  end
end
