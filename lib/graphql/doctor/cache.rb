# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require_relative "source/index"

module GraphQL
  module Doctor
    class Cache
      FORMAT_VERSION = 3

      def initialize(directory: ".graphql-doctor/cache")
        @directory = directory
      end

      def fetch(path, config_digest: "")
        begin
          source = File.binread(path)
        rescue SystemCallError
          return yield
        end

        key = Digest::SHA256.hexdigest(
          [File.expand_path(path), source, VERSION, FORMAT_VERSION, config_digest].join("\0")
        )
        cache_path = File.join(@directory, "#{key}.json")
        if File.file?(cache_path)
          begin
            return Source::Index.from_h(JSON.parse(File.read(cache_path)))
          rescue StandardError
            nil
          end
        end

        value = yield(source)
        begin
          FileUtils.mkdir_p(@directory)
          File.write(cache_path, JSON.generate(value.to_h))
        rescue SystemCallError
          nil
        end
        value
      end
    end
  end
end
