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
          @config_digest = Digest::SHA256.hexdigest(JSON.generate(config.values))
        end

        def load(paths = [], jobs: 1)
          files = discover(paths)
          return Index.new.freeze! if files.empty?

          indexes = parse_files(files, jobs.to_i)
          indexes.reduce(Index.new, &:merge).freeze!
        end

        def discover(paths = [])
          patterns = paths.empty? ? @config["include"] : paths
          included = patterns.flat_map { |pattern| expand(pattern) }.uniq
          excluded = @config["exclude"].flat_map { |pattern| expand(pattern) }
          (included - excluded).select { |path| File.file?(path) && File.extname(path) == ".rb" }.sort
        end

        private

        def parse_files(files, jobs)
          workers = jobs.clamp(1, files.length)
          return files.map { |path| parse(path) } if workers == 1

          pairs = if Process.respond_to?(:fork) && RUBY_ENGINE == "ruby"
                    parse_with_forks(files, workers)
                  else
                    parse_with_threads(files, workers)
                  end
          indexes = pairs.to_h
          files.map { |path| indexes.fetch(path) }
        end

        def parse_with_threads(files, workers)
          queue = Queue.new
          files.each { |path| queue << path }
          Array.new(workers) do
            Thread.new do
              results = []
              until queue.empty?
                path = queue.pop(true)
                results << [path, parse(path)]
              end
              results
            rescue ThreadError
              results
            end
          end.flat_map(&:value)
        end

        def parse_with_forks(files, workers)
          chunks = Array.new(workers) { [] }
          files.each_with_index { |path, index| chunks[index % workers] << path }
          children = chunks.map { |chunk| fork_worker(chunk) }
          children.flat_map do |pid, reader|
            response = JSON.parse(reader.read)
            reader.close
            Process.wait(pid)
            raise Error, response["message"] if response["status"] == "error"

            response.fetch("indexes").map do |entry|
              [entry.fetch("path"), Index.from_h(entry.fetch("index"))]
            end
          end
        end

        def fork_worker(files)
          reader, writer = IO.pipe
          pid = Process.fork do
            reader.close
            begin
              indexes = files.map { |path| {"path" => path, "index" => parse(path).to_h} }
              writer.write(JSON.generate("status" => "ok", "indexes" => indexes))
            rescue StandardError => e
              writer.write(JSON.generate("status" => "error", "message" => e.message))
            ensure
              writer.close
            end
            exit! 0
          end
          writer.close
          [pid, reader]
        end

        def expand(pattern)
          path = File.expand_path(pattern, @root)
          return Dir.glob(File.join(path, "**/*.rb")) if File.directory?(path)
          return [path] if File.file?(path)

          Dir.glob(path)
        end

        def parse(path)
          return @cache.fetch(path, config_digest: @config_digest) { |source| parse_uncached(path, source) } if @cache

          parse_uncached(path)
        end

        def parse_uncached(path, source = nil)
          source ||= File.binread(path)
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
