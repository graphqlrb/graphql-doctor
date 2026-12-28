# frozen_string_literal: true

require "prism"
require_relative "doctor/version"
require_relative "doctor/location"
require_relative "doctor/diagnostic"
require_relative "doctor/config"
require_relative "doctor/ir"
require_relative "doctor/source/loader"
require_relative "doctor/source/name_mangler"
require_relative "doctor/runtime/boot_location"
require_relative "doctor/runtime/schema_loader"
require_relative "doctor/runtime/reflector"
require_relative "doctor/runtime/dump"
require_relative "doctor/correlation/correlator"
require_relative "doctor/checks/engine"
require_relative "doctor/suppression"
require_relative "doctor/runner"

module GraphQL
  module Doctor
    class Error < StandardError; end
  end
end
