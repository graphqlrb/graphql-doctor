# frozen_string_literal: true

module GraphQL
  module Doctor
    module Runtime
      # The line of the application that an exception during boot came from.
      module BootLocation
        def self.find(error, root:)
          root = File.join(File.realpath(root), "")
          path, line = frames(error).find do |file, _|
            file&.start_with?(root) && Gem.path.none? { |directory| file.start_with?(File.join(directory, "")) }
          end
          build(path, line, root) if path
        end

        def self.frames(error)
          return error.message.scan(/\A(.+?):(\d+):/).map { |path, line| [path, line.to_i] } if error.is_a?(SyntaxError)

          loader = File.join(__dir__, "schema_loader.rb")
          Array(error&.backtrace_locations).map { |frame| [frame.absolute_path, frame.lineno] }
                                           .take_while { |file, _| file != loader }
        end

        def self.build(path, line, root)
          lines = File.binread(path).lines
          text = lines[line - 1].to_s.chomp
          indent = text[/\A\s*/].bytesize
          offset = lines.first(line - 1).sum(&:bytesize)
          Location.new(
            path: path.delete_prefix(root), start_line: line, end_line: line,
            start_column: indent, end_column: text.bytesize,
            start_offset: offset + indent, end_offset: offset + text.bytesize
          )
        end

        private_class_method :frames, :build
      end
    end
  end
end
