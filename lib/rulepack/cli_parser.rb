# frozen_string_literal: true

require 'pathname'
require_relative 'errors'

module Rulepack
  module CliParser
    module_function

    # Parses ARGV for verification and repair tools
    # Returns a Hash with symbolized options
    def parse(argv_array)
      args = argv_array.dup

      options = {
        package_name: nil,
        target: nil,
        project_path: nil,
        dry_run: false,
        auto: false,
        force: false,
        needed: false,
        select: false,
        on_collision: nil,
        verbose: false,
        check_mode: false,
        targets_mode: false,
        rules_to: nil,
        apply: false,
        yes: false,
        quiet: false
      }

      positional = []
      i = 0
      while i < args.length
        arg = args[i]
        case arg
        when '--target', '-t'
          raise Rulepack::MissingOptionValue, 'Missing value for --target' if i + 1 >= args.length
          options[:target] = args[i + 1]
          i += 2
        when '--project', '-p'
          raise Rulepack::MissingOptionValue, 'Missing path for --project' if i + 1 >= args.length
          options[:project_path] = args[i + 1]
          i += 2
        when '--on-collision'
          raise Rulepack::MissingOptionValue, 'Missing value for --on-collision' if i + 1 >= args.length
          val = args[i + 1].downcase
          unless %w[stop ignore overwrite append].include?(val)
            raise Rulepack::InvalidOptionValue, "Invalid collision strategy: #{val}. Valid: stop, ignore, overwrite, append"
          end
          options[:on_collision] = val
          i += 2
        when '--dry-run'
          options[:dry_run] = true
          i += 1
        when '--auto'
          options[:auto] = true
          i += 1
        when '--force', '-f'
          options[:force] = true
          i += 1
        when '--needed'
          options[:needed] = true
          i += 1
        when '--select'
          if i + 1 < args.length && !args[i + 1].start_with?('-')
            options[:select] = args[i + 1].split(',').map(&:strip).reject(&:empty?)
            i += 2
          else
            options[:select] = :interactive
            i += 1
          end
        when '--verbose', '-v'
          options[:verbose] = true
          i += 1
        when '--check'
          options[:check_mode] = true
          i += 1
        when '--strict', '-s'
          options[:strict] = true
          i += 1
        when '--format'
          raise Rulepack::MissingOptionValue, 'Missing value for --format' if i + 1 >= args.length
          fmt_val = args[i + 1].downcase
          unless %w[text json yaml jsonl].include?(fmt_val)
            raise Rulepack::InvalidOptionValue, "Invalid --format value: #{fmt_val}. Valid: text, json, yaml, jsonl"
          end
          options[:format] = fmt_val.to_sym
          i += 2
        when '--rules-to'
          raise Rulepack::MissingOptionValue, 'Missing value for --rules-to' if i + 1 >= args.length
          val = args[i + 1].downcase
          unless %w[rules_dir rules_file].include?(val)
            raise Rulepack::InvalidOptionValue, "Invalid --rules-to value: #{val}. Valid: rules_dir, rules_file"
          end
          options[:rules_to] = val
          i += 2
        when '--targets'
          options[:targets_mode] = true
          i += 1
        when '--apply'
          options[:apply] = true
          i += 1
        when '--locked'
          options[:locked] = true
          i += 1
        when '--remove'
          options[:remove] = true
          i += 1
        when '--yes', '--noconfirm'
          options[:yes] = true
          i += 1
        when '--quiet', '-q'
          options[:quiet] = true
          i += 1
        else
          positional << arg
          i += 1
        end
      end

      options[:package_name] = positional.first
      options[:positional] = positional
      options
    end
  end
end
