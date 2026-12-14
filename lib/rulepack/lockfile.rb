# frozen_string_literal: true

require 'yaml'
require_relative 'io'

# Lockfile — pins (pkgname, version, source_sha256) tuples for reproducible installs.
#
# Usage:
#   lock = Rulepack::Lockfile.new('rulepack.lock')
#   lock.add('memory', version: '1.0.0', source_sha256: 'abc...')
#   lock.write!
#   lock.locked?('memory', version: '1.0.0', source_sha256: 'abc...')  # => true
#
#   # Enforce during install:
#   lock.enforce!(pkgname, version: '1.0.0')
module Rulepack
  class Lockfile
    def initialize(path = nil)
      @path = path ? Pathname.new(path.to_s) : Pathname.new(Dir.pwd).join('rulepack.lock')
      @entries = {}
      load! if @path.exist?
    end

    def add(pkgname, version:, source_sha256: nil, pkgrel: nil, epoch: nil)
      @entries[pkgname.to_s] = {
        'version' => version.to_s,
        'source_sha256' => source_sha256,
        'pkgrel' => pkgrel,
        'epoch' => epoch
      }.compact
    end

    def remove(pkgname)
      @entries.delete(pkgname.to_s)
    end

    def locked?(pkgname, version: nil, source_sha256: nil, pkgrel: nil, epoch: nil)
      entry = @entries[pkgname.to_s]
      return false unless entry

      return false if version && entry['version'] != version.to_s
      return false if pkgrel && !entry['pkgrel'].nil? && entry['pkgrel'].to_s != pkgrel.to_s
      return false if epoch && !entry['epoch'].nil? && entry['epoch'].to_s != epoch.to_s
      return false if source_sha_mismatch?(entry_sha256(entry), source_sha256)

      true
    end

    def enforce!(pkgname, version:, source_sha256: nil, pkgrel: nil, epoch: nil)
      entry = @entries[pkgname.to_s]
      unless entry
        raise Rulepack::StateError, "Package '#{pkgname}' is not pinned. Run `rulepack lock #{pkgname}` first."
      end

      if version && entry['version'] != version.to_s
        raise Rulepack::StateError, "Version mismatch for '#{pkgname}': locked #{entry['version']}, requested #{version}"
      end

      if pkgrel && !entry['pkgrel'].nil? && entry['pkgrel'].to_s != pkgrel.to_s
        raise Rulepack::StateError, "Pkgrel mismatch for '#{pkgname}': locked #{entry['pkgrel']}, requested #{pkgrel}"
      end
      if epoch && !entry['epoch'].nil? && entry['epoch'].to_s != epoch.to_s
        raise Rulepack::StateError, "Epoch mismatch for '#{pkgname}': locked #{entry['epoch']}, requested #{epoch}"
      end

      locked_sha = entry_sha256(entry)
      candidate_sha = normalize_sha(source_sha256)
      if locked_sha.nil? && !candidate_sha.nil?
        raise Rulepack::StateError,
              "Source hash mismatch for '#{pkgname}': locked without a source hash, requested #{candidate_sha}"
      end
      if !locked_sha.nil? && candidate_sha.nil?
        raise Rulepack::StateError,
              "Source hash mismatch for '#{pkgname}': locked #{locked_sha}, requested no source hash"
      end
      if locked_sha && candidate_sha && locked_sha != candidate_sha
        raise Rulepack::StateError, "Source hash mismatch for '#{pkgname}': locked #{locked_sha}, requested #{candidate_sha}"
      end

      true
    end

    def entries
      @entries.dup
    end

    def write!
      Rulepack::IO.atomic_write(@path, YAML.dump({
        'version' => 1,
        'generated' => Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'),
        'packages' => @entries
      }))
    end

    private

    def entry_sha256(entry)
      normalize_sha(entry['source_sha256'] || entry[:source_sha256])
    end

    def normalize_sha(sha)
      return nil if sha.nil? || sha.to_s.strip.empty?

      sha.to_s.strip.downcase
    end

    # Fail-closed: only skip the sha check when BOTH sides lack a hash.
    # A pinned hash against a hash-less candidate (or vice versa) must not
    # silently pass --locked.
    def source_sha_mismatch?(locked_sha, candidate_sha)
      candidate_sha = normalize_sha(candidate_sha)
      return true if locked_sha.nil? != candidate_sha.nil?
      return false if locked_sha.nil?

      locked_sha != candidate_sha
    end

    def load!
      data = begin
        YAML.safe_load(@path.read, permitted_classes: [Symbol])
      rescue Psych::Exception => e
        raise Rulepack::StateError, "Lockfile at #{@path} is not valid YAML (#{e.message}). Fix or delete it."
      end
      return unless data

      unless data.is_a?(Hash)
        raise Rulepack::StateError, "Lockfile at #{@path} is corrupt: expected a YAML mapping. Fix or delete it."
      end

      entries = data['packages'] || data[:packages] || {}
      unless entries.is_a?(Hash)
        raise Rulepack::StateError, "Lockfile at #{@path} is corrupt: 'packages' must be a mapping. Fix or delete it."
      end

      entries.each do |name, entry|
        unless entry.is_a?(Hash)
          raise Rulepack::StateError,
                "Lockfile at #{@path} is corrupt: entry for '#{name}' must be a mapping. Fix or delete it."
        end
      end

      @entries = entries.transform_keys(&:to_s)
    end
  end
end
