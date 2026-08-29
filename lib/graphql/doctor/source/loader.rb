# frozen_string_literal: true

require_relative "../cache"
require_relative "file_visitor"

module GraphQL
  module Doctor
    module Source
      class Loader
        def initialize(root: Dir.pwd, config: Config.new, cache: true)
          @root = File.expand_path(root)
          @config = config
          @cache = cache && Cache.new(directory: File.join(@root, ".graphql-doctor/cache"))
        end

        def load(paths = [], jobs: 1)
          files = discover(paths)
          return Index.new if files.empty?

          queue = Queue.new
          files.each { |path| queue << path }
          indexes = Array.new([jobs.to_i, files.length].min) do
            Thread.new do
              results = []
              results << parse(queue.pop(true)) until queue.empty?
              results
            rescue ThreadError
              results
            end
          end.flat_map(&:value)
          indexes.reduce(Index.new, &:merge)
        end

        def discover(paths = [])
          patterns = paths.empty? ? @config["include"] : paths
          included = patterns.flat_map { |pattern| expand(pattern) }.uniq
          excluded = @config["exclude"].flat_map { |pattern| expand(pattern) }
          (included - excluded).select { |path| File.file?(path) && File.extname(path) == ".rb" }.sort
        end

        private

        def expand(pattern)
          path = File.expand_path(pattern, @root)
          return Dir.glob(File.join(path, "**/*.rb")) if File.directory?(path)
          return [path] if File.file?(path)

          Dir.glob(path)
        end

        def parse(path)
          return @cache.fetch(path) { parse_uncached(path) } if @cache

          parse_uncached(path)
        end

        def parse_uncached(path)
          source = File.binread(path)
          result = Prism.parse(source)
          relative_path = path.delete_prefix("#{@root}/")
          return parse_failure(relative_path, result) if result.failure?

          visitor = FileVisitor.new(path: relative_path, source: source, comments: result.comments)
          visitor.visit(result.value)
          visitor.index
        rescue SystemCallError => e
          Index.new(diagnostics: [diagnostic("GQLD104", e.message, path, 1, 0)])
        end

        def parse_failure(path, result)
          diagnostics = result.errors.map do |error|
            diagnostic("GQLD104", error.message, path, error.location.start_line, error.location.start_column)
          end
          Index.new(diagnostics: diagnostics)
        end

        def diagnostic(code, message, path, line, column)
          Diagnostic.new(
            code: code,
            severity: "error",
            message: message,
            location: Location.new(
              path: path, start_line: line, end_line: line, start_column: column,
              end_column: column + 1, start_offset: 0, end_offset: 1
            )
          )
        end
      end
    end
  end
end
