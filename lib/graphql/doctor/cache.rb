# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require_relative "source/index"

module GraphQL
  module Doctor
    class Cache
      def initialize(directory: ".graphql-doctor/cache")
        @directory = directory
      end

      def fetch(path, config_digest: "")
        key = Digest::SHA256.hexdigest([File.binread(path), VERSION, config_digest].join("\0"))
        cache_path = File.join(@directory, "#{key}.json")
        return Source::Index.from_h(JSON.parse(File.read(cache_path))) if File.file?(cache_path)

        value = yield
        FileUtils.mkdir_p(@directory)
        File.write(cache_path, JSON.generate(value.to_h))
        value
      end
    end
  end
end
