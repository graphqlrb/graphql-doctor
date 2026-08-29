# frozen_string_literal: true

require "optparse"
require_relative "../doctor"
require_relative "reporters/text"

module GraphQL
  module Doctor
    class CLI
      HELP = <<~TEXT
        Usage: graphql-doctor COMMAND [options] [paths]

        Commands:
          check [paths]       Check resolver contracts (default)
          dump-schema        Dump runtime schema as JSON
          coverage           Show source/runtime mapping coverage
          explain CODE       Explain a diagnostic
          version            Print the version
      TEXT

      def self.start(argv = ARGV, out: $stdout, err: $stderr)
        new(argv, out: out, err: err).run
      end

      def initialize(argv, out:, err:)
        @argv = argv.dup
        @out = out
        @err = err
      end

      def run
        if %w[help --help -h].include?(@argv.first)
          @out.puts(HELP)
          return 0
        end

        command = @argv.first&.start_with?("-") ? "check" : (@argv.shift || "check")
        case command
        when "version", "--version", "-v" then @out.puts(VERSION)
        when "help", "--help", "-h" then @out.puts(HELP)
        else
          @err.puts("Command #{command.inspect} is not implemented yet")
          return 2
        end
        0
      rescue Error, OptionParser::ParseError => e
        @err.puts(e.message)
        2
      end
    end
  end
end
